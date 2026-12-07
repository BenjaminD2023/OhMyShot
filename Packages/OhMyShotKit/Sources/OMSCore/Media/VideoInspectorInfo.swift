import AudioToolbox
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// File, container, and track metadata for a movie or animated GIF, presented in a QuickTime-style inspector.
nonisolated public struct VideoInspectorInfo: Equatable, Sendable {
    public struct VideoTrackInfo: Equatable, Sendable, Identifiable {
        public let id: Int
        public let codec: String
        public let codecFourCC: String?
        public let encodedWidth: Int
        public let encodedHeight: Int
        public let displayWidth: Int
        public let displayHeight: Int
        public let aspectRatio: String
        public let encodedFPS: Double?
        public let dataRateBitsPerSecond: Double?
        public let colorProfile: String?
        public let isHDR: Bool

        public init(
            id: Int,
            codec: String,
            codecFourCC: String? = nil,
            encodedWidth: Int,
            encodedHeight: Int,
            displayWidth: Int,
            displayHeight: Int,
            aspectRatio: String,
            encodedFPS: Double? = nil,
            dataRateBitsPerSecond: Double? = nil,
            colorProfile: String? = nil,
            isHDR: Bool = false
        ) {
            self.id = id
            self.codec = codec
            self.codecFourCC = codecFourCC
            self.encodedWidth = encodedWidth
            self.encodedHeight = encodedHeight
            self.displayWidth = displayWidth
            self.displayHeight = displayHeight
            self.aspectRatio = aspectRatio
            self.encodedFPS = encodedFPS
            self.dataRateBitsPerSecond = dataRateBitsPerSecond
            self.colorProfile = colorProfile
            self.isHDR = isHDR
        }

        public var dimensionsText: String {
            "\(displayWidth) × \(displayHeight)"
        }

        public var encodedDimensionsText: String {
            "\(encodedWidth) × \(encodedHeight)"
        }

        public var isRotated: Bool {
            encodedWidth > 0 && encodedHeight > 0 && (encodedWidth != displayWidth || encodedHeight != displayHeight)
        }

        public var formattedFPS: String? {
            encodedFPS.map(VideoInspectorInfo.formatFPS)
        }

        public var formattedDataRate: String? {
            dataRateBitsPerSecond.flatMap(VideoInspectorInfo.formatDataRate)
        }

        public var formatSummary: String {
            var parts = [codec, dimensionsText]
            if let colorProfile { parts.append(colorProfile) }
            return parts.joined(separator: ", ")
        }
    }

    public struct AudioTrackInfo: Equatable, Sendable, Identifiable {
        public let id: Int
        public let codec: String
        public let sampleRateHz: Double?
        public let channelCount: Int?
        public let channelDescription: String?
        public let bitDepth: Int?
        public let dataRateBitsPerSecond: Double?

        public init(
            id: Int,
            codec: String,
            sampleRateHz: Double? = nil,
            channelCount: Int? = nil,
            channelDescription: String? = nil,
            bitDepth: Int? = nil,
            dataRateBitsPerSecond: Double? = nil
        ) {
            self.id = id
            self.codec = codec
            self.sampleRateHz = sampleRateHz
            self.channelCount = channelCount
            self.channelDescription = channelDescription
            self.bitDepth = bitDepth
            self.dataRateBitsPerSecond = dataRateBitsPerSecond
        }

        public var formattedSampleRate: String? {
            sampleRateHz.flatMap(VideoInspectorInfo.formatSampleRate)
        }

        public var formattedBitDepth: String? {
            guard let bitDepth, bitDepth > 0 else { return nil }
            return String(localized: "\(bitDepth)-bit", bundle: .module)
        }

        public var formattedDataRate: String? {
            dataRateBitsPerSecond.flatMap(VideoInspectorInfo.formatDataRate)
        }

        public var formatSummary: String {
            var parts = [codec]
            if let sampleRate = formattedSampleRate { parts.append(sampleRate) }
            if let channels = channelDescription { parts.append(channels) }
            if let bitDepth = formattedBitDepth { parts.append(bitDepth) }
            if let rate = formattedDataRate { parts.append(rate) }
            return parts.joined(separator: ", ")
        }
    }

    /// Human-readable origin: original file path if opened from disk, recorded app name, or the file's name.
    public let sourceLabel: String
    /// Original file on disk when opened from an external file, used to reveal it in Finder.
    public let sourceURL: URL?
    /// Active media file inspected.
    public let fileURL: URL
    /// Container format name (e.g. "MPEG-4 Movie", "QuickTime Movie", "GIF Image").
    public let containerFormat: String
    public let fileSizeBytes: Int64
    public let duration: TimeInterval
    public let totalDataRateBitsPerSecond: Double?
    public let videoTracks: [VideoTrackInfo]
    public let audioTracks: [AudioTrackInfo]
    /// Frame count for animated GIFs.
    public let frameCount: Int?

    public init(
        sourceLabel: String,
        sourceURL: URL?,
        fileURL: URL,
        containerFormat: String,
        fileSizeBytes: Int64,
        duration: TimeInterval,
        totalDataRateBitsPerSecond: Double?,
        videoTracks: [VideoTrackInfo],
        audioTracks: [AudioTrackInfo],
        frameCount: Int? = nil
    ) {
        self.sourceLabel = sourceLabel
        self.sourceURL = sourceURL
        self.fileURL = fileURL
        self.containerFormat = containerFormat
        self.fileSizeBytes = fileSizeBytes
        self.duration = duration
        self.totalDataRateBitsPerSecond = totalDataRateBitsPerSecond
        self.videoTracks = videoTracks
        self.audioTracks = audioTracks
        self.frameCount = frameCount
    }

    public var primaryVideo: VideoTrackInfo? { videoTracks.first }
    public var primaryAudio: AudioTrackInfo? { audioTracks.first }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: max(fileSizeBytes, 0), countStyle: .file)
    }

    public var formattedDuration: String {
        Self.formatDuration(duration)
    }

    public var formattedDataRate: String? {
        totalDataRateBitsPerSecond.flatMap(Self.formatDataRate)
    }

    /// Plain-text summary suitable for copying to the clipboard.
    public var plainTextSummary: String {
        var lines: [String] = [
            "\(String(localized: "Source", bundle: .module)): \(sourceLabel)",
            "\(String(localized: "Format", bundle: .module)): \(containerFormat)",
            "\(String(localized: "File Size", bundle: .module)): \(formattedFileSize)",
            "\(String(localized: "Duration", bundle: .module)): \(formattedDuration)",
        ]
        if let rate = formattedDataRate {
            lines.append("\(String(localized: "Data Rate", bundle: .module)): \(rate)")
        }
        for track in videoTracks {
            lines.append("\(String(localized: "Video", bundle: .module)): \(track.formatSummary)")
            lines.append("\(String(localized: "Aspect Ratio", bundle: .module)): \(track.aspectRatio)")
            if let fps = track.formattedFPS {
                lines.append("\(String(localized: "Encoded FPS", bundle: .module)): \(fps)")
            }
        }
        for track in audioTracks {
            lines.append("\(String(localized: "Audio", bundle: .module)): \(track.formatSummary)")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Loading

    @concurrent
    public static func load(from url: URL, sourcePath: String? = nil, appName: String? = nil) async -> VideoInspectorInfo {
        let sizeBytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let resolvedSourceURL = sourcePath.map { URL(fileURLWithPath: $0) }
        let sourceLabel = Self.resolveSourceLabel(fileURL: url, sourcePath: sourcePath, appName: appName)

        if url.pathExtension.lowercased() == "gif" {
            return loadGIF(from: url, sourceLabel: sourceLabel, sourceURL: resolvedSourceURL, fileSizeBytes: sizeBytes)
        }
        return await loadMovie(from: url, sourceLabel: sourceLabel, sourceURL: resolvedSourceURL, fileSizeBytes: sizeBytes)
    }

    private static func resolveSourceLabel(fileURL: URL, sourcePath: String?, appName: String?) -> String {
        if let sourcePath, !sourcePath.isEmpty {
            return (sourcePath as NSString).abbreviatingWithTildeInPath
        }
        if let appName, !appName.isEmpty {
            return String(localized: "Recorded from \(appName)", bundle: .module)
        }
        return fileURL.lastPathComponent
    }

    private static func containerName(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": String(localized: "MPEG-4 Movie", bundle: .module)
        case "mov": String(localized: "QuickTime Movie", bundle: .module)
        case "gif": String(localized: "GIF Image", bundle: .module)
        case "webm": String(localized: "WebM Movie", bundle: .module)
        case "mkv": String(localized: "Matroska Movie", bundle: .module)
        default:
            if let type = UTType(filenameExtension: url.pathExtension), let description = type.localizedDescription {
                description
            } else {
                String(localized: "Movie", bundle: .module)
            }
        }
    }

    private static func loadGIF(from url: URL, sourceLabel: String, sourceURL: URL?, fileSizeBytes: Int64) -> VideoInspectorInfo {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return VideoInspectorInfo(
                sourceLabel: sourceLabel, sourceURL: sourceURL, fileURL: url,
                containerFormat: containerName(for: url), fileSizeBytes: fileSizeBytes,
                duration: 0, totalDataRateBitsPerSecond: nil, videoTracks: [], audioTracks: []
            )
        }
        let count = CGImageSourceGetCount(source)
        var width = 0
        var height = 0
        if count > 0, let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
            height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        }
        var totalDuration: TimeInterval = 0
        for index in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
            totalDuration += max(delay, 0)
        }
        let fps: Double? = (count > 1 && totalDuration > 0) ? Double(count) / totalDuration : nil
        let rate: Double? = (fileSizeBytes > 0 && totalDuration > 0) ? (Double(fileSizeBytes) * 8) / totalDuration : nil
        let tracks: [VideoTrackInfo] = width > 0 && height > 0 ? [
            VideoTrackInfo(
                id: 1,
                codec: "GIF",
                codecFourCC: nil,
                encodedWidth: width,
                encodedHeight: height,
                displayWidth: width,
                displayHeight: height,
                aspectRatio: aspectRatioText(width: width, height: height),
                encodedFPS: fps,
                dataRateBitsPerSecond: rate,
                colorProfile: nil,
                isHDR: false
            ),
        ] : []
        return VideoInspectorInfo(
            sourceLabel: sourceLabel, sourceURL: sourceURL, fileURL: url,
            containerFormat: containerName(for: url), fileSizeBytes: fileSizeBytes,
            duration: totalDuration, totalDataRateBitsPerSecond: rate,
            videoTracks: tracks, audioTracks: [], frameCount: count
        )
    }

    private static func loadMovie(from url: URL, sourceLabel: String, sourceURL: URL?, fileSizeBytes: Int64) async -> VideoInspectorInfo {
        let asset = AVURLAsset(url: url)
        let rawDuration = (try? await asset.load(.duration).seconds) ?? 0
        let duration = rawDuration.isFinite && rawDuration > 0 ? rawDuration : 0

        let rawVideoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        var videoTracks: [VideoTrackInfo] = []
        for (index, track) in rawVideoTracks.enumerated() {
            let natural = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let shown = CGRect(origin: .zero, size: natural).applying(transform)
            let encodedWidth = max(0, Int(abs(natural.width).rounded()))
            let encodedHeight = max(0, Int(abs(natural.height).rounded()))
            let displayWidth = max(0, Int(abs(shown.width).rounded()))
            let displayHeight = max(0, Int(abs(shown.height).rounded()))

            let nominal = (try? await track.load(.nominalFrameRate)) ?? 0
            let fps: Double? = nominal > 0 && nominal.isFinite ? Double(nominal) : nil
            let estimated = (try? await track.load(.estimatedDataRate)) ?? 0
            let dataRate: Double? = estimated > 0 && estimated.isFinite ? Double(estimated) : nil

            let descriptions = (try? await track.load(.formatDescriptions)) ?? []
            let firstDescription = descriptions.first
            let codecInfo = firstDescription.map(videoCodecInfo(from:)) ?? (name: String(localized: "Video", bundle: .module), fourCC: nil)
            let colorInfo = firstDescription.map(colorProfile(from:)) ?? (name: nil, isHDR: false)

            videoTracks.append(VideoTrackInfo(
                id: Int(track.trackID != kCMPersistentTrackID_Invalid ? track.trackID : CMPersistentTrackID(index + 1)),
                codec: codecInfo.name,
                codecFourCC: codecInfo.fourCC,
                encodedWidth: encodedWidth,
                encodedHeight: encodedHeight,
                displayWidth: displayWidth,
                displayHeight: displayHeight,
                aspectRatio: aspectRatioText(width: displayWidth, height: displayHeight),
                encodedFPS: fps,
                dataRateBitsPerSecond: dataRate,
                colorProfile: colorInfo.name,
                isHDR: colorInfo.isHDR
            ))
        }

        let rawAudioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var audioTracks: [AudioTrackInfo] = []
        for (index, track) in rawAudioTracks.enumerated() {
            let estimated = (try? await track.load(.estimatedDataRate)) ?? 0
            let dataRate: Double? = estimated > 0 && estimated.isFinite ? Double(estimated) : nil
            let descriptions = (try? await track.load(.formatDescriptions)) ?? []
            let details = descriptions.first.map(audioDetails(from:))

            audioTracks.append(AudioTrackInfo(
                id: Int(track.trackID != kCMPersistentTrackID_Invalid ? track.trackID : CMPersistentTrackID(index + 1)),
                codec: details?.codec ?? String(localized: "Audio", bundle: .module),
                sampleRateHz: details?.sampleRateHz,
                channelCount: details?.channelCount,
                channelDescription: details?.channelCount.map(channelName(for:)),
                bitDepth: details?.bitDepth,
                dataRateBitsPerSecond: dataRate
            ))
        }

        let trackRateSum = videoTracks.compactMap(\.dataRateBitsPerSecond).reduce(0, +)
            + audioTracks.compactMap(\.dataRateBitsPerSecond).reduce(0, +)
        let totalRate: Double?
        if fileSizeBytes > 0, duration > 0 {
            totalRate = (Double(fileSizeBytes) * 8) / duration
        } else if trackRateSum > 0 {
            totalRate = trackRateSum
        } else {
            totalRate = nil
        }

        return VideoInspectorInfo(
            sourceLabel: sourceLabel,
            sourceURL: sourceURL,
            fileURL: url,
            containerFormat: containerName(for: url),
            fileSizeBytes: fileSizeBytes,
            duration: duration,
            totalDataRateBitsPerSecond: totalRate,
            videoTracks: videoTracks,
            audioTracks: audioTracks
        )
    }

    // MARK: - Formatters & Parsers

    public static func aspectRatioText(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "—" }
        let ratio = Double(width) / Double(height)
        let standard: [(Int, Int)] = [
            (16, 9), (16, 10), (4, 3), (3, 2), (5, 4), (1, 1),
            (9, 16), (10, 16), (3, 4), (2, 3), (21, 9), (32, 9),
        ]
        for (w, h) in standard {
            let target = Double(w) / Double(h)
            if abs(ratio - target) / target <= 0.006 {
                return "\(w):\(h)"
            }
        }
        let divisor = gcd(width, height)
        let rw = width / divisor
        let rh = height / divisor
        if rw <= 21 && rh <= 21 {
            return "\(rw):\(rh)"
        }
        if ratio >= 1 {
            return "\(trimmedTwoDecimals(ratio)):1"
        }
        return "1:\(trimmedTwoDecimals(1 / ratio))"
    }

    public static func formatFPS(_ fps: Double) -> String {
        guard fps.isFinite, fps > 0 else { return "—" }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.01 {
            return String(localized: "\(Int(rounded)) fps", bundle: .module)
        }
        let number = String(format: "%.2f", fps)
        return String(localized: "\(number) fps", bundle: .module)
    }

    public static func formatDataRate(_ bitsPerSecond: Double) -> String? {
        guard bitsPerSecond.isFinite, bitsPerSecond > 0 else { return nil }
        if bitsPerSecond >= 1_000_000 {
            let mbps = bitsPerSecond / 1_000_000
            let formatted = mbps < 10 ? String(format: "%.2f", mbps) : mbps < 100 ? String(format: "%.1f", mbps) : String(format: "%.0f", mbps)
            return "\(formatted) Mbit/s"
        }
        if bitsPerSecond >= 1_000 {
            let kbps = bitsPerSecond / 1_000
            let formatted = kbps < 10 ? String(format: "%.1f", kbps) : String(format: "%.0f", kbps)
            return "\(formatted) kbit/s"
        }
        return "\(Int(bitsPerSecond.rounded())) bit/s"
    }

    public static func formatSampleRate(_ hertz: Double) -> String? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        if hertz >= 1_000 {
            let khz = hertz / 1_000
            let rounded = khz.rounded()
            if abs(khz - rounded) < 0.01 {
                return "\(Int(rounded)) kHz"
            }
            return String(format: "%.1f kHz", khz)
        }
        return "\(Int(hertz.rounded())) Hz"
    }

    public static func formatDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let totalHundredths = Int((seconds * 100).rounded(.down))
        let hundredths = totalHundredths % 100
        let totalSeconds = totalHundredths / 100
        let secs = totalSeconds % 60
        let mins = (totalSeconds / 60) % 60
        let hours = totalSeconds / 3600
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%d:%02d.%02d", mins, secs, hundredths)
    }

    public static func videoCodecName(for fourCC: FourCharCode) -> String? {
        switch fourCC {
        case kCMVideoCodecType_H264: "H.264"
        case kCMVideoCodecType_HEVC: "HEVC"
        case kCMVideoCodecType_HEVCWithAlpha: "HEVC with Alpha"
        case kCMVideoCodecType_AppleProRes422: "Apple ProRes 422"
        case kCMVideoCodecType_AppleProRes422HQ: "Apple ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422LT: "Apple ProRes 422 LT"
        case kCMVideoCodecType_AppleProRes422Proxy: "Apple ProRes 422 Proxy"
        case kCMVideoCodecType_AppleProRes4444: "Apple ProRes 4444"
        case kCMVideoCodecType_AppleProRes4444XQ: "Apple ProRes 4444 XQ"
        case kCMVideoCodecType_VP9: "VP9"
        case kCMVideoCodecType_AV1: "AV1"
        case kCMVideoCodecType_MPEG4Video: "MPEG-4 Video"
        case kCMVideoCodecType_JPEG: "Photo - JPEG"
        case kCMVideoCodecType_Animation: "Apple Animation"
        default: nil
        }
    }

    public static func audioCodecName(for formatID: AudioFormatID) -> String {
        switch formatID {
        case kAudioFormatMPEG4AAC: "AAC"
        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: "HE-AAC"
        case kAudioFormatLinearPCM: "Linear PCM"
        case kAudioFormatAppleLossless: "Apple Lossless"
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatOpus: "Opus"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatAC3: "AC-3"
        case kAudioFormatEnhancedAC3: "Enhanced AC-3"
        default: fourCCString(formatID)
        }
    }

    static func channelName(for count: Int) -> String {
        switch count {
        case 1: String(localized: "audio.channel.mono", defaultValue: "Mono", bundle: .module)
        case 2: String(localized: "Stereo", bundle: .module)
        case 6: "5.1"
        case 8: "7.1"
        default: String(localized: "\(count) channels", bundle: .module)
        }
    }

    private static func videoCodecInfo(from description: CMFormatDescription) -> (name: String, fourCC: String?) {
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        let fourCC = fourCCString(subtype)
        if let known = videoCodecName(for: subtype) {
            return (known, fourCC)
        }
        if let extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any],
           let formatName = extensions[kCMFormatDescriptionExtension_FormatName] as? String,
           !formatName.isEmpty {
            return (formatName, fourCC)
        }
        return (fourCC.isEmpty ? String(localized: "Video", bundle: .module) : fourCC, fourCC.isEmpty ? nil : fourCC)
    }

    private static func audioDetails(from description: CMFormatDescription) -> (codec: String, sampleRateHz: Double?, channelCount: Int?, bitDepth: Int?) {
        let subtype = CMFormatDescriptionGetMediaSubType(description)
        var codec = audioCodecName(for: subtype)
        var sampleRate: Double?
        var channels: Int?
        var bitDepth: Int?
        if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
            codec = audioCodecName(for: asbd.mFormatID)
            if asbd.mSampleRate > 0 { sampleRate = asbd.mSampleRate }
            if asbd.mChannelsPerFrame > 0 { channels = Int(asbd.mChannelsPerFrame) }
            if asbd.mBitsPerChannel > 0 { bitDepth = Int(asbd.mBitsPerChannel) }
        }
        return (codec, sampleRate, channels, bitDepth)
    }

    private static func colorProfile(from description: CMFormatDescription) -> (name: String?, isHDR: Bool) {
        guard let extensions = CMFormatDescriptionGetExtensions(description) as? [CFString: Any] else { return (nil, false) }
        let primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries] as? String
        let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction] as? String

        let isPQ = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        let isHLG = transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)

        if isPQ { return ("HDR10 (PQ)", true) }
        if isHLG { return ("HLG (Rec. 2100)", true) }
        if primaries == (kCVImageBufferColorPrimaries_P3_D65 as String) { return ("Display P3", false) }
        if primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) { return ("Rec. 2020", false) }
        if primaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String) { return ("HD (1-1-1)", false) }
        if primaries == (kCVImageBufferColorPrimaries_SMPTE_C as String)
            || primaries == (kCVImageBufferColorPrimaries_EBU_3213 as String) {
            return ("SD (6-1-6)", false)
        }
        return (nil, false)
    }

    static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return "" }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 {
            let r = x % y
            x = y
            y = r
        }
        return max(x, 1)
    }

    private static func trimmedTwoDecimals(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        if text.hasSuffix(".00") {
            text.removeLast(3)
        } else if text.hasSuffix("0") {
            text.removeLast()
        }
        return text
    }
}
