import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelTests {
    private func solidFrame(on display: DisplayInfo) throws -> CapturedFrame {
        let width = Int(display.pixelSize.width)
        let height = Int(display.pixelSize.height)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    @Test func joinsTheActiveFullscreenAppSpace() {
        let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func beginRefreshesThePrimaryPanelBeforeEachSelection() throws {
        let display = DisplayInfo(
            id: 1, name: "Primary", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache())
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = controller.debugPanel(for: display.id)
        controller.injectedFrames = [display.id: try solidFrame(on: display)]
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let first = controller.debugPanel(for: display.id)

        #expect(prepared != nil)
        #expect(first != nil)
        #expect(prepared !== first)

        controller.cancel()
        controller.injectedFrames = [display.id: try solidFrame(on: display)]
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let second = controller.debugPanel(for: display.id)

        #expect(second != nil)
        #expect(first !== second)
    }
}
