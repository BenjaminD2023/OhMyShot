import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Built-in GPU image filters for screenshots and videos (Wallpaper Machine style).
nonisolated public enum MediaImageFilter: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case none
    case vivid
    case warm
    case cool
    case chrome
    case fade
    case instant
    case process
    case transfer
    case sepia
    case mono
    case tonal
    case noir
    case cinematic

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: String(localized: "No Filter", bundle: .module)
        case .vivid: String(localized: "Vivid", bundle: .module)
        case .warm: String(localized: "Warm", bundle: .module)
        case .cool: String(localized: "Cool", bundle: .module)
        case .chrome: String(localized: "Chrome", bundle: .module)
        case .fade: String(localized: "Fade", bundle: .module)
        case .instant: String(localized: "Instant", bundle: .module)
        case .process: String(localized: "Process", bundle: .module)
        case .transfer: String(localized: "Transfer", bundle: .module)
        case .sepia: String(localized: "Sepia", bundle: .module)
        case .mono: String(localized: "Mono", bundle: .module)
        case .tonal: String(localized: "Tonal", bundle: .module)
        case .noir: String(localized: "Noir", bundle: .module)
        case .cinematic: String(localized: "Cinematic", bundle: .module)
        }
    }
}

/// Non-destructive color adjustments and image filters shared by images (Annotation Editor) and videos (Recording Window & Studio).
///
/// Follows Wallpaper Machine's control layout:
/// - `isColorEnabled` gates the four `0...100` sliders (`50` is neutral for brightness, contrast, saturation, hue shift).
/// - `filter` chooses a built-in GPU Core Image filter blended by `filterStrength` (`0...100%`, default `100%`).
nonisolated public struct MediaColorAdjustments: Codable, Hashable, Sendable {
    public static let neutralSliderValue: Double = 50
    public static let sliderRange: ClosedRange<Double> = 0...100
    public static let strengthRange: ClosedRange<Double> = 0...100
    public static let identity = MediaColorAdjustments()

    public var isColorEnabled: Bool
    public var brightness: Double
    public var contrast: Double
    public var saturation: Double
    public var hueShift: Double
    public var filter: MediaImageFilter
    public var filterStrength: Double

    public init(
        isColorEnabled: Bool = false,
        brightness: Double = 50,
        contrast: Double = 50,
        saturation: Double = 50,
        hueShift: Double = 50,
        filter: MediaImageFilter = .none,
        filterStrength: Double = 100
    ) {
        self.isColorEnabled = isColorEnabled
        self.brightness = Self.clamp(brightness, to: Self.sliderRange)
        self.contrast = Self.clamp(contrast, to: Self.sliderRange)
        self.saturation = Self.clamp(saturation, to: Self.sliderRange)
        self.hueShift = Self.clamp(hueShift, to: Self.sliderRange)
        self.filter = filter
        self.filterStrength = Self.clamp(filterStrength, to: Self.strengthRange)
    }

    private enum CodingKeys: String, CodingKey {
        case isColorEnabled, brightness, contrast, saturation, hueShift, filter, filterStrength
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try container.decodeIfPresent(Bool.self, forKey: .isColorEnabled) ?? false
        let brightness = try container.decodeIfPresent(Double.self, forKey: .brightness) ?? Self.neutralSliderValue
        let contrast = try container.decodeIfPresent(Double.self, forKey: .contrast) ?? Self.neutralSliderValue
        let saturation = try container.decodeIfPresent(Double.self, forKey: .saturation) ?? Self.neutralSliderValue
        let hueShift = try container.decodeIfPresent(Double.self, forKey: .hueShift) ?? Self.neutralSliderValue
        let filter = (try? container.decodeIfPresent(MediaImageFilter.self, forKey: .filter)) ?? .none
        let strength = try container.decodeIfPresent(Double.self, forKey: .filterStrength) ?? 100
        self.init(
            isColorEnabled: enabled,
            brightness: brightness,
            contrast: contrast,
            saturation: saturation,
            hueShift: hueShift,
            filter: filter,
            filterStrength: strength
        )
    }

    /// True when the color adjustment sliders actively alter the picture.
    public var hasActiveColorChanges: Bool {
        guard isColorEnabled else { return false }
        return abs(brightness - Self.neutralSliderValue) > 0.05
            || abs(contrast - Self.neutralSliderValue) > 0.05
            || abs(saturation - Self.neutralSliderValue) > 0.05
            || abs(hueShift - Self.neutralSliderValue) > 0.05
    }

    /// True when a filter is chosen with non-zero strength.
    public var hasActiveFilter: Bool {
        filter != .none && filterStrength > 0.05
    }

    /// True when applying these adjustments produces the original image unchanged.
    public var isIdentity: Bool {
        !hasActiveColorChanges && !hasActiveFilter
    }

    /// Returns `nil` when effectively identity so documents omit no-op payloads.
    public var normalized: MediaColorAdjustments? {
        isIdentity ? nil : self
    }

    public mutating func reset() {
        self = .identity
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    // MARK: - Core Image Rendering

    /// Thread-safe shared GPU Core Image context (`cacheIntermediates: false` keeps memory flat across frames).
    public static let sharedContext = CIContext(options: [.cacheIntermediates: false])

    /// Applies color adjustments and image filter to `input`, preserving its exact `extent`.
    public func apply(to input: CIImage) -> CIImage {
        guard !isIdentity else { return input }
        let extent = input.extent
        var current = input

        if hasActiveColorChanges {
            let b = Self.clamp(brightness, to: Self.sliderRange)
            let c = Self.clamp(contrast, to: Self.sliderRange)
            let s = Self.clamp(saturation, to: Self.sliderRange)
            let h = Self.clamp(hueShift, to: Self.sliderRange)

            let ciBrightness = Float(((b - 50) / 50) * 0.45)
            // 0 -> 0.5, 50 -> 1.0, 100 -> 1.75
            let ciContrast: Float = c >= 50
                ? Float(1.0 + ((c - 50) / 50) * 0.75)
                : Float(0.5 + (c / 50) * 0.5)
            // 0 -> 0.0, 50 -> 1.0, 100 -> 2.0
            let ciSaturation = Float(s / 50.0)

            let colorControls = CIFilter.colorControls()
            colorControls.inputImage = current
            colorControls.brightness = ciBrightness
            colorControls.contrast = ciContrast
            colorControls.saturation = ciSaturation
            if let out = colorControls.outputImage {
                current = out
            }

            if abs(h - 50) > 0.05 {
                let hue = CIFilter.hueAdjust()
                hue.inputImage = current
                hue.angle = Float(((h - 50) / 50) * Double.pi)
                if let out = hue.outputImage {
                    current = out
                }
            }
        }

        if hasActiveFilter {
            let filtered = Self.applyFilter(filter, to: current).cropped(to: extent)
            let strength = Self.clamp(filterStrength, to: Self.strengthRange) / 100.0
            if strength >= 0.999 {
                current = filtered
            } else {
                let dissolve = CIFilter.dissolveTransition()
                dissolve.inputImage = current
                dissolve.targetImage = filtered
                dissolve.time = Float(strength)
                current = dissolve.outputImage ?? filtered
            }
        }

        return current.cropped(to: extent)
    }

    /// Applies color adjustments and image filter to a `CGImage`, returning `cgImage` unchanged when identity.
    public func apply(to cgImage: CGImage) -> CGImage? {
        guard !isIdentity else { return cgImage }
        let input = CIImage(cgImage: cgImage)
        let output = apply(to: input)
        let colorSpace = cgImage.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return Self.sharedContext.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: colorSpace)
    }

    /// Generates small preview thumbnails for every filter from `source` in one pass.
    public static func filterThumbnails(from source: CGImage, maxSide: Int = 96) -> [MediaImageFilter: CGImage] {
        let base = downscale(source, maxSide: maxSide) ?? source
        let baseCI = CIImage(cgImage: base)
        let colorSpace = base.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        var result: [MediaImageFilter: CGImage] = [.none: base]
        for filter in MediaImageFilter.allCases where filter != .none {
            let filtered = applyFilter(filter, to: baseCI).cropped(to: baseCI.extent)
            if let rendered = sharedContext.createCGImage(filtered, from: baseCI.extent, format: .RGBA8, colorSpace: colorSpace) {
                result[filter] = rendered
            }
        }
        return result
    }

    private static func downscale(_ image: CGImage, maxSide: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxSide, maxSide > 0 else { return image }
        let scale = Double(maxSide) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func applyFilter(_ filter: MediaImageFilter, to input: CIImage) -> CIImage {
        switch filter {
        case .none:
            return input
        case .vivid:
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = input
            vibrance.amount = 0.65
            let controls = CIFilter.colorControls()
            controls.inputImage = vibrance.outputImage ?? input
            controls.contrast = 1.12
            controls.saturation = 1.18
            return controls.outputImage ?? input
        case .warm:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = input
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5000, y: 12)
            return temp.outputImage ?? input
        case .cool:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = input
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 8400, y: -8)
            return temp.outputImage ?? input
        case .chrome:
            let f = CIFilter.photoEffectChrome()
            f.inputImage = input
            return f.outputImage ?? input
        case .fade:
            let f = CIFilter.photoEffectFade()
            f.inputImage = input
            return f.outputImage ?? input
        case .instant:
            let f = CIFilter.photoEffectInstant()
            f.inputImage = input
            return f.outputImage ?? input
        case .process:
            let f = CIFilter.photoEffectProcess()
            f.inputImage = input
            return f.outputImage ?? input
        case .transfer:
            let f = CIFilter.photoEffectTransfer()
            f.inputImage = input
            return f.outputImage ?? input
        case .sepia:
            let f = CIFilter.sepiaTone()
            f.inputImage = input
            f.intensity = 0.85
            return f.outputImage ?? input
        case .mono:
            let f = CIFilter.photoEffectMono()
            f.inputImage = input
            return f.outputImage ?? input
        case .tonal:
            let f = CIFilter.photoEffectTonal()
            f.inputImage = input
            return f.outputImage ?? input
        case .noir:
            let f = CIFilter.photoEffectNoir()
            f.inputImage = input
            return f.outputImage ?? input
        case .cinematic:
            let temp = CIFilter.temperatureAndTint()
            temp.inputImage = input
            temp.neutral = CIVector(x: 6500, y: 0)
            temp.targetNeutral = CIVector(x: 5800, y: 6)
            let controls = CIFilter.colorControls()
            controls.inputImage = temp.outputImage ?? input
            controls.contrast = 1.16
            controls.saturation = 0.92
            controls.brightness = -0.02
            let vignette = CIFilter.vignette()
            vignette.inputImage = controls.outputImage ?? input
            vignette.intensity = 0.75
            vignette.radius = 1.4
            return vignette.outputImage ?? input
        }
    }
}
