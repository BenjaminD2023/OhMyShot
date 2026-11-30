import AppKit
import KeyboardShortcuts

/// Runs the entry held by each menu item, and the recording's Stop.
final class StatusItemMenuTarget: NSObject, NSMenuItemValidation, NSMenuDelegate {
    var stop: (() -> Void)?
    var launcher: (() -> Void)?
    /// Called as a command is chosen, before it runs.
    var willPerform: (() -> Void)?

    @objc func launcherClicked(_ sender: Any?) { launcher?() }

    /// A submenu's entry, held by its item.
    private final class Held {
        let entry: StatusItemController.Entry

        init(_ entry: StatusItemController.Entry) {
            self.entry = entry
        }
    }

    @objc func stopClicked(_ sender: Any?) {
        stop?()
    }

    func item(for entry: StatusItemController.Entry) -> NSMenuItem {
        if let special = Self.special(entry) { return special }
        let item = NSMenuItem(title: entry.title, action: entry.children == nil ? #selector(run(_:)) : nil, keyEquivalent: entry.keyEquivalent)
        item.target = self
        item.representedObject = Held(entry)
        if let shortcutName = entry.shortcutName {
            item.setShortcut(KeyboardShortcuts.getShortcut(for: shortcutName))
        }
        if entry.children != nil {
            let submenu = NSMenu(title: entry.title)
            submenu.delegate = self
            item.submenu = submenu
        }
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let parent = menu.supermenu?.items.first(where: { $0.submenu === menu })?.representedObject as? Held,
              let children = parent.entry.children else { return }
        menu.removeAllItems()
        for entry in children() {
            menu.addItem(item(for: entry))
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let held = menuItem.representedObject as? Held else { return true }
        let entry = held.entry
        if let title = entry.currentTitle?() { menuItem.title = title }
        if let isHidden = entry.isHidden { menuItem.isHidden = isHidden() }
        if let isChecked = entry.isChecked { menuItem.state = isChecked() ? .on : .off }
        return entry.isEnabled?() ?? true
    }

    @objc private func run(_ sender: NSMenuItem) {
        guard let held = sender.representedObject as? Held else { return }
        perform(held.entry)
    }

    private func perform(_ entry: StatusItemController.Entry) {
        // Once the menu has closed: a window opened while it was still up went behind the app in front
        // again as the menu closed, and a capture began over the closing menu.
        willPerform?()
        Task { @MainActor in entry.perform() }
    }

    /// The item for a separator or a group's title.
    private static func special(_ entry: StatusItemController.Entry) -> NSMenuItem? {
        switch entry.kind {
        case .item: nil
        case .separator: .separator()
        case .header: .sectionHeader(title: entry.title)
        }
    }
}
