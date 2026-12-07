import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    /// CleanShot X-style screen-edge auto-hide for Quick Access: geometry, settings persistence, and hover/reveal lifecycle.
    @MainActor
    @Suite
    struct QuickAccessEdgeHideTests {}
}

extension QuickAccessWindowTests.QuickAccessEdgeHideTests {
    private func item() throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: UUID(), fileURL: URL(filePath: "/tmp/edge-hide.png"), thumbnail: try #require(context.makeImage()),
            pixelWidth: 800, pixelHeight: 600, displayID: 0
        )
    }

    private func actions(preferences: @escaping () -> QuickAccessPreferences) -> QuickAccessController.Actions {
        var actions = QuickAccessController.Actions(
            copy: { _ in true }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in true }, moveToTrash: { _ in }, closed: { _ in }
        )
        actions.preferences = preferences
        return actions
    }

    @Test(arguments: QuickAccessCorner.allCases)
    func edgeTuckGeometryStaysInsideDisplayAndAlignsAcrossFrames(corner: QuickAccessCorner) {
        let screen = CGRect(x: 100, y: 50, width: 1440, height: 900)
        let visible = CGRect(x: 100, y: 90, width: 1440, height: 830)
        let margin: CGFloat = 30
        let cardWidth: CGFloat = 220
        let cardHeight: CGFloat = 165
        let resting = QuickAccessPlacement.panelFrame(
            corner: corner, visible: visible,
            panelWidth: cardWidth + margin * 2,
            panelHeight: cardHeight + margin * 2,
            margin: margin,
            offset: CGSize(width: 40, height: 24)
        )
        let layout = QuickAccessPlacement.edgeTuckLayout(resting: resting, corner: corner, screen: screen, margin: margin)

        // Never spills onto a neighboring display.
        #expect(layout.tuckedPanelFrame.minX >= screen.minX && layout.tuckedPanelFrame.maxX <= screen.maxX)
        #expect(layout.animatedPanelFrame.minX >= screen.minX && layout.animatedPanelFrame.maxX <= screen.maxX)
        #expect(layout.tuckedPanelFrame.width == QuickAccessPlacement.edgePeek + margin)
        #expect(layout.visiblePeekFrame.width == QuickAccessPlacement.edgePeek)

        // Resting card X inside animatedPanelFrame matches resting panel pixel-for-pixel.
        let restingCardScreenX = resting.minX + margin
        let animatedRestingCardScreenX = layout.animatedPanelFrame.minX + margin + layout.restingStackOffsetX
        #expect(abs(restingCardScreenX - animatedRestingCardScreenX) < 0.01)

        // Tucked card X matches seamlessly between animatedPanelFrame and tuckedPanelFrame.
        let animatedTuckedCardScreenX = layout.animatedPanelFrame.minX + margin + layout.tuckedStackOffsetX
        let settledTuckedCardScreenX = layout.tuckedPanelFrame.minX + margin + layout.tuckedStackOriginXInTuckedPanel
        #expect(abs(animatedTuckedCardScreenX - settledTuckedCardScreenX) < 0.01)

        if corner.slidesFromLeft {
            #expect(abs((settledTuckedCardScreenX + cardWidth) - (screen.minX + QuickAccessPlacement.edgePeek)) < 0.01)
            #expect(layout.visiblePeekFrame.minX == screen.minX)
        } else {
            #expect(abs(settledTuckedCardScreenX - (screen.maxX - QuickAccessPlacement.edgePeek)) < 0.01)
            #expect(layout.visiblePeekFrame.maxX == screen.maxX)
        }
    }

    @Test func settingsStorePersistsQuickAccessAutoHidesAtEdge() throws {
        let suiteName = "com.ohmyshot.tests.edgehide.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.quickAccessAutoHidesAtEdge == false)
        #expect(store.quickAccessPreferences.autoHidesAtEdge == false)

        store.quickAccessAutoHidesAtEdge = true
        #expect(store.quickAccessPreferences.autoHidesAtEdge == true)

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.quickAccessAutoHidesAtEdge == true)
        #expect(reloaded.quickAccessPreferences.autoHidesAtEdge == true)
    }

    @Test func autoHideTucksAfterDelayRevealsOnHoverAndRetucksOnLeave() async throws {
        var prefs = QuickAccessPreferences(corner: .bottomLeft, size: .medium, autoHidesAtEdge: true)
        let controller = QuickAccessController(actions: actions { prefs })
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.edgeHideInitialDelay = .milliseconds(30)
        controller.edgeHideLeaveDelay = .milliseconds(30)
        controller.edgeSlideDuration = 0
        defer { controller.dismissAll() }

        controller.add(try item())
        let panel = try #require(controller.debugPanel)
        let fullWidth = panel.frame.width
        #expect(!controller.isTuckedAtEdge)

        // Wait for automatic edge tucking.
        try await Task.sleep(for: .milliseconds(90))
        #expect(controller.isTuckedAtEdge)
        #expect(panel.frame.width == QuickAccessPlacement.edgePeek + CardStackView.margin)
        #expect(controller.cardsFrame?.width == QuickAccessPlacement.edgePeek)

        // Pointer enters the peeking tab -> reveals full stack.
        controller.handleEdgeHoverChange(true)
        #expect(!controller.isTuckedAtEdge)
        #expect(abs(panel.frame.width - fullWidth) < 0.5)

        // Pointer leaves -> re-tucks after leave delay.
        controller.handleEdgeHoverChange(false)
        try await Task.sleep(for: .milliseconds(90))
        #expect(controller.isTuckedAtEdge)

        // Turning the preference off untucks immediately and stays untucked.
        prefs.autoHidesAtEdge = false
        controller.preferencesChanged()
        #expect(!controller.isTuckedAtEdge)
        #expect(abs(panel.frame.width - fullWidth) < 0.5)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!controller.isTuckedAtEdge)
    }

    @Test func newCaptureAndKeyboardFocusRevealTuckedStack() async throws {
        let prefs = QuickAccessPreferences(corner: .bottomRight, size: .medium, autoHidesAtEdge: true)
        let controller = QuickAccessController(actions: actions { prefs })
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.edgeHideInitialDelay = .milliseconds(25)
        controller.edgeHideLeaveDelay = .milliseconds(25)
        controller.edgeSlideDuration = 0
        defer { controller.dismissAll() }

        controller.add(try item())
        try await Task.sleep(for: .milliseconds(80))
        #expect(controller.isTuckedAtEdge)

        // A newly arriving capture untucks the stack so it is visible.
        controller.add(try item())
        #expect(!controller.isTuckedAtEdge)

        // Auto-tucks again once idle.
        try await Task.sleep(for: .milliseconds(80))
        #expect(controller.isTuckedAtEdge)

        // Giving keyboard focus reveals the stack and keeps it untucked while focused.
        controller.focusLatest()
        #expect(!controller.isTuckedAtEdge)
        try await Task.sleep(for: .milliseconds(60))
        #expect(!controller.isTuckedAtEdge)
    }

    @Test func staysUntuckedWhenPreferenceIsDisabled() async throws {
        let prefs = QuickAccessPreferences(corner: .bottomLeft, size: .medium, autoHidesAtEdge: false)
        let controller = QuickAccessController(actions: actions { prefs })
        QuickAccessWindowTests.fixLayout(of: controller)
        controller.edgeHideInitialDelay = .milliseconds(25)
        controller.edgeSlideDuration = 0
        defer { controller.dismissAll() }

        controller.add(try item())
        try await Task.sleep(for: .milliseconds(80))
        #expect(!controller.isTuckedAtEdge)
    }
}
