import CoreGraphics
import Foundation
import ImageIO
@testable import OMSVLM
import Testing
import UniformTypeIdentifiers

struct BoundedHandwritingTests {
    @Test func handwritingCapsInputBeforePatchingAndNeverUpscalesPastTheBound() throws {
        let context = try #require(CGContext(
            data: nil, width: 4096, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let image = try PaddleOCRVLReader.image(at: url, task: .ocr)
        let bound = PaddleOCRVLReader.handwritingMaxDimension
        #expect(image.height == bound && image.width == bound / 64)
        let patches = try PaddleOCRVLPicture(image, maximumDimension: bound)
        #expect(max(patches.width, patches.height) * PaddleOCRVLPicture.patchSize <= bound)
        #expect(patches.width > 0 && patches.height > 0)
    }

    @Test func handwritingStopsAtTheHardTokenLimitAndReportsTruncation() {
        let limit = PaddleOCRVLReader.tokenLimit(for: .ocr, requested: .max)
        #expect(limit == 512)
        #expect(PaddleOCRVLReader.tokenLimit(for: .ocr, requested: 17) == 17)
        #expect(PaddleOCRVLReader.tokenLimit(for: .table, requested: 2048) == 2048)
        var generation = PaddleOCRVL.Generation(maximum: limit, detectsRepetition: true)
        for token in 0..<limit {
            let ending = generation.accept(token, endToken: -1)
            #expect(ending == (token + 1 == limit ? .length : nil))
        }
        #expect(generation.tokens.count == limit)
    }

    @Test(arguments: [[7], [2, 3], [10, 11, 12, 13, 14], Array(0..<48)])
    func aRepeatingSuffixIsTrimmedAndNotReportedAsComplete(phrase: [Int]) {
        var generation = PaddleOCRVL.Generation(maximum: 512, detectsRepetition: true)
        #expect(generation.accept(1000, endToken: -1) == nil)
        var ending: PaddleOCRVL.Ending?
        for i in 0..<512 {
            ending = generation.accept(phrase[i % phrase.count], endToken: -1)
            if ending != nil { break }
        }
        #expect(ending == .repeats)
        #expect(generation.tokens == [1000] + phrase)
    }

    @Test func aNaturalEndAndARepeatedWordAreNotTruncation() {
        var generation = PaddleOCRVL.Generation(maximum: 512, detectsRepetition: true)
        for token in [1, 2, 3, 1, 2, 3, 4] { #expect(generation.accept(token, endToken: 0) == nil) }
        #expect(generation.accept(0, endToken: 0) == .end)
    }
}
