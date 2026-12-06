import CoreGraphics
import Foundation

/// How a page lies turned in a picture: a photograph of a page, or a capture of one, whose lines run at an angle. Vision
/// reads such lines well, but their upright boxes overlap the lines above and below, so put in order by their boxes a
/// paragraph's lines and a table's cells interleave (Docs/ocr.md › Photographs of pages). The lines' own corners say how
/// the page is turned; put in order and assembled as they lie on the page turned level, they read as on a flat page.
public enum PageSlant {
    /// A slant under this is a level page: on screenshots the median of Vision's lines stays within a degree, though a
    /// line here and there strays further.
    static let least = 3 * Double.pi / 180
    /// Beyond this a line runs down the page (vertical text) rather than across a turned one.
    static let most = 45 * Double.pi / 180
    /// The lines that say how the page lies are long ones: at least this long, and three times as long as high.
    static let longest: CGFloat = 60

    /// The angle the page's lines run at, in radians, positive down to the right (the picture's y grows downward): the
    /// median slant of its long lines, when it is `least` or more and half of them at least run within 5° of it. Nil for
    /// a level page, and for one with fewer than three long lines whose corners are known.
    public static func angle(of lines: [OCRLine]) -> Double? {
        let slants = lines.compactMap { line -> Double? in
            guard let corners = line.corners, corners.length >= longest, corners.length >= corners.height * 3 else { return nil }
            let slant = corners.slant
            return abs(slant) <= most ? slant : nil
        }
        guard slants.count >= 3 else { return nil }
        let median = slants.sorted()[slants.count / 2]
        guard abs(median) >= least else { return nil }
        let together = slants.count { abs($0 - median) <= 5 * Double.pi / 180 }
        return together * 2 >= slants.count ? median : nil
    }

    /// Turns the picture's points so that a page turned by `angle` lies level (about the picture's origin).
    static func leveling(_ angle: Double) -> CGAffineTransform {
        CGAffineTransform(rotationAngle: -angle)
    }

    /// `lines` as they lie on the page turned level: a line's box upright around its own corners turned, a line without
    /// corners its size around its middle turned. Their text and order stay; their corners, where known, are turned too.
    static func level(_ lines: [OCRLine], by angle: Double) -> [OCRLine] {
        let transform = leveling(angle)
        return lines.map { line in
            var level = line
            if let corners = line.corners {
                let turned = corners.applying(transform)
                level.corners = turned
                level.box = turned.bounds
            } else {
                let middle = CGPoint(x: line.box.midX, y: line.box.midY).applying(transform)
                level.box = CGRect(x: middle.x - line.box.width / 2, y: middle.y - line.box.height / 2, width: line.box.width, height: line.box.height)
            }
            return level
        }
    }

    /// `lines` as they lie on the page put straight: on the picture straightened when they were read there
    /// (`OCRLine.straightening`), else turned level when the page is turned; nil when it lies level.
    static func leveled(_ lines: [OCRLine]) -> [OCRLine]? {
        if let how = lines.lazy.compactMap(\.straightening).first { return lines.map { how.straightened($0) } }
        return angle(of: lines).map { level(lines, by: $0) }
    }

    /// The corners of a page's region turned by `angle` that stands upright in the picture as `box` (a layout model's
    /// region around a table on the turned page): the region's own width and height, worked out from its upright box, turned
    /// with the page. Nil when the box can't be one (the angle near 45°, or a box too square for it).
    static func corners(of box: CGRect, turnedBy angle: Double) -> OCRLine.Corners? {
        let c = abs(cos(angle)), s = abs(sin(angle)), d = c * c - s * s
        guard d > 0.2 else { return nil }
        let width = (box.width * c - box.height * s) / d, height = (box.height * c - box.width * s) / d
        guard width > 0, height > 0 else { return nil }
        let middle = CGPoint(x: box.midX, y: box.midY).applying(leveling(angle))
        let level = CGRect(x: middle.x - width / 2, y: middle.y - height / 2, width: width, height: height)
        return OCRLine.Corners(level).applying(leveling(angle).inverted())
    }
}
