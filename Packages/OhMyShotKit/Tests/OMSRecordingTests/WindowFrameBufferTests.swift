import CoreGraphics
import CoreMedia
import Foundation
import OMSCore
import Testing
@testable import OMSRecording

struct WindowFrameBufferTests {
    let scene = WindowCaptureScene(frame: CGRect(x: 0, y: 0, width: 50, height: 50), pid: 7,
                                   isOnScreen: true)

    func policy(from seconds: Double, read: (@Sendable () -> WindowCaptureScene?)? = nil) -> WindowFrameAdmission {
        let source = WindowTrackingSource(windowFrame: scene.frame, displayFrame: scene.frame)
        return .window(source, from: TestMedia.time(seconds), read: read ?? { [scene] in scene })
    }

    @Test func drainsOnlyTheNewestAcknowledgedFrameOnceBeforeTheNextLiveFrame() {
        let frames = WindowFrameBuffer(admission: .blocked)
        let generation = frames.reset(to: .blocked, buffering: true)
        var appended: [CMTime] = []
        func append(_ sample: CMSampleBuffer) { appended.append(sample.presentationTimeStamp) }
        for time in [1.0, 3.0, 2.0] { frames.receive(TestMedia.frame(at: time), append: append) }
        #expect(appended.isEmpty)
        frames.resume(with: policy(from: 3), generation: generation, append: append)
        frames.resume(with: policy(from: 3), generation: generation, append: append)
        frames.receive(TestMedia.frame(at: 4), append: append)
        #expect(appended == [TestMedia.time(3), TestMedia.time(4)])
    }

    @Test func refusesPreAcknowledgementFramesAndUnsafeScenes() {
        for admission in [policy(from: 2), policy(from: 1, read: { nil })] {
            let frames = WindowFrameBuffer(admission: .blocked)
            let generation = frames.reset(to: .blocked, buffering: true)
            var appended = 0
            frames.receive(TestMedia.frame(at: 1)) { _ in appended += 1 }
            frames.resume(with: admission, generation: generation) { _ in appended += 1 }
            #expect(appended == 0)
        }
    }

    @Test func newTransitionsAndCancellationReleaseTheFrameAndInvalidatePendingDrains() {
        let frames = WindowFrameBuffer(admission: .blocked)
        var generation = frames.reset(to: .blocked, buffering: true)
        for buffering in [true, false] {
            weak var held: CMSampleBuffer?
            autoreleasepool {
                let sample = TestMedia.frame(at: 1)
                held = sample
                frames.receive(sample) { _ in Issue.record("Unexpected live frame") }
            }
            #expect(held != nil)
            let replacement = frames.reset(to: .blocked, buffering: buffering)
            #expect(held == nil)
            frames.resume(with: .unrestricted, generation: generation) { _ in Issue.record("Cancelled drain") }
            generation = replacement
        }
        weak var afterStop: CMSampleBuffer?
        autoreleasepool {
            let sample = TestMedia.frame(at: 2)
            afterStop = sample
            frames.receive(sample) { _ in Issue.record("Unexpected frame after stop") }
        }
        #expect(afterStop == nil)
    }

    @Test func cancellationDuringTheSceneCheckInvalidatesTheDrain() {
        let frames = WindowFrameBuffer(admission: .blocked)
        let generation = frames.reset(to: .blocked, buffering: true)
        frames.receive(TestMedia.frame(at: 1)) { _ in Issue.record("Frame was not buffered") }
        let admission = policy(from: 1) { [scene] in
            frames.reset(to: .blocked)
            return scene
        }
        frames.resume(with: admission, generation: generation) { _ in Issue.record("Stale frame") }
    }

    @Test func onlyIsolatedSnapshotsBridgeTheTransitionWithinItsTimeWindow() {
        let frames = WindowFrameBuffer(admission: .unrestricted)
        let generation = frames.reset(to: .blocked, buffering: true, bridgeFrom: TestMedia.time(1))
        var appended: [CMTime] = []
        func append(_ sample: CMSampleBuffer) { appended.append(sample.presentationTimeStamp) }
        func snapshot(_ time: Double, delivered: Double) {
            frames.receiveIsolated(TestMedia.frame(at: time), generation: generation, now: TestMedia.time(delivered), append: append)
        }
        frames.receive(TestMedia.frame(at: 1.1), append: append)
        snapshot(0.9, delivered: 1.1)
        snapshot(1.3, delivered: 1.2)
        snapshot(1.2, delivered: 1.3)
        snapshot(1.15, delivered: 1.4)
        snapshot(1.5, delivered: 2.1)
        frames.endBridge(generation: generation)
        snapshot(1.4, delivered: 1.5)
        frames.resume(with: policy(from: 1), generation: generation, append: append)
        frames.receive(TestMedia.frame(at: 2), append: append)
        #expect(appended == [TestMedia.time(1.2), TestMedia.time(2)])
    }

    @Test func staleSnapshotCompletionsCannotWriteDuringALaterSwitchOrAfterFailure() {
        let frames = WindowFrameBuffer(admission: .blocked)
        let old = frames.reset(to: .blocked, buffering: true, bridgeFrom: TestMedia.time(1))
        let current = frames.reset(to: .blocked, buffering: true, bridgeFrom: TestMedia.time(2))
        let sample = TestMedia.frame(at: 2.1)
        frames.receiveIsolated(sample, generation: old, now: TestMedia.time(2.2)) { _ in Issue.record("Stale generation") }
        frames.abandon(generation: current)
        frames.receiveIsolated(sample, generation: current, now: TestMedia.time(2.2)) { _ in Issue.record("Failed switch") }
    }
}
