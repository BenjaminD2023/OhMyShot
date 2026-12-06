import CoreGraphics
import Foundation
@testable import OMSOCR
import Testing

/// The VLM pack's tables and charts in place of Vision's lines there, where they bear themselves out.
struct TableMergeTests {
    private static func line(_ text: String, y: CGFloat, x: CGFloat = 40, width: CGFloat = 600) -> OCRLine {
        OCRLine(text: text, box: CGRect(x: x, y: y, width: width, height: 24), confidence: 0.9)
    }

    /// A page as tests/page-table.png draws it: a paragraph, a table of four columns, a paragraph.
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

    private static let read = TableText.rows(otsl: "<fcel>Region<fcel>Q1<fcel>Q2<fcel>Change<nl><fcel>North<fcel>1,240<fcel>1,385<fcel>+11.7%<nl><fcel>South<fcel>980<fcel>912<fcel>-6.9%<nl><fcel>West<fcel>1,105<fcel>1,230<fcel>+11.3%<nl><fcel>East<fcel>860<fcel>940<fcel>+9.3%<nl>")
    private static let box = CGRect(x: 37, y: 169, width: 785, height: 240)

    @Test func otslBecomesRowsOfCells() {
        #expect(Self.read.count == 5)
        #expect(Self.read[1] == ["North", "1,240", "1,385", "+11.7%"])
        // Empty and merged cells are empty; rows are padded to the widest.
        #expect(TableText.rows(otsl: "<fcel>Name<lcel><fcel>Size<nl><fcel>a<ecel><fcel>1<nl><ucel><fcel>b<nl>")
            == [["Name", "", "Size"], ["a", "", "1"], ["", "b", ""]])
        // A last row without its <nl>, and text broken over lines in a cell.
        #expect(TableText.rows(otsl: "<fcel>A<fcel>B<nl><fcel>first<br>second<fcel>2") == [["A", "B"], ["first second", "2"]])
        // A line break the model writes as a backslash and an n; one that is the cell's text stays.
        #expect(TableText.rows(otsl: #"<fcel>East<fcel>940\n(est.)<nl><fcel>\n<fcel>Line feed (\n)<nl>"#) == [["East", "940 (est.)"], [#"\n"#, #"Line feed (\n)"#]])
    }

    @Test func chartDataBecomesRowsOfCells() {
        #expect(TableText.rows(chart: "Month | Users (thousands)\nJan | 42\nFeb | 55\n") == [["Month", "Users (thousands)"], ["Jan", "42"], ["Feb", "55"]])
        // A Markdown table, its rule line left out.
        #expect(TableText.rows(chart: "| Year | Sales |\n|---|:---:|\n| 2025 | 10 |") == [["Year", "Sales"], ["2025", "10"]])
    }

    @Test func aTableTakesTheLinesInsideItsBox() {
        let table = TableMerge.Table(kind: .table, box: Self.box, rows: Self.read, isWhole: true)
        let merge = TableMerge.merged(Self.page, with: [table])
        #expect(merge.taken == [0])
        #expect(merge.lines.count == 2 + 5 + 2)
        #expect(merge.lines[2].text == "Region\tQ1\tQ2\tChange")
        #expect(merge.lines[2...6].allSatisfy { $0.isTableRow && $0.isExact && $0.wrapsToNextLine == false })
        #expect(merge.lines[2...6].allSatisfy { Self.box.contains($0.box) })
        #expect(merge.tables == [OCRTable(rows: Self.read)])
        // Paragraph, rows, paragraph; the paragraphs' wrapped lines joined, the rows never.
        let text = TextAssembler.assemble(merge.lines, options: .init(joinsWrappedLines: true))
        #expect(text == """
            Revenue grew in every region but the South, where a supplier change delayed two large orders into the next quarter.
            Region\tQ1\tQ2\tChange
            North\t1,240\t1,385\t+11.7%
            South\t980\t912\t-6.9%
            West\t1,105\t1,230\t+11.3%
            East\t860\t940\t+9.3%
            Next quarter we expect the South to recover once the new supplier ships the backlog, which would put the total near 4,700.
            """)
    }

    @Test func aReadingThatDoesntBearItselfOutLeavesVisionsLines() {
        func refused(_ rows: [[String]], kind: TableMerge.Table.Kind = .table, whole: Bool = true, lines: [OCRLine] = Self.page) -> TableMerge.Refusal? {
            let merge = TableMerge.merged(lines, with: [TableMerge.Table(kind: kind, box: Self.box, rows: rows, isWhole: whole)])
            #expect(merge.taken.isEmpty == !merge.refused.isEmpty)
            if !merge.taken.isEmpty { #expect(merge.lines != lines) } else { #expect(merge.lines == lines) }
            return merge.refused.first?.refusal
        }
        #expect(refused(Self.read, whole: false) == .cut)
        #expect(refused([["Region", "Q1"]]) == .small)
        #expect(refused([["Region"], ["North"]]) == .small)
        #expect(refused(Self.read, lines: Array(Self.page.prefix(2)) + Array(Self.page.suffix(2))) == .unseen)
        // Numbers Vision never read there: a made-up or misread table. One or two that differ of the 22 pass: the VLM
        // reads digits better than Vision, and either may be the one wrong.
        var changed = Self.read
        changed[1][1] = "7,240"
        changed[2][2] = "315"
        #expect(refused(changed) == nil)
        changed[3][1] = "2,105"
        changed[4][1] = "760"
        changed[4][2] = "990"
        #expect(refused(changed) == .numbers)
        // Numbers Vision read that the table lacks: a table read short.
        #expect(refused(Array(Self.read.prefix(2))) == .numbers)
        // A chart holds its labels' numbers, not the axis's steps.
        let chartLines = [Self.line("Monthly Active Users", y: 182), Self.line("100 80 60 40 20 0", y: 230), Self.line("42 55 61", y: 278), Self.line("Jan Feb Mar", y: 326)]
        #expect(refused([["Month", "Users"], ["Jan", "42"], ["Feb", "55"], ["Mar", "61"]], kind: .chart, lines: Array(Self.page.prefix(2)) + chartLines) == nil)
        // A chart's values estimated from bars Vision saw no labels on.
        #expect(refused([["Month", "Users"], ["Jan", "43"], ["Feb", "57"], ["Mar", "64"]], kind: .chart, lines: Array(Self.page.prefix(2)) + chartLines) == .numbers)
        // Text that isn't what Vision read there.
        #expect(refused([["Name", "Kind"], ["Alpha", "Folder"], ["Beta", "Document"]], lines: Array(Self.page.prefix(2)) + [Self.line("Region Change", y: 182), Self.line("North South West", y: 230)] ) == .characters)
        // A code listing in columns.
        let code = [Self.line("let a = f(x)", y: 182), Self.line("let b = g(y)", y: 230), Self.line("return a + b;", y: 278)]
        #expect(refused([["let", "a", "f(x)"], ["let", "b", "g(y)"]], lines: code) == .code)
        // The app's own characters there (Text from apps): the reading mustn't change them.
        let exact = Self.page.map { line -> OCRLine in
            var line = line
            line.isExact = true
            return line
        }
        #expect(refused(Self.read, lines: exact) == .appText)
    }

    @Test func aChartsMadeUpHeaderIsLeftOut() throws {
        let chart = Array(Self.page.prefix(2)) + [
            Self.line("Browser share", y: 182), Self.line("Chrome 64.2%", y: 230), Self.line("Safari 18.7%", y: 278),
            Self.line("Edge 5.3% Other 9%", y: 326), Self.line("0% 16% 32% 48% 64%", y: 374),
        ]
        func merge(_ rows: [[String]], kind: TableMerge.Table.Kind = .chart) -> TableMerge.Merged {
            TableMerge.merged(chart, with: [TableMerge.Table(kind: kind, box: Self.box, rows: rows, isWhole: true)])
        }
        let data = [["Chrome", "64.2%"], ["Safari", "18.7%"], ["Edge", "5.3%"], ["Other", "9%"]]
        // Names of the model's own over the chart's rows: left out, and the chart taken.
        let madeUp = merge([["Category", "Percentage"]] + data)
        #expect(madeUp.taken == [0] && madeUp.madeUpHeaders == [0])
        #expect(madeUp.lines.filter(\.isTableRow).map(\.text) == data.map { $0.joined(separator: "\t") })
        // Names the picture shows, and a legend's years, stay.
        let shown = merge([["Browser", "Share"]] + data)
        #expect(shown.taken == [0] && shown.madeUpHeaders.isEmpty && shown.lines.contains { $0.text == "Browser\tShare" })
        #expect(merge([["Name", "2025"]] + data).madeUpHeaders.isEmpty)
        // A table's header is its own.
        #expect(merge([["Category", "Percentage"]] + data, kind: .table).madeUpHeaders.isEmpty)
        // A chart's names may lie below the region (Vision read only "Q4" of them there): its values bear it out.
        let line = Array(Self.page.prefix(2)) + [Self.line("18.6 17.9 15.1", y: 182), Self.line("13.8 13.4 12.4", y: 230), Self.line("8.9 4.5 0.0 Q4", y: 278)]
        let quarters = [["Q1", "12.4"], ["Q2", "15.1"], ["Q3", "13.8"], ["Q4", "18.6"]]
        #expect(TableMerge.merged(line, with: [TableMerge.Table(kind: .chart, box: Self.box, rows: quarters, isWhole: true)]).taken == [0])
        // Values Vision never read stay refused all the same.
        let guessed = [["Q1", "12"], ["Q2", "16"], ["Q3", "14"], ["Q4", "19"]]
        #expect(TableMerge.merged(line, with: [TableMerge.Table(kind: .chart, box: Self.box, rows: guessed, isWhole: true)]).refused.first?.refusal == .numbers)
    }

    @Test func whereVisionIsUnsureItsDigitsAreMatchedInOrder() {
        func unsure(_ lines: [OCRLine]) -> [OCRLine] { lines.map { var line = $0; line.confidence = 0.3; return line } }
        // A blurred photograph: Vision misread a sign, dropped a digit and a separator.
        let blurred = Array(Self.page.prefix(2)) + unsure([
            Self.line("Region Q1 Q2 Change", y: 182), Self.line("North 1,240 1,385 411.7%", y: 230), Self.line("South 980 912 -69%", y: 278),
            Self.line("West 1,105 230 +11.3%", y: 326), Self.line("East 860940 +9.3%", y: 374),
        ]) + Array(Self.page.suffix(2))
        func merge(_ rows: [[String]], _ lines: [OCRLine]) -> TableMerge.Merged {
            TableMerge.merged(lines, with: [TableMerge.Table(kind: .table, box: Self.box, rows: rows, isWhole: true)])
        }
        #expect(merge(Self.read, blurred).taken == [0])
        // As sure as on a screenshot, the same lines don't bear the reading out.
        let sure = blurred.map { var line = $0; line.confidence = 1; return line }
        #expect(merge(Self.read, sure).refused.first?.refusal == .numbers)
        // Digits in another order, or many of them other, still don't.
        var shuffled = Self.read
        shuffled.swapAt(1, 4)
        shuffled.swapAt(2, 3)
        #expect(merge(shuffled, blurred).refused.first?.refusal == .numbers)
        var guessed = Self.read
        for row in 1..<5 { guessed[row][2] = "2,\(row)\(row)\(row)" }
        #expect(merge(guessed, blurred).refused.first?.refusal == .numbers)
        // One line L2 read over again, with its own confidence, leaves Vision as unsure: the median, not the mean.
        #expect(TableMerge.isUnsure([0.998, 0.3, 0.3, 0.3, 0.3, 0.5, 1].map { OCRLine(text: "", box: .zero, confidence: $0) }))
        #expect(!TableMerge.isUnsure([0.3, 0.5, 0.5, 1].map { OCRLine(text: "", box: .zero, confidence: $0) }))
        // Unsure, whole numbers that bear it out out of order still do: a small photograph turned on a level screen.
        #expect(merge(Self.read, unsure(Array(Self.page.reversed()))).taken == [0])
        #expect(TableMerge.commonLength(Array("128400987012"), Array("1284009870412")) == 12)
        #expect(TableMerge.commonLength(Array("abc"), Array("")) == 0)
    }

    @Test func aRowThePicturesEdgeCutsIsLeftToVision() {
        // A table whose first row the picture's top cuts through: Vision read scraps there, the VLM a whole row it
        // guessed, as on a crop of tests/page-table.png.
        let box = CGRect(x: 37, y: 0, width: 785, height: 192)
        let picture = CGRect(x: 0, y: 0, width: 1000, height: 400)
        let rows = [["South", "980", "912", "-6.9%"], ["West", "1,105", "1,230", "+11.3%"], ["East", "860", "940", "+9.3%"]]
        let below = [Self.line("South 980 912 -6.9%", y: 60), Self.line("West 1,105 1,230 +11.3%", y: 108), Self.line("East 860 940 +9.3%", y: 156)]
        let paragraph = Self.line("Next quarter we expect the South to recover.", y: 250)
        let scraps = [Self.line(",440 1,00 111.1/0", y: 2, width: 500)] + below + [paragraph]
        let cut = TableMerge.merged(scraps, with: [TableMerge.Table(kind: .table, box: box, rows: [["Nortu", "1,240", "1,365", "+11.7%"]] + rows, isWhole: true)], in: picture)
        #expect(cut.taken == [0] && cut.cutRows == 1)
        #expect(cut.lines.map(\.text) == [",440 1,00 111.1/0", "South\t980\t912\t-6.9%", "West\t1,105\t1,230\t+11.3%", "East\t860\t940\t+9.3%", paragraph.text])
        // The box's top past Vision's scraps (and the 4 px a line may stray over it).
        #expect(cut.regions == [CGRect(x: 37, y: 30.5, width: 785, height: 161.5)])
        #expect(cut.tables == [OCRTable(rows: rows)])
        // Without the picture's bounds, as before: the guessed row is taken.
        #expect(TableMerge.merged(scraps, with: [TableMerge.Table(kind: .table, box: box, rows: [["Nortu", "1,240", "1,365", "+11.7%"]] + rows, isWhole: true)]).lines[0].text == "Nortu\t1,240\t1,365\t+11.7%")

        // A selection drawn just around the whole table: its edge rows read as Vision read them, and stay.
        let north = ["North", "1,240", "1,385", "+11.7%"]
        let whole = [Self.line("North 1,240 1,385 +11.7%", y: 2)] + below + [paragraph]
        let tight = TableMerge.merged(whole, with: [TableMerge.Table(kind: .table, box: box, rows: [north] + rows, isWhole: true)], in: CGRect(x: 0, y: 0, width: 1000, height: 196))
        #expect(tight.taken == [0] && tight.cutRows == 0 && tight.tables == [OCRTable(rows: [north] + rows)])

        // The bottom row cut, which Vision read nothing of.
        let bottom = TableMerge.merged(Array(whole.prefix(3)), with: [TableMerge.Table(kind: .table, box: box, rows: [north] + rows, isWhole: true)], in: CGRect(x: 0, y: 0, width: 1000, height: 196))
        #expect(bottom.taken == [0] && bottom.cutRows == 1 && bottom.tables == [OCRTable(rows: [north] + rows.dropLast())])

        // Only a sliver of the first row shows, which Vision read nothing of: the row the VLM guessed goes, and the
        // next row is the table's, once.
        let sliver = TableMerge.merged(below + [paragraph], with: [TableMerge.Table(kind: .table, box: box, rows: [north] + rows, isWhole: true)], in: picture)
        #expect(sliver.taken == [0] && sliver.cutRows == 1)
        #expect(sliver.lines.filter { $0.text.hasPrefix("South") }.count == 1)
        #expect(sliver.regions.first?.minY == 59)

        // A chart's rows are its data, not bands of the picture.
        let chart = TableMerge.Table(kind: .chart, box: box, rows: [["Month", "Users"], ["Jan", "42"]], isWhole: true)
        #expect(TableMerge.trimmed(chart, against: [], in: picture) == chart)
    }

    @Test func aTablesWrappedCellsDontReadAsCutRows() {
        // Drawn just around a table whose header has a cell on two lines and whose last row has one, cells set at their
        // tops: Vision reads each second line as a row of its own, which the edge rows hold.
        func cell(_ text: String, x: CGFloat, y: CGFloat) -> OCRLine { Self.line(text, y: y, x: x, width: 120) }
        let lines = [
            cell("Region", x: 40, y: 2), cell("Monthly", x: 240, y: 2), cell("Q1", x: 440, y: 2), cell("revenue", x: 240, y: 30),
            cell("North", x: 40, y: 70), cell("1,240", x: 240, y: 70), cell("1,385", x: 440, y: 70),
            cell("South", x: 40, y: 118), cell("980", x: 240, y: 118), cell("912", x: 440, y: 118),
            cell("East", x: 40, y: 166), cell("860", x: 240, y: 166), cell("940", x: 440, y: 166), cell("(est.)", x: 440, y: 194),
        ]
        let rows = [["Region", "Monthly revenue", "Q1"], ["North", "1,240", "1,385"], ["South", "980", "912"], ["East", "860", "940 (est.)"]]
        let box = CGRect(x: 37, y: 0, width: 600, height: 222)
        let merge = TableMerge.merged(lines, with: [TableMerge.Table(kind: .table, box: box, rows: rows, isWhole: true)], in: CGRect(x: 0, y: 0, width: 640, height: 224))
        #expect(merge.taken == [0] && merge.cutRows == 0)
        #expect(merge.tables == [OCRTable(rows: rows)])
        #expect(TableMerge.visionRows(lines).map(\.count) == [3, 1, 3, 3, 3, 1])
    }

    @Test func theAnalysisTakesTheTableInPlaceOfVisions() {
        let vision = OCRTable(rows: [["Region Q1", "Q2 Change"]], cellBoxes: [[CGRect(x: 40, y: 182, width: 300, height: 24), CGRect(x: 360, y: 182, width: 300, height: 24)]])
        let elsewhere = OCRTable(rows: [["a", "b"]], cellBoxes: [[CGRect(x: 40, y: 900, width: 100, height: 24), CGRect(x: 160, y: 900, width: 100, height: 24)]])
        let analysis = TextAnalysis(result: OCRResult(lines: Self.page, text: "", duration: .zero), tables: [vision, elsewhere], codes: [])
        let (merged, merge) = analysis.withTables([TableMerge.Table(kind: .table, box: Self.box, rows: Self.read, isWhole: true)], assembly: .init())
        #expect(merge.taken == [0])
        #expect(merged.tables == [elsewhere, OCRTable(rows: Self.read)])
        #expect(merged.result.text.contains("North\t1,240\t1,385\t+11.7%"))
        // Nothing taken, nothing changed.
        let (same, _) = analysis.withTables([TableMerge.Table(kind: .table, box: Self.box, rows: Self.read, isWhole: false)], assembly: .init())
        #expect(same.tables == analysis.tables)
    }

    @Test func theLayoutFindsTablesAndChartsApartFromFormulas() {
        let layout = FormulaConfiguration.Layout(file: "layout.mlpackage", input: "pixel_values", size: 800, logits: "logits", boxes: "boxes",
                                                 classes: ["table": 21, "chart": 3, "inline": 15], threshold: 0.5)
        var logits = [Float](repeating: -9, count: 3 * 25)
        logits[0 * 25 + 21] = 3 // a table
        logits[1 * 25 + 15] = 3 // a formula in it
        logits[2 * 25 + 3] = 3 // a chart below
        let boxes: [Float] = [0.5, 0.3, 0.8, 0.4, 0.3, 0.3, 0.1, 0.05, 0.5, 0.8, 0.6, 0.3]
        let tile = LayoutFinder.Tile(area: CGRect(x: 0, y: 0, width: 1000, height: 1000), canvas: CGSize(width: 1000, height: 1000))
        let found = LayoutFinder.merged(LayoutFinder.regions(logits: logits, boxes: boxes, classes: 25, layout: layout, in: tile))
        #expect(Set(found.map(\.kind)) == [.table, .inline, .chart])
    }
}
