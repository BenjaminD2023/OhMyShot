import AppKit
import CoreGraphics
import OMSCore
import ScreenCaptureKit

/// A window that can be captured on its own.
nonisolated public struct WindowTarget: Equatable, Sendable {
    public let id: CGWindowID
    /// The window's frame in AppKit's global space.
    public let frame: CGRect
    public let ownerName: String
    public let title: String?
    /// The process that owns the window, which window mode asks for the parts of it (`ElementChain`); nil when not
    /// known.
    public let pid: pid_t?

    public init(id: CGWindowID, frame: CGRect, ownerName: String, title: String?, pid: pid_t? = nil) {
        self.id = id
        self.frame = frame
        self.ownerName = ownerName
        self.title = title
        self.pid = pid
    }

    /// The display holding most of this window, independent of the pointer or the selector's host.
    public func display(in layout: DisplayLayout) -> DisplayInfo? {
        layout.displays.filter { frame.intersects($0.frame) }.max {
            let a = frame.intersection($0.frame), b = frame.intersection($1.frame)
            return a.width * a.height < b.width * b.height
        } ?? layout.primary
    }
}

nonisolated struct TransientWindow: Equatable, Sendable {
    let id: CGWindowID
    let ownerPID: pid_t
    let frame: CGRect
    let keepsWhenPresent: Bool
}

nonisolated struct OnScreenWindowOwner: Equatable, Sendable {
    let id: CGWindowID
    let ownerPID: pid_t
}

/// The on-screen windows, front to back, read once when window selection starts. Hit-testing the
/// pointer against this snapshot is plain arithmetic, so hovering costs nothing per event.
///
/// Standard windows and eligible elevated surfaces from other apps appear here; this app's own elevated panels do not.
public enum WindowCatalog {
    /// A shareable window from any display or Space. Kept separate from the visible hit-test catalog:
    /// windows on different Spaces may occupy exactly the same coordinates.
    struct Choice: Equatable {
        let target: WindowTarget
        let processID: pid_t
        let isOnScreen: Bool
        var layer = 0

        func matches(_ query: String) -> Bool {
            query.split(whereSeparator: \.isWhitespace).allSatisfy {
                "\(target.ownerName) \(target.title ?? "")".localizedStandardContains(String($0))
            }
        }
    }

    static func choices(from windows: [SCWindow], layout: DisplayLayout) -> [Choice] {
        let order = Dictionary(uniqueKeysWithValues: snapshot(layout: layout, excludingPID: getpid()).enumerated().map { ($0.element.id, $0.offset) })
        return windows.compactMap { window -> Choice? in
            guard let app = window.owningApplication, app.processID != getpid(),
                  window.frame.width >= 100, window.frame.height >= 80,
                  window.windowLayer >= 0 else { return nil }
            // Some games use an elevated full-screen window. Ordinary app windows and these full-screen
            // surfaces are selectable. Menus, tooltips, desktops and our own panels are not.
            let fillsDisplay = layout.displays.contains {
                let screen = layout.flipped($0.frame)
                return window.frame.insetBy(dx: -1, dy: -1).contains(screen)
            }
            let isRegularApplication = NSRunningApplication(processIdentifier: app.processID)?.activationPolicy == .regular
            guard Self.isSelectableWindow(
                layer: window.windowLayer,
                isOnScreen: window.isOnScreen,
                isRegularApplication: isRegularApplication,
                ownerName: app.applicationName,
                fillsDisplay: fillsDisplay,
                pickerAllowsHighLayerFullscreenRegularApplication: true
            ) else { return nil }
            return Choice(
                target: WindowTarget(id: window.windowID, frame: layout.flipped(window.frame), ownerName: app.applicationName, title: window.title),
                processID: app.processID, isOnScreen: window.isOnScreen, layer: window.windowLayer
            )
        }.sorted {
            let lhs = order[$0.target.id] ?? Int.max, rhs = order[$1.target.id] ?? Int.max
            if lhs != rhs { return lhs < rhs }
            return $0.target.frame.width * $0.target.frame.height > $1.target.frame.width * $1.target.frame.height
        }
    }

    /// Read on any thread: All-In-One reads it off the main one.
    nonisolated public static func snapshot(layout: DisplayLayout, excludingPID: pid_t? = nil) -> [WindowTarget] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t, excludingPID.map({ pid != $0 }) ?? true,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                isSelectableWindow(
                    info: info,
                    isRegularApplication: NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular,
                    isOwnApplication: pid == getpid()
                )
            else { return nil }
            let cgFrame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            return WindowTarget(
                id: id,
                frame: layout.flipped(cgFrame),
                ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                title: info[kCGWindowName as String] as? String,
                pid: pid
            )
        }
    }

    nonisolated static func cornerDetectionSnapshot(
        layout: DisplayLayout, excludingPID: pid_t? = nil, area: CGRect? = nil,
        displayBounds: CGRect? = nil, windowID: CGWindowID? = nil
    ) -> [WindowTarget] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return cornerDetectionTargets(
            from: list, layout: layout, excludingPID: excludingPID, area: area,
            displayBounds: displayBounds, windowID: windowID
        )
    }

    nonisolated static func cornerDetectionTargets(
        from list: [[String: Any]], layout: DisplayLayout, excludingPID: pid_t? = nil,
        area: CGRect? = nil, displayBounds: CGRect? = nil, windowID: CGWindowID? = nil
    ) -> [WindowTarget] {
        list.compactMap { info in
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                excludingPID.map({ pid != $0 }) ?? true,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let bounds = info[kCGWindowBounds as String] as? [String: CGFloat]
            else { return nil }
            let cgFrame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            let frame = layout.flipped(cgFrame)
            let matchesArea = area.map { Self.matchesCornerArea(frame, $0, on: displayBounds) } ?? false
            let isExplicitlySelected = windowID.map { $0 == id } ?? false
            guard isStandard(info) || (
                (matchesArea || isExplicitlySelected)
                    && isSelectableWindow(
                        info: info,
                        isRegularApplication: NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular,
                        isOwnApplication: pid == getpid()
                    )
            ) else { return nil }
            return WindowTarget(
                id: id,
                frame: frame,
                ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                title: info[kCGWindowName as String] as? String,
                pid: pid
            )
        }
    }

    nonisolated private static func matchesCornerFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= 1 && abs(lhs.minY - rhs.minY) <= 1
            && abs(lhs.maxX - rhs.maxX) <= 1 && abs(lhs.maxY - rhs.maxY) <= 1
    }

    nonisolated private static func matchesCornerArea(_ frame: CGRect, _ area: CGRect, on displayBounds: CGRect?) -> Bool {
        if matchesCornerFrame(frame, area) { return true }
        guard let displayBounds else { return false }
        let visibleFrame = frame.intersection(displayBounds)
        return !visibleFrame.isNull && !visibleFrame.isEmpty && matchesCornerFrame(visibleFrame, area)
    }

    nonisolated static func transientWindows(
        layout: DisplayLayout, frontmostPID: pid_t? = nil, includingOwnWindowID: CGWindowID? = nil
    ) -> [TransientWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return transientWindows(
            in: list, layout: layout, ownPID: getpid(), frontmostPID: frontmostPID,
            includingOwnWindowID: includingOwnWindowID
        )
    }

    nonisolated static func transientWindows(
        in list: [[String: Any]], layout: DisplayLayout, ownPID: pid_t, frontmostPID: pid_t? = nil,
        includingOwnWindowID: CGWindowID? = nil
    ) -> [TransientWindow] {
        let popupMenuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let normalWindowLevel = Int(CGWindowLevelForKey(.normalWindow))
        let screenSaverLevel = Int(CGWindowLevelForKey(.screenSaverWindow))
        let systemChromeLevels = Set([
            .desktopWindow, .desktopIconWindow, .dockWindow, .mainMenuWindow, .statusWindow,
        ].map { Int(CGWindowLevelForKey($0)) })
        return list.compactMap { info in
            guard
                let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                (info[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01
            else { return nil }
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            let isRequestedOwnWindow = id == includingOwnWindowID && pid == ownPID
            let isExternalPopupMenu = pid != ownPID && layer == popupMenuLevel && !systemChromeLevels.contains(layer)
            let isFrontmostAppWindow = pid == frontmostPID && pid != ownPID
                && layer >= normalWindowLevel && layer < screenSaverLevel && !systemChromeLevels.contains(layer)
            guard isRequestedOwnWindow || isExternalPopupMenu || isFrontmostAppWindow else { return nil }
            let cgFrame = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            guard cgFrame.width >= 1, cgFrame.height >= 1 else { return nil }
            return TransientWindow(
                id: id, ownerPID: pid, frame: layout.flipped(cgFrame),
                keepsWhenPresent: isRequestedOwnWindow || isExternalPopupMenu
            )
        }
    }

    nonisolated static func onScreenWindowOwners() -> [OnScreenWindowOwner] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return onScreenWindowOwners(in: list)
    }

    nonisolated static func onScreenWindowOwners(in list: [[String: Any]]) -> [OnScreenWindowOwner] {
        list.compactMap { info in
            guard
                let id = info[kCGWindowNumber as String] as? CGWindowID,
                let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                (info[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01
            else { return nil }
            return OnScreenWindowOwner(id: id, ownerPID: ownerPID)
        }
    }

    nonisolated static func transientWindowsToRestore(
        _ candidates: [TransientWindow], onScreenOwners: [OnScreenWindowOwner]
    ) -> [TransientWindow] {
        let ownersByID = Dictionary(onScreenOwners.map { ($0.id, $0.ownerPID) }, uniquingKeysWith: { first, _ in first })
        return candidates.filter { candidate in
            guard let ownerPID = ownersByID[candidate.id] else { return true }
            return ownerPID == candidate.ownerPID && candidate.keepsWhenPresent
        }
    }

    /// The title of the front window of the app with process `pid`, read from the window list now: what an area
    /// taken in that app is named after. Nil when it has none on screen, or no title.
    public static func frontWindowTitle(ofProcess pid: pid_t) -> String? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        return frontWindowTitle(ofProcess: pid, in: CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? [])
    }

    /// The same from a window list, front to back: the first standard window of the process that has a title.
    static func frontWindowTitle(ofProcess pid: pid_t, in list: [[String: Any]]) -> String? {
        for info in list {
            guard
                isStandard(info), (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                let title = info[kCGWindowName as String] as? String, !title.isEmpty
            else { continue }
            return title
        }
        return nil
    }

    /// Whether a window-list entry is standard: on layer 0, not see-through, and more than a sliver.
    nonisolated static func isStandard(_ info: [String: Any]) -> Bool {
        guard
            (info[kCGWindowLayer as String] as? Int) == 0,
            (info[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01,
            let bounds = info[kCGWindowBounds as String] as? [String: CGFloat]
        else { return false }
        return (bounds["Width"] ?? 0) >= 20 && (bounds["Height"] ?? 0) >= 20
    }

    /// A window that can be selected from the live overlay or the window picker. Layer zero includes ordinary
    /// application windows and visible helper-owned dialogs. Higher layers below the screen-saver level include
    /// visible or display-filling panels from other apps; the picker can also admit display-filling regular apps above it.
    nonisolated static func isSelectableWindow(
        layer: Int,
        isOnScreen: Bool,
        isRegularApplication: Bool,
        ownerName: String,
        fillsDisplay: Bool = false,
        isOwnApplication: Bool = false,
        pickerAllowsHighLayerFullscreenRegularApplication: Bool = false
    ) -> Bool {
        let isPickerFullscreenApplication = pickerAllowsHighLayerFullscreenRegularApplication
            && fillsDisplay && isRegularApplication
        guard layer >= 0,
              layer < Int(CGWindowLevelForKey(.screenSaverWindow)) || isPickerFullscreenApplication
        else { return false }
        let systemChromeLevels = Set([
            .desktopWindow, .desktopIconWindow, .dockWindow, .mainMenuWindow, .statusWindow,
        ].map { Int(CGWindowLevelForKey($0)) })
        guard !systemChromeLevels.contains(layer),
              layer != Int(CGWindowLevelForKey(.popUpMenuWindow)),
              layer != Int(CGWindowLevelForKey(.helpWindow))
        else { return false }
        let isQuickLook = isQuickLookOwner(ownerName)
        if layer == 0 { return isOnScreen || isRegularApplication || (fillsDisplay && isQuickLook) }
        guard !isOwnApplication else { return false }
        guard isOnScreen || fillsDisplay else { return false }
        return isRegularApplication || isQuickLook
    }

    nonisolated static func isSelectableWindow(
        info: [String: Any], isRegularApplication: Bool, isOwnApplication: Bool
    ) -> Bool {
        guard
            let layer = info[kCGWindowLayer as String] as? Int,
            let ownerName = info[kCGWindowOwnerName as String] as? String,
            let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
            (info[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0.01,
            (bounds["Width"] ?? 0) >= 20,
            (bounds["Height"] ?? 0) >= 20
        else { return false }
        return isSelectableWindow(
            layer: layer,
            isOnScreen: true,
            isRegularApplication: isRegularApplication,
            ownerName: ownerName,
            isOwnApplication: isOwnApplication
        )
    }

    nonisolated private static func isQuickLookOwner(_ ownerName: String) -> Bool {
        let normalized = ownerName.replacingOccurrences(of: " ", with: "").lowercased()
        return normalized.contains("quicklook")
    }

    /// The process a window belongs to, read from the window list now; nil once the window is gone.
    public static func owner(of window: CGWindowID) -> pid_t? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]]
        return list?.first?[kCGWindowOwnerPID as String] as? pid_t
    }

    /// The frontmost window under a point in AppKit's global space.
    public static func target(at point: CGPoint, in windows: [WindowTarget]) -> WindowTarget? {
        windows.first { $0.frame.contains(point) }
    }

    static func cornerDetectionTarget(
        for area: CGRect, windowID: CGWindowID? = nil, in windows: [WindowTarget]
    ) -> WindowTarget? {
        if let windowID { return windows.first { $0.id == windowID } }
        return target(at: CGPoint(x: area.midX, y: area.midY), in: windows)
    }

    /// All windows under a point in AppKit's global space, front to back.
    public static func targets(at point: CGPoint, in windows: [WindowTarget]) -> [WindowTarget] {
        windows.filter { $0.frame.contains(point) }
    }

    /// Cycles to the next (or previous) window: among the overlapping windows under `point` when there are two or more,
    /// otherwise across all `windows` on screen.
    public static func cycledTarget(
        from current: WindowTarget?, at point: CGPoint?, in windows: [WindowTarget], backward: Bool = false
    ) -> WindowTarget? {
        let under = point.map { targets(at: $0, in: windows) } ?? []
        let pool = under.count > 1 ? under : windows
        guard !pool.isEmpty else { return nil }
        if let current, let index = pool.firstIndex(of: current) {
            let step = backward ? -1 : 1
            return pool[(index + step + pool.count) % pool.count]
        }
        return backward ? pool.last : pool.first
    }
}
