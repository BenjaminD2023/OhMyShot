import CoreGraphics
import Foundation

/// One WindowServer observation of a window, in global Quartz points.
public struct WindowCaptureScene: Equatable, Sendable {
    public let frame: CGRect
    public let pid: pid_t
    public let isOnScreen: Bool
    public init(frame: CGRect, pid: pid_t, isOnScreen: Bool) {
        self.frame = frame
        self.pid = pid
        self.isOnScreen = isOnScreen
    }

    public static func read(windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        read(windowID: windowID, expectedPID: expectedPID) { option in
            CGWindowListCopyWindowInfo(option, kCGNullWindowID) as? [[String: Any]]
        }
    }

    static func read(windowID: CGWindowID, expectedPID: pid_t?, list: (CGWindowListOption) -> [[String: Any]]?) -> Self? {
        guard windowID != kCGNullWindowID else { return nil }
        for option: CGWindowListOption in [.optionOnScreenOnly, .optionAll] {
            if let rows = list(option), let match = scene(in: rows, windowID: windowID, expectedPID: expectedPID) { return match }
        }
        return nil
    }

    static func scene(in rows: [[String: Any]], windowID: CGWindowID, expectedPID: pid_t?) -> Self? {
        guard let index = rows.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == windowID }),
              let pid = rows[index][kCGWindowOwnerPID as String] as? pid_t, expectedPID == nil || expectedPID == pid,
              let frame = bounds(of: rows[index]), !frame.isEmpty else { return nil }
        let visible = rows[index][kCGWindowIsOnscreen as String] as? Bool == true
        return Self(frame: frame, pid: pid, isOnScreen: visible)
    }

    private static func bounds(of row: [String: Any]) -> CGRect? {
        guard let data = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: data), frame.minX.isFinite, frame.minY.isFinite,
              frame.maxX.isFinite, frame.maxY.isFinite else { return nil }
        return frame
    }
}
