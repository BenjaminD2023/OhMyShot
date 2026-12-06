import AppKit
import Testing
import OMSCore
@testable import OMSCapture

/// All-In-One's hovered window: the parts windows in front of it cover, and its edge dashed there.
@MainActor
struct AllInOneCoveredEdgeTests: OverlayControllerTestSupport {
    private let window = WindowTarget(id: 1, frame: CGRect(x: 100, y: 100, width: 400, height: 300), ownerName: "App", title: nil)

    private func front(_ id: CGWindowID, _ frame: CGRect, alpha: CGFloat = 1, elevated: Bool = false) -> WindowTarget {
        var target = WindowTarget(id: id, frame: frame, ownerName: "Front \\(id)", title: nil)
        target.globalAlpha = alpha
        target.isElevatedDisplayCovering = elevated
        return target
    }

    @Test func onlyWindowsInFrontThatShowCoverIt() {
        let covering = front(2, CGRect(x: 400, y: 150, width: 300, height: 100))
        let clear = front(3, CGRect(x: 50, y: 50, width: 120, height: 120), alpha: 0)
        let overlay = front(4, CGRect(x: 0, y: 0, width: 2000, height: 1200), elevated: true)
        let behind = front(5, CGRect(x: 300, y: 300, width: 400, height: 300))
        let catalog = [overlay, clear, covering, window, behind]

        #expect(OverlayController.coveringRects(over: window, picture: window.frame, in: catalog)
            == [CGRect(x: 400, y: 150, width: 100, height: 100)])
        #expect(OverlayController.coveringRects(over: window, picture: window.frame, in: catalog, skipping: [2]).isEmpty)
        #expect(OverlayController.coveringRects(over: behind, picture: behind.frame, in: [window]).isEmpty)
    }

    @Test func aWindowThePointerPassedThroughCoversNothing() {
        // A full-screen app's overlay, transparent where the pointer is, lies over the whole window.
        let overlay = front(2, CGRect(x: 0, y: 0, width: 1600, height: 1000))
        let covering = front(3, CGRect(x: 450, y: 350, width: 200, height: 200))
        let catalog = [overlay, covering, window]
        let pointer = CGPoint(x: 150, y: 150)

        #expect(OverlayController.coveringRects(over: window, picture: window.frame, in: catalog).count == 2)
        #expect(OverlayController.coveringRects(over: window, picture: window.frame, in: catalog, passedThroughAt: pointer)
            == [CGRect(x: 450, y: 350, width: 50, height: 50)])
    }

    @Test func theEdgeIsDashedOnlyWhereItIsCovered() throws {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let edge = OverlayView.roundedWindowPath([rect])

        let none = OverlayView.splitEdge(edge, of: rect, coveredBy: [])
        #expect(none.covered == nil)
        #expect(none.visible.boundingBoxOfPath == edge.boundingBoxOfPath)

        // One side partly covered: the dashes stay on that side, the rest of the edge stays solid.
        let side = OverlayView.splitEdge(edge, of: rect, coveredBy: [CGRect(x: 300, y: 100, width: 100, height: 100)])
        let sideDashes = try #require(side.covered).boundingBoxOfPath
        #expect(abs(sideDashes.minX - 400) < 0.5 && abs(sideDashes.maxX - 400) < 0.5)
        #expect(abs(sideDashes.minY - 100) < 0.5 && abs(sideDashes.maxY - 200) < 0.5)
        #expect(side.visible.boundingBoxOfPath.insetBy(dx: -0.5, dy: -0.5).contains(rect))

        // Two covers on one side leave a solid stretch between them.
        let two = OverlayView.splitEdge(edge, of: rect, coveredBy: [
            CGRect(x: 300, y: 40, width: 100, height: 60), CGRect(x: 300, y: 200, width: 100, height: 60)
        ])
        let twoDashes = try #require(two.covered)
        #expect(twoDashes.boundingBoxOfPath.minY > 39 && twoDashes.boundingBoxOfPath.maxY < 261)
        #expect(!twoDashes.contains(CGPoint(x: 400, y: 150)))
        #expect(two.visible.lineIntersection(CGPath(rect: CGRect(x: 395, y: 120, width: 10, height: 60), transform: nil)).isEmpty == false)

        // A cover over a corner dashes the rounded corner and both sides next to it.
        let corner = OverlayView.splitEdge(edge, of: rect, coveredBy: [CGRect(x: 250, y: 200, width: 150, height: 100)])
        let cornerDashes = try #require(corner.covered).boundingBoxOfPath
        #expect(abs(cornerDashes.minX - 250) < 0.5 && abs(cornerDashes.maxX - 400) < 0.5)
        #expect(abs(cornerDashes.minY - 200) < 0.5 && abs(cornerDashes.maxY - 300) < 0.5)

        // A window covered all over is all dashes.
        let all = OverlayView.splitEdge(edge, of: rect, coveredBy: [rect])
        #expect(all.visible.isEmpty)
        #expect(try #require(all.covered).boundingBoxOfPath.insetBy(dx: -0.5, dy: -0.5).contains(rect))
    }

    @Test func aHoveredWindowIsDashedWhereCoveredBeforeItsPixelsArrive() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = true
        controller.disablesStartupWatchdogForTesting = true
        let (frames, presented) = AsyncStream<CGDirectDisplayID>.makeStream()
        defer { presented.finish() }
        controller.injectedFramePresented = { presented.yield($0) }
        controller.begin(options: .init(allInOne: .init())) { _ in }
        var frameIterator = frames.makeAsyncIterator()
        #expect(await frameIterator.next() == Self.displayA.id)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let frame = CGRect(x: 100_100, y: 100, width: 300, height: 200)
        let target = WindowTarget(id: 91, frame: frame, ownerName: "App", title: nil)
        let covering = front(92, frame.offsetBy(dx: 150, dy: 80))
        controller.injectHoverWindows([covering, target])
        controller.overlayView(view, didMovePointerTo: CGPoint(x: 100_120, y: 150))

        #expect(view.highlightedWindow?.window == target)
        #expect(view.debugWindowPreviewOcclusion[target.id] == [covering.frame.intersection(frame)])
        let dashes = try #require(view.occludedWindowOutline.path).boundingBoxOfPath
        #expect(abs(dashes.minX - 250) < 0.5 && abs(dashes.maxX - 400) < 0.5)
        #expect(abs(dashes.minY - 180) < 0.5 && abs(dashes.maxY - 300) < 0.5)
        #expect(view.border.path?.isEmpty == false)

        controller.overlayView(view, didMovePointerTo: CGPoint(x: 100_700, y: 550))
        #expect(view.highlightedWindow == nil)
        #expect(view.occludedWindowOutline.path == nil)
    }

    @Test func aHoveredWindowWithClearWindowsInFrontHasASolidEdge() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = true
        controller.disablesStartupWatchdogForTesting = true
        let (frames, presented) = AsyncStream<CGDirectDisplayID>.makeStream()
        defer { presented.finish() }
        controller.injectedFramePresented = { presented.yield($0) }
        controller.begin(options: .init(allInOne: .init())) { _ in }
        var frameIterator = frames.makeAsyncIterator()
        #expect(await frameIterator.next() == Self.displayA.id)
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let frame = CGRect(x: 100_100, y: 100, width: 300, height: 200)
        let target = WindowTarget(id: 81, frame: frame, ownerName: "App", title: nil)
        let clear = front(82, frame.offsetBy(dx: 150, dy: 0), alpha: 0)
        controller.injectHoverWindows([clear, target])
        controller.overlayView(view, didMovePointerTo: CGPoint(x: 100_120, y: 150))

        #expect(view.highlightedWindow?.window == target)
        #expect(view.debugWindowPreviewOcclusion[target.id] == nil)
        #expect(view.occludedWindowOutline.path == nil)
    }
}
