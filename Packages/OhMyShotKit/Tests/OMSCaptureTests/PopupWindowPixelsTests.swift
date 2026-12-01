import CoreGraphics
import Foundation
import Testing
@testable import OMSCapture

private struct PixelCoordinate: Sendable {
    let x: Int
    let y: Int
}

struct MenuPixelFixture: Sendable {
    let scale: Int
    let menuAlpha: UInt8
}

private struct ImageFixture: Sendable {
    var width = 20
    var height = 20
    var hasAlpha = true
    var usesBGRA = false
}

@MainActor
struct PopupWindowPixelsTests {
    @Test(arguments: [
        MenuPixelFixture(scale: 1, menuAlpha: 255),
        MenuPixelFixture(scale: 1, menuAlpha: 120),
        MenuPixelFixture(scale: 2, menuAlpha: 255),
        MenuPixelFixture(scale: 2, menuAlpha: 120)
    ])
    func smallMenuWithWideShadow(_ fixture: MenuPixelFixture) throws {
        let pictureFrame = CGRect(x: -300, y: 50, width: 166, height: 168)
        let image = try makeImage(
            .init(width: 166 * fixture.scale, height: 168 * fixture.scale, usesBGRA: fixture.scale == 2)
        ) { pixel in
            alphaForMenuPixel(pixel, fixture: fixture)
        }

        let expected = CGRect(x: -226, y: 132, width: 11, height: 9)
        #expect(PopupWindowPixels.contentFrame(in: image, pictureFrame: pictureFrame) == expected)

        let target = WindowTarget(id: 20, frame: pictureFrame, ownerName: "Menu", title: nil, pid: 10)
        let snapshot = WindowSnapshot(
            sessionID: UUID(), target: target,
            frame: CapturedFrame(image: image, hdrImage: image, displayID: 3, frame: pictureFrame.insetBy(dx: 5, dy: 5)),
            pictureFrame: pictureFrame, pixelsPerPoint: CGFloat(fixture.scale), capturedAt: Date()
        )
        let cropped = try #require(PopupWindowPixels.croppedSnapshot(snapshot))
        #expect(cropped.pictureFrame == expected)
        #expect(cropped.frame.frame == expected)
        #expect(cropped.frame.image.width == 11 * fixture.scale)
        #expect(cropped.frame.image.height == 9 * fixture.scale)
        #expect(cropped.frame.hdrImage?.width == 11 * fixture.scale)
        #expect(cropped.frame.hdrImage?.height == 9 * fixture.scale)
        #expect(cropped.frame.displayID == snapshot.frame.displayID)
        #expect(cropped.sessionID == snapshot.sessionID)
        #expect(cropped.target == target)
        #expect(cropped.capturedAt == snapshot.capturedAt)
        #expect(cropped.pixelsPerPoint == snapshot.pixelsPerPoint)
        #expect(try alpha(at: PixelCoordinate(x: 0, y: 0), in: cropped.frame.image) == 39)
        #expect(try alpha(at: PixelCoordinate(x: 1, y: 0), in: cropped.frame.image) == fixture.menuAlpha)
    }

    @Test func croppingPreservesFrozenDisplayFallbackProvenance() throws {
        let pictureFrame = CGRect(x: 20, y: 30, width: 166, height: 168)
        let fixture = MenuPixelFixture(scale: 1, menuAlpha: 255)
        let image = try makeImage(.init(width: 166, height: 168)) { pixel in
            alphaForMenuPixel(pixel, fixture: fixture)
        }
        let target = WindowTarget(id: 21, frame: pictureFrame, ownerName: "Menu", title: nil, pid: 10)
        let snapshot = WindowSnapshot(
            sessionID: UUID(), target: target,
            frame: CapturedFrame(image: image, hdrImage: nil, displayID: 3, frame: pictureFrame),
            pictureFrame: pictureFrame, pixelsPerPoint: 1, capturedAt: Date(), isFrozenDisplayCrop: true
        )

        let cropped = try #require(PopupWindowPixels.croppedSnapshot(snapshot))

        #expect(cropped.isFrozenDisplayCrop)
    }

    private func alphaForMenuPixel(_ pixel: PixelCoordinate, fixture: MenuPixelFixture) -> UInt8 {
        if isRoundedMenuCorner(pixel, fixture: fixture) { return 39 }
        if isMenuPixel(pixel, fixture: fixture) { return fixture.menuAlpha }
        if isStrayPixelOrStreak(pixel) { return 255 }
        if isTransparentEdge(pixel) { return 0 }
        return 119
    }

    private func isMenuPixel(_ pixel: PixelCoordinate, fixture: MenuPixelFixture) -> Bool {
        let horizontal = (74 * fixture.scale..<85 * fixture.scale)
        guard horizontal.contains(pixel.x) else { return false }
        return (77 * fixture.scale..<86 * fixture.scale).contains(pixel.y)
    }

    private func isRoundedMenuCorner(_ pixel: PixelCoordinate, fixture: MenuPixelFixture) -> Bool {
        guard pixel.x == 74 * fixture.scale else { return false }
        return pixel.y == 77 * fixture.scale
    }

    private func isStrayPixelOrStreak(_ pixel: PixelCoordinate) -> Bool {
        if pixel.x == 1 { return pixel.y == 3 }
        guard pixel.x == 3 else { return false }
        guard pixel.y > 10 else { return false }
        return pixel.y < 22
    }

    private func isTransparentEdge(_ pixel: PixelCoordinate) -> Bool {
        if pixel.x < 10 { return true }
        return pixel.y < 10
    }

    @Test func rejectsImagesWithoutReliableCropBounds() throws {
        let frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        let opaque = try makeImage(.init(hasAlpha: false)) { _ in 255 }
        let belowThreshold = try makeImage { _ in 119 }
        let fullFrame = try makeImage { _ in 255 }
        let sparse = try makeImage { pixel in
            let first = (2..<5).contains(pixel.x) && (2..<5).contains(pixel.y)
            let second = (15..<18).contains(pixel.x) && (15..<18).contains(pixel.y)
            return first || second ? 255 : 0
        }
        for image in [opaque, belowThreshold, fullFrame, sparse] {
            #expect(PopupWindowPixels.contentFrame(in: image, pictureFrame: frame) == nil)
        }
    }

    @Test func selectionProcessesNativeRetryAndKeepsFallbackMapping() async throws {
        let image = try makeImage { pixel in
            (5..<15).contains(pixel.x) && (5..<15).contains(pixel.y) ? 180 : 10
        }
        let frame = CGRect(x: -40, y: 60, width: 20, height: 20)
        var menu = WindowTarget(id: 31, frame: frame, ownerName: "Menu", title: nil, pid: 10)
        menu.isPopupMenu = true
        menu.hasPaddedPopupBounds = true
        let sessionID = UUID()
        let capture = WindowSnapshot(
            sessionID: sessionID, target: menu,
            frame: CapturedFrame(image: image, hdrImage: nil, displayID: 3, frame: frame),
            pictureFrame: frame, pixelsPerPoint: 1, capturedAt: Date()
        )
        let native = try await OverlayController.captureSelectionSnapshot(
            menu, sessionID: sessionID, native: { _ in capture }, pregrab: { nil },
            fallback: { Issue.record("Native success must take precedence"); return nil }
        )
        #expect(native.pictureFrame == CGRect(x: -35, y: 65, width: 10, height: 10))

        let crop = WindowSnapshot(
            sessionID: native.sessionID, target: native.target, frame: native.frame, pictureFrame: native.pictureFrame,
            pixelsPerPoint: native.pixelsPerPoint, capturedAt: native.capturedAt, isFrozenDisplayCrop: true
        )
        let nextID = UUID()
        let recovered = try await OverlayController.captureSelectionSnapshot(
            menu, sessionID: nextID, native: { _ in throw CaptureError.emptyResult }, pregrab: { nil },
            fallback: { crop }
        )
        #expect(recovered.sessionID == nextID)
        #expect(recovered.isFrozenDisplayCrop)
        #expect(recovered.frame.image === native.frame.image)
        #expect(recovered.pictureFrame == native.pictureFrame)
        #expect(recovered.capturedAt == native.capturedAt)
    }

    private func makeImage(
        _ fixture: ImageFixture = ImageFixture(), alpha: (PixelCoordinate) -> UInt8
    ) throws -> CGImage {
        var bytes = Data(count: fixture.width * fixture.height * 4)
        for y in 0..<fixture.height {
            for x in 0..<fixture.width {
                bytes[(y * fixture.width + x) * 4 + 3] = alpha(PixelCoordinate(x: x, y: y))
            }
        }
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let alphaInfo: CGImageAlphaInfo = fixture.hasAlpha
            ? (fixture.usesBGRA ? .premultipliedFirst : .premultipliedLast) : .noneSkipLast
        let byteOrder: CGBitmapInfo = fixture.usesBGRA ? .byteOrder32Little : .byteOrder32Big
        return try #require(CGImage(
            width: fixture.width, height: fixture.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: fixture.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: alphaInfo.rawValue | byteOrder.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    private func alpha(at pixel: PixelCoordinate, in image: CGImage) throws -> UInt8 {
        let cropped = try #require(image.cropping(to: CGRect(x: pixel.x, y: pixel.y, width: 1, height: 1)))
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let data = try #require(context.data)
        return data.assumingMemoryBound(to: UInt8.self)[3]
    }
}
