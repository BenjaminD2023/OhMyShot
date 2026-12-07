#if DEBUG
import AppIntents
import AppKit
import AVFoundation
import CoreMedia
import CoreGraphics
import Foundation
import ImageIO
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSStudio
import OMSUI
import OSLog
import ScreenCaptureKit
import UniformTypeIdentifiers

/// `debug/history-*` and `debug/qa-*` endpoints: the History window, its search and retention, and the Quick Access cards.
extension DebugHooks {
    /// Returns true when `hook` was one of these.
    func handleHistoryHook(_ hook: String, _ url: URL) -> Bool {
        switch hook {
        case "history":
            showHistory()
        case "qa-hover":
            quickAccess.previewHoverOnLatest()
        case "qa-copied":
            quickAccess.copyLatest()
        case "qa-dismiss-all":
            quickAccess.dismissAll()
        case "qa-restore":
            quickAccess.restoreRecentlyClosed()
        case "qa-dismiss-latest":
            quickAccess.dismissLatest()
        case "qa-trash":
            // The newest card to the Trash as its button does: it waits under Undo, then its capture goes.
            quickAccess.debugTrashLatest()
        case "qa-undo":
            Log.app.notice("debug.qa-undo \(quickAccess.undoTrash(), privacy: .public)")
        case "qa-render":
            // The Quick Access panel captured on its own (only this app's cards, nothing else of the screen)
            // into qa-cards.png. It holds every card showing: run it only when the cards are the checks' own.
            if let panel = quickAccess.debugPanel {
                Task { await captureHiddenWindow(panel, name: "qa-cards") }
            } else {
                Log.app.notice("debug.qa-render no cards")
            }
        case "history-key":
            // key=left|right|up|down|return|space|cmd-c|cmd-s|cmd-delete, sent through the window like a
            // real key press.
            let key = Self.parameter("key", in: url) ?? ""
            // activate=1 brings the app forward first, so the window is key and a ⌘ key goes as the menu sends it.
            if Self.hasParameter("activate", in: url) {
                NSApp.activate()
            }
            sendKey(key, to: historyWindow())
            if key == "return" {
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    let window = historyWindow()
                    Log.app.notice("debug.history-key first responder: \(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none", privacy: .public)")
                }
            }
        case "history-restore-latest":
            restoreLatestFromHistory()
        case "history-area-check":
            // The drawn page kept as a capture of an area, another area taken after it, then the page restored from
            // Capture History: logs the area the record keeps and what Capture Previous Area takes before and after
            // (numbers only), then deletes the page again. The screen is never read.
            guard let image = DebugPanelDemo.image(), let display = displays.layout.primary else { return true }
            let kept = CGRect(x: display.frame.minX + 120, y: display.frame.minY + 140, width: 400, height: 260)
            let later = CGRect(x: display.frame.minX + 10, y: display.frame.minY + 10, width: 50, height: 50)
            Task { [self] in
                guard let entry = await captures.deliverDemo(image, displayID: display.id, area: kept) else {
                    return Log.app.notice("debug.history-area-check failed to keep the page")
                }
                captures.noteLastArea(later)
                let before = captures.previousArea.map(NSStringFromRect) ?? "none"
                // Restore reads the record back from disk, so "after" shows what was written.
                let record = entry.area.map { NSStringFromRect($0.area) } ?? "none"
                restoreLatestFromHistory()
                try? await Task.sleep(for: .milliseconds(500))
                let after = captures.previousArea.map(NSStringFromRect) ?? "none"
                Log.app.notice("debug.history-area-check kept=\(NSStringFromRect(kept), privacy: .public) record=\(record, privacy: .public) before=\(before, privacy: .public) after=\(after, privacy: .public)")
                deleteLatestFromHistory()
            }
        case "retention":
            // value=never|oneDay|threeDays|oneWeek|oneMonth
            let value = Self.parameter("value", in: url)
            if let retention = value.flatMap(HistoryRetention.init(rawValue:)) {
                setRetention(retention)
                Log.app.notice("debug.retention \(retention.rawValue, privacy: .public)")
            }
        case "history-retention-preview":
            // value=never|oneDay|…; anything else dismisses the dialog. Never confirms anything.
            let value = Self.parameter("value", in: url)
            previewRetentionChange(value.flatMap(HistoryRetention.init(rawValue:)))
            Log.app.notice("debug.history-retention-preview \(value ?? "dismiss", privacy: .public)")
        case "history-add":
            // path=/…/picture.png: added to the history as a screenshot taken in "OhMyShot Test", then read.
            if let path = Self.parameter("path", in: url) { historySearch.add(URL(filePath: path)) }
        case "history-remove-tests":
            historySearch.removeTests()
        case "history-read":
            historySearch.read()
            Log.app.notice("debug.history-read \(historySearch.reading(), privacy: .public) being read")
        case "history-search":
            // q=words: counts across the history, and what was found in the test pictures.
            let query = Self.parameter("q", in: url) ?? ""
            Log.app.notice("debug.history-search \(historySearch.search(query), privacy: .public)")
        case "history-query":
            // q=words typed into the History window's search field.
            historySearch.setQuery(Self.parameter("q", in: url) ?? "")
        case "history-size":
            // w=points, h=points: the History window's size (at least 560 × 420), its height kept unless given.
            if let width = Self.intParameter("w", in: url), let window = historyWindow() {
                let height = Self.intParameter("h", in: url).map { CGFloat($0) } ?? window.frame.height
                window.setFrame(CGRect(origin: window.frame.origin, size: CGSize(width: CGFloat(width), height: height)), display: true)
            }
        case "history-filter":
            // value=all|screenshots|recordings
            historySearch.setFilter(Self.parameter("value", in: url) ?? "all")
        case "history-click":
            // count=1|2: a click or a double-click at the middle of the first card's picture, sent through the
            // window like real mouse events.
            clickFirstHistoryCard(times: Self.intParameter("count", in: url) ?? 1)
        case "history-close":
            historyWindow()?.close()
        case "history-count":
            Log.app.notice("debug.history-count \(historyCount(), privacy: .public) in history, \(quickAccess.itemIDs.count, privacy: .public) card(s), can restore: \(quickAccess.canRestoreRecentlyClosed, privacy: .public)")
        case "qa-demo":
            // The drawn page delivered as a capture: into the history and a card, never the clipboard.
            if let image = DebugPanelDemo.image(), let display = displays.layout.primary {
                Task { await captures.deliverDemo(image, displayID: display.id) }
            }
        case "qa-fill":
            // count= numbered drawn captures (8 unless given) as Quick Access cards, a minute apart, every third a
            // recording: enough to fill the column and fold the rest. Cards only: never the history or the clipboard.
            fillQuickAccess(count: Self.parameter("count", in: url).flatMap(Int.init) ?? 8)
        case "qa-gesture":
            // act=resize&dx=N drags a card's inner edge N points outward; act=move&dx=&dy= Option-drags the stack;
            // act=state logs alone. Each logs the panel, the cards' widths, and what Settings now keep, numbers only.
            let dx = Self.parameter("dx", in: url).flatMap(Double.init) ?? 0
            let dy = Self.parameter("dy", in: url).flatMap(Double.init) ?? 0
            switch Self.parameter("act", in: url) {
            case "resize": quickAccess.debugResize(by: dx)
            case "move": quickAccess.debugMove(by: CGSize(width: dx, height: dy))
            default: break
            }
            Task { [self] in
                // Settings reach the cards through an observation, a turn or two later.
                try? await Task.sleep(for: .milliseconds(400))
                let panel = quickAccess.debugPanel.map { NSStringFromRect($0.frame) } ?? "none"
                let visible = quickAccess.debugPanel?.screen.map { NSStringFromRect($0.visibleFrame) } ?? "none"
                let preferences = settings.quickAccessPreferences
                Log.app.notice("debug.qa-gesture panel=\(panel, privacy: .public) visible=\(visible, privacy: .public) size=\(preferences.size.rawValue, privacy: .public) corner=\(preferences.corner.rawValue, privacy: .public) offset=\(Int(preferences.offset.width), privacy: .public),\(Int(preferences.offset.height), privacy: .public)")
            }
        case "qa-overflow":
            // act=open (as hovering the count does), close, or choose&index= (0 is the newest folded capture).
            switch Self.parameter("act", in: url) {
            case "close": quickAccess.debugCloseOverflowPicker()
            case "tracking":
                // How the list, opened, follows the pointer: whether its rows light up while another app is in front.
                quickAccess.debugOpenOverflowPicker()
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    let lines = quickAccess.debugOverflowPickerTracking
                    Log.app.notice("debug.qa-overflow tracking \(lines.count, privacy: .public) area(s): \(lines.joined(separator: " | "), privacy: .public)")
                }
            case "choose":
                let index = Self.parameter("index", in: url).flatMap(Int.init) ?? 0
                Log.app.notice("debug.qa-overflow chose=\(self.quickAccess.debugChooseOverflow(at: index), privacy: .public)")
            default: quickAccess.debugOpenOverflowPicker()
            }
        case "qa-screen":
            // Our windows around the cards as they stand on screen (the panel and anything over or beside it), without
            // the rest of the screen, into <name>.png. frames=N takes N in a row as fast as they come, <name>-00.png
            // on, with act= (fill1, open, or choose&index=) done after the first: the motion it starts.
            // backdrop=1 (one frame only) keeps the desktop picture behind them, so the list's glass shows as it would.
            let name = Self.parameter("name", in: url) ?? "qa-screen"
            let frames = max(1, Self.parameter("frames", in: url).flatMap(Int.init) ?? 1)
            let backdrop = Self.hasParameter("backdrop", in: url)
            let act = Self.parameter("act", in: url)
            let index = Self.parameter("index", in: url).flatMap(Int.init) ?? 0
            Task {
                await captureCardsOnScreen(name: name, frames: frames, backdrop: backdrop) { [self] in
                    switch act {
                    case "fill1": fillQuickAccess(count: 1, from: quickAccess.itemIDs.count)
                    case "open": quickAccess.debugOpenOverflowPicker()
                    case "close": quickAccess.debugCloseOverflowPicker()
                    case "choose": _ = quickAccess.debugChooseOverflow(at: index)
                    default: break
                    }
                }
            }
        case "history-print":
            // The selected screenshot printed as File › Print… prints it, the panel a sheet on the window.
            let controller = historyWindow()?.windowController as? HistoryWindowController
            Log.app.notice("debug.history-print started=\(controller?.debugPrintSelection() ?? false, privacy: .public)")
        case "qa-annotate":
            quickAccess.annotateLatest()
        case "history-annotate-latest":
            // The newest capture in the editor, as Capture History's Annotate opens it.
            annotateLatestFromHistory()
        case "history-delete-latest":
            // Deletes the newest capture outright (no Trash), its card too: cleanup after scripted checks.
            deleteLatestFromHistory()
        default:
            return false
        }
        return true
    }

    /// Captures each of this app's on-screen windows to a PNG, so UI can be reviewed from scripts
    /// without granting the terminal Screen Recording permission.
    private func sendKey(_ key: String, to window: NSWindow?) {
        guard let window else {
            Log.app.error("debug.history-key: no history window")
            return
        }
        let table: [String: (code: UInt16, characters: String, flags: NSEvent.ModifierFlags)] = [
            "left": (123, "\u{F702}", [.function, .numericPad]),
            "right": (124, "\u{F703}", [.function, .numericPad]),
            "down": (125, "\u{F701}", [.function, .numericPad]),
            "up": (126, "\u{F700}", [.function, .numericPad]),
            "return": (36, "\r", []),
            "space": (49, " ", []),
            "cmd-c": (8, "c", .command),
            "cmd-s": (1, "s", .command),
            "cmd-delete": (51, "\u{7F}", .command),
            "cmd-f": (3, "f", .command),
            "cmd-p": (35, "p", .command),
        ]
        guard let entry = table[key] else {
            Log.app.error("debug.history-key: unknown key \(key, privacy: .public)")
            return
        }
        if entry.flags.contains(.command) {
            // A ⌘ key is a menu key equivalent: find its item in the main menu, then send the item's
            // action to the key window's responder chain, as the menu does.
            let characters = key == "cmd-delete" ? "\u{8}" : entry.characters
            let item = NSApp.mainMenu.flatMap { Self.menuItem(withKeyEquivalent: characters, in: $0) }
            window.makeKeyAndOrderFront(nil)
            // Up the window's own responder chain, as the menu would while it is the key window (an app
            // opened in the background may not be let in front).
            let handled = item?.action.map { action in
                window.isKeyWindow
                    ? NSApp.sendAction(action, to: nil, from: item)
                    : window.firstResponder?.tryToPerform(action, with: item) ?? false
            } ?? false
            Log.app.notice("debug.history-key \(key, privacy: .public) menu=\(item?.title ?? "none", privacy: .public) handled=\(handled, privacy: .public)")
            Task {
                try? await Task.sleep(for: .milliseconds(300))
                Log.app.notice("debug.history-key first responder: \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none", privacy: .public)")
            }
            return
        }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: entry.flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                characters: entry.characters,
                charactersIgnoringModifiers: entry.characters,
                isARepeat: false,
                keyCode: entry.code
            ) else { continue }
            window.sendEvent(event)
        }
        Log.app.notice("debug.history-key \(key, privacy: .public) key=\(window.isKeyWindow, privacy: .public)")
    }

    private func clickFirstHistoryCard(times: Int) {
        guard let window = historyWindow() else { return Log.app.error("debug.history-click: no history window") }
        // Where the grid puts its first card (DESIGN.md › Layout): 24 pt in, 20 pt below the toolbar, 150 pt tall,
        // as wide as the adaptive columns make it.
        let width = window.frame.width, toolbar = window.frame.height - window.contentLayoutRect.height
        let columns = max(1, Int((width - 48 + 20) / 220))
        let cardWidth = min(280, (width - 48 - 20 * CGFloat(columns - 1)) / CGFloat(columns))
        let point = CGPoint(x: 24 + cardWidth / 2, y: window.frame.height - (toolbar + 20 + 75))
        var number = 0
        for click in 1...max(1, times) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                number += 1
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: click, pressure: 1
                ) else { continue }
                window.sendEvent(event)
            }
        }
        Log.app.notice("debug.history-click \(times, privacy: .public) at \(Int(point.x), privacy: .public),\(Int(point.y), privacy: .public)")
    }

    /// `count` numbered pictures as Quick Access cards, a minute apart and numbered on from `first`, every third a
    /// recording.
    private func fillQuickAccess(count: Int, from first: Int = 0) {
        let folder = AppFolders.caches.appending(path: "debug-qa-fill", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let display = displays.layout.primary?.id ?? 0
        for offset in 0..<max(count, 0) {
            let number = first + offset + 1
            let isRecording = number % 3 == 0
            let image = NSImage(size: NSSize(width: 720, height: 450), flipped: false) { rect in
                NSColor(hue: CGFloat(number % 8) / 8, saturation: 0.32, brightness: 0.96, alpha: 1).setFill()
                rect.fill()
                ("\(number)" as NSString).draw(at: NSPoint(x: 48, y: 40), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 300, weight: .bold), .foregroundColor: NSColor(white: 0, alpha: 0.72),
                ])
                return true
            }
            guard let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let file = folder.appending(path: "capture-\(number).\(isRecording ? "mp4" : "png")")
            if !isRecording, let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, picture, nil)
                CGImageDestinationFinalize(destination)
            }
            quickAccess.add(QuickAccessItem(
                id: UUID(), kind: isRecording ? .recording : .screenshot, fileURL: file, thumbnail: picture,
                pixelWidth: 1440, pixelHeight: 900, displayID: display,
                createdAt: .now.addingTimeInterval(Double(number - first - count) * 60), duration: isRecording ? 12 : nil
            ))
        }
    }

    /// Our on-screen windows around the cards, drawn as they stand without the rest of the screen: the panel and 320 pt
    /// on either side of it, where the list of folded captures opens.
    private func captureCardsOnScreen(name: String, frames: Int, backdrop: Bool, after first: @escaping @MainActor () -> Void) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let pid = ProcessInfo.processInfo.processIdentifier
            guard let panel = quickAccess.debugPanel,
                  let cards = content.windows.first(where: { $0.windowID == CGWindowID(panel.windowNumber) }),
                  let app = cards.owningApplication,
                  let display = content.displays.first(where: { $0.frame.contains(CGPoint(x: cards.frame.midX, y: cards.frame.midY)) })
            else { return Log.app.notice("debug.qa-screen no cards") }
            // Every window of the app, including one that opens during the motion, but the menu bar's status item.
            let statusItems = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.height <= 40 }
            var filter = SCContentFilter(display: display, including: [app], exceptingWindows: statusItems)
            let area = cards.frame.insetBy(dx: -320, dy: -40).intersection(display.frame)
            let scale = CGFloat(filter.pointPixelScale)
            let sourceRect = area.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
            let width = Int((area.width * scale).rounded())
            let height = Int((area.height * scale).rounded())
            try FileManager.default.createDirectory(at: Self.snapshotDirectory, withIntermediateDirectories: true)
            if frames == 1 {
                first()
                try? await Task.sleep(for: .milliseconds(450))
                if backdrop {
                    let windows = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).windows
                    // Whatever draws the desktop: the system's wallpaper, or an app that puts its own there.
                    let desktop = windows.filter {
                        $0.windowLayer < 0 && $0.frame.width >= display.frame.width * 0.9 && $0.frame.intersects(display.frame)
                    }
                    let ours = windows.filter { $0.owningApplication?.processID == pid && $0.frame.height > 40 && $0.frame.intersects(display.frame) }
                    filter = SCContentFilter(display: display, including: desktop + ours)
                }
            }
            let start = ContinuousClock.now
            for frame in 0..<frames {
                let image: CGImage?
                if #available(macOS 26, *) {
                    let configuration = SCScreenshotConfiguration()
                    configuration.dynamicRange = .sdr
                    configuration.showsCursor = false
                    configuration.sourceRect = sourceRect
                    configuration.width = width
                    configuration.height = height
                    image = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration).sdrImage
                } else {
                    let configuration = SCStreamConfiguration()
                    configuration.captureDynamicRange = .SDR
                    configuration.showsCursor = false
                    configuration.sourceRect = sourceRect
                    configuration.width = width
                    configuration.height = height
                    image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                }
                let time = ContinuousClock.now - start
                if frames > 1, frame == 0 { first() }
                guard let image else { continue }
                let file = Self.snapshotDirectory.appending(path: frames == 1 ? "\(name).png" : String(format: "%@-%02d.png", name, frame))
                try await ImageExporter.write(image, to: file, format: .png)
                Log.app.notice("debug.qa-screen \(file.lastPathComponent, privacy: .public) at \(time.components.seconds * 1000 + time.components.attoseconds / 1_000_000_000_000_000, privacy: .public) ms")
            }
        } catch {
            Log.app.error("debug.qa-screen failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func menuItem(withKeyEquivalent characters: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.keyEquivalent == characters, item.keyEquivalentModifierMask == .command { return item }
            if let submenu = item.submenu, let found = menuItem(withKeyEquivalent: characters, in: submenu) { return found }
        }
        return nil
    }
}
#endif
