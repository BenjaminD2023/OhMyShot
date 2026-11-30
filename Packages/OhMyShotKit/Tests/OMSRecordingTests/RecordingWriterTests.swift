import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import OMSRecording

struct RecordingFormatTests {
    @Test func h264WhileTheFrameFitsTheHardwareEncoder() {
        #expect(RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 60).codec == .h264)
        #expect(RecordingFormat.choose(width: 4096, height: 2304, framesPerSecond: 60).codec == .h264)
        #expect(RecordingFormat.choose(width: 2304, height: 4096, framesPerSecond: 60).codec == .h264)
    }

    @Test func hevcBeyondIt() {
        // The built-in XDR's own framebuffer in its scaled mode is already too wide for H.264.
        #expect(RecordingFormat.choose(width: 4112, height: 2658, framesPerSecond: 60).codec == .hevc)
        #expect(RecordingFormat.choose(width: 6880, height: 2880, framesPerSecond: 60).codec == .hevc)
        #expect(RecordingFormat.choose(width: 2000, height: 4098, framesPerSecond: 60).codec == .hevc)
    }

    @Test func hevcWhenPreferred() {
        #expect(RecordingFormat.choose(width: 1920, height: 1080, framesPerSecond: 60, prefersHEVC: true).codec == .hevc)
    }

    @Test func sidesAreMadeEvenNeverLarger() {
        let format = RecordingFormat.choose(width: 1001, height: 701, framesPerSecond: 30)
        #expect(format.width == 1000)
        #expect(format.height == 700)
        // An odd side just over the limit comes back under it.
        #expect(RecordingFormat.choose(width: 4097, height: 2000, framesPerSecond: 30).codec == .h264)
        #expect(RecordingFormat.choose(width: 1, height: 1, framesPerSecond: 30).width == 2)
    }
}

@Suite(.serialized)
struct RecordingWriterTests {
    @Test func aStillScreenLastsUntilTheEnd() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        // Half a second of change, then nothing: the stream sends no more frames.
        for index in 0..<15 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30, gray: UInt8(40 + index * 8)), to: writer)
        }
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 15)
        #expect(abs(statistics.duration.seconds - 3) < 0.001)
        let timing = try await TestMedia.timing(of: url)
        #expect(abs(timing.duration - 3) < 0.05)
        #expect(abs(timing.video.upperBound - timing.video.lowerBound - 3) < 0.05)
    }

    @Test func pausesAreCutOut() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        for index in 0..<30 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        await writer.pause(at: TestMedia.time(1))
        for index in 0..<60 {
            try await TestMedia.append(TestMedia.frame(at: 1 + Double(index) / 30, gray: 200), to: writer)
        }
        await writer.resume(at: TestMedia.time(3))
        for index in 1..<30 {
            try await TestMedia.append(TestMedia.frame(at: 3 + Double(index) / 30, gray: 60), to: writer)
        }
        let statistics = try await writer.finish(at: TestMedia.time(4))
        #expect(statistics.framesWhilePaused == 60)
        // The 30 before, the newest held back during the pause, and 29 after.
        #expect(statistics.framesWritten == 60)
        #expect(abs(statistics.duration.seconds - 2) < 0.001)
        let timing = try await TestMedia.timing(of: url)
        #expect(abs(timing.duration - 2) < 0.05)
        // Those 60, and the last once more a frame before the end.
        #expect(statistics.framesRepeated == 1)
        #expect(try await TestMedia.frameCount(of: url) == 61)
    }

    @Test func stoppingWhilePausedEndsWhereThePauseBegan() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        for index in 0..<30 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        await writer.pause(at: TestMedia.time(1.5))
        try await TestMedia.append(TestMedia.frame(at: 2), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(5))
        #expect(abs(statistics.duration.seconds - 1.5) < 0.001)
        #expect(statistics.pauses.map(\.start) == [TestMedia.time(1.5)])
        #expect(statistics.pauses.map(\.end) == [TestMedia.time(5)])
        #expect(abs(try await TestMedia.timing(of: url).duration - 1.5) < 0.05)
    }

    @Test func framesTakenBeforeAPauseButDeliveredAfterItAreKept() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        await writer.pause(at: TestMedia.time(1))
        // Taken just before the pause, delivered a moment after it was asked for.
        try await TestMedia.append(TestMedia.frame(at: 0.99), to: writer)
        await writer.resume(at: TestMedia.time(2))
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 2)
        #expect(statistics.framesWhilePaused == 0)
    }

    @Test func pausedBeforeTheFirstFrameStartsWhenResumed() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        await writer.pause(at: TestMedia.time(0))
        try await TestMedia.append(TestMedia.frame(at: 0.1), to: writer)
        await writer.resume(at: TestMedia.time(2))
        try await TestMedia.append(TestMedia.frame(at: 2.5), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(statistics.framesWritten == 2)
        #expect(abs(statistics.duration.seconds - 1) < 0.001)
    }

    @Test func framesOutOfOrderAreLeftOutWithoutFailingTheMovie() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.5), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.4), to: writer)
        try await TestMedia.append(TestMedia.frame(at: 0.5), to: writer)
        let statistics = try await writer.finish(at: TestMedia.time(1))
        #expect(statistics.framesWritten == 2)
        #expect(statistics.framesDropped == 2)
    }

    @Test func noFramesMeansNothingToKeep() async throws {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        await #expect(throws: RecordingWriter.WriterError.noFrames) {
            try await writer.finish(at: TestMedia.time(1))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func cancellingRemovesTheFile() async throws {
        let url = TestMedia.temporaryMovie()
        let writer = try TestMedia.writer(url: url)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        await writer.cancel()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func audioFollowsTheFramesAndItsPauses() async throws {
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: .systemDefault))
        // Audio before the first frame is left out.
        await writer.appendAudio(TestMedia.audio(at: -0.04), to: .systemAudio)
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)
        var seconds = 0.0
        await writer.pause(at: TestMedia.time(1))
        while seconds < 3 {
            if seconds >= 2 { await writer.resume(at: TestMedia.time(2)) }
            await writer.appendAudio(TestMedia.audio(at: seconds), to: .systemAudio)
            await writer.appendAudio(TestMedia.audio(at: seconds, channels: 1), to: .microphone)
            seconds += 0.02
        }
        let statistics = try await writer.finish(at: TestMedia.time(3))
        #expect(abs(statistics.duration.seconds - 2) < 0.001)
        // 50 buffers a second over the two seconds kept, give or take one at each edge.
        #expect((98...101).contains(statistics.audioBuffersWritten))
        #expect((98...101).contains(statistics.microphoneBuffersWritten))
        let timing = try await TestMedia.timing(of: url)
        #expect(timing.audio.count == 2)
        for track in timing.audio {
            #expect(abs(track.upperBound - track.lowerBound - 2) < 0.1)
        }
        // With audio beside it, the video still reaches the end although its only frame came first.
        #expect(abs(timing.video.upperBound - timing.video.lowerBound - 2) < 0.05)
    }

    @Test func aWriterFailureReportsOnceWithWrittenDurationAndFailsFinish() async throws {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            var firstFrames: [CMTime] = []
            var failures: [RecordingWriter.Failure] = []
            func recordFirstFrame(_ time: CMTime) { lock.withLock { firstFrames.append(time) } }
            func recordFailure(_ failure: RecordingWriter.Failure) { lock.withLock { failures.append(failure) } }
            func snapshot() -> ([CMTime], [RecordingWriter.Failure]) { lock.withLock { (firstFrames, failures) } }
        }
        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let recorder = Recorder()
        let format = RecordingFormat.choose(width: 320, height: 240, framesPerSecond: 30)
        let writer = try RecordingWriter(
            url: url, format: format, audio: RecordingAudio(system: true, microphone: nil),
            queue: DispatchSerialQueue(label: "test.recording.failure"),
            onFirstFrame: { recorder.recordFirstFrame($0) },
            onFailure: { recorder.recordFailure($0) }
        )
        for index in 0..<10 {
            try await TestMedia.append(TestMedia.frame(at: Double(index) / 30), to: writer)
        }
        // Feeding a DepthFloat32 video frame to an H.264 writer causes AVAssetWriterInput.append to fail
        // and transition AVAssetWriter to .failed without throwing an Objective-C exception.
        var badPixels: CVPixelBuffer?
        CVPixelBufferCreate(nil, 320, 240, kCVPixelFormatType_DepthFloat32, nil, &badPixels)
        var badDescription: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: badPixels!, formatDescriptionOut: &badDescription)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: TestMedia.time(0.5), decodeTimeStamp: .invalid)
        var badSample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: badPixels!, formatDescription: badDescription!, sampleTiming: &timing, sampleBufferOut: &badSample
        )
        try await TestMedia.append(badSample!, to: writer)
        // AVAssetWriter may transition to .failed synchronously on append or asynchronously while encoding.
        var deadline = 0
        while recorder.snapshot().1.isEmpty, deadline < 200 {
            await writer.checkHealth()
            if !recorder.snapshot().1.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
            deadline += 1
        }
        // Subsequent frames, audio, and health checks must not trigger duplicate failure notifications.
        for index in 16..<22 {
            await writer.appendFrame(TestMedia.frame(at: Double(index) / 30))
            await writer.appendAudio(TestMedia.audio(at: Double(index) / 30), to: .systemAudio)
            await writer.checkHealth()
        }

        let (recordedFirstFrames, recordedFailures) = recorder.snapshot()
        #expect(recordedFirstFrames.count == 1)
        #expect(abs(recordedFirstFrames[0].seconds - TestMedia.origin) < 0.001)
        #expect(recordedFailures.count == 1)
        #expect((recordedFailures.first?.writtenDuration.seconds ?? 0) > 0.25)

        do {
            _ = try await writer.finish(at: TestMedia.time(2))
            Issue.record("Expected finish(at:) to throw writerFailed after a mid-recording failure")
        } catch RecordingWriter.WriterError.writerFailed {
            // Expected.
        }
        let stats = await writer.currentStatistics
        #expect(stats.start != nil)
        #expect(stats.framesWritten >= 10)
    }

    @Test func mutingMicrophoneLiveSilencesMicWhilePreservingSystemAudio() async throws {
        let sample = TestMedia.audio(at: 0, channels: 1)
        #expect((AudioLevel.rms(of: sample) ?? 0) > 0.01)
        let silent = try #require(RecordingWriter.silenced(sample, at: TestMedia.time(0)))
        #expect(AudioLevel.rms(of: silent) == 0)
        #expect(CMSampleBufferGetNumSamples(silent) == CMSampleBufferGetNumSamples(sample))

        let url = TestMedia.temporaryMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try TestMedia.writer(url: url, audio: RecordingAudio(system: true, microphone: .systemDefault))
        try await TestMedia.append(TestMedia.frame(at: 0), to: writer)

        var seconds = 0.0
        while seconds < 2.0 {
            writer.isMicrophoneMuted = seconds >= 1.0
            await writer.appendAudio(TestMedia.audio(at: seconds, channels: 2), to: .systemAudio)
            await writer.appendAudio(TestMedia.audio(at: seconds, channels: 1), to: .microphone)
            seconds += 0.02
        }
        let statistics = try await writer.finish(at: TestMedia.time(2))
        #expect(abs(statistics.duration.seconds - 2) < 0.001)

        // Read back decoded PCM from both tracks in the muted second [1.2, 1.8) and unmuted [0.1, 0.8).
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        #expect(audioTracks.count == 2)
        func peakRMS(of track: AVAssetTrack, in range: ClosedRange<Double>) async throws -> Float {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: range.lowerBound, preferredTimescale: 48_000),
                end: CMTime(seconds: range.upperBound, preferredTimescale: 48_000)
            )
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
                AVLinearPCMIsBigEndianKey: false,
            ])
            reader.add(output)
            #expect(reader.startReading())
            var peak: Float = 0
            while let buffer = output.copyNextSampleBuffer() {
                if let rms = AudioLevel.rms(of: buffer) { peak = max(peak, rms) }
            }
            return peak
        }
        let systemMutedWindow = try await peakRMS(of: audioTracks[0], in: 1.2...1.8)
        let micUnmutedWindow = try await peakRMS(of: audioTracks[1], in: 0.1...0.8)
        let micMutedWindow = try await peakRMS(of: audioTracks[1], in: 1.2...1.8)
        #expect(systemMutedWindow > 0.01)
        #expect(micUnmutedWindow > 0.01)
        #expect(micMutedWindow < 0.001)
    }
}
