import CoreGraphics
import Foundation
@testable import OMSOCR
import Testing

/// A page turned in the picture (a photograph of it) is put in order and assembled as it lies turned level.
struct PageSlantTests {
    private static func line(_ text: String, y: CGFloat, x: CGFloat = 40, width: CGFloat = 600) -> OCRLine {
        let box = CGRect(x: x, y: y, width: width, height: 24)
        return OCRLine(text: text, box: box, confidence: 0.9, corners: OCRLine.Corners(box))
    }

    /// The page TableMergeTests reads: a paragraph, a table of four columns, a paragraph.
    private static let page: [OCRLine] = [
        line("Revenue grew in every region but the South, where a supplier change", y: 85),
        line("delayed two large orders into the next quarter.", y: 115),
        line("Region Q1 Q2 Change", y: 182),
        line("North 1,240 1,385 +11.7%", y: 230),
        line("South 980 912 -6.9%", y: 278),
        line("West 1,105 1,230 +11.3%", y: 326),
        line("East 860 940 +9.3%", y: 374),
        line("Next quarter we expect the South to recover once the new supplier", y: 450),
        line("ships the backlog, which would put the total near 4,700.", y: 480),
    ]
    private static let tableBox = CGRect(x: 37, y: 169, width: 785, height: 240)

    /// Turns the picture's points by `degrees` (positive down to the right) about the page's middle.
    private static func turning(_ degrees: Double) -> CGAffineTransform {
        let middle = CGPoint(x: 430, y: 290)
        return CGAffineTransform(translationX: middle.x, y: middle.y)
            .rotated(by: degrees * .pi / 180)
            .translatedBy(x: -middle.x, y: -middle.y)
    }

    private static func turned(_ lines: [OCRLine], by degrees: Double) -> [OCRLine] {
        lines.map { line in
            var turned = line
            turned.corners = line.corners!.applying(turning(degrees))
            turned.box = turned.corners!.bounds
            return turned
        }
    }

    @Test func aTurnedPagesAngleIsItsLinesSlant() throws {
        #expect(PageSlant.angle(of: Self.page) == nil)
        for degrees in [12.0, -25, 4] {
            let angle = try #require(PageSlant.angle(of: Self.turned(Self.page, by: degrees)))
            #expect(abs(angle * 180 / .pi - degrees) < 0.01)
        }
        // Under 3° the page is level: Vision's corners stray that far on screenshots.
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 2)) == nil)
        // Lines without corners, short lines, and lines running down the page say nothing.
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 12).map { var line = $0; line.corners = nil; return line }) == nil)
        #expect(PageSlant.angle(of: Self.turned(Self.page.map { var line = $0; line.box.size.width = 50; line.corners = OCRLine.Corners(line.box); return line }, by: 12)) == nil)
        #expect(PageSlant.angle(of: Self.turned(Self.page, by: 90)) == nil)
    }

    @Test func aFewTurnedLinesOnALevelPageLeaveItLevel() {
        // A small photograph turned on a level screen: its three lines among nine level ones.
        let photo = Self.turned(Array(Self.page.prefix(3)), by: 18).map { line in
            var moved = line
            moved.corners = line.corners!.applying(CGAffineTransform(translationX: 900, y: 0))
            moved.box = moved.corners!.bounds
            return moved
        }
        #expect(PageSlant.angle(of: Self.page + photo) == nil)
        // Half of the lines or more must run with the median: lines at all angles are no page.
        let scattered = Self.page.enumerated().map { index, line in Self.turned([line], by: [5, 20, -8, 33, 12, -15, 26, 7, 40][index])[0] }
        #expect(PageSlant.angle(of: scattered) == nil)
    }

    @Test func aTurnedPageReadsInTheOrderOfTheLevelOne() {
        let level = ReadingOrder.sorted(Self.page).map(\.text)
        let text = TextAssembler.assemble(Self.page)
        for degrees in [12.0, -25, 8] {
            let turned = Self.turned(Self.page, by: degrees)
            // Their upright boxes, sorted as they are, interleave the lines.
            #expect(ReadingOrder.sorted(turned).map(\.text) == level)
            #expect(TextAssembler.assemble(turned) == text)
            // Shuffled, they come back in order too, as the lines they are in the picture.
            let sorted = ReadingOrder.sorted(turned.reversed())
            #expect(sorted.map(\.text) == level)
            #expect(sorted.allSatisfy { line in turned.contains(line) })
        }
    }

    @Test func aRegionsCornersComeFromItsUprightBox() throws {
        let region = CGRect(x: 100, y: 200, width: 600, height: 300)
        let corners = OCRLine.Corners(region).applying(Self.turning(-25))
        let found = try #require(PageSlant.corners(of: corners.bounds, turnedBy: -25 * .pi / 180))
        for (a, b) in zip(found.all, corners.all) {
            #expect(hypot(a.x - b.x, a.y - b.y) < 0.01)
        }
        // At 45° an upright box could be any region.
        #expect(PageSlant.corners(of: corners.bounds, turnedBy: .pi / 4) == nil)
    }

    @Test func aTableOnATurnedPageTakesItsPlaceAmongTheLines() throws {
        let read = TableText.rows(otsl: "<fcel>Region<fcel>Q1<fcel>Q2<fcel>Change<nl><fcel>North<fcel>1,240<fcel>1,385<fcel>+11.7%<nl><fcel>South<fcel>980<fcel>912<fcel>-6.9%<nl><fcel>West<fcel>1,105<fcel>1,230<fcel>+11.3%<nl><fcel>East<fcel>860<fcel>940<fcel>+9.3%<nl>")
        for degrees in [12.0, -25] {
            let turned = Self.turned(Self.page, by: degrees)
            // The layout model's region: upright around the turned table.
            let region = OCRLine.Corners(Self.tableBox).applying(Self.turning(degrees)).bounds
            let merge = TableMerge.merged(turned, with: [TableMerge.Table(kind: .table, box: region, rows: read, isWhole: true)])
            #expect(merge.taken == [0])
            // Its rows stand where Vision's lines of it stood, the paragraphs around them untouched.
            let texts = ReadingOrder.sorted(merge.lines).map(\.text)
            #expect(texts == [
                Self.page[0].text, Self.page[1].text,
                "Region\tQ1\tQ2\tChange", "North\t1,240\t1,385\t+11.7%", "South\t980\t912\t-6.9%", "West\t1,105\t1,230\t+11.3%", "East\t860\t940\t+9.3%",
                Self.page[7].text, Self.page[8].text,
            ])
            let rows = merge.lines.filter(\.isTableRow)
            let slant = try #require(rows.first?.corners?.slant)
            #expect(abs(slant * 180 / .pi - degrees) < 0.01)
        }
    }
}
