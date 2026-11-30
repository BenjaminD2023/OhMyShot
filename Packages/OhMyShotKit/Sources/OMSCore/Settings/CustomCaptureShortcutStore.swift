import Foundation
import Observation

/// Persists user-created custom capture shortcuts in `UserDefaults`, in display order.
@MainActor
@Observable
public final class CustomCaptureShortcutStore {
    public private(set) var shortcuts: [CustomCaptureShortcut]

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let shortcuts = "customCaptureShortcuts"
    }

    public enum MoveDirection: Sendable {
        case up
        case down
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcuts = defaults.data(forKey: Key.shortcuts)
            .flatMap { try? JSONDecoder().decode([CustomCaptureShortcut].self, from: $0) } ?? []
    }

    public func shortcut(id: UUID) -> CustomCaptureShortcut? {
        shortcuts.first { $0.id == id }
    }

    /// Adds a new custom shortcut or replaces an existing one with the same `id`.
    public func save(_ shortcut: CustomCaptureShortcut) {
        var cleaned = shortcut
        cleaned.pruneInapplicableOverrides()
        if let index = shortcuts.firstIndex(where: { $0.id == cleaned.id }) {
            shortcuts[index] = cleaned
        } else {
            shortcuts.append(cleaned)
        }
        persist()
    }

    /// Creates a copy of the shortcut with a new identifier right after the original.
    @discardableResult
    public func duplicate(id: UUID) -> CustomCaptureShortcut? {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return nil }
        let source = shortcuts[index]
        var copy = source
        copy.id = UUID()
        let baseName = source.displayTitle
        copy.name = String(localized: "\(baseName) Copy", bundle: .module)
        shortcuts.insert(copy, at: index + 1)
        persist()
        return copy
    }

    public func remove(id: UUID) {
        guard shortcuts.contains(where: { $0.id == id }) else { return }
        shortcuts.removeAll { $0.id == id }
        persist()
    }

    @discardableResult
    public func move(id: UUID, direction: MoveDirection) -> Bool {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return false }
        let target: Int = switch direction {
        case .up: index - 1
        case .down: index + 1
        }
        guard shortcuts.indices.contains(target) else { return false }
        shortcuts.swapAt(index, target)
        persist()
        return true
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(shortcuts), forKey: Key.shortcuts)
    }
}
