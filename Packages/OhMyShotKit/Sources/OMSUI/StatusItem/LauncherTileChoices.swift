import Foundation

/// A tile of the menu bar launcher as Customize Tiles… lists it: its shortcut's name, and its title and symbol.
public struct LauncherTileChoice: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String?

    public init(id: String, title: String, systemImage: String?) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
    }
}

/// The launcher's tiles in their own order, in its two groups.
public struct LauncherTileChoices: Sendable {
    public let capture: [LauncherTileChoice]
    public let tools: [LauncherTileChoice]

    public init(capture: [LauncherTileChoice], tools: [LauncherTileChoice]) {
        self.capture = capture
        self.tools = tools
    }

    public static let none = LauncherTileChoices(capture: [], tools: [])
}
