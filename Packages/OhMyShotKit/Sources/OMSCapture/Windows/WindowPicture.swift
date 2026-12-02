import Accelerate
import CoreGraphics
import Foundation

nonisolated struct WindowPicture: Sendable {
    let image: CGImage
    var windowPixels: CGRect? = nil

    func frame(around window: CGRect) -> CGRect? {
        guard let windowPixels else { return nil }
        let xScale = window.width / windowPixels.width, yScale = window.height / windowPixels.height
        let height = CGFloat(image.height) * yScale
        return CGRect(x: window.minX - windowPixels.minX * xScale, y: window.maxY + windowPixels.minY * yScale - height,
                      width: CGFloat(image.width) * xScale, height: height)
    }

    /// Only fully covered window pixels may borrow display color. A display has already blended
    /// fractional coverage over the desktop; reusing that RGB would bake it into translucent windows and edges.
    @concurrent static func render(base: CGImage, matte: CGImage, backdrop: CGImage, shadow: Bool) async -> Self {
        let window = CGRect(x: 0, y: 0, width: matte.width, height: matte.height)
        let canvas = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        guard matte.width == backdrop.width, matte.height == backdrop.height,
              let alpha = AlphaPlane(matte), let peak = alpha.peak, peak > 0,
              let threshold = alpha.threshold(at: peak) else { return Self(image: base) }
        let placed = shadow ? threshold.placement(of: window, in: base, peak: peak) : (window == canvas ? window : nil)
        guard let placed, canvas.contains(placed) else { return Self(image: base) }
        let native = Self(image: base, windowPixels: placed)
        guard peak == 255, !Task.isCancelled, let mask = threshold.grayImage else { return native }
        return native.replacingColors(with: backdrop, at: placed, mask: mask, canvas: canvas)
    }

    private func replacingColors(with backdrop: CGImage, at placed: CGRect, mask: CGImage, canvas: CGRect) -> Self {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return self }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: canvas)
        let destination = CGRect(x: placed.minX, y: canvas.height - placed.maxY, width: placed.width, height: placed.height)
        context.clip(to: destination, mask: mask)
        context.draw(backdrop, in: destination)
        return Self(image: context.makeImage() ?? image, windowPixels: placed)
    }

    private struct AlphaPlane {
        let context: CGContext

        init?(_ image: CGImage) {
            guard let alpha = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: nil, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue)),
                  alpha.data != nil else { return nil }
            alpha.setBlendMode(.copy)
            alpha.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context = alpha
        }

        var buffer: vImage_Buffer {
            vImage_Buffer(data: context.data, height: vImagePixelCount(context.height), width: vImagePixelCount(context.width),
                          rowBytes: context.bytesPerRow)
        }

        var peak: Int? {
            var source = buffer
            var histogram = [vImagePixelCount](repeating: 0, count: 256)
            guard vImageHistogramCalculation_Planar8(&source, &histogram, 0) == kvImageNoError else { return nil }
            return histogram.lastIndex { $0 > 0 }
        }

        func threshold(at value: Int) -> AlphaPlane? {
            let table: [UInt8] = (0..<256).map { $0 >= value ? 255 : 0 }
            var source = buffer, destination = source
            guard vImageTableLookUp_Planar8(&source, &destination, table, 0) == kvImageNoError else { return nil }
            return self
        }

        func placement(of rect: CGRect, in shadow: CGImage, peak: Int) -> CGRect? {
            guard let inner = bounds, let outer = AlphaPlane(shadow)?.threshold(at: peak)?.bounds,
                  inner.size == outer.size else { return nil }
            return rect.offsetBy(dx: outer.minX - inner.minX, dy: outer.minY - inner.minY)
        }

        var bounds: CGRect? {
            guard let bytes = context.data else { return nil }
            var left = context.width, right = -1, top = context.height, bottom = -1
            for y in 0..<context.height {
                let row = bytes.advanced(by: y * context.bytesPerRow)
                guard let first = memchr(row, 255, context.width) else { continue }
                left = min(left, row.distance(to: first))
                var x = context.width - 1
                let samples = row.assumingMemoryBound(to: UInt8.self)
                while x > right && samples[x] == 0 { x -= 1 }
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
            guard bottom >= top else { return nil }
            return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }

        var grayImage: CGImage? {
            guard let provider = context.makeImage()?.dataProvider else { return nil }
            return CGImage(width: context.width, height: context.height, bitsPerComponent: 8, bitsPerPixel: 8,
                           bytesPerRow: context.bytesPerRow, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }
}
