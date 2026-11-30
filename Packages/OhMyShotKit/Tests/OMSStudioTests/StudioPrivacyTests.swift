import AppKit
import Foundation
import OMSCore
import QuartzCore
import Testing
@testable import OMSStudio

@MainActor
struct StudioPrivacyTests {
    @Test func windowKeysRequireTheirOriginalRecipientAndMatchingFocus() {
        let recorder = TelemetryRecorder()
        recorder.begin(area: CGRect(x: 0, y: 0, width: 300, height: 200), pixelsPerPoint: 2, targetWindowID: 17, targetPID: 42)
        recorder.isSecureInputOn = { false }
        recorder.keyMode = .all
        recorder.frontmostPID = { 42 }
        recorder.focusedWindow = { _ in 17 }
        let key = Keystroke(keyCode: 0, modifiers: [], characters: "a", keyCharacters: "a")
        recorder.press(key, at: 1, eventPID: 42)
        recorder.focusedWindow = { _ in 18 }
        recorder.press(key, at: 2, eventPID: 42)
        recorder.focusedWindow = { _ in nil }
        recorder.press(key, at: 3, eventPID: 42)
        recorder.frontmostPID = { 43 }
        recorder.press(key, at: 4, eventPID: 43)
        recorder.frontmostPID = { 42 }
        recorder.focusedWindow = { _ in 17 }
        recorder.press(key, at: 5, eventPID: 43)
        recorder.press(key, at: 6, eventPID: 42, eventWindow: 18)
        recorder.press(key, at: 7, eventPID: 42, eventWindow: 17)
        recorder.press(key, at: 8)
        #expect(recorder.stop().keys.map(\.time) == [1, 7])
    }

    @Test func pausedAcquisitionKeepsNoEventsAndReseedsThePointer() {
        let recorder = TelemetryRecorder()
        let now = CACurrentMediaTime()
        recorder.begin(area: CGRect(x: 0, y: 0, width: 300, height: 200), pixelsPerPoint: 2)
        recorder.keyMode = .all
        recorder.isSecureInputOn = { false }
        recorder.sample(at: now, location: .zero, cursor: 0)
        recorder.pause()
        let key = Keystroke(keyCode: 0, modifiers: [], characters: "private", keyCharacters: "private")
        recorder.press(key)
        recorder.click(.primary, number: 0, at: now, location: .zero)
        recorder.move(at: now + 1, location: CGPoint(x: 10, y: 10))
        recorder.sample(at: now + 1, location: CGPoint(x: 20, y: 20), cursor: 0)
        #expect(recorder.isRecording && recorder.isPaused)
        #expect(recorder.snapshot().samples.count == 1 && recorder.snapshot().keys.isEmpty && recorder.snapshot().clicks.isEmpty)
        recorder.keyMode = nil
        recorder.resume()
        recorder.click(.primary, number: 0, at: now, location: .zero)
        let captured = recorder.stop()
        #expect(captured.samples.last?.beginsActiveInterval == true)
        #expect(captured.samples.count == 2 && captured.clicks.isEmpty && captured.keys.isEmpty)
        #expect(!recorder.isRecording && !recorder.isPaused)
    }

    @Test func movieIntervalTrimsPausedEventsLateReleasesAndEvenFinalizedCheckpoints() {
        let raw = StudioTelemetry(
            width: 200, height: 100, pixelsPerPoint: 2,
            samples: [1, 2, 3, 4, 5, 7].map { .init(time: $0, x: $0, y: 0, cursor: 0) },
            clicks: [.init(time: 2, x: 0, y: 0, button: .primary, releaseTime: 6, releaseX: 40, releaseY: 0)],
            keys: [1, 2, 3, 4, 5, 7].map { .unrecorded(time: $0, isRepeat: false) },
            camera: .init(start: 0.5, fills: [0...10], bubble: .init())
        )
        let complete = raw.retimed(start: 1, pauses: [3...4, 4...5], movieDuration: 2)
        #expect(complete.keys.map(\.time) == [0, 1] && complete.samples.map(\.time) == [0, 1])
        #expect(complete.clicks[0].releaseTime == nil && complete.clicks[0].releaseX == nil)
        #expect(complete.camera?.fills == [0...2])
        let interrupted = StudioDraftTelemetry(telemetry: raw, isRetimed: false, movieStart: 1, pauses: [.init(start: 2)])
        #expect(interrupted.resolvedTelemetry(movieDuration: 4, hasCameraFile: false).keys.map(\.time) == [0])
        let final = StudioDraftTelemetry(telemetry: complete, isRetimed: true)
        #expect(final.resolvedTelemetry(movieDuration: 1, hasCameraFile: false).keys.map(\.time) == [0])
    }

    @Test func windowPositionsAtAcquisitionFollowMovesResizesAndLetterboxing() throws {
        let recorder = TelemetryRecorder()
        let initial = CGRect(x: 0, y: 0, width: 200, height: 100)
        recorder.begin(area: initial, pixelsPerPoint: 2, targetWindowID: 17, targetPID: 42)
        recorder.windowGeometry = { _, time in
            let bounds = time < 2 ? initial.offsetBy(dx: 500, dy: 200) : CGRect(x: 100, y: 100, width: 100, height: 100)
            return .init(time: time, bounds: bounds, pixelsPerPoint: time < 2 ? 2 : 1)
        }
        recorder.refreshGeometry(at: 1)
        recorder.refreshGeometry(at: 2)
        recorder.click(.primary, number: 0, at: 1.5, location: CGPoint(x: 510, y: 280))
        recorder.release(number: 0, at: 2.5, location: CGPoint(x: 110, y: 180))
        let captured = recorder.stop().retimed(start: 1, pauses: [], movieDuration: 4)
        let click = try #require(captured.clicks.first)
        #expect(click.x == 10 && click.y == 20 && click.releaseX == 60 && click.releaseY == 20)
        #expect(captured.samples.map(\.x) == [10, 60])
        #expect(captured.windowGeometry?.map(\.time) == [0, 1])
        #expect(captured.windowGeometry?.map(\.pixelsPerPoint) == [2, 1])
        #expect(try JSONDecoder().decode(StudioTelemetry.self, from: JSONEncoder().encode(captured)) == captured)
    }

    @Test func packageStrippingDoesNotChangeSourceOrRetainAnonymousPresses() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let source = folder.appending(path: "source.mp4")
        let data = Data(repeating: 33, count: 3 << 20)
        try data.write(to: source)
        let telemetry = StudioTelemetry(width: 100, height: 100, pixelsPerPoint: 2,
                                        clicks: [.init(time: 0.2, x: 10, y: 10, button: .primary)],
                                        keys: [.init(time: 0, keyCode: 2, modifiers: 0, characters: "private", keyCharacters: "private", isRepeat: false),
                                               .unrecorded(time: 1, isRepeat: false)], keystrokeMode: .all)
        let telemetryURL = folder.appending(path: StudioFiles.telemetry)
        try JSONEncoder().encode(telemetry).write(to: telemetryURL)
        let package = folder.appending(path: "test.omsstudio")
        try StudioPackage.export(sourceMovie: source, studioFolder: folder, project: StudioProject(cuts: [0...100]), to: package,
                                 stripKeystrokes: true, movieDuration: 2)
        let kept = try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: package.appending(path: StudioFiles.telemetry)))
        let project = try JSONDecoder().decode(StudioProject.self, from: Data(contentsOf: package.appending(path: StudioFiles.project)))
        #expect(!project.showsKeys && (project.cuts.first?.upperBound ?? 2) <= 1.95)
        #expect(kept.keys.isEmpty && kept.keystrokeMode == nil && kept.clicks == telemetry.clicks)
        #expect(try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: telemetryURL)) == telemetry)
        #expect(try Data(contentsOf: package.appending(path: StudioPackage.movieFileName)) == data)
        nonisolated final class ProgressLog: @unchecked Sendable {
            private let lock = NSLock()
            private var events: [Double] = []
            var values: [Double] { lock.withLock { events } }
            func note(_ value: Double) { lock.withLock { events.append(value) } }
        }
        let progress = ProgressLog()
        let cancel = Task.detached {
            try StudioPackage.export(sourceMovie: source, studioFolder: folder, project: StudioProject(), to: package) { fraction in
                progress.note(fraction)
                if fraction > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await cancel.value }
        #expect(progress.values.contains { $0 > 0 && $0 < 1 })
        #expect(!progress.values.contains(1))
        #expect(try JSONDecoder().decode(StudioTelemetry.self, from: Data(contentsOf: package.appending(path: StudioFiles.telemetry))) == kept)
        #expect(try fm.contentsOfDirectory(atPath: folder.path).sorted() == ["source.mp4", "telemetry.json", "test.omsstudio"])
    }
}
