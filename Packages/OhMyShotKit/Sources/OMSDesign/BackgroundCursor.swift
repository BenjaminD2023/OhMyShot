import CoreFoundation
import Darwin

/// Lets OhMyShot hide and change the pointer while another app is in front: the capture overlay before macOS makes
/// OhMyShot the active app, or when it never does, and Quick Access cards, which never make it active. The
/// window server ignores cursor changes from an app in the background, and after a global shortcut activation comes late
/// or not at all (`NSApp.isActive` can even say true meanwhile). The hide then never took, and the system's pointer showed
/// beside the drawn crosshair. Private window-server API, looked up at run time; where it is missing nothing changes.
@MainActor
public enum BackgroundCursor {
    /// What asks for it: it stays allowed while either still does, so one letting go leaves the other's pointer alone.
    public enum Holder: Sendable {
        case overlay
        case quickAccess
    }

    private typealias MainConnection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    private static var holders: Set<Holder> = []

    public static func allow(_ allowed: Bool, for holder: Holder = .overlay) {
        if allowed { holders.insert(holder) } else { holders.remove(holder) }
        let process = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connection = dlsym(process, "CGSMainConnectionID"), let set = dlsym(process, "CGSSetConnectionProperty") else { return }
        let id = unsafeBitCast(connection, to: MainConnection.self)()
        _ = unsafeBitCast(set, to: SetProperty.self)(id, id, "SetsCursorInBackground" as CFString, holders.isEmpty ? kCFBooleanFalse : kCFBooleanTrue)
    }
}
