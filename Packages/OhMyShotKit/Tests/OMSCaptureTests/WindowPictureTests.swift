import CoreGraphics
import Foundation
import Testing
@testable import OMSCapture

struct WindowPictureTests {
    private let clear: [UInt8] = [0, 0, 0, 0]
    private let gray: [UInt8] = [102, 102, 102, 255]
    private let red: [UInt8] = [255, 0, 0, 255]
    private let blue: [UInt8] = [0, 0, 255, 255]
    private let translucent: [UInt8] = [128, 0, 0, 166]

    @Test func nativeCoverageClipsDisplayColorsWithoutBakingInTranslucentContent() async throws {
        let matte = try image([[clear, gray], [gray, translucent]])
        let display = try image([[red, red], [blue, blue]])
        let picture = await WindowPicture.render(base: matte, matte: matte, backdrop: display, shadow: false)
        #expect(try pixel(picture.image, 0, 0) == clear)
        #expect(try pixel(picture.image, 1, 0) == red)
        #expect(try pixel(picture.image, 0, 1) == blue)
        #expect(try pixel(picture.image, 1, 1) == translucent)
    }

    @Test func offsetMatteWithEmptyCenterRegistersInAsymmetricNativeShadow() async throws {
        let rows = [[gray, clear, gray], [clear, clear, clear], [gray, clear, gray]]
        let matte = try image(rows)
        let shadowPixel: [UInt8] = [0, 0, 0, 54]
        var shadow = Array(repeating: Array(repeating: shadowPixel, count: 6), count: 8)
        shadow[0][0] = clear
        for y in 0..<3 {
            for x in 0..<3 { shadow[y + 2][x + 1] = rows[y][x] }
        }
        let base = try image(shadow)
        let display = try image([[red, red, red], [red, blue, red], [blue, blue, blue]])
        let picture = await WindowPicture.render(base: base, matte: matte, backdrop: display, shadow: true)
        #expect(picture.windowPixels == CGRect(x: 1, y: 2, width: 3, height: 3))
        #expect(picture.frame(around: CGRect(x: 0, y: 500, width: 1.5, height: 1.5))
            == CGRect(x: -0.5, y: 498.5, width: 3, height: 4))
        #expect(try pixel(picture.image, 1, 2) == red)
        #expect(try pixel(picture.image, 3, 4) == blue)
        #expect(try pixel(picture.image, 2, 3) == clear)
        #expect(try pixel(picture.image, 4, 6) == shadowPixel)
        #expect(try pixel(picture.image, 0, 0) == clear)
    }

    @Test func translucentNativeWindowKeepsItsOwnColorAndKnownPlacementAtScreenEdge() async throws {
        let row = [translucent, translucent, translucent]
        let matte = try image([row, row])
        let padding = Array(repeating: clear, count: 5)
        let base = try image([padding, [clear] + row + [clear], [clear] + row + [clear], padding, padding])
        let display = try image([[blue, blue, blue], [blue, blue, blue]])
        let plain = await WindowPicture.render(base: matte, matte: matte, backdrop: display, shadow: false)
        let shadow = await WindowPicture.render(base: base, matte: matte, backdrop: display, shadow: true)
        #expect(plain.image === matte && shadow.image === base)
        #expect(shadow.frame(around: CGRect(x: 0, y: 500, width: 1.5, height: 1))
            == CGRect(x: -0.5, y: 499, width: 2.5, height: 2.5))
    }

    @Test func mismatchedMatteOrBackdropCannotIntroduceDisplayPixels() async throws {
        let matte = try image([[gray, gray]])
        let tooSmall = try image([[gray]])
        let base = try image([[clear, clear, clear], [clear, gray, clear], [clear, clear, clear]])
        let badSize = await WindowPicture.render(base: base, matte: matte, backdrop: tooSmall, shadow: true)
        let badPlacement = await WindowPicture.render(base: base, matte: matte, backdrop: matte, shadow: true)
        #expect(badSize.image === base && badPlacement.image === base)
        #expect(badSize.windowPixels == nil && badPlacement.windowPixels == nil)
    }

    private func image(_ rows: [[[UInt8]]]) throws -> CGImage {
        let width = try #require(rows.first?.count)
        let bytes = rows.flatMap { $0.flatMap { $0 } }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let sample = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setBlendMode(.copy)
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }
}
