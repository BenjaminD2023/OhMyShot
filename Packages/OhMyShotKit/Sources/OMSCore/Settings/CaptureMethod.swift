import Foundation

/// How Capture Area chooses what it takes: an area dragged out, or a window clicked (Space, or the bar's Window).
/// Screen is not one of them: it takes its picture at once, and Capture Fullscreen has a shortcut of its own.
public enum CaptureMethod: String, CaseIterable, Sendable {
    case area
    case window
}
