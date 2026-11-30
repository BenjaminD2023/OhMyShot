import CoreGraphics
import Foundation
import ImageIO
@testable import OMSOCR
import Synchronization
import Testing
import UniformTypeIdentifiers

struct OCRCoverageAndOrientationTests {
    private func picture() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 16, y: 0, width: 16, height: 16))
        return try #require(context.makeImage())
    }

    @Test(arguments: 1...8)
    func fileOCRAppliesRotationsAndReflections(orientation: Int) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try picture(), [kCGImagePropertyOrientation: orientation] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        let upright = try PictureText.image(at: url)
        let sideways = orientation >= 5
        #expect(upright.width == (sideways ? 16 : 32))
        #expect(upright.height == (sideways ? 32 : 16))
        let gray = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let sample = try #require(upright.cropping(to: CGRect(x: 3, y: 3, width: 1, height: 1)))
        gray.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let first = try #require(gray.data).load(as: UInt8.self)
        #expect((first < 128) == [1, 4, 5, 6].contains(orientation))
    }

    @Test func aTimedOutPassIsPartialAndOnlyThatPassIsRetried() async throws {
        let calls = Mutex<[TextRecognition.Model: Int]>([:])
        let recognition = TextRecognition(try picture()) { model in
            let attempt = calls.withLock { counts in
                counts[model, default: 0] += 1
                return counts[model]
            }
            if model == .chinese && attempt == 1 { throw OCRError.timedOut }
            return []
        }
        let scanner = SensitiveTextScanner()
        let partial = try await scanner.scanWithCoverage(recognition)
        #expect(partial.matches.isEmpty && partial.isPartial)
        #expect(try await !scanner.scanWithCoverage(recognition).isPartial)
        #expect(calls.withLock { $0 } == [.latin: 1, .chinese: 2])
    }
}
