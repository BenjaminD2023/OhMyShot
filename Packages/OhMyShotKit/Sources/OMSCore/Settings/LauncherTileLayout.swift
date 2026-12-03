import Foundation

/// Which tiles the menu bar launcher shows, and in what order (Settings › General › Menu bar › Customize Tiles…). Tiles
/// go by their shortcut's name. Left as it is, every tile shows in its own order.
public struct LauncherTileLayout: Equatable, Sendable {
    /// The tiles in the order chosen. One not listed, such as a command added since, keeps its own place after them.
    public var order: [String]
    /// The tiles left out. Their commands keep their shortcuts and their places in the status menu.
    public var hidden: Set<String>

    public init(order: [String] = [], hidden: Set<String> = []) {
        self.order = order
        self.hidden = hidden
    }

    /// Whether nothing was chosen: every tile shows, in its own order.
    public var isDefault: Bool { order.isEmpty && hidden.isEmpty }

    /// `items` in the order chosen, those left out dropped unless `includingHidden`.
    public func arranged<Item>(_ items: [Item], includingHidden: Bool = false, id: (Item) -> String) -> [Item] {
        var rank: [String: Int] = [:]
        for (index, name) in order.enumerated() where rank[name] == nil { rank[name] = index }
        return items.enumerated()
            .filter { includingHidden || !hidden.contains(id($0.element)) }
            .sorted { (rank[id($0.element)] ?? Int.max, $0.offset) < (rank[id($1.element)] ?? Int.max, $1.offset) }
            .map(\.element)
    }
}
