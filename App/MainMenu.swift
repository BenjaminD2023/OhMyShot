import AppKit
import Foundation
import OMSCore

/// The app's main menu. As a menu bar app OhMyShot never shows a menu bar, but key equivalents still go
/// through this menu: without it, ⌘C, ⌘V, ⌘W and the rest would do nothing in its windows.
enum MainMenu {
    /// - Parameter settingsTarget: receives `showSettings(_:)` for ⌘,.
    static func make(settingsTarget: AppDelegate, updates: UpdateController) -> NSMenu {
        let appName = AppIdentity.displayName
        let menu = NSMenu()

        let app = submenu(appName, in: menu)
        let about = app.addItem(withTitle: String(localized: "About \(appName)"), action: #selector(AppDelegate.showAbout(_:)), keyEquivalent: "")
        about.target = settingsTarget
        let checkForUpdates = app.addItem(withTitle: String(localized: "Check for Updates…"), action: #selector(UpdateController.checkForUpdates(_:)), keyEquivalent: "")
        checkForUpdates.target = updates
        app.addItem(.separator())
        let settings = app.addItem(withTitle: String(localized: "Settings…"), action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        settings.target = settingsTarget
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Hide \(appName)"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(String(localized: "File"), in: menu)
        // Answered by Capture History: what a double-click on the selected captures does.
        file.addItem(withTitle: String(localized: "Open in Editor"), action: Selector(("openInEditor:")), keyEquivalent: "o")
        file.addItem(.separator())
        file.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: String(localized: "Save"), action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        let project = file.addItem(withTitle: String(localized: "Save a Copy as Project…"), action: Selector(("saveProject:")), keyEquivalent: "s")
        project.keyEquivalentModifierMask = [.command, .shift]
        // Answered by the editor: a copy of its picture where and how the person chooses.
        let saveAs = file.addItem(withTitle: String(localized: "Save As…"), action: Selector(("saveScreenshotAs:")), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .option, .shift]
        file.addItem(.separator())
        // Answered by the editor, with a card's keys: its picture, edits kept, pinned, shared, or uploaded.
        let pin = file.addItem(withTitle: String(localized: "Pin to Screen"), action: Selector(("pinToScreen:")), keyEquivalent: "p")
        pin.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(withTitle: String(localized: "Share…"), action: Selector(("shareCapture:")), keyEquivalent: "")
        let upload = file.addItem(withTitle: String(localized: "Upload"), action: Selector(("uploadCapture:")), keyEquivalent: "u")
        upload.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        // Answered by the editor and Capture History, which print the capture in front of them.
        file.addItem(withTitle: String(localized: "Print…"), action: Selector(("printCapture:")), keyEquivalent: "p")
        // Answered by Capture History, on the screenshots selected there.
        file.addItem(withTitle: String(localized: "Combine into Collage…"), action: Selector(("combineIntoCollage:")), keyEquivalent: "")
        file.addItem(withTitle: String(localized: "Export as PDF…"), action: Selector(("exportPDF:")), keyEquivalent: "")
        file.addItem(.separator())
        let trash = file.addItem(withTitle: String(localized: "Move to Trash"), action: Selector(("moveToTrash:")), keyEquivalent: "\u{8}")
        trash.keyEquivalentModifierMask = .command

        let edit = submenu(String(localized: "Edit"), in: menu)
        edit.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let copyMarks = edit.addItem(withTitle: String(localized: "Copy Marks"), action: Selector(("copyAnnotations:")), keyEquivalent: "c")
        copyMarks.keyEquivalentModifierMask = [.command, .option]
        edit.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let findActions: [(String, String, NSEvent.ModifierFlags, NSFindPanelAction)] = [
            (String(localized: "Find…"), "f", .command, .showFindPanel),
            (String(localized: "Find Next"), "g", .command, .next),
            (String(localized: "Find Previous"), "g", [.command, .shift], .previous),
            (String(localized: "Use Selection for Find"), "e", .command, .setFindString),
        ]
        for (title, key, modifiers, action) in findActions {
            let item = edit.addItem(withTitle: title, action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.tag = Int(action.rawValue)
        }

        // Answered by the annotation editor, which turns, flips, and resizes its picture; off with no editor in front.
        let image = submenu(String(localized: "Image"), in: menu)
        let size = image.addItem(withTitle: String(localized: "Image Size…"), action: Selector(("showImageSize:")), keyEquivalent: "i")
        size.keyEquivalentModifierMask = [.command, .option]
        image.addItem(.separator())
        image.addItem(withTitle: String(localized: "Rotate Left"), action: Selector(("rotateLeft:")), keyEquivalent: "l")
        image.addItem(withTitle: String(localized: "Rotate Right"), action: Selector(("rotateRight:")), keyEquivalent: "r")
        image.addItem(withTitle: String(localized: "Flip Horizontal"), action: Selector(("flipHorizontal:")), keyEquivalent: "")
        image.addItem(withTitle: String(localized: "Flip Vertical"), action: Selector(("flipVertical:")), keyEquivalent: "")
        image.addItem(.separator())
        image.addItem(withTitle: String(localized: "Lock Canvas"), action: Selector(("toggleCanvasLock:")), keyEquivalent: "")

        let window = submenu(String(localized: "Window"), in: menu)
        window.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        return menu
    }

    private static func submenu(_ title: String, in menu: NSMenu) -> NSMenu {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        return submenu
    }
}
