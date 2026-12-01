import CoreGraphics
import Foundation
import OMSCore

/// Estimates the content bounds of a captured native menu from its alpha channel.
nonisolated public enum PopupWindowPixels {
    /// Maps the menu's pixel bounds onto the AppKit rect occupied by the entire image.
    /// Returns nil when there is no stable region smaller than the image.
    public static func contentFrame(in image: CGImage, pictureFrame: CGRect) -> CGRect? {
        guard let bounds = contentPixelBounds(in: image) else { return nil }
        return appKitFrame(for: bounds, in: image, pictureFrame: pictureFrame)
    }

    @MainActor
    static func processingNativeSnapshot(_ snapshot: WindowSnapshot) -> WindowSnapshot {
        guard snapshot.target.hasPaddedPopupBounds else { return snapshot }
        return croppedSnapshot(snapshot) ?? snapshot
    }

    /// Crops the original images so that rounded corners and translucency within the bounds are preserved.
    /// The target retains its catalog geometry. Use the returned frame or pictureFrame for the cropped geometry.
    @MainActor
    public static func croppedSnapshot(_ snapshot: WindowSnapshot) -> WindowSnapshot? {
        let source = snapshot.frame
        guard let bounds = contentPixelBounds(in: source.image),
              let frame = appKitFrame(for: bounds, in: source.image, pictureFrame: snapshot.pictureFrame),
              let image = source.image.cropping(to: bounds) else { return nil }

        let hdrImage: CGImage?
        if let hdr = source.hdrImage {
            // A shared pixel crop requires both images to use the same pixel grid.
            guard hdr.width == source.image.width, hdr.height == source.image.height,
                  let croppedHDR = hdr.cropping(to: bounds) else { return nil }
            hdrImage = croppedHDR
        } else {
            hdrImage = nil
        }

        return WindowSnapshot(
            sessionID: snapshot.sessionID, target: snapshot.target,
            frame: CapturedFrame(image: image, hdrImage: hdrImage, displayID: source.displayID, frame: frame),
            pictureFrame: frame, pixelsPerPoint: snapshot.pixelsPerPoint, capturedAt: snapshot.capturedAt,
            isFrozenDisplayCrop: snapshot.isFrozenDisplayCrop
        )
    }

    private static func appKitFrame(for bounds: CGRect, in image: CGImage, pictureFrame: CGRect) -> CGRect? {
        guard pictureFrame.origin.x.isFinite, pictureFrame.origin.y.isFinite,
              pictureFrame.width.isFinite, pictureFrame.height.isFinite,
              pictureFrame.size.width > 0, pictureFrame.size.height > 0,
              pictureFrame.maxX.isFinite, pictureFrame.maxY.isFinite else { return nil }

        let pointsPerPixelX = pictureFrame.width / CGFloat(image.width)
        let pointsPerPixelY = pictureFrame.height / CGFloat(image.height)
        return CGRect(
            x: pictureFrame.minX + bounds.minX * pointsPerPixelX,
            y: pictureFrame.maxY - bounds.maxY * pointsPerPixelY,
            width: bounds.width * pointsPerPixelX,
            height: bounds.height * pointsPerPixelY
        )
    }

    private static func contentPixelBounds(in image: CGImage) -> CGRect? {
        guard hasReliableAlpha(image.alphaInfo) else { return nil }
        let width = image.width
        let height = image.height
        guard width >= 3 else { return nil }
        guard height >= 3 else { return nil }
        guard let context = alphaContext(for: image, width: width, height: height) else { return nil }
        return contentPixelBounds(in: context, width: width, height: height)
    }

    private static func hasReliableAlpha(_ info: CGImageAlphaInfo) -> Bool {
        switch info {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly:
            return true
        default:
            return false
        }
    }

    private static func alphaContext(for image: CGImage, width: Int, height: Int) -> CGContext? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }
        guard context.data != nil else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func contentPixelBounds(in context: CGContext, width: Int, height: Int) -> CGRect? {
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let stride = context.bytesPerRow
        let threshold: UInt8 = 120

        var left = width
        var top = height
        var right = 0
        var bottom = 0
        var supported = 0
        // A 2×2 block of qualifying alpha supports a bound. Single pixels and thin streaks cannot extend it.
        for y in 1..<height {
            let row = bytes + y * stride
            let previous = row - stride
            var leftPair = row[3] >= threshold && previous[3] >= threshold
            for x in 1..<width {
                let offset = x * 4 + 3
                let rightPair = row[offset] >= threshold && previous[offset] >= threshold
                if leftPair && rightPair {
                    left = min(left, x - 1)
                    top = min(top, y - 1)
                    right = max(right, x + 1)
                    bottom = y + 1
                    supported += 1
                }
                leftPair = rightPair
            }
        }

        let contentWidth = right - left
        let contentHeight = bottom - top
        guard contentWidth >= 3, contentHeight >= 3,
              contentWidth < width || contentHeight < height else { return nil }
        // Sparse, widely separated blocks do not give a reliable menu rectangle.
        let possibleBlocks = (contentWidth - 1) * (contentHeight - 1)
        guard supported >= possibleBlocks - supported else { return nil }
        return CGRect(x: left, y: top, width: contentWidth, height: contentHeight)
    }
}

// The on-screen screenshot path uses the same PID checks, native scale, picture mapping, and
// popup processing as an All-In-One snapshot.
extension ScreenCapturer {
    public func captureWindowSelectionSnapshot(
        _ target: WindowTarget, shadow: Bool, layout: DisplayLayout, showsCursor: Bool
    ) async throws -> WindowSnapshot {
        let source = windowSnapshotSource(sessionID: UUID(), layout: layout, shadow: shadow, showsCursor: showsCursor)
        return PopupWindowPixels.processingNativeSnapshot(try await source.capture(target))
    }
}
