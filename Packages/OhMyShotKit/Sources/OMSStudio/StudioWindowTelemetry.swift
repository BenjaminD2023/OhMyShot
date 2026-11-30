import AppKit
import ApplicationServices

enum StudioWindowTelemetry {
    static func geometry(for window: CGWindowID, at time: Double) -> StudioTelemetry.WindowGeometry? {
        guard let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first,
              let rect = bounds(info), rect.width > 0, rect.height > 0 else { return nil }
        let bounds = CGRect(x: rect.minX, y: CGDisplayBounds(CGMainDisplayID()).height - rect.maxY, width: rect.width, height: rect.height)
        let screen = NSScreen.screens.max {
            let a = $0.frame.intersection(bounds), b = $1.frame.intersection(bounds)
            return a.width * a.height < b.width * b.height
        }
        return .init(time: time, bounds: bounds, pixelsPerPoint: Double(screen?.backingScaleFactor ?? 1))
    }

    static func owner(of window: CGWindowID) -> pid_t? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first?[kCGWindowOwnerPID as String] as? pid_t
    }

    static func focusedWindow(of pid: pid_t) -> CGWindowID? {
        guard AXIsProcessTrusted() else { return nil }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let windows = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.05)
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, [kAXPositionAttribute, kAXSizeAttribute] as CFArray, [], &values) == .success,
              let values = values as? [AnyObject], values.count == 2,
              CFGetTypeID(values[0]) == AXValueGetTypeID(), CFGetTypeID(values[1]) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(values[0] as! AXValue, .cgPoint, &position),
              AXValueGetValue(values[1] as! AXValue, .cgSize, &size) else { return nil }
        let frame = CGRect(origin: position, size: size)
        let matching = windows.filter { info in
            guard let r = bounds(info) else { return false }
            return abs(r.minX - frame.minX) <= 1 && abs(r.minY - frame.minY) <= 1 && abs(r.maxX - frame.maxX) <= 1 && abs(r.maxY - frame.maxY) <= 1
        }
        return matching.count == 1 ? matching[0][kCGWindowNumber as String] as? CGWindowID : nil
    }

    private static func bounds(_ info: [String: Any]) -> CGRect? {
        guard let data = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: data)
    }
}
