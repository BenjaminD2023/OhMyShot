import AppKit
import CoreGraphics
import Foundation
import OMSCore
import QuickLookUI
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite
    struct QuickAccessFocusTests {
        let fixture = QuickAccessHistoryFixture()
    }
}

extension QuickAccessWindowTests.QuickAccessFocusTests {
    private struct CopyAttempt {
        let id: UUID
        let data: Data?
        let error: String?
    }

    @MainActor
    private final class CopyRecorder {
        private(set) var attempts: [CopyAttempt] = []

        func record(_ item: QuickAccessItem) -> Bool {
            do {
                attempts.append(CopyAttempt(id: item.id, data: try Data(contentsOf: item.fileURL), error: nil))
                return true
            } catch {
                attempts.append(CopyAttempt(id: item.id, data: nil, error: String(describing: error)))
                return false
            }
        }
    }

    private struct QuickLookScenario {
        let captures: [QuickAccessItem]
        let visibleIDs: [UUID]
        let overflowIDs: [UUID]
        let previewPNG: Data

        var focused: QuickAccessItem { captures[4] }
        var neighbor: QuickAccessItem { captures[6] }
    }

    @MainActor
    private struct QuickLookFixtureContext {
        let cards: QuickAccessController
        let scenario: QuickLookScenario
        let stack: CardStackView
        let panel: QuickAccessPanel
        let originalFiles: [UUID: Data]
    }

    @MainActor
    private final class QuickLookCallbackCounts {
        private(set) var closed = 0
        private(set) var ownershipLost = 0

        func recordClose() { closed += 1 }
        func recordOwnershipLost() { ownershipLost += 1 }
    }

    private func keyEvent(
        _ characters: String,
        code: UInt16,
        modifiers: NSEvent.ModifierFlags = .command,
        windowNumber: Int = 0
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters.lowercased(), isARepeat: false, keyCode: code
        ))
    }

    private func sendKey(
        _ characters: String,
        code: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        to window: NSWindow
    ) throws {
        NSApp.sendEvent(try keyEvent(characters, code: code, modifiers: modifiers, windowNumber: window.windowNumber))
    }

    private func pngData(from image: CGImage) throws -> Data {
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    private func keyableWindow() -> NSWindow {
        NSPanel(contentRect: CGRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    }

    private func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "Timed out waiting for the window state", sourceLocation: sourceLocation)
    }

    private func withQuickLookFixture(_ run: (QuickLookFixtureContext) async throws -> Void) async throws {
        try await fixture { cards, make in
            defer { cards.dismissAll() }
            let scenario = try makeQuickLookScenario(cards: cards, make: make)
            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let originalFiles = try Dictionary(uniqueKeysWithValues: scenario.captures.map { capture in
                (capture.id, try Data(contentsOf: capture.fileURL))
            })
            try await run(QuickLookFixtureContext(
                cards: cards, scenario: scenario, stack: stack, panel: panel, originalFiles: originalFiles
            ))
        }
    }

    private func observeQuickLookCallbacks(_ quickLook: CardQuickLook) -> QuickLookCallbackCounts {
        let counts = QuickLookCallbackCounts()
        let onClose = quickLook.onClose
        let onOwnershipLost = quickLook.onOwnershipLost
        quickLook.onClose = { counts.recordClose(); onClose?() }
        quickLook.onOwnershipLost = { counts.recordOwnershipLost(); onOwnershipLost?() }
        return counts
    }

    private func beginStackQuickLookSession(
        _ context: QuickLookFixtureContext,
        for item: QuickAccessItem,
        ownsPanel: Bool = true
    ) async throws -> UUID {
        try await focusCard(item.id, in: context.stack)
        #expect(context.cards.beginStackQuickLookFocusReturn(for: item.id))
        return context.stack.quickLook.beginPresentation(for: item.fileURL, ownsPanel: ownsPanel)
    }

    private func beginVisibleStackQuickLookSession(
        _ context: QuickLookFixtureContext,
        for item: QuickAccessItem
    ) async throws -> UUID {
        let sessionID = try await beginStackQuickLookSession(context, for: item)
        context.stack.quickLook.receivePresentationEvent(.becameVisible, for: sessionID, hasExternalOwner: false)
        context.stack.quickLook.finishPresentation(for: sessionID, isVisible: true)
        return sessionID
    }

    private func expectDisposableHistoryUnchanged(_ context: QuickLookFixtureContext) throws {
        #expect(context.cards.trashing.isEmpty)
        #expect(context.cards.visibleItems.map(\.id) == context.scenario.visibleIDs)
        #expect(context.cards.overflowItems.map(\.id) == context.scenario.overflowIDs)
        for capture in context.scenario.captures {
            #expect(try Data(contentsOf: capture.fileURL) == context.originalFiles[capture.id])
        }
    }

    @Test func quickLookOpeningIgnoresCloseSignalsUntilVisible() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let sessionID = try await beginStackQuickLookSession(context, for: context.scenario.focused, ownsPanel: false)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: sessionID, hasExternalOwner: true)
            #expect(callbacks.closed == 0)
            #expect(callbacks.ownershipLost == 0)
            context.stack.quickLook.claimPresentation(for: sessionID)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: sessionID, hasExternalOwner: false)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 0)
            context.panel.onResignKey?()
            #expect(context.cards.selectedID == context.scenario.focused.id)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    @Test func quickLookOpeningVisibilityCyclePreservesSessionUntilFinished() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let sessionID = try await beginStackQuickLookSession(context, for: context.scenario.focused)

            context.stack.quickLook.receivePresentationEvent(.becameVisible, for: sessionID, hasExternalOwner: false)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 0)
            #expect(callbacks.ownershipLost == 0)
            context.panel.onResignKey?()
            #expect(context.cards.selectedID == context.scenario.focused.id)

            context.stack.quickLook.receivePresentationEvent(.becameVisible, for: sessionID, hasExternalOwner: false)
            context.stack.quickLook.finishPresentation(for: sessionID, isVisible: true)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 1)
            #expect(callbacks.ownershipLost == 0)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    @Test func quickLookBecameHiddenClosesVisibleSessionOnce() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let sessionID = try await beginVisibleStackQuickLookSession(context, for: context.scenario.focused)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 1)
            #expect(callbacks.ownershipLost == 0)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: sessionID, hasExternalOwner: true)
            #expect(callbacks.closed == 1)
            #expect(callbacks.ownershipLost == 0)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    @Test func quickLookWillCloseClosesVisibleSessionOnce() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let sessionID = try await beginVisibleStackQuickLookSession(context, for: context.scenario.focused)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 1)
            #expect(callbacks.ownershipLost == 0)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: sessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 1)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    @Test func staleQuickLookSessionCannotOverrideOpeningOwnershipTakeover() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let oldSessionID = try await beginVisibleStackQuickLookSession(context, for: context.scenario.focused)
            context.stack.quickLook.receivePresentationEvent(.becameHidden, for: oldSessionID, hasExternalOwner: false)
            #expect(callbacks.closed == 1)

            let openingSessionID = try await beginStackQuickLookSession(context, for: context.scenario.neighbor, ownsPanel: false)
            context.stack.quickLook.claimPresentation(for: openingSessionID)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: oldSessionID, hasExternalOwner: true)
            #expect(callbacks.ownershipLost == 0)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: openingSessionID, hasExternalOwner: true)
            #expect(callbacks.ownershipLost == 1)
            #expect(context.cards.selectedID == nil)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    @Test func quickLookVisibleSessionCancelsOnExternalOwnershipTakeover() async throws {
        try await withQuickLookFixture { context in
            let callbacks = observeQuickLookCallbacks(context.stack.quickLook)
            let sessionID = try await beginVisibleStackQuickLookSession(context, for: context.scenario.focused)
            context.stack.quickLook.receivePresentationEvent(.willClose, for: sessionID, hasExternalOwner: true)
            #expect(callbacks.closed == 0)
            #expect(callbacks.ownershipLost == 1)
            #expect(context.cards.selectedID == nil)
            try expectDisposableHistoryUnchanged(context)
        }
    }

    private func selectedCardIDs(in stack: CardStackView) -> [UUID] {
        stack.subviews.compactMap { $0 as? CaptureCardView }.filter(\.isSelected).map(\.item.id)
    }

    private func focusCard(_ id: UUID, in stack: CardStackView) async throws {
        try await waitFor { cardViews(for: id, in: stack).count == 1 }
        let matches = cardViews(for: id, in: stack)
        #expect(matches.count == 1)
        let card = try #require(matches.first)
        card.onFocus?()
    }

    private func makeQuickLookScenario(cards: QuickAccessController, make: QuickAccessItemFactory) throws -> QuickLookScenario {
        cards.maximumCards = 5
        let captures = try (1...7).map {
            try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
        }
        captures.forEach(cards.add)
        for item in [captures[0], captures[1], captures[3], captures[4]] {
            #expect(cards.selectOverflowItem(item.id))
        }

        let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[4].id, captures[6].id]
        let overflowIDs = [captures[2].id, captures[5].id]
        #expect(cards.visibleItems.map(\.id) == visibleIDs)
        #expect(cards.overflowItems.map(\.id) == overflowIDs)

        let previewPNG = try pngData(from: make.thumbnail)
        let previewBitmap = try #require(NSBitmapImageRep(data: previewPNG))
        #expect(previewBitmap.pixelsWide == 1)
        #expect(previewBitmap.pixelsHigh == 1)
        try previewPNG.write(to: captures[4].fileURL, options: .atomic)
        return QuickLookScenario(captures: captures, visibleIDs: visibleIDs, overflowIDs: overflowIDs, previewPNG: previewPNG)
    }

    private func cardViews(for id: UUID, in stack: CardStackView) -> [CaptureCardView] {
        stack.subviews.compactMap { $0 as? CaptureCardView }.filter { $0.item.id == id }
    }

    @Test func keyedTrashRestoresVisibleNeighborForImmediateCopyInBothDirections() async throws {
        let copies = CopyRecorder()
        try await fixture(configure: { actions in
            actions.copy = { copies.record($0) }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 5
            let captures = try (1...7).map {
                try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
            }
            captures.forEach(cards.add)
            let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[5].id, captures[6].id]
            let overflowIDs = [captures[2].id, captures[4].id]
            #expect(cards.selectOverflowItem(captures[0].id))
            #expect(cards.selectOverflowItem(captures[1].id))
            #expect(cards.selectOverflowItem(captures[3].id))
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)

            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let deletions = [(captures[3], captures[5]), (captures[6], captures[5])]
            for (focused, neighbor) in deletions {
                try await focusCard(focused.id, in: stack)
                #expect(cards.selectedID == focused.id)
                #expect(selectedCardIDs(in: stack) == [focused.id])
                #expect(panel.allowsKey)
                #expect(panel.firstResponder === stack)

                let copiedCount = copies.attempts.count
                #expect(try stack.performKeyEquivalent(with: keyEvent("\u{8}", code: 51)))
                try await Task.sleep(for: .milliseconds(250))
                #expect(cards.selectedID == neighbor.id)
                #expect(panel.allowsKey)
                #expect(panel.firstResponder === stack)
                #expect(selectedCardIDs(in: stack) == [neighbor.id])
                #expect(cards.visibleItems.map(\.id) == visibleIDs)
                #expect(cards.overflowItems.map(\.id) == overflowIDs)

                #expect(try stack.performKeyEquivalent(with: keyEvent("c", code: 8, modifiers: [.command, .option])))
                try await waitFor { copies.attempts.count == copiedCount + 1 }
                #expect(copies.attempts.count == copiedCount + 1)
                #expect(copies.attempts.last?.error == nil)
                #expect(copies.attempts.last?.id == neighbor.id)
                #expect(copies.attempts.last?.data == Data([6]))
                #expect(cards.selectedID == neighbor.id)
                #expect(panel.firstResponder === stack)
            }

            #expect(cards.trashing.map(\.id) == [captures[3].id, captures[6].id])
            #expect(try Data(contentsOf: captures[3].fileURL) == Data([4]))
            #expect(try Data(contentsOf: captures[6].fileURL) == Data([7]))
            #expect(cards.undoTrash(captures[3].id))
            #expect(cards.undoTrash(captures[6].id))
            #expect(try Data(contentsOf: captures[3].fileURL) == Data([4]))
            #expect(try Data(contentsOf: captures[6].fileURL) == Data([7]))
        }
    }

    @Test func stackQuickLookReturnRestoresFocusAfterHistoryBecomesKey() async throws {
        let copies = CopyRecorder()
        try await fixture(configure: { actions in
            actions.copy = { copies.record($0) }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            let scenario = try makeQuickLookScenario(cards: cards, make: make)
            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let historyWindow = keyableWindow()
            let previewWindow = keyableWindow()
            defer { previewWindow.orderOut(nil); historyWindow.orderOut(nil) }

            historyWindow.makeKeyAndOrderFront(nil)
            #expect(NSApp.keyWindow === historyWindow)
            try await focusCard(scenario.focused.id, in: stack)
            #expect(panel.isKeyWindow)
            #expect(cards.selectedID == scenario.focused.id)
            #expect(cards.beginStackQuickLookFocusReturn(for: scenario.focused.id))

            previewWindow.makeKeyAndOrderFront(nil)
            #expect(NSApp.keyWindow === previewWindow)
            #expect(cards.selectedID == scenario.focused.id)
            #expect(selectedCardIDs(in: stack) == [scenario.focused.id])
            stack.quickLook.onClose?()
            previewWindow.orderOut(nil)
            historyWindow.makeKeyAndOrderFront(nil)
            #expect(NSApp.keyWindow === historyWindow)
            try await waitFor { NSApp.keyWindow === panel }
            #expect(panel.isKeyWindow)
            #expect(panel.firstResponder === stack)
            #expect(cards.selectedID == scenario.focused.id)
            #expect(selectedCardIDs(in: stack) == [scenario.focused.id])

            #expect(try stack.performKeyEquivalent(with: keyEvent("\u{8}", code: 51, modifiers: .command)))
            try await Task.sleep(for: .milliseconds(250))
            #expect(cards.trashing.map(\.id) == [scenario.focused.id])
            #expect(cards.selectedID == scenario.neighbor.id)
            #expect(cards.visibleItems.map(\.id) == scenario.visibleIDs)
            #expect(cards.overflowItems.map(\.id) == scenario.overflowIDs)

            #expect(try stack.performKeyEquivalent(with: keyEvent("c", code: 8, modifiers: [.command, .option])))
            try await waitFor { copies.attempts.count == 1 }
            #expect(copies.attempts.last?.error == nil)
            #expect(copies.attempts.last?.id == scenario.neighbor.id)
            #expect(copies.attempts.last?.data == Data([7]))
            #expect(cards.undoTrash(scenario.focused.id))
            #expect(try Data(contentsOf: scenario.focused.fileURL) == scenario.previewPNG)
        }
    }

    @Test func passiveWindowChangesAndExternalPreviewCloseDoNotReclaimKeyboard() async throws {
        try await fixture { cards, make in
            defer { cards.dismissAll() }
            let capture = try make(pixelValue: 4, pixelWidth: 1_000, pixelHeight: 100)
            cards.add(capture)
            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let historyWindow = keyableWindow()
            defer { historyWindow.orderOut(nil) }

            historyWindow.makeKeyAndOrderFront(nil)
            try await focusCard(capture.id, in: stack)
            #expect(panel.isKeyWindow)
            #expect(cards.selectedID == capture.id)
            historyWindow.makeKeyAndOrderFront(nil)
            #expect(NSApp.keyWindow === historyWindow)
            #expect(cards.selectedID == nil)

            stack.quickLook.onClose?()
            stack.onPointerHover?(capture.id, true)
            try await Task.sleep(for: .milliseconds(20))
            #expect(NSApp.keyWindow === historyWindow)
            #expect(!panel.isKeyWindow)
            #expect(cards.selectedID == nil)
        }
    }

    @Test func replacedReturnAndExternalQuickLookOwnershipCancelStaleFocus() async throws {
        try await fixture { cards, make in
            defer { cards.dismissAll() }
            let scenario = try makeQuickLookScenario(cards: cards, make: make)
            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let historyWindow = keyableWindow()
            defer { historyWindow.orderOut(nil) }

            historyWindow.makeKeyAndOrderFront(nil)
            try await focusCard(scenario.focused.id, in: stack)
            #expect(cards.beginStackQuickLookFocusReturn(for: scenario.focused.id))
            stack.quickLook.onClose?()

            try await focusCard(scenario.neighbor.id, in: stack)
            #expect(cards.beginStackQuickLookFocusReturn(for: scenario.neighbor.id))
            historyWindow.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(20))
            #expect(NSApp.keyWindow === historyWindow)
            #expect(!panel.isKeyWindow)
            #expect(cards.selectedID == scenario.neighbor.id)

            stack.quickLook.onClose?()
            stack.quickLook.onOwnershipLost?()
            stack.quickLook.onClose?()
            stack.onPointerHover?(scenario.neighbor.id, true)
            try await Task.sleep(for: .milliseconds(20))
            #expect(NSApp.keyWindow === historyWindow)
            #expect(!panel.isKeyWindow)
            #expect(cards.selectedID == nil)
        }
    }

    private func focusAndOpenQuickLook(
        _ scenario: QuickLookScenario,
        cards: QuickAccessController,
        stack: CardStackView,
        panel: QuickAccessPanel,
        previewPanel: QLPreviewPanel
    ) async throws {
        try await focusCard(scenario.focused.id, in: stack)
        #expect(cards.selectedID == scenario.focused.id)
        #expect(selectedCardIDs(in: stack) == [scenario.focused.id])
        #expect(NSApp.keyWindow === panel)
        #expect(panel.isKeyWindow)
        #expect(panel.firstResponder === stack)

        try sendKey(" ", code: 49, to: panel)
        try await waitFor { stack.quickLook.isShowing }
        try await waitFor { NSApp.keyWindow === previewPanel }
        try await waitFor {
            (previewPanel.currentController as AnyObject?) === stack
                && previewPanel.currentPreviewItem?.previewItemURL == scenario.focused.fileURL
                && hasImagePreview(in: previewPanel.firstResponder as? NSView)
        }
        #expect(stack.quickLook.isShowing)
        #expect(NSApp.keyWindow === previewPanel)
        #expect(!panel.isKeyWindow)
        #expect(cards.selectedID == scenario.focused.id)
    }

    private func hasImagePreview(in view: NSView?) -> Bool {
        guard let view else { return false }
        return view.accessibilityRole() == .image || view.subviews.contains { hasImagePreview(in: $0) }
    }

    private func closeQuickLookAndReturnFocus(
        _ scenario: QuickLookScenario,
        cards: QuickAccessController,
        stack: CardStackView,
        panel: QuickAccessPanel,
        previewPanel: QLPreviewPanel
    ) async throws {
        NSApp.postEvent(try keyEvent("\u{1B}", code: 53, modifiers: [], windowNumber: previewPanel.windowNumber), atStart: false)
        try await waitFor { !previewPanel.isVisible && !stack.quickLook.isShowing }
        try await waitFor { NSApp.keyWindow === panel }
        try await waitFor { panel.firstResponder === stack }
        #expect(!stack.quickLook.isShowing)
        #expect(NSApp.keyWindow === panel)
        #expect(panel.isKeyWindow)
        #expect(panel.firstResponder === stack)
        #expect(cards.selectedID == scenario.focused.id)
        #expect(selectedCardIDs(in: stack) == [scenario.focused.id])
    }

    private func deleteAndCopyVisibleNeighbor(
        _ scenario: QuickLookScenario,
        cards: QuickAccessController,
        stack: CardStackView,
        panel: QuickAccessPanel,
        copies: CopyRecorder
    ) async throws {
        #expect(NSApp.keyWindow === panel)
        #expect(panel.firstResponder === stack)
        #expect(cards.selectedID == scenario.focused.id)
        let copiedCount = copies.attempts.count
        try sendKey("\u{8}", code: 51, modifiers: .command, to: panel)
        try await Task.sleep(for: .milliseconds(250))
        #expect(cards.trashing.map(\.id) == [scenario.focused.id])
        #expect(cards.selectedID == scenario.neighbor.id)
        #expect(selectedCardIDs(in: stack) == [scenario.neighbor.id])
        #expect(NSApp.keyWindow === panel)
        #expect(panel.firstResponder === stack)
        #expect(cards.visibleItems.map(\.id) == scenario.visibleIDs)
        #expect(cards.overflowItems.map(\.id) == scenario.overflowIDs)
        #expect(try Data(contentsOf: scenario.focused.fileURL) == scenario.previewPNG)

        try sendKey("c", code: 8, modifiers: [.command, .option], to: panel)
        try await waitFor { copies.attempts.count == copiedCount + 1 }
        #expect(copies.attempts.count == copiedCount + 1)
        #expect(copies.attempts.last?.error == nil)
        #expect(copies.attempts.last?.id == scenario.neighbor.id)
        #expect(copies.attempts.last?.data == Data([7]))
        #expect(cards.selectedID == scenario.neighbor.id)
        #expect(panel.firstResponder === stack)
    }

    private func withQuickLookHost(_ run: (NSWindow) async throws -> Void) async throws {
        let app = NSApplication.shared
        let policy = app.activationPolicy()
        let previousApp = NSWorkspace.shared.frontmostApplication
        defer { app.setActivationPolicy(policy); previousApp?.activate() }
        let needsEventLoop = !app.isRunning
        if needsEventLoop {
            await withCheckedContinuation { started in
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        started.resume()
                        app.run()
                    }
                }
            }
        }
        defer {
            if needsEventLoop {
                app.stop(nil)
                if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    app.postEvent(wake, atStart: true)
                }
            }
        }
        let window = NSWindow(contentRect: CGRect(x: 40, y: 40, width: 160, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        AppActivation.bringForward(window)
        defer { window.close() }
        try await waitFor { app.isActive && app.keyWindow === window }
        try await run(window)
    }

    @Test func escapeFromQuickLookReturnsKeyCommandsToVisibleCardStack() async throws {
        try await withQuickLookHost { _ in try await exerciseEscape() }
    }

    private final class OtherPreviewController: NSView, QLPreviewPanelDataSource {
        var url: URL?
        override var acceptsFirstResponder: Bool { true }

        nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
            MainActor.assumeIsolated { url != nil }
        }

        nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
            MainActor.assumeIsolated { panel.dataSource = self }
        }

        nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
            MainActor.assumeIsolated { panel.dataSource = nil }
        }

        func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

        func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
            url.map { $0 as NSURL }
        }
    }

    @Test func anotherResponderTakingQuickLookControlDoesNotReturnKeyboardToStack() async throws {
        try await withQuickLookHost { history in
            let other = OtherPreviewController()
            history.contentView = other
            try await withQuickLookFixture { context in
                let quickLook = context.stack.quickLook
                let callbacks = observeQuickLookCallbacks(quickLook)
                let preview: QLPreviewPanel = QLPreviewPanel.shared()
                let hidesOnDeactivate = preview.hidesOnDeactivate
                defer { preview.orderOut(nil) }
                try await focusAndOpenQuickLook(context.scenario, cards: context.cards, stack: context.stack,
                                                panel: context.panel, previewPanel: preview)
                let otherURL = context.scenario.focused.fileURL.deletingLastPathComponent().appending(path: "external.png")
                try context.scenario.previewPNG.write(to: otherURL)
                other.url = otherURL
                history.makeFirstResponder(other)
                history.makeKeyAndOrderFront(nil)
                try await waitFor { (preview.currentController as AnyObject?) === other && callbacks.ownershipLost == 1 }
                #expect(preview.isVisible)
                #expect((preview.dataSource as AnyObject?) === other)
                #expect(preview.currentPreviewItem?.previewItemURL == otherURL)
                #expect(preview.hidesOnDeactivate == hidesOnDeactivate)
                #expect(!quickLook.isShowing)
                #expect(quickLook.url == nil)
                #expect(context.cards.selectedID == nil)
                preview.orderOut(nil)
                try await waitFor { !preview.isVisible && NSApp.keyWindow === history }
                #expect(!context.panel.isKeyWindow)
                #expect(callbacks.closed == 0)
                #expect(callbacks.ownershipLost == 1)
                try expectDisposableHistoryUnchanged(context)
            }
        }
    }

    private func exerciseEscape() async throws {
        let copies = CopyRecorder()
        try await fixture(configure: { actions in
            actions.copy = { copies.record($0) }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            let scenario = try makeQuickLookScenario(cards: cards, make: make)
            let stack = try #require(cards.stack)
            let panel = try #require(cards.debugPanel as? QuickAccessPanel)
            let previewPanel: QLPreviewPanel = QLPreviewPanel.shared()
            try await focusAndOpenQuickLook(scenario, cards: cards, stack: stack, panel: panel, previewPanel: previewPanel)
            try await closeQuickLookAndReturnFocus(scenario, cards: cards, stack: stack, panel: panel, previewPanel: previewPanel)
            try await deleteAndCopyVisibleNeighbor(scenario, cards: cards, stack: stack, panel: panel, copies: copies)

            #expect(cards.undoTrash(scenario.focused.id))
            #expect(cards.item(scenario.focused.id) != nil)
            #expect(try Data(contentsOf: scenario.focused.fileURL) == scenario.previewPNG)
        }
    }
}
