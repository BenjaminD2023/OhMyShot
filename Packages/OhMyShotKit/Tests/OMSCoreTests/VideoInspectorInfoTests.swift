import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import OMSCore

struct VideoInspectorInfoTests {
    @Test func aspectRatioSimplifiesStandardAndCustomSizes() {
        #expect(VideoInspectorInfo.aspectRatioText(width: 1920, height: 1080) == "16:9")
        #expect(VideoInspectorInfo.aspectRatioText(width: 1366, height: 768) == "16:9")
        #expect(VideoInspectorInfo.aspectRatioText(width: 2560, height: 1600) == "16:10")
        #expect(VideoInspectorInfo.aspectRatioText(width: 1200, height: 900) == "4:3")
        #expect(VideoInspectorInfo.aspectRatioText(width: 1080, height: 1920) == "9:16")
        #expect(VideoInspectorInfo.aspectRatioText(width: 1000, height: 1000) == "1:1")
        #expect(VideoInspectorInfo.aspectRatioText(width: 1728, height: 1117) == "1.55:1")
        #expect(VideoInspectorInfo.aspectRatioText(width: 0, height: 1080) == "—")
    }

    @Test func formattersProduceQuickTimeStyleReadings() {
        #expect(VideoInspectorInfo.formatFPS(60) == "60 fps")
        #expect(VideoInspectorInfo.formatFPS(29.97) == "29.97 fps")
        #expect(VideoInspectorInfo.formatDataRate(12_500_000) == "12.5 Mbit/s")
        #expect(VideoInspectorInfo.formatDataRate(2_450_000) == "2.45 Mbit/s")
        #expect(VideoInspectorInfo.formatDataRate(128_000) == "128 kbit/s")
        #expect(VideoInspectorInfo.formatSampleRate(48_000) == "48 kHz")
        #expect(VideoInspectorInfo.formatSampleRate(44_100) == "44.1 kHz")
        #expect(VideoInspectorInfo.formatDuration(12.34) == "0:12.34")
        #expect(VideoInspectorInfo.formatDuration(3665) == "1:01:05")
        #expect(VideoInspectorInfo.videoCodecName(for: kCMVideoCodecType_H264) == "H.264")
        #expect(VideoInspectorInfo.videoCodecName(for: kCMVideoCodecType_HEVC) == "HEVC")
        #expect(VideoInspectorInfo.audioCodecName(for: kAudioFormatMPEG4AAC) == "AAC")
    }

    @Test func loadReadsMovieTracksCodecFPSAspectRatioAndSource() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "oms-inspector-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let movieURL = dir.appending(path: "sample.mp4")
        try await writeSampleMovie(to: movieURL, width: 320, height: 180, fps: 30, frameCount: 15)

        let info = await VideoInspectorInfo.load(from: movieURL, sourcePath: "/tmp/OriginalClip.mp4", appName: nil)
        #expect(info.sourceLabel == "/tmp/OriginalClip.mp4")
        #expect(info.sourceURL?.path(percentEncoded: false) == "/tmp/OriginalClip.mp4")
        #expect(info.containerFormat == "MPEG-4 Movie")
        #expect(info.fileSizeBytes > 0)
        #expect(info.duration > 0.3)
        #expect((info.totalDataRateBitsPerSecond ?? 0) > 0)

        let video = try #require(info.primaryVideo)
        #expect(video.codec == "H.264")
        #expect(video.displayWidth == 320)
        #expect(video.displayHeight == 180)
        #expect(video.aspectRatio == "16:9")
        #expect(abs((video.encodedFPS ?? 0) - 30) < 1.5)
        #expect(info.audioTracks.isEmpty)
        #expect(info.plainTextSummary.contains("16:9"))
        #expect(info.plainTextSummary.contains("H.264"))
    }

    @Test func historyItemPreservesSourcePathAndDecodesLegacyRecords() throws {
        let legacyJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","kind":"recording","createdAt":0,"pixelWidth":640,"pixelHeight":360,"fileName":"clip.mp4"}
        """
        let decoded = try JSONDecoder().decode(HistoryItem.self, from: Data(legacyJSON.utf8))
        #expect(decoded.sourcePath == nil)

        let withSource = HistoryItem(
            kind: .recording, pixelWidth: 640, pixelHeight: 360, appName: nil, fileName: "clip.mp4",
            sourcePath: "/Users/test/Movies/demo.mp4"
        )
        #expect(withSource.favoriting(true).sourcePath == "/Users/test/Movies/demo.mp4")
    }

    private func writeSampleMovie(to url: URL, width: Int, height: Int, fps: Int32, frameCount: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for frame in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
            let buffer = try #require(pixelBuffer)
            let pts = CMTime(value: CMTimeValue(frame), timescale: fps)
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }
}
