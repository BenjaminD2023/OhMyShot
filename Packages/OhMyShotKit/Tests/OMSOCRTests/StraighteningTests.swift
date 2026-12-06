import CoreGraphics
import Foundation
@testable import OMSOCR
import Testing

/// A photograph of a page is read put straight, and what is read on it is handed back in the picture's own pixels.
struct StraighteningTests {
    @Test func isolatedReaderRetainsStraighteningMetadata() throws {
        var line = OCRLine(text: "Page", box: CGRect(x: 20, y: 30, width: 80, height: 15), confidence: 0.9)
        line.straightening = Straightening.turning(width: 640, height: 400, by: 0.2)
        let data = try JSONEncoder().encode([line])
        let decoded = try JSONDecoder().decode([OCRLine].self, from: data)
        #expect(decoded == [line])
        #expect(decoded.first?.straightening == line.straightening)
    }

    /// A white picture with a red square of `side` at each of `marks` (top-left origin).
    private static func picture(width: Int, height: Int, marks: [CGPoint], side: CGFloat = 12) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        for mark in marks {
            context.fill(CGRect(x: mark.x - side / 2, y: CGFloat(height) - mark.y - side / 2, width: side, height: side))
        }
        return context.makeImage()!
    }

    /// Whether the pixel at `point` (top-left origin) is red.
    private static func isRed(_ image: CGImage, at point: CGPoint) -> Bool {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -point.x.rounded(.down), y: point.y.rounded(.down) - CGFloat(image.height) + 1, width: CGFloat(image.width), height: CGFloat(image.height)))
        let pixel = context.data!.assumingMemoryBound(to: UInt8.self)
        return pixel[0] > 200 && pixel[1] < 80 && pixel[2] < 80
    }

    private static func line(_ corners: OCRLine.Corners, _ text: String = "The quick brown fox jumps over the lazy dog") -> OCRLine {
        OCRLine(text: text, box: corners.bounds, confidence: 0.5, corners: corners)
    }

    @Test func aTurnedPictureIsDrawnWhereItsPointsAreMapped() throws {
        let marks = [CGPoint(x: 100, y: 80), CGPoint(x: 500, y: 300), CGPoint(x: 260, y: 360)]
        let image = Self.picture(width: 640, height: 400, marks: marks)
        for degrees in [12.0, -25] {
            let how = Straightening.turning(width: 640, height: 400, by: degrees * .pi / 180)
            let turned = try #require(how.picture(from: image))
            #expect(CGFloat(turned.width) == how.size.width && CGFloat(turned.height) == how.size.height)
            for mark in marks {
                let at = how.straightened(mark)
                #expect(Self.isRed(turned, at: at))
                let back = how.original(at)
                #expect(hypot(back.x - mark.x, back.y - mark.y) < 0.001)
            }
            // The page's lines run level on it.
            let slanted = OCRLine.Corners(CGRect(x: 100, y: 100, width: 300, height: 20)).applying(
                CGAffineTransform(translationX: 320, y: 200).rotated(by: degrees * .pi / 180).translatedBy(x: -320, y: -200)
            )
            let level = OCRLine.Corners(
                topLeft: how.straightened(slanted.topLeft), topRight: how.straightened(slanted.topRight),
                bottomRight: how.straightened(slanted.bottomRight), bottomLeft: how.straightened(slanted.bottomLeft)
            )
            #expect(abs(level.slant) < 1e-9)
        }
    }

    @Test func aSquaredPageTakesItsCornersToItsRectangle() throws {
        let page = OCRLine.Corners(topLeft: CGPoint(x: 140, y: 60), topRight: CGPoint(x: 560, y: 90), bottomRight: CGPoint(x: 600, y: 360), bottomLeft: CGPoint(x: 80, y: 330))
        let image = Self.picture(width: 680, height: 420, marks: [CGPoint(x: 160, y: 80), CGPoint(x: 570, y: 340), CGPoint(x: 340, y: 210)], side: 10)
        let how = try #require(Straightening.squaring(image, page: page))
        let squared = try #require(how.picture(from: image))
        let corner = how.straightened(page.topLeft), far = how.straightened(page.bottomRight)
        #expect(hypot(corner.x, corner.y) < 0.01)
        #expect(hypot(far.x - how.size.width, far.y - how.size.height) < 0.01)
        for mark in [CGPoint(x: 160, y: 80), CGPoint(x: 570, y: 340), CGPoint(x: 340, y: 210)] {
            #expect(Self.isRed(squared, at: how.straightened(mark)))
            let back = how.original(how.straightened(mark))
            #expect(hypot(back.x - mark.x, back.y - mark.y) < 0.01)
        }
    }

    @Test func onlyAPageWhollyInViewAtAnAngleIsSquaredUp() throws {
        let page = OCRLine.Corners(topLeft: CGPoint(x: 140, y: 60), topRight: CGPoint(x: 560, y: 90), bottomRight: CGPoint(x: 600, y: 360), bottomLeft: CGPoint(x: 80, y: 330))
        let lines = (0..<6).map { row in
            Self.line(OCRLine.Corners(CGRect(x: 160, y: 110 + CGFloat(row) * 36, width: 360, height: 20)))
        }
        #expect(Straightening.squaring(page: page, lines: lines, width: 680, height: 420) == page)
        // Vision may name the corners a quarter turn round, or the other way round the page.
        let quarter = OCRLine.Corners(topLeft: page.bottomLeft, topRight: page.topLeft, bottomRight: page.topRight, bottomLeft: page.bottomRight)
        #expect(Straightening.squaring(page: quarter, lines: lines, width: 680, height: 420) == page)
        let mirrored = OCRLine.Corners(topLeft: page.topRight, topRight: page.topLeft, bottomRight: page.bottomLeft, bottomLeft: page.bottomRight)
        #expect(Straightening.squaring(page: mirrored, lines: lines, width: 680, height: 420) == page)
        // A corner at the picture's edge: a capture inside the page, where the document found is anything.
        var cut = page
        cut.topLeft = CGPoint(x: 3, y: 60)
        #expect(Straightening.squaring(page: cut, lines: lines, width: 680, height: 420) == nil)
        // Upright already: a window, a card.
        let upright = OCRLine.Corners(CGRect(x: 80, y: 60, width: 520, height: 300))
        #expect(Straightening.squaring(page: upright, lines: lines, width: 680, height: 420) == nil)
        // Small: a picture within the picture.
        let small = OCRLine.Corners(topLeft: CGPoint(x: 400, y: 200), topRight: CGPoint(x: 560, y: 215), bottomRight: CGPoint(x: 570, y: 330), bottomLeft: CGPoint(x: 390, y: 320))
        #expect(Straightening.squaring(page: small, lines: lines, width: 680, height: 420) == nil)
        // Text outside the page: the page is a picture on a screen of text.
        let outside = lines + [Self.line(OCRLine.Corners(CGRect(x: 20, y: 380, width: 640, height: 20)), String(repeating: "Release notes ", count: 4))]
        #expect(Straightening.squaring(page: page, lines: outside, width: 680, height: 420) == nil)
    }

    @Test func aPageIsLookedForOnlyWhenLinesRunOffLevel() {
        let level = (0..<10).map { Self.line(OCRLine.Corners(CGRect(x: 40, y: 40 + CGFloat($0) * 30, width: 400, height: 20))) }
        #expect(!Straightening.mayBePhotographed(level))
        // Vision's corners stray on a screenshot: two lines of ten.
        let strays = level.enumerated().map { index, line in
            index < 2 ? Self.line(line.corners!.applying(CGAffineTransform(rotationAngle: 0.05))) : line
        }
        #expect(!Straightening.mayBePhotographed(strays))
        let photographed = level.enumerated().map { index, line in
            index < 4 ? Self.line(line.corners!.applying(CGAffineTransform(rotationAngle: 0.04))) : line
        }
        #expect(Straightening.mayBePhotographed(photographed))
    }

    @Test func aSquaredPagesLinesReadInTheOrderTheyHaveOnIt() throws {
        // The page TableMergeTests reads, as read on it squared up (860 × 580), photographed at a strong angle.
        func line(_ text: String, y: CGFloat) -> OCRLine {
            OCRLine(text: text, box: CGRect(x: 40, y: y, width: 600, height: 24), confidence: 0.9, corners: OCRLine.Corners(CGRect(x: 40, y: y, width: 600, height: 24)))
        }
        let read = [
            line("Revenue grew in every region but the South, where a supplier change", y: 85),
            line("delayed two large orders into the next quarter.", y: 115),
            line("Region Q1 Q2 Change", y: 182), line("North 1,240 1,385 +11.7%", y: 230), line("South 980 912 -6.9%", y: 278),
            line("West 1,105 1,230 +11.3%", y: 326), line("East 860 940 +9.3%", y: 374),
            line("Next quarter we expect the South to recover once the new supplier", y: 450),
            line("ships the backlog, which would put the total near 4,700.", y: 480),
        ]
        let page = [CGPoint(x: 459, y: 114), CGPoint(x: 1295, y: 53), CGPoint(x: 1637, y: 808), CGPoint(x: 58, y: 720)]
        let matrix = try #require(Straightening.homography(from: page, to: [.zero, CGPoint(x: 860, y: 0), CGPoint(x: 860, y: 580), CGPoint(x: 0, y: 580)]))
        let how = Straightening(kind: .squared, matrix: matrix, size: CGSize(width: 860, height: 580), angle: nil, page: OCRLine.Corners(topLeft: page[0], topRight: page[1], bottomRight: page[2], bottomLeft: page[3]))
        let placed = read.map { how.original($0) }
        // Without the straightening their upright boxes in the picture interleave.
        let bare = placed.map { var line = $0; line.straightening = nil; return line }
        #expect(ReadingOrder.sorted(bare).map(\.text) != read.map(\.text))
        #expect(ReadingOrder.sorted(placed.reversed()).map(\.text) == read.map(\.text))
        #expect(TextAssembler.assemble(placed) == TextAssembler.assemble(read))
        // A table read on it, its region handed back upright in the picture, takes the place of its lines.
        let rows = TableText.rows(otsl: "<fcel>Region<fcel>Q1<fcel>Q2<fcel>Change<nl><fcel>North<fcel>1,240<fcel>1,385<fcel>+11.7%<nl><fcel>South<fcel>980<fcel>912<fcel>-6.9%<nl><fcel>West<fcel>1,105<fcel>1,230<fcel>+11.3%<nl><fcel>East<fcel>860<fcel>940<fcel>+9.3%<nl>")
        let table = TableMerge.Table(kind: .table, box: CGRect(x: 37, y: 169, width: 785, height: 240), rows: rows, isWhole: true).original(through: how)
        #expect(table.box == how.original(CGRect(x: 37, y: 169, width: 785, height: 240)))
        let merge = TableMerge.merged(placed, with: [table], in: CGRect(x: 0, y: 0, width: 1696, height: 862))
        #expect(merge.taken == [0])
        #expect(ReadingOrder.sorted(merge.lines).map(\.text) == [
            read[0].text, read[1].text,
            "Region\tQ1\tQ2\tChange", "North\t1,240\t1,385\t+11.7%", "South\t980\t912\t-6.9%", "West\t1,105\t1,230\t+11.3%", "East\t860\t940\t+9.3%",
            read[7].text, read[8].text,
        ])
    }

    @Test func aRowTheStraightenedPicturesEdgeCutsIsLeftToVision() throws {
        // As TableMergeTests.aRowThePicturesEdgeCutsIsLeftToVision, on a page squared up to 1000 × 400: the first row
        // cut by its top edge, where Vision read scraps and the VLM a row it guessed.
        func line(_ text: String, y: CGFloat, width: CGFloat = 600) -> OCRLine {
            let box = CGRect(x: 40, y: y, width: width, height: 24)
            return OCRLine(text: text, box: box, confidence: 0.9, corners: OCRLine.Corners(box))
        }
        let page = [CGPoint(x: 459, y: 114), CGPoint(x: 1295, y: 53), CGPoint(x: 1637, y: 808), CGPoint(x: 58, y: 720)]
        let matrix = try #require(Straightening.homography(from: page, to: [.zero, CGPoint(x: 1000, y: 0), CGPoint(x: 1000, y: 400), CGPoint(x: 0, y: 400)]))
        let how = Straightening(kind: .squared, matrix: matrix, size: CGSize(width: 1000, height: 400), angle: nil, page: OCRLine.Corners(topLeft: page[0], topRight: page[1], bottomRight: page[2], bottomLeft: page[3]))
        let paragraph = line("Next quarter we expect the South to recover.", y: 250)
        let read = [line(",440 1,00 111.1/0", y: 2, width: 500), line("South 980 912 -6.9%", y: 60), line("West 1,105 1,230 +11.3%", y: 108),
                    line("East 860 940 +9.3%", y: 156), paragraph]
        let rows = [["Nortu", "1,240", "1,365", "+11.7%"], ["South", "980", "912", "-6.9%"], ["West", "1,105", "1,230", "+11.3%"], ["East", "860", "940", "+9.3%"]]
        let table = TableMerge.Table(kind: .table, box: CGRect(x: 37, y: 0, width: 785, height: 192), rows: rows, isWhole: true).original(through: how)
        let merge = TableMerge.merged(read.map { how.original($0) }, with: [table], in: CGRect(x: 0, y: 0, width: 1696, height: 862))
        #expect(merge.taken == [0] && merge.cutRows == 1)
        #expect(ReadingOrder.sorted(merge.lines).map(\.text) == [
            ",440 1,00 111.1/0", "South\t980\t912\t-6.9%", "West\t1,105\t1,230\t+11.3%", "East\t860\t940\t+9.3%", paragraph.text,
        ])
    }

    @Test func aSecondReadingIsMatchedAsTheLinesLieStraightened() {
        // A page turned 12°, read put straight: each line's upright box in the picture reaches over the lines above and
        // below it, so L2's reading of the second line (read on the straightened picture, handed back) covered three.
        let how = Straightening.turning(width: 1200, height: 800, by: 12 * .pi / 180)
        func line(_ text: String, y: CGFloat, confidence: Float = 0.5) -> OCRLine {
            let box = CGRect(x: 200, y: y, width: 640, height: 24)
            return how.original(OCRLine(text: text, box: box, confidence: confidence, corners: OCRLine.Corners(box)))
        }
        let first = [line("本季度活跃用户继续增长", y: 300), line("付费终伦事设上季爱楼开", y: 330), line("主要增长来自华东和华南", y: 360)]
        let second = [line("付费转化率较上季度提升", y: 331, confidence: 0.95)]
        #expect(first[0].box.intersects(first[2].box))
        let merged = SecondReading.merged(first, with: second)
        #expect(merged.map(\.text) == ["本季度活跃用户继续增长", "付费转化率较上季度提升", "主要增长来自华东和华南"])
        // Handed back where they lie in the picture, with the straightening.
        #expect(merged.allSatisfy { $0.straightening == how })
        // A table's row L2 read whole, where L1 read its cells, doesn't go in beside them; a line L1 missed does.
        let cells = [OCRLine(text: "西部", box: CGRect(x: 200, y: 400, width: 60, height: 24), confidence: 0.5),
                     OCRLine(text: "41,300", box: CGRect(x: 330, y: 400, width: 90, height: 24), confidence: 0.5),
                     OCRLine(text: "2,488", box: CGRect(x: 490, y: 400, width: 80, height: 24), confidence: 0.5)]
            .map { how.original(OCRLine(text: $0.text, box: $0.box, confidence: $0.confidence, corners: OCRLine.Corners($0.box))) }
        let row = how.original(OCRLine(text: "西部 41,300 2,488", box: CGRect(x: 198, y: 399, width: 374, height: 26), confidence: 0.95))
        let missed = how.original(OCRLine(text: "下季度计划上线团队版", box: CGRect(x: 200, y: 460, width: 400, height: 24), confidence: 0.95))
        #expect(SecondReading.merged(first + cells, with: [row, missed]).map(\.text) == first.map(\.text) + ["西部", "41,300", "2,488", "下季度计划上线团队版"])
        for (a, b) in zip(merged, first) {
            #expect(abs(a.box.minX - b.box.minX) < 0.01 && abs(a.box.minY - b.box.minY) < 0.01 && abs(a.box.width - b.box.width) < 0.01)
        }
    }

    @Test func homographiesTakeFourPointsToFour() throws {
        let from = [CGPoint(x: 10, y: 20), CGPoint(x: 300, y: 5), CGPoint(x: 320, y: 240), CGPoint(x: 0, y: 260)]
        let to = [CGPoint.zero, CGPoint(x: 400, y: 0), CGPoint(x: 400, y: 300), CGPoint(x: 0, y: 300)]
        let matrix = try #require(Straightening.homography(from: from, to: to))
        let how = Straightening(kind: .squared, matrix: matrix, size: CGSize(width: 400, height: 300), angle: nil, page: nil)
        for (p, q) in zip(from, to) {
            let mapped = how.straightened(p)
            #expect(hypot(mapped.x - q.x, mapped.y - q.y) < 1e-6)
        }
        // Three on a line: no homography.
        #expect(Straightening.homography(from: [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 2, y: 2), CGPoint(x: 0, y: 5)], to: to) == nil)
    }
}
