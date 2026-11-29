import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelTests {
    @Test func joinsTheActiveFullscreenAppSpace() {
        let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func refreshesThePrimaryPanelBeforeEachSelection() {
        let display = DisplayInfo(
            id: 1, name: "Primary", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache())
        )
        defer { controller.cancel() }

        controller.prepare()
        let first = controller.debugPanel(for: display.id)
        controller.prepare(refreshing: display.id)
        let refreshed = controller.debugPanel(for: display.id)

        #expect(first != nil)
        #expect(refreshed != nil)
        #expect(first !== refreshed)
    }
}
