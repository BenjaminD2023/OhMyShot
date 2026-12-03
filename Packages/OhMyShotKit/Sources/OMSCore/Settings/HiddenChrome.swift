import Foundation

/// What of the system's own bars a capture leaves out, so the wallpaper shows in their place: the menu bar and the
/// Dock. Settings › Screenshots and Settings › Recording choose them apart.
public struct HiddenChrome: Equatable, Sendable {
    public var menuBar: Bool
    public var dock: Bool

    public init(menuBar: Bool = false, dock: Bool = false) {
        self.menuBar = menuBar
        self.dock = dock
    }

    /// Nothing left out: the screen as it shows.
    public static let none = HiddenChrome()

    public var isEmpty: Bool { !menuBar && !dock }
}
