import AppKit
import Foundation
import OMSCore

/// The app's main menu. It shows only while a standard window is open (Settings, Capture History, the editor: the
/// app is a regular app for as long, `AppActivation`), but key equivalents always go through it: without it, ⌘C, ⌘V,
/// ⌘W and the rest would do nothing in its windows.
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
        let hideOthers = app.addItem(withTitle: String(localized: "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: String(localized: "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: String(localized: "Quit \(appName)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(String(localized: "File"), in: menu)
        // Answered by Capture History: what a double-click on the selected captures does. Its ⌘E, a card's key and a
        // pin's, is taken by History's own window (HistoryView): here ⌘E is Find's, and of two items with one key
        // the first takes it even while it is off.
        file.addItem(withTitle: String(localized: "Open in Editor"), action: Selector(("openInEditor:")), keyEquivalent: "")
        // Answered by Capture History: the selected captures in their default app, a card's ⌘O.
        file.addItem(withTitle: String(localized: "Open"), action: Selector(("openCapture:")), keyEquivalent: "o")
        file.addItem(.separator())
        file.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: String(localized: "Save"), action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        // Answered by the editor and Capture History, with a card's key and a pin's: a copy where and how the person chooses.
        let saveAs = file.addItem(withTitle: String(localized: "Save As…"), action: Selector(("saveScreenshotAs:")), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        // Answered by the editor: a copy of the capture with its marks still editable.
        let project = file.addItem(withTitle: String(localized: "Save a Copy as Project…"), action: Selector(("saveProject:")), keyEquivalent: "s")
        project.keyEquivalentModifierMask = [.command, .option, .shift]
        file.addItem(.separator())
        // Answered by the editor, with a card's keys: its picture, edits kept, pinned, shared, or uploaded. Capture
        // History answers Pin to Screen for one selected screenshot.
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
        // Named as Settings › General › Deleting says each time the menu opens: Move to Trash, or Delete.
        fileMenuNaming = FileMenuNaming(trash: trash) { [weak settingsTarget] in settingsTarget?.deletesCapturesImmediately ?? false }
        file.delegate = fileMenuNaming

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

        // Answered by the annotation editor and recording window.
        let image = submenu(String(localized: "Image"), in: menu)
        let size = image.addItem(withTitle: String(localized: "Image Size…"), action: Selector(("showImageSize:")), keyEquivalent: "i")
        size.keyEquivalentModifierMask = [.command, .option]
        image.addItem(withTitle: String(localized: "Color & Filters…"), action: Selector(("showColorAdjustments:")), keyEquivalent: "")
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
        window.addItem(.separator())
        window.addItem(withTitle: String(localized: "Show Movie Inspector"), action: Selector(("toggleInspector:")), keyEquivalent: "i")
        window.addItem(.separator())
        window.addItem(withTitle: String(localized: "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window
        return menu
    }

    /// The File menu's delegate, kept here: a menu holds its delegate weakly.
    private static var fileMenuNaming: FileMenuNaming?

    private final class FileMenuNaming: NSObject, NSMenuDelegate {
        let trash: NSMenuItem
        let deletesImmediately: () -> Bool

        init(trash: NSMenuItem, deletesImmediately: @escaping () -> Bool) {
            self.trash = trash
            self.deletesImmediately = deletesImmediately
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            trash.title = deletesImmediately() ? String(localized: "Delete") : String(localized: "Move to Trash")
        }
    }

    private static func submenu(_ title: String, in menu: NSMenu) -> NSMenu {
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        return submenu
    }
}
