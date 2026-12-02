import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite
    struct QuickAccessKeyboardTests {}
}

extension QuickAccessWindowTests.QuickAccessKeyboardTests {
    private func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code
        ))
    }

    private func item(width: Int, height: Int) throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: UUID(), fileURL: URL(filePath: "/tmp/none.png"), thumbnail: try #require(context.makeImage()),
            pixelWidth: width, pixelHeight: height, displayID: 0
        )
    }

    /// The command the stack passes on for a key, or nil when it passes none. A key with ⌘ arrives as a key
    /// equivalent, any other as a key down.
    private func command(for event: NSEvent) -> CardCommand? {
        let stack = CardStackView(frame: .zero)
        var received: CardCommand?
        stack.onKey = { command in
            received = command
            return true
        }
        if event.modifierFlags.contains(.command) {
            _ = stack.performKeyEquivalent(with: event)
        } else {
            stack.keyDown(with: event)
        }
        return received
    }

    @Test func thePanelTakesTheKeysOnlyWhenAskedTo() {
        let panel = QuickAccessPanel()
        #expect(!panel.canBecomeKey)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        panel.allowsKey = true
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
    }

    @Test func thePanelSaysWhenItLosesTheKeys() {
        let panel = QuickAccessPanel()
        var lost = 0
        panel.onResignKey = { lost += 1 }
        panel.resignKey()
        #expect(lost == 1)
    }

    @Test func commandKeysReachTheStackAsCommands() throws {
        #expect(try command(for: key("c", code: 8, modifiers: .command)) == CardCommand.copy)
        #expect(try command(for: key("s", code: 1, modifiers: [.command, .shift])) == CardCommand.saveAs)
        #expect(try command(for: key("p", code: 35, modifiers: [.command, .shift])) == CardCommand.pin)
        #expect(try command(for: key("p", code: 35, modifiers: .command)) == CardCommand.print)
    }

    @Test func closeAndTrashKeysReachTheStackAsCommands() throws {
        #expect(try command(for: key("w", code: 13, modifiers: .command)) == CardCommand.close)
        #expect(try command(for: key("w", code: 13, modifiers: [.command, .option])) == CardCommand.closeAll)
        #expect(try command(for: key("\u{8}", code: 51, modifiers: .command)) == CardCommand.moveToTrash)
        #expect(try command(for: key("z", code: 6, modifiers: .command)) == CardCommand.undoTrash)
    }

    @Test func plainKeysReachTheStackAsCommands() throws {
        #expect(try command(for: key("\u{1B}", code: 53)) == CardCommand.releaseKeyboard)
        #expect(try command(for: key(" ", code: 49)) == CardCommand.quickLook)
        // Delete alone is the app in front's: it never throws a capture away.
        #expect(try command(for: key("\u{8}", code: 51)) == nil)
        #expect(try command(for: key("\u{F700}", code: 126)) == CardCommand.selectOlder)
        #expect(try command(for: key("\u{F701}", code: 125)) == CardCommand.selectNewer)
    }

    @Test func escapeReleasesKeyboardWithoutClosingCardWhileCommandWClosesIt() throws {
        var closed: [UUID] = []
        let actions = QuickAccessController.Actions(
            copy: { _ in true }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in true }, moveToTrash: { _ in }, closed: { closed.append($0.id) }
        )
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        let capture = try item(width: 800, height: 600)
        controller.add(capture)
        controller.focusLatest()
        let panel = try #require(controller.debugPanel as? QuickAccessPanel)
        let card = try #require(panel.contentView?.subviews.compactMap { $0 as? CaptureCardView }.first)
        #expect(panel.allowsKey)
        #expect(card.isSelected)

        // Escape gives the keyboard back and leaves the card on screen.
        controller.perform(.releaseKeyboard, on: capture, keyed: true)
        #expect(!panel.allowsKey)
        #expect(!card.isSelected)
        #expect(controller.item(capture.id) != nil)
        #expect(closed.isEmpty)

        // ⌘W closes the card and releases the keyboard.
        controller.focusLatest()
        controller.perform(.close, on: capture, keyed: true)
        #expect(controller.isEmpty)
        #expect(closed == [capture.id])
    }

    @Test func aKeyThatMeansNothingIsNotTaken() throws {
        let stack = CardStackView(frame: .zero)
        var asked = false
        stack.onKey = { _ in
            asked = true
            return true
        }
        #expect(try !stack.performKeyEquivalent(with: key("q", code: 12, modifiers: .command)))
        #expect(!asked)
    }

    @Test func aStackWithoutAnOwnerTakesNoKeys() throws {
        let stack = CardStackView(frame: .zero)
        #expect(try !stack.performKeyEquivalent(with: key("c", code: 8, modifiers: .command)))
    }

    @Test func cardsGrowWithTheirSizeAndKeepTheirShapeWithinBounds() throws {
        let standard = try item(width: 800, height: 600)
        #expect(CaptureCardView.preferredHeight(for: standard) == 165)
        #expect(CaptureCardView.preferredHeight(for: standard, size: .small) == 135)
        #expect(CaptureCardView.preferredHeight(for: standard, size: .large) == 195)
        let strip = try item(width: 3000, height: 100)
        for size in QuickAccessSize.allCases {
            #expect(CaptureCardView.preferredHeight(for: strip, size: size) == QuickAccessSize.shortest)
        }
    }

    @Test func theStackIsAsWideAndTallAsItsCards() throws {
        let items = [try item(width: 800, height: 600), try item(width: 600, height: 1200)]
        let margin = CardStackView.margin
        #expect(CardStackView.width(for: .medium) == 220 + margin * 2)
        #expect(CardStackView.width(for: .large) == 260 + margin * 2)
        // 165 + 172 and one 12 pt gap, between the margins.
        #expect(CardStackView.height(for: items, size: .medium) == 165 + 172 + CardStackView.gap + margin * 2)
        #expect(CardStackView.height(for: [], size: .medium) == margin * 2)
    }

    /// A card waiting to go to the Trash offers Undo and nothing else: no menu, no hover controls, one action for VoiceOver.
    @Test func aCardWaitingToGoOnlyComesBack() throws {
        let card = CaptureCardView(item: try item(width: 1200, height: 800), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 147)
        var undone = 0
        card.onCommand = { if $0 == .undoTrash { undone += 1 } }
        card.isTrashing = true
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        #expect(card.menu(for: event) == nil)
        card.setHovering(true)
        #expect(card.subviews.compactMap { $0 as? CardButton }.filter { !$0.isHidden }.map(\.title) == [String(localized: "Undo", bundle: .module)])
        let actions = try #require(card.accessibilityCustomActions())
        #expect(actions.count == 1)
        _ = actions.first?.handler?()
        #expect(undone == 1)
        card.isTrashing = false
        #expect(card.menu(for: event) != nil)
    }

    @Test func activePointerEntryNotifiesHoverFocusWhileStationaryHoverDoesNot() throws {
        let card = CaptureCardView(item: try item(width: 1200, height: 800), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 147)
        var hoverEvents: [Bool] = []
        card.onPointerHover = { hoverEvents.append($0) }

        // Stationary pointer when card appears (`setHovering(true)`) does not fire `onPointerHover`.
        card.setHovering(true)
        #expect(hoverEvents.isEmpty)
        card.setHovering(false)

        // Active pointer entry (`mouseEntered`) and exit (`mouseExited`) fire `onPointerHover`.
        let entered = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: CGPoint(x: 50, y: 50), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        let exited = try #require(NSEvent.enterExitEvent(
            with: .mouseExited, location: CGPoint(x: -10, y: -10), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        card.mouseEntered(with: entered)
        card.mouseExited(with: exited)
        #expect(hoverEvents == [true, false])
    }
}
