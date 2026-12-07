import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import OMSCore

struct MediaColorAdjustmentsTests {
    private static func solidRGB(red: UInt8, green: UInt8, blue: UInt8, width: Int = 32, height: Int = 24) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(
            colorSpace: space,
            components: [CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255, 1]
        )!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    private static func centerRGB(_ image: CGImage) throws -> (r: Int, g: Int, b: Int) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixel = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(image, in: CGRect(x: -(image.width / 2), y: -(image.height / 2), width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    @Test func identityAndDisabledStatesAreNoOps() throws {
        let base = try Self.solidRGB(red: 200, green: 80, blue: 40)
        #expect(MediaColorAdjustments.identity.isIdentity)
        #expect(MediaColorAdjustments.identity.apply(to: base) === base)

        let disabledSliders = MediaColorAdjustments(isColorEnabled: false, brightness: 90, contrast: 80, saturation: 10, hueShift: 95)
        #expect(disabledSliders.isIdentity)
        #expect(disabledSliders.normalized == nil)

        let zeroStrengthFilter = MediaColorAdjustments(filter: .noir, filterStrength: 0)
        #expect(zeroStrengthFilter.isIdentity)
    }

    @Test func colorSlidersAlterPixelsAndPreserveExtent() throws {
        let base = try Self.solidRGB(red: 180, green: 60, blue: 40)

        // Brighten
        let bright = MediaColorAdjustments(isColorEnabled: true, brightness: 85)
        let brightImage = try #require(bright.apply(to: base))
        #expect(brightImage.width == base.width && brightImage.height == base.height)
        let brightPixel = try Self.centerRGB(brightImage)
        #expect(brightPixel.r > 200 && brightPixel.g > 90)

        // Desaturate completely
        let gray = MediaColorAdjustments(isColorEnabled: true, saturation: 0)
        let grayImage = try #require(gray.apply(to: base))
        let grayPixel = try Self.centerRGB(grayImage)
        #expect(abs(grayPixel.r - grayPixel.g) <= 2 && abs(grayPixel.g - grayPixel.b) <= 2)

        // Hue shift changes dominant channel away from red
        let shifted = MediaColorAdjustments(isColorEnabled: true, hueShift: 85)
        let shiftedImage = try #require(shifted.apply(to: base))
        let shiftedPixel = try Self.centerRGB(shiftedImage)
        #expect(shiftedPixel != (180, 60, 40))

        // CIImage extent preserved
        let ci = CIImage(cgImage: base)
        #expect(bright.apply(to: ci).extent == ci.extent)
    }

    @Test func allFiltersRenderAndStrengthBlendsSmoothly() throws {
        let base = try Self.solidRGB(red: 220, green: 70, blue: 40)
        for filter in MediaImageFilter.allCases {
            let adj = MediaColorAdjustments(filter: filter, filterStrength: 100)
            let out = try #require(adj.apply(to: base))
            #expect(out.width == base.width && out.height == base.height, "Filter \(filter.rawValue)")
        }

        let fullMono = try #require(MediaColorAdjustments(filter: .mono, filterStrength: 100).apply(to: base))
        let halfMono = try #require(MediaColorAdjustments(filter: .mono, filterStrength: 50).apply(to: base))
        let baseRGB = try Self.centerRGB(base)
        let fullRGB = try Self.centerRGB(fullMono)
        let halfRGB = try Self.centerRGB(halfMono)
        // Full mono reduces red-minus-blue spread to ~0; half mono sits cleanly in between.
        let baseSpread = baseRGB.r - baseRGB.b
        let halfSpread = halfRGB.r - halfRGB.b
        let fullSpread = abs(fullRGB.r - fullRGB.b)
        #expect(fullSpread <= 3)
        #expect(halfSpread > fullSpread + 15 && halfSpread < baseSpread - 15)

        let thumbs = MediaColorAdjustments.filterThumbnails(from: base, maxSide: 48)
        #expect(thumbs.count == MediaImageFilter.allCases.count)
    }

    @Test func codableRoundTripAndUnknownFilterFallback() throws {
        let original = MediaColorAdjustments(
            isColorEnabled: true, brightness: 62, contrast: 58, saturation: 44, hueShift: 53,
            filter: .cinematic, filterStrength: 75
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(MediaColorAdjustments.self, from: data)
        #expect(decoded == original)

        let futureJSON = """
        {"isColorEnabled":true,"brightness":60,"filter":"futureFilterV9","filterStrength":80}
        """
        let fallback = try JSONDecoder().decode(MediaColorAdjustments.self, from: Data(futureJSON.utf8))
        #expect(fallback.filter == .none)
        #expect(fallback.brightness == 60)
        #expect(fallback.isColorEnabled == true)
    }
}
