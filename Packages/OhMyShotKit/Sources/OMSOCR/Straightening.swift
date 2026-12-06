import CoreGraphics
import CoreImage
import Foundation
import Vision

/// How a picture is put straight before it is read (Docs/ocr.md › Photographs of pages): a page turned in it is turned
/// upright (`PageSlant`), and a photographed page in view whole, seen at an angle, is squared up. Its lines are read on
/// the straightened picture and handed back in the picture's own pixels, and so are its tables and formulas.
public struct Straightening: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The picture turned by the page's angle, on a white ground as large as it needs.
        case turned
        /// The page's four corners taken to a rectangle.
        case squared
    }

    public let kind: Kind
    /// From the picture's pixels to the straightened picture's, both with a top-left origin: a homography, row by row.
    let matrix: [Double]
    /// The straightened picture's size in pixels.
    public let size: CGSize
    /// For `turned`, the angle the page's lines ran at (`PageSlant.angle`).
    let angle: Double?
    /// For `squared`, the page's corners in the picture, top left first.
    let page: OCRLine.Corners?

    /// The straightened picture's point at the picture's `point`.
    public func straightened(_ point: CGPoint) -> CGPoint { Self.map(point, by: matrix) }

    /// The picture's point at the straightened picture's `point`.
    public func original(_ point: CGPoint) -> CGPoint { Self.map(point, by: Self.inverse(of: matrix)) }

    public func original(_ corners: OCRLine.Corners) -> OCRLine.Corners {
        let inverse = Self.inverse(of: matrix)
        return OCRLine.Corners(
            topLeft: Self.map(corners.topLeft, by: inverse), topRight: Self.map(corners.topRight, by: inverse),
            bottomRight: Self.map(corners.bottomRight, by: inverse), bottomLeft: Self.map(corners.bottomLeft, by: inverse)
        )
    }

    /// The upright rectangle in the picture around the straightened picture's `box`.
    public func original(_ box: CGRect) -> CGRect { original(OCRLine.Corners(box)).bounds }

    public func straightened(_ corners: OCRLine.Corners) -> OCRLine.Corners {
        OCRLine.Corners(
            topLeft: straightened(corners.topLeft), topRight: straightened(corners.topRight),
            bottomRight: straightened(corners.bottomRight), bottomLeft: straightened(corners.bottomLeft)
        )
    }

    /// A line read on the straightened picture, as it lies in the picture: its corners (or its box's) carried back, its
    /// box upright around them, and the straightening with it, by which it is put in order (`OCRLine.straightening`).
    public func original(_ line: OCRLine) -> OCRLine {
        var placed = line
        let corners = original(line.corners ?? OCRLine.Corners(line.box))
        placed.corners = corners
        placed.box = corners.bounds
        placed.straightening = self
        return placed
    }

    /// A line of the picture as it lies on the straightened picture: its corners (or its box's) carried there, its box
    /// upright around them, and no straightening left to it (it lies straight).
    func straightened(_ line: OCRLine) -> OCRLine {
        var placed = line
        let corners = straightened(line.corners ?? OCRLine.Corners(line.box))
        placed.corners = corners
        placed.box = corners.bounds
        placed.straightening = nil
        return placed
    }

    /// The straightened picture, drawn off the caller's actor: a photograph's take a tenth of a second or so.
    @concurrent
    public func drawn(from image: CGImage) async -> CGImage? { picture(from: image) }

    /// The straightened picture.
    public func picture(from image: CGImage) -> CGImage? {
        switch kind {
        case .turned: Self.turned(image, by: angle ?? 0, into: size)
        case .squared: page.flatMap { Self.squared(image, page: $0) }
        }
    }

    // MARK: Deciding

    /// How a picture whose page lies turned by `angle` (`PageSlant.angle`) is turned upright: about its middle, on a
    /// canvas large enough for all of it.
    static func turning(width: Int, height: Int, by angle: Double) -> Straightening {
        let w = CGFloat(width), h = CGFloat(height)
        let leveling = PageSlant.leveling(angle)
        let turned = OCRLine.Corners(CGRect(x: 0, y: 0, width: w, height: h)).applying(leveling).bounds
        let size = CGSize(width: turned.width.rounded(.up), height: turned.height.rounded(.up))
        // About the middle: the picture's middle goes to the canvas's.
        let middle = CGPoint(x: w / 2, y: h / 2).applying(leveling)
        let transform = leveling.concatenating(CGAffineTransform(translationX: size.width / 2 - middle.x, y: size.height / 2 - middle.y))
        let matrix = [Double(transform.a), Double(transform.c), Double(transform.tx), Double(transform.b), Double(transform.d), Double(transform.ty), 0, 0, 1]
        return Straightening(kind: .turned, matrix: matrix, size: size, angle: angle, page: nil)
    }

    /// Whether the picture's first reading shows it may be a photographed page, worth looking for one in: a quarter of
    /// its long lines (four at least) run 1.5° or more off level. On screenshots, where Vision's corners stray here and
    /// there, a fifth at most do wherever four do (Docs/ocr.md › Photographs of pages).
    static func mayBePhotographed(_ lines: [OCRLine]) -> Bool {
        let long = lines.compactMap(\.corners).filter { $0.length >= PageSlant.longest && $0.length >= $0.height * 3 }
        let off = long.count { abs($0.slant) >= 1.5 * Double.pi / 180 && abs($0.slant) <= PageSlant.most }
        return off >= 4 && off * 4 >= long.count
    }

    /// How a page with corners `page` (a document Vision found, in the picture's pixels) is squared up, or nil when it
    /// shouldn't be: when it isn't whole in view (a corner within 2% of the picture's edge, as with a capture inside a
    /// page, where the document Vision finds is anything), when it takes under a fifth of the picture, when it stands
    /// upright already (its corners within 3° of square, its top within 3° of level: a window, a card), or when the
    /// picture's `lines` lie outside it (a twentieth of their characters or more: the page is a picture within the
    /// picture). Its corners are taken in the order nearest upright: Vision may name them a quarter turn round.
    static func squaring(page found: OCRLine.Corners, lines: [OCRLine], width: Int, height: Int) -> OCRLine.Corners? {
        let w = CGFloat(width), h = CGFloat(height), margin = min(w, h) * 0.02
        let points = found.all
        guard points.allSatisfy({ $0.x >= margin && $0.x <= w - margin && $0.y >= margin && $0.y <= h - margin }) else { return nil }
        guard let page = upright(points), isConvex(page.all), area(of: page.all) >= w * h * 0.2 else { return nil }
        let corners = page.all
        let square = corners.indices.map { index -> Double in
            let a = corners[(index + 3) % 4], b = corners[index], c = corners[(index + 1) % 4]
            let turn = atan2(Double(a.y - b.y), Double(a.x - b.x)) - atan2(Double(c.y - b.y), Double(c.x - b.x))
            return abs(abs(remainder(turn, 2 * .pi)) - .pi / 2)
        }.max() ?? 0
        guard square >= 3 * Double.pi / 180 || abs(page.slant) >= 3 * Double.pi / 180 else { return nil }
        let path = CGMutablePath()
        path.addLines(between: corners)
        path.closeSubpath()
        let all = lines.reduce(0) { $0 + $1.text.count }
        let inside = lines.filter { path.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }.reduce(0) { $0 + $1.text.count }
        guard all > 0, inside * 20 >= all * 19 else { return nil }
        return page
    }

    /// The four `points`, in their order round the page, named from the one that makes the top run nearest level and
    /// rightward; nil when none does.
    static func upright(_ points: [CGPoint]) -> OCRLine.Corners? {
        // Vision's order round a document may run either way: clockwise on the picture is top-left, top-right, …
        let clockwise = cross(points) > 0 ? points : Array(points.reversed())
        for start in 0..<4 {
            let p = (0..<4).map { clockwise[(start + $0) % 4] }
            let slant = atan2(Double(p[1].y - p[0].y), Double(p[1].x - p[0].x))
            if abs(slant) < .pi / 4 {
                return OCRLine.Corners(topLeft: p[0], topRight: p[1], bottomRight: p[2], bottomLeft: p[3])
            }
        }
        return nil
    }

    /// Twice the signed area: positive when the points run clockwise on a picture whose y grows downward.
    private static func cross(_ points: [CGPoint]) -> CGFloat {
        points.indices.reduce(0) { sum, index in
            let a = points[index], b = points[(index + 1) % points.count]
            return sum + (a.x * b.y - b.x * a.y)
        }
    }

    private static func area(of points: [CGPoint]) -> CGFloat { abs(cross(points)) / 2 }

    private static func isConvex(_ points: [CGPoint]) -> Bool {
        let turns = points.indices.map { index -> CGFloat in
            let a = points[index], b = points[(index + 1) % 4], c = points[(index + 2) % 4]
            return (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
        }
        return turns.allSatisfy { $0 > 0 } || turns.allSatisfy { $0 < 0 }
    }

    /// How the page with `page` corners is squared up: Core Image's perspective correction, whose rectangle the corners
    /// go to.
    static func squaring(_ image: CGImage, page: OCRLine.Corners) -> Straightening? {
        guard let squared = squared(image, page: page) else { return nil }
        let size = CGSize(width: squared.width, height: squared.height)
        let to = [CGPoint.zero, CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height), CGPoint(x: 0, y: size.height)]
        guard let matrix = homography(from: page.all, to: to) else { return nil }
        return Straightening(kind: .squared, matrix: matrix, size: size, angle: nil, page: page)
    }

    // MARK: Drawing

    private static func turned(_ image: CGImage, by angle: Double, into size: CGSize) -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.interpolationQuality = .high
        // Core Graphics' y grows upward: about the middles, the picture turned the other way round.
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.rotate(by: CGFloat(angle))
        let w = CGFloat(image.width), h = CGFloat(image.height)
        context.draw(image, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        return context.makeImage()
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    private static func squared(_ image: CGImage, page: OCRLine.Corners) -> CGImage? {
        let h = CGFloat(image.height)
        // Core Image's y grows upward.
        func vector(_ point: CGPoint) -> CIVector { CIVector(x: point.x, y: h - point.y) }
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
        filter.setValue(vector(page.topLeft), forKey: "inputTopLeft")
        filter.setValue(vector(page.topRight), forKey: "inputTopRight")
        filter.setValue(vector(page.bottomRight), forKey: "inputBottomRight")
        filter.setValue(vector(page.bottomLeft), forKey: "inputBottomLeft")
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width >= 1, extent.height >= 1, extent.width * extent.height <= 64_000_000,
              let picture = context.createCGImage(output, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        else { return nil }
        return picture
    }

    // MARK: Homographies

    private static func map(_ point: CGPoint, by m: [Double]) -> CGPoint {
        let x = Double(point.x), y = Double(point.y)
        let w = m[6] * x + m[7] * y + m[8]
        return CGPoint(x: (m[0] * x + m[1] * y + m[2]) / w, y: (m[3] * x + m[4] * y + m[5]) / w)
    }

    private static func inverse(of m: [Double]) -> [Double] {
        let a = m[0], b = m[1], c = m[2], d = m[3], e = m[4], f = m[5], g = m[6], h = m[7], i = m[8]
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        guard det != 0 else { return m }
        return [A, -(b * i - c * h), b * f - c * e, B, a * i - c * g, -(a * f - c * d), C, -(a * h - b * g), a * e - b * d].map { $0 / det }
    }

    /// The homography taking the four points `from` to the four `to`, or nil when three of them lie on a line.
    static func homography(from: [CGPoint], to: [CGPoint]) -> [Double]? {
        var rows: [[Double]] = []
        for (p, q) in zip(from, to) {
            let x = Double(p.x), y = Double(p.y), u = Double(q.x), v = Double(q.y)
            rows.append([x, y, 1, 0, 0, 0, -u * x, -u * y, u])
            rows.append([0, 0, 0, x, y, 1, -v * x, -v * y, v])
        }
        // Gaussian elimination with partial pivoting on the 8 × 9 augmented matrix.
        for column in 0..<8 {
            guard let pivot = (column..<8).max(by: { abs(rows[$0][column]) < abs(rows[$1][column]) }), abs(rows[pivot][column]) > 1e-12 else { return nil }
            rows.swapAt(column, pivot)
            for row in 0..<8 where row != column {
                let factor = rows[row][column] / rows[column][column]
                for k in column..<9 { rows[row][k] -= factor * rows[column][k] }
            }
        }
        return (0..<8).map { rows[$0][8] / rows[$0][$0] } + [1]
    }
}
