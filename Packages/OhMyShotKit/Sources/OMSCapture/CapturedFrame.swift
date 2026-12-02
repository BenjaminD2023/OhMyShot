import CoreGraphics
import OMSCore

nonisolated public struct TransientCaptureSnapshot: Sendable {
    public enum Compositing: Sendable, Equatable { case replace, over }

    public let frame: CapturedFrame
    public let regions: [CGRect]
    public let compositing: Compositing
    public let windowID: CGWindowID?

    public init(
        frame: CapturedFrame, regions: [CGRect], compositing: Compositing = .replace, windowID: CGWindowID? = nil
    ) {
        self.frame = frame
        self.regions = regions
        self.compositing = compositing
        self.windowID = windowID
    }

    /// A live base capture already contains this window only when it remains visible across the capture interval.
    public func needsRestoration(visibleBefore: Set<CGWindowID>, visibleAfter: Set<CGWindowID>) -> Bool {
        guard let windowID else { return true }
        return !visibleBefore.contains(windowID) || !visibleAfter.contains(windowID)
    }
}

/// One captured image and where on screen it came from.
public struct CapturedFrame: Sendable {
    /// The image in the display's SDR color space. Clipboard, OCR, and the color picker always use this.
    public let image: CGImage
    /// The same capture in extended sRGB, when HDR was requested and the display could show it.
    public let hdrImage: CGImage?
    public let displayID: CGDirectDisplayID
    /// The captured area in AppKit's global space, in points.
    public let frame: CGRect
    /// The placement of a native window image, including shadow pixels beyond its window frame.
    public let windowPictureFrame: CGRect?

    public init(image: CGImage, hdrImage: CGImage?, displayID: CGDirectDisplayID, frame: CGRect, windowPictureFrame: CGRect? = nil) {
        self.image = image
        self.hdrImage = hdrImage
        self.displayID = displayID
        self.frame = frame
        self.windowPictureFrame = windowPictureFrame
    }

    /// Image pixels per point of screen.
    nonisolated public var pixelsPerPoint: CGFloat {
        frame.width > 0 ? CGFloat(image.width) / frame.width : 1
    }

    /// The color of the pixel at (`x`, `y`), counted from the top-left corner, as the display showed it: read
    /// in the capture's own space, so a Display P3 color keeps what sRGB cannot hold. Nil outside it.
    public func color(atPixel x: Int, _ y: Int) -> ScreenColor? {
        guard x >= 0, y >= 0, x < image.width, y < image.height,
              let single = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        let space = Self.bitmapSpace(of: image)
        var bytes: [UInt8] = [0, 0, 0, 0]
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(single, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn, let color = CGColor(colorSpace: space, components: bytes.prefix(3).map { CGFloat($0) / 255 } + [1]) else { return nil }
        return ScreenColor(color)
    }

    /// The space a bitmap of `image`'s pixels is drawn in: the image's own when it is an RGB one, so the pixels keep
    /// the display's colors (a Display P3 capture keeps what sRGB cannot hold); sRGB when it is not, since a bitmap
    /// context of 8-bit BGRA takes no other model.
    static func bitmapSpace(of image: CGImage) -> CGColorSpace {
        image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// The part of this capture under `rect` (AppKit's global space), in whole pixels: what a capture of
    /// that area would have given when this one was taken. The pixels are copied out, so the whole
    /// capture can be let go. Nil when `rect` misses it.
    public func cropped(to rect: CGRect) -> CapturedFrame? {
        cropped(to: rect, mappedFrom: frame, pixelsPerPoint: pixelsPerPoint)
    }

    /// Crops an image whose pixels map to `imageFrame` rather than `frame`, such as a native window capture
    /// whose image also contains shadow pixels beyond the window's bounds.
    public func cropped(to rect: CGRect, mappedFrom imageFrame: CGRect, pixelsPerPoint scale: CGFloat) -> CapturedFrame? {
        let area = rect.standardized.intersection(imageFrame)
        guard scale > 0, !area.isNull, area.width > 0, area.height > 0 else { return nil }
        // Global space is y up; the image is y down from the capture's top-left corner.
        let minX = ((area.minX - imageFrame.minX) * scale).rounded()
        let maxX = ((area.maxX - imageFrame.minX) * scale).rounded()
        let minY = ((imageFrame.maxY - area.maxY) * scale).rounded()
        let maxY = ((imageFrame.maxY - area.minY) * scale).rounded()
        let pixels = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1, let part = image.cropping(to: pixels) else { return nil }
        // Drawn into a bitmap of its own in the capture's color space, so the pixels stay as they were.
        let space = Self.bitmapSpace(of: image)
        guard let context = CGContext(
            data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.interpolationQuality = .none
        context.draw(part, in: CGRect(origin: .zero, size: pixels.size))
        guard let copy = context.makeImage() else { return nil }
        return CapturedFrame(image: copy, hdrImage: nil, displayID: displayID, frame: CGRect(
            x: imageFrame.minX + pixels.minX / scale, y: imageFrame.maxY - pixels.maxY / scale,
            width: pixels.width / scale, height: pixels.height / scale
        ))
    }

    /// Restores user-visible transient windows from their pre-overlay frame while leaving the rest of a live capture
    /// untouched. Nil when a needed image cannot be composited; callers can then keep the live capture as it was.
    public func restoringTransientContent(
        from snapshots: [TransientCaptureSnapshot], cursor: (image: CGImage, frame: CGRect)? = nil
    ) -> CapturedFrame? {
        guard !snapshots.isEmpty || cursor != nil else { return self }
        guard frame.width > 0, frame.height > 0 else { return nil }
        guard let restored = Self.restoringTransientContent(
            in: image, frame: frame, snapshots: snapshots, cursor: cursor, usesHDR: false
        ) else { return nil }
        let restoredHDR: CGImage?
        if let hdrImage {
            restoredHDR = Self.restoringTransientContent(
                in: hdrImage, frame: frame, snapshots: snapshots, cursor: cursor, usesHDR: true
            )
        } else {
            restoredHDR = nil
        }
        return CapturedFrame(image: restored, hdrImage: restoredHDR, displayID: displayID, frame: frame)
    }

    private static func restoringTransientContent(
        in baseImage: CGImage, frame: CGRect, snapshots: [TransientCaptureSnapshot],
        cursor: (image: CGImage, frame: CGRect)?, usesHDR: Bool
    ) -> CGImage? {
        let scale = CGFloat(baseImage.width) / frame.width
        guard scale.isFinite, scale > 0 else { return nil }
        let bitmap = CGRect(x: 0, y: 0, width: baseImage.width, height: baseImage.height)
        guard let context = CGContext(
            data: nil, width: baseImage.width, height: baseImage.height,
            bitsPerComponent: baseImage.bitsPerComponent, bytesPerRow: 0,
            space: bitmapSpace(of: baseImage), bitmapInfo: baseImage.bitmapInfo
        ) else { return nil }
        context.draw(baseImage, in: bitmap)
        var changed = false
        for snapshot in snapshots {
            let sourceImage = usesHDR ? snapshot.frame.hdrImage ?? snapshot.frame.image : snapshot.frame.image
            let sourceScale = CGFloat(sourceImage.width) / snapshot.frame.frame.width
            guard sourceScale.isFinite, sourceScale > 0 else { return nil }
            for region in snapshot.regions {
                let area = frame.intersection(snapshot.frame.frame).intersection(region)
                guard !area.isNull, area.width > 0, area.height > 0 else { continue }
                let minX = ((area.minX - snapshot.frame.frame.minX) * sourceScale).rounded(.down)
                let maxX = ((area.maxX - snapshot.frame.frame.minX) * sourceScale).rounded(.up)
                let minY = ((snapshot.frame.frame.maxY - area.maxY) * sourceScale).rounded(.down)
                let maxY = ((snapshot.frame.frame.maxY - area.minY) * sourceScale).rounded(.up)
                let sourceRect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                    .intersection(CGRect(x: 0, y: 0, width: sourceImage.width, height: sourceImage.height))
                guard !sourceRect.isNull, sourceRect.width > 0, sourceRect.height > 0 else { continue }
                guard let source = sourceImage.cropping(to: sourceRect) else { return nil }
                let sourceFrame = CGRect(
                    x: snapshot.frame.frame.minX + sourceRect.minX / sourceScale,
                    y: snapshot.frame.frame.maxY - sourceRect.maxY / sourceScale,
                    width: sourceRect.width / sourceScale,
                    height: sourceRect.height / sourceScale
                )
                let destination = CGRect(
                    x: (sourceFrame.minX - frame.minX) * scale,
                    y: (sourceFrame.minY - frame.minY) * scale,
                    width: sourceFrame.width * scale,
                    height: sourceFrame.height * scale
                )
                let clip = CGRect(
                    x: (area.minX - frame.minX) * scale,
                    y: (area.minY - frame.minY) * scale,
                    width: area.width * scale,
                    height: area.height * scale
                ).intersection(bitmap)
                guard !clip.isNull, clip.width > 0, clip.height > 0 else { continue }
                context.saveGState()
                context.clip(to: bitmap)
                context.clip(to: clip)
                context.interpolationQuality = abs(sourceScale - scale) < 0.001 ? .none : .high
                context.setBlendMode(snapshot.compositing == .replace ? .copy : .normal)
                context.draw(source, in: destination)
                context.restoreGState()
                changed = true
            }
        }
        if let cursor, cursor.frame.intersects(frame) {
            let destination = CGRect(
                x: (cursor.frame.minX - frame.minX) * scale,
                y: (cursor.frame.minY - frame.minY) * scale,
                width: cursor.frame.width * scale,
                height: cursor.frame.height * scale
            )
            context.interpolationQuality = .high
            context.setBlendMode(.normal)
            context.draw(cursor.image, in: destination)
            changed = true
        }
        return changed ? context.makeImage() : baseImage
    }

    /// The edges of what `rect` (AppKit's global space) holds in this capture, in the same space and on its pixels:
    /// Measure's area detection, run on that part of the picture alone with a margin around it wide enough that an edge
    /// at the area's side is judged as it would be on the whole capture, so a large capture is never copied whole. Nil
    /// when nothing in it has edges to fit to. Off the main actor: an area across a 6K display takes a while.
    nonisolated public func contentBounds(in rect: CGRect, tolerance: MeasureTolerance = .medium) -> CGRect? {
        let scale = pixelsPerPoint
        let area = rect.standardized.intersection(frame)
        guard !area.isNull, area.width > 0, area.height > 0 else { return nil }
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        // Global space is y up; the image is y down from the capture's top-left corner.
        let minX = ((area.minX - frame.minX) * scale).rounded()
        let maxX = ((area.maxX - frame.minX) * scale).rounded()
        let minY = ((frame.maxY - area.maxY) * scale).rounded()
        let maxY = ((frame.maxY - area.minY) * scale).rounded()
        let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(whole)
        // The detector looks up to ten pixels past an edge; what lies further out cannot change what it finds.
        let read = box.insetBy(dx: -16, dy: -16).intersection(whole)
        guard !box.isNull, box.width >= 1, box.height >= 1, let part = image.cropping(to: read),
              let grid = PixelGrid(part, pixelsPerPoint: scale),
              let found = grid.contentBounds(in: box.offsetBy(dx: -read.minX, dy: -read.minY), tolerance: tolerance) else { return nil }
        let pixels = found.offsetBy(dx: read.minX, dy: read.minY)
        return CGRect(
            x: frame.minX + pixels.minX / scale, y: frame.maxY - pixels.maxY / scale,
            width: pixels.width / scale, height: pixels.height / scale
        )
    }

    /// The captures of an area's parts on several displays, put together as one capture of `area`: at
    /// `pixelsPerPoint` (the sharpest display's), in the parts' color space when they share one and in
    /// Display P3 when they do not, and clear where no display reaches. It belongs to the display that
    /// holds most of it. Nil without parts.
    public static func stitched(_ parts: [CapturedFrame], covering area: CGRect, pixelsPerPoint scale: CGFloat) -> CapturedFrame? {
        let width = Int((area.width * scale).rounded())
        let height = Int((area.height * scale).rounded())
        guard let largest = parts.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
              width > 0, height > 0 else { return nil }
        let spaces = parts.map { $0.image.colorSpace }
        let shared = spaces.allSatisfy { $0 == spaces[0] } ? spaces[0].flatMap { $0.model == .rgb ? $0 : nil } : nil
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: shared ?? CGColorSpace(name: CGColorSpace.displayP3)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        for part in parts {
            // Both are y up: each part goes where it lies within the area.
            let rect = CGRect(
                x: (part.frame.minX - area.minX) * scale, y: (part.frame.minY - area.minY) * scale,
                width: part.frame.width * scale, height: part.frame.height * scale
            )
            context.interpolationQuality = abs(part.pixelsPerPoint - scale) < 0.001 ? .none : .high
            context.draw(part.image, in: rect)
        }
        guard let image = context.makeImage() else { return nil }
        return CapturedFrame(image: image, hdrImage: nil, displayID: largest.displayID, frame: area)
    }
}

public enum CaptureError: Error, Equatable, Sendable {
    case permissionDenied
    case displayNotFound(CGDirectDisplayID)
    case windowNotFound(CGWindowID)
    case emptyResult
}
