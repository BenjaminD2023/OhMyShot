import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

@MainActor
struct ColorAdjustmentsTests {
    private static func solidRed(width: Int = 40, height: Int = 30) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(colorSpace: space, components: [0.85, 0.2, 0.15, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(ctx.makeImage())
    }

    @Test func projectUsesVersionFiveOnlyWhenAdjustmentsAreActiveAndRoundTrips() throws {
        let image = try Self.solidRed()
        var doc = AnnotationDocument(pixelSize: CGSize(width: 40, height: 30), scale: 1)
        #expect(doc.isEmpty)
        #expect(AnnotationProject.version(for: doc) == 1)

        doc.adjustments = MediaColorAdjustments(isColorEnabled: true, brightness: 70, filter: .sepia, filterStrength: 80)
        #expect(!doc.isEmpty)
        #expect(AnnotationProject.version(for: doc) == 5)

        let data = try AnnotationProject(capture: image, document: doc).data()
        let restored = try AnnotationProject.read(data)
        #expect(restored.document.adjustments == doc.adjustments)
    }

    @Test func sessionAdjustmentsUndoCoalesceAndRevert() throws {
        let image = try Self.solidRed()
        let session = AnnotationSession(image: image, scale: 1)
        #expect(session.picture === image)

        session.beginLiveChange()
        session.changeAdjustments("Brightness") {
            $0.isColorEnabled = true
            $0.brightness = 65
        }
        session.changeAdjustments("Brightness") {
            $0.isColorEnabled = true
            $0.brightness = 80
        }
        session.endLiveChange(actionName: "Brightness")

        #expect(session.document.adjustments?.brightness == 80)
        #expect(session.picture !== image)
        #expect(session.canRevertToOriginal)

        // Single undo returns all the way to neutral.
        session.undoManager.undo()
        #expect(session.document.adjustments == nil)
        #expect(session.picture === image)

        // Redo restores the adjustment; revert clears it back.
        session.undoManager.redo()
        #expect(session.document.adjustments?.brightness == 80)
        session.revertToOriginal()
        #expect(session.document.adjustments == nil)
        #expect(session.document.isEmpty)
    }

    @Test func flattenedImageIncludesColorAdjustments() throws {
        let image = try Self.solidRed()
        var doc = AnnotationDocument(pixelSize: CGSize(width: 40, height: 30), scale: 1)
        doc.adjustments = MediaColorAdjustments(filter: .mono, filterStrength: 100)
        let flattened = try #require(AnnotationRenderer.flatten(doc, base: image))

        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(flattened, in: CGRect(x: -20, y: -15, width: 40, height: 30))
        #expect(abs(Int(pixel[0]) - Int(pixel[1])) <= 3)
        #expect(abs(Int(pixel[1]) - Int(pixel[2])) <= 3)
    }
}
