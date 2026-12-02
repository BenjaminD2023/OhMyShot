#if DEBUG
import AppKit
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
@Suite(.serialized)
struct OverlayFrozenStartupTests {
    private let display = DisplayInfo(
        id: 1, name: "Preferred", frame: CGRect(x: 0, y: 0, width: 80, height: 60),
        pixelSize: CGSize(width: 80, height: 60), backingScale: 1, maximumPotentialEDR: 1
    )

    private func makeController() -> OverlayController {
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter()
        )
        controller.presentsPanels = false
        controller.freezesScreen = true
        return controller
    }

    private func makeFrame() throws -> CapturedFrame {
        let context = try #require(CGContext(
            data: nil, width: 80, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func panelsWaitForTheRequiredStartupFrame(captureSuspends: Bool, holdsStill: Bool) async throws {
        let controller = makeController()
        defer { controller.cancel() }
        controller.freezesScreen = holdsStill
        controller.disablesStartupWatchdogForTesting = true
        let frame = try makeFrame()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        let (captureStarted, signalCaptureStarted) = AsyncStream<CGDirectDisplayID>.makeStream()
        let (framePresented, signalFramePresented) = AsyncStream<CGDirectDisplayID>.makeStream()
        controller.injectedDisplayCapture = { display in
            signalCaptureStarted.yield(display.id)
            #expect(display.id == frame.displayID)
            return await startupFrame(frame, waitsForRelease: captureSuspends, release: release)
        }
        controller.injectedFramePresented = { signalFramePresented.yield($0) }
        controller.begin(mode: .window) { _ in }
        let panel = try #require(controller.debugPanel(for: display.id))
        if captureSuspends {
            var captureStartedIterator = captureStarted.makeAsyncIterator()
            #expect(await captureStartedIterator.next() == display.id)
            #expect(panel.ignoresMouseEvents == holdsStill)
            #expect(!controller.hasFrames)
            resume.finish()
        }
        var framePresentedIterator = framePresented.makeAsyncIterator()
        #expect(await framePresentedIterator.next() == display.id)
        #expect(controller.hasFrames)
        #expect(!panel.ignoresMouseEvents)
    }

    private func startupFrame(
        _ frame: CapturedFrame, waitsForRelease: Bool, release: AsyncStream<Void>
    ) async -> CapturedFrame {
        if waitsForRelease {
            for await _ in release {}
        }
        return frame
    }

    @Test(arguments: [false, true], [(false, false), (false, true), (true, false), (true, true)])
    func watchdogKeepsOnlyAnInteractiveLiveWindowWithoutADisplayFrame(
        holdsStill: Bool, liveState: (hasInput: Bool, hasNativeWindowSnapshot: Bool)
    ) {
        let (hasInput, hasNativeWindowSnapshot) = liveState
        let dismiss = OverlayController.watchdogShouldDismiss(
            firstFrameArrived: false, windowPickerIsOpen: false, holdsStill: holdsStill,
            hasInput: hasInput, hasNativeWindowSnapshot: hasNativeWindowSnapshot
        )
        #expect(dismiss == (holdsStill || !hasInput || !hasNativeWindowSnapshot))
    }

    @Test(.timeLimit(.minutes(1)))
    func watchdogDismissesWhileThePreferredFrameIsBlocked() async throws {
        let controller = makeController()
        defer { controller.cancel() }
        let frame = try makeFrame()
        let (release, resume) = AsyncStream<Void>.makeStream()
        defer { resume.finish() }
        controller.injectedDisplayCapture = { _ in
            for await _ in release {}
            return frame
        }
        let (outcomes, completion) = AsyncStream<Bool>.makeStream()
        defer { completion.finish() }
        controller.begin { value in
            if case .cancelled = value { completion.yield(true) }
            else { completion.yield(false) }
        }
        var outcomeIterator = outcomes.makeAsyncIterator()
        let result = await outcomeIterator.next()
        #expect(result == true, "Expected the watchdog to cancel the frozen startup")
        #expect(!controller.isActive)
        #expect(!controller.hasFrames)
    }
}
#endif
