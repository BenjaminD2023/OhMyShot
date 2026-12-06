import CoreGraphics
import Foundation

/// The tables and charts the VLM pack read (Docs/ocr.md › The VLM pack), put in place of what Vision read there: each
/// row a line of its own, cells apart by tabs, as a spreadsheet pastes them. Vision's lines stay wherever the reading
/// doesn't bear itself out against them: a table or chart is taken only when its reading is whole, has two rows and two
/// columns at least, isn't over a code listing or the app's own characters, and holds mostly what Vision read there, the numbers above all, so that a
/// region the layout model took for a chart (a picture, an icon) can't put a made-up table into the text. A table's first or
/// last row that the picture's edge cuts through is left to Vision (`trimmed`).
public enum TableMerge {
    /// A table or chart read: its region in the picture's pixels (top-left origin), its rows of cells.
    public struct Table: Sendable, Equatable {
        public enum Kind: String, Sendable, Codable {
            case table, chart
        }

        public var kind: Kind
        public var box: CGRect
        public var rows: [[String]]
        /// Whether the model said it was done, rather than stopping at its length or a deadline.
        public var isWhole: Bool
        /// Its region on the picture put straight, when it was read there (`Straightening`): `box` is upright around
        /// where that lies in the picture, a larger region once it is carried back.
        public var straightBox: CGRect?

        public init(kind: Kind, box: CGRect, rows: [[String]], isWhole: Bool, straightBox: CGRect? = nil) {
            self.kind = kind
            self.box = box
            self.rows = rows
            self.isWhole = isWhole
            self.straightBox = straightBox
        }

        /// The table read on the picture put straight as `how` says, its region upright around where it lies in the
        /// picture's own pixels.
        public func original(through how: Straightening) -> Table {
            Table(kind: kind, box: how.original(box), rows: rows, isWhole: isWhole, straightBox: box)
        }
    }

    /// Why a table's reading was left out.
    public enum Refusal: String, Sendable {
        /// The reading stopped before the model said it was done.
        case cut
        /// Fewer than two rows or two columns.
        case small
        /// Vision read no line there to set it against.
        case unseen
        /// Vision's lines there read as code: a listing in columns stays as it is.
        case code
        /// Most of the lines there are the app's own characters (`AppTextMerge`), which a reading mustn't change.
        case appText
        /// Its numbers aren't those Vision read there.
        case numbers
        /// Its characters aren't those Vision read there.
        case characters
    }

    public struct Merged: Sendable {
        public var lines: [OCRLine]
        /// The tables taken, as tables, in the order given.
        public var tables: [OCRTable]
        /// Which of the tables given were taken, and why the others weren't.
        public var taken: [Int]
        /// Where each table taken lies, as it was put in: without a row the picture's edge cut, if it had one.
        public var regions: [CGRect]
        public var refused: [(index: Int, refusal: Refusal)]
        /// Rows at the picture's edge left as Vision read them (`trimmed`).
        public var cutRows: Int
        /// The charts taken without the first row the model made up for them (`withoutMadeUpHeader`), by their place in
        /// the tables given.
        public var madeUpHeaders: [Int] = []
    }

    /// `lines` (in reading order) with each table that bears itself out in place of the lines inside its box; with the
    /// `picture`'s bounds, a row its edge cuts through is left to Vision.
    ///
    /// On a page turned in the picture (`PageSlant`) the lines are judged as they lie on it turned level, and each row
    /// taken has its own corners, turned with the page, so that it is put in order among the lines around the table. On
    /// a photographed page read put straight (`OCRLine.straightening`), likewise as they lie on the page straightened.
    public static func merged(_ lines: [OCRLine], with tables: [Table], in picture: CGRect? = nil) -> Merged {
        var lines = lines
        var merged = Merged(lines: lines, tables: [], taken: [], regions: [], refused: [], cutRows: 0)
        let how = lines.lazy.compactMap(\.straightening).first
        let angle = how == nil ? PageSlant.angle(of: lines) : nil
        for (index, read) in tables.enumerated() {
            var table = read
            if let how, picture != nil, let straight = read.straightBox {
                // Read on the picture put straight: its rows at that picture's edge are found there.
                let level = Table(kind: read.kind, box: straight, rows: read.rows, isWhole: read.isWhole)
                let cut = trimmed(level, against: lines.map { how.straightened($0) }, in: CGRect(origin: .zero, size: how.size))
                if cut.box != straight || cut.rows != read.rows { table = cut.original(through: how) }
            } else if let picture {
                table = trimmed(read, against: lines, in: picture)
            }
            // The table's corners in the picture, and its region on the page put straight or turned level.
            var turned: OCRLine.Corners?, region: CGRect?
            if let how {
                let straight = table.straightBox ?? how.straightened(OCRLine.Corners(table.box)).bounds
                (turned, region) = (how.original(OCRLine.Corners(straight)), straight)
            } else if let angle, let corners = PageSlant.corners(of: table.box, turnedBy: angle) {
                (turned, region) = (corners, corners.applying(PageSlant.leveling(angle)).bounds)
            }
            let inside: [Int], judged: [OCRLine]
            if let region, let level = how.map({ how in lines.map { how.straightened($0) } }) ?? angle.map({ PageSlant.level(lines, by: $0) }) {
                // Upright boxes of a turned paragraph's lines reach into the table's: which lines lie in it is seen on
                // the page put straight.
                inside = lines.indices.filter { isInside(level[$0].box, region) }
                judged = inside.map { level[$0] }
            } else {
                inside = lines.indices.filter { isInside(lines[$0].box, table.box) }
                judged = inside.map { lines[$0] }
            }
            let header = withoutMadeUpHeader(table, against: judged)
            if let refusal = refusal(of: header ?? table, against: judged) {
                merged.refused.append((index, refusal))
                continue
            }
            if let header {
                table = header
                merged.madeUpHeaders.append(index)
            }
            let rows = table.rows.filter { row in row.contains { !$0.isEmpty } }
            let height = table.box.height / CGFloat(rows.count)
            let rowLines = rows.enumerated().map { row, cells in
                // On a squared page a row's share of the table is taken where it is straight: perspective isn't even.
                let part = if let how, let region { how.original(Self.row(row, of: rows.count, in: OCRLine.Corners(region))) }
                    else { turned.map { Self.row(row, of: rows.count, in: $0) } }
                var line = OCRLine(
                    text: cells.joined(separator: "\t"),
                    box: part?.bounds ?? CGRect(x: table.box.minX, y: table.box.minY + CGFloat(row) * height, width: table.box.width, height: height),
                    confidence: 1, wrapsToNextLine: false, isExact: true, isTableRow: true, corners: part
                )
                line.straightening = how
                return line
            }
            let at = inside.first!
            for i in inside.reversed() { lines.remove(at: i) }
            lines.insert(contentsOf: rowLines, at: at)
            merged.tables.append(OCRTable(rows: rows))
            merged.taken.append(index)
            merged.regions.append(table.box)
            merged.cutRows += read.rows.filter { row in row.contains { !$0.isEmpty } }.count - rows.count
        }
        merged.lines = lines
        return merged
    }

    /// The corners of the `row`th of `count` rows of equal height across a region with `corners`.
    static func row(_ row: Int, of count: Int, in corners: OCRLine.Corners) -> OCRLine.Corners {
        func along(_ from: CGPoint, _ to: CGPoint, _ share: CGFloat) -> CGPoint {
            CGPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
        }
        let top = CGFloat(row) / CGFloat(count), bottom = CGFloat(row + 1) / CGFloat(count)
        return OCRLine.Corners(
            topLeft: along(corners.topLeft, corners.bottomLeft, top), topRight: along(corners.topRight, corners.bottomRight, top),
            bottomRight: along(corners.topRight, corners.bottomRight, bottom), bottomLeft: along(corners.topLeft, corners.bottomLeft, bottom)
        )
    }

    /// `tables` (Vision's) without those lying where `merge` took a table, and with the tables taken after them.
    public static func tables(_ tables: [OCRTable], after merge: Merged) -> [OCRTable] {
        let regions = merge.regions
        let kept = tables.filter { table in
            let cells = table.cellBoxes.flatMap { $0 }.filter { !$0.isNull && $0.width > 0 }
            guard let first = cells.first else { return true }
            let box = cells.dropFirst().reduce(first) { $0.union($1) }
            return !regions.contains { isInside(box, $0) || isInside($0, box) }
        }
        return kept + merge.tables
    }

    /// `table` without a first or last row that the edge of the `picture` cuts through. A selection's edge across a row
    /// leaves the tops or bottoms of its characters, which the VLM reads as a whole row it guesses ("North 1,240 1,385"
    /// cut through came back as "Nortu 1,240 1,365", a header as "Region Rating"), and which looks right: Vision reads
    /// such a row as the scraps it is (",440 1,00", or nothing). So a row the edge lies within half a row of stays only
    /// when it reads as Vision read it: the same numbers both ways, and nine in ten of the characters.
    ///
    /// Vision's reading of the row is its rows of lines (`visionRows`) from the edge in that the row holds better than the
    /// next row does (half of their characters at least): a header's cell that wraps puts its second line in a row of
    /// its own, which the header holds too. A row that goes takes the box's edge past its own lines, which stay as Vision
    /// read them; one Vision read nothing of (a sliver of a row, a header's lowest pixels) takes the edge to just before
    /// the next row's lines, which the table then stands for. A selection drawn just around a whole table keeps its rows.
    /// A chart's rows are its data, not rows of the picture: a chart is left as it is.
    static func trimmed(_ table: Table, against lines: [OCRLine], in picture: CGRect) -> Table {
        guard table.kind == .table else { return table }
        var rows = table.rows.filter { row in row.contains { !$0.isEmpty } }
        guard rows.count >= 2 else { return table }
        let near = table.box.height / CGFloat(rows.count) / 2
        let groups = visionRows(lines.filter { isInside($0.box, table.box) })
        var top = table.box.minY, bottom = table.box.maxY, cut = false
        if top - picture.minY < near, let edge = edge(of: rows[0], next: rows[1], in: groups, fromTop: true) {
            rows.removeFirst()
            top = edge
            cut = true
        }
        if picture.maxY - bottom < near, rows.count >= 2, let edge = edge(of: rows[rows.count - 1], next: rows[rows.count - 2], in: groups.reversed(), fromTop: false) {
            rows.removeLast()
            bottom = edge
            cut = true
        }
        // Nothing cut: the table as it came, its region on a straightened page (`straightBox`) with it.
        guard cut else { return table }
        guard bottom > top else { return Table(kind: table.kind, box: table.box, rows: [], isWhole: table.isWhole) }
        return Table(kind: table.kind, box: CGRect(x: table.box.minX, y: top, width: table.box.width, height: bottom - top), rows: rows, isWhole: table.isWhole)
    }

    /// Where the table's box should end for the edge `row` to go, or nil when it stays: `groups` are Vision's rows of
    /// lines from the edge in, `next` the row after it in the same direction.
    private static func edge(of row: [String], next: [String], in groups: [[OCRLine]], fromTop: Bool) -> CGFloat? {
        func held(_ group: [OCRLine], by row: [String]) -> Double {
            share(of: characters(of: group.map(\.text).joined(separator: " ")), in: characters(of: row.joined(separator: " ")))
        }
        var own: [OCRLine] = []
        var following: [OCRLine]?
        for group in groups {
            let mine = held(group, by: row), theirs = held(group, by: next)
            if mine >= 0.5, mine >= theirs {
                own += group
            } else if theirs >= 0.5 || !own.isEmpty {
                following = group
                break
            }
        }
        if !own.isEmpty, reads(row, as: own) { return nil }
        // Past its own lines (and the 4 px a line may stray over the box), never into the next row's.
        if !own.isEmpty {
            let past = fromTop ? own.map(\.box.maxY).max()! + 4.5 : own.map(\.box.minY).min()! - 4.5
            guard let following else { return past }
            return fromTop ? min(past, following.map(\.box.minY).min()!) : max(past, following.map(\.box.maxY).max()!)
        }
        guard let following else { return nil }
        return fromTop ? following.map(\.box.minY).min()! - 1 : following.map(\.box.maxY).max()! + 1
    }

    /// Vision's `lines` in rows, top to bottom: lines whose heights overlap by a third of the shorter are one row.
    static func visionRows(_ lines: [OCRLine]) -> [[OCRLine]] {
        var rows: [(top: CGFloat, bottom: CGFloat, lines: [OCRLine])] = []
        for line in lines.sorted(by: { $0.box.minY < $1.box.minY }) {
            if let last = rows.last, min(last.bottom, line.box.maxY) - max(last.top, line.box.minY) >= min(last.bottom - last.top, line.box.height) / 3 {
                rows[rows.count - 1] = (last.top, max(last.bottom, line.box.maxY), last.lines + [line])
            } else {
                rows.append((line.box.minY, line.box.maxY, [line]))
            }
        }
        return rows.map(\.lines)
    }

    /// Whether `row` reads as Vision's `lines` do: the same numbers both ways and nine in ten of the characters.
    static func reads(_ row: [String], as lines: [OCRLine]) -> Bool {
        guard !lines.isEmpty else { return false }
        let seen = lines.map(\.text).joined(separator: " "), read = row.joined(separator: " ")
        guard numbers(in: seen).sorted() == numbers(in: read).sorted() else { return false }
        let seenCharacters = characters(of: seen), readCharacters = characters(of: read)
        return share(of: readCharacters, in: seenCharacters) >= 0.9 && share(of: seenCharacters, in: readCharacters) >= 0.9
    }

    /// Mostly (0.6 of it) inside `region`, grown a little: a line Vision boxed tight to the region's edge.
    static func isInside(_ box: CGRect, _ region: CGRect) -> Bool {
        let shared = box.intersection(region.insetBy(dx: -4, dy: -4))
        guard !shared.isNull, box.width > 0, box.height > 0 else { return false }
        return shared.width * shared.height >= box.width * box.height * 0.6
    }

    /// Why `table` shouldn't stand for Vision's `lines` inside it, or nil when it should.
    static func refusal(of table: Table, against lines: [OCRLine]) -> Refusal? {
        guard table.isWhole else { return .cut }
        let rows = table.rows.filter { row in row.contains { !$0.isEmpty } }
        guard rows.count >= 2, rows.contains(where: { $0.count >= 2 }) else { return .small }
        guard !lines.isEmpty else { return .unseen }
        guard !TextAssembler.isCodeListing(lines) else { return .code }
        guard lines.count(where: { $0.isExact }) * 2 < lines.count else { return .appText }
        let seen = lines.map(\.text).joined(separator: " ")
        let read = rows.flatMap { $0 }.joined(separator: " ")
        // A chart's data holds what its labels say, while Vision also read its axis's steps; a table holds what Vision
        // read and no more. A chart's values are what its numbers must bear out: its first column names them ("Q1",
        // "2025"), and a name below the axis may lie outside the region, where its characters stand for little.
        let values = table.kind == .chart ? rows.flatMap { $0.dropFirst() }.joined(separator: " ") : read
        let seenNumbers = numbers(in: seen), readNumbers = numbers(in: values)
        let numbersHold = (readNumbers.isEmpty || share(of: readNumbers, in: seenNumbers) >= 0.8)
            && (table.kind != .table || seenNumbers.isEmpty || share(of: seenNumbers, in: readNumbers) >= 0.8)
        // Where Vision is unsure of what it read (a page photographed blurred or from afar), it misreads digits one by
        // one ("+12.4%" as "412.4%", "41,300" as "4,300"), and its runs of them don't bear out a reading that has them
        // right. Its digits may bear it out in their order instead, nine in ten of them.
        if !numbersHold, !(isUnsure(lines) && digitsHold(values, against: seen, both: table.kind == .table)) { return .numbers }
        let seenCharacters = characters(of: seen), readCharacters = characters(of: read)
        if share(of: readCharacters, in: seenCharacters) < 0.75 { return .characters }
        if table.kind == .table, share(of: seenCharacters, in: readCharacters) < 0.75 { return .characters }
        return nil
    }

    /// `table` without its first row, when it is a chart's and the model made the row up: none of its cells has a digit or
    /// stands among what Vision read there ("Category", "Percentage" over a chart that names neither). The model heads
    /// the rows it reads off a chart with names of its own, which the text mustn't take for the picture's; with them the
    /// chart's characters don't bear out against Vision's. Nil when the chart has no such row, or for a table.
    static func withoutMadeUpHeader(_ table: Table, against lines: [OCRLine]) -> Table? {
        guard table.kind == .chart else { return nil }
        let rows = table.rows.filter { row in row.contains { !$0.isEmpty } }
        guard rows.count >= 3, let first = rows.first else { return nil }
        let seen = String(characters(of: lines.map(\.text).joined(separator: " ")))
        let madeUp = first.allSatisfy { cell in
            let read = String(characters(of: cell))
            return read.isEmpty || (!read.contains(where: \.isNumber) && !seen.contains(read))
        }
        guard madeUp else { return nil }
        return Table(kind: table.kind, box: table.box, rows: Array(rows.dropFirst()), isWhole: table.isWhole, straightBox: table.straightBox)
    }

    /// Whether Vision was unsure of the `lines` it read: their median confidence under 0.4, most of them at its lowest.
    /// Vision gives a line 0.3, 0.5, or 1; the tables and charts on the corpus's screenshots have a median of 0.5 or more
    /// (most of them 1), the steep photograph's blurred table 0.3 (Docs/ocr.md › Photographs of pages). Not the mean: L2
    /// reading the header over again (`SecondReading`), with its own confidence of 0.998, took that page's from 0.37 to 0.42.
    static func isUnsure(_ lines: [OCRLine]) -> Bool {
        let confidences = lines.map { Double($0.confidence) }.sorted()
        guard !confidences.isEmpty else { return false }
        let middle = confidences.count / 2
        let median = confidences.count % 2 == 1 ? confidences[middle] : (confidences[middle - 1] + confidences[middle]) / 2
        return median < 0.4
    }

    /// Whether the digits of `read` are, nine in ten, those of `seen` in the same order; `both` ways, for a table.
    static func digitsHold(_ read: String, against seen: String, both: Bool) -> Bool {
        let seenDigits = Array(seen.filter { $0.isASCII && $0.isNumber }), readDigits = Array(read.filter { $0.isASCII && $0.isNumber })
        let common = Double(commonLength(readDigits, seenDigits))
        if !readDigits.isEmpty, common < Double(readDigits.count) * 0.9 { return false }
        return !both || seenDigits.isEmpty || common >= Double(seenDigits.count) * 0.9
    }

    /// The length of the longest run of `a`'s items found in `b` in the same order, not necessarily side by side.
    static func commonLength<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var current = [0]
            current.reserveCapacity(b.count + 1)
            for (j, y) in b.enumerated() {
                current.append(x == y ? previous[j] + 1 : max(previous[j + 1], current[j]))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// The runs of digits in `text`: "1,240.5" is 1, 240, and 5, as Vision may read the separators otherwise.
    static func numbers(in text: String) -> [String] {
        text.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map(String.init)
    }

    /// The characters of `text` but spaces, widths and case folded.
    static func characters(of text: String) -> [Character] {
        text.compactMap { character in
            character.isWhitespace ? nil : Character(SecondReading.folded(character).lowercased())
        }
    }

    /// How much of `items` (counted with repeats) `other` holds too, from 0 to 1; 1 when there are none.
    static func share<T: Hashable>(of items: [T], in other: [T]) -> Double {
        guard !items.isEmpty else { return 1 }
        var counts: [T: Int] = [:]
        for item in other { counts[item, default: 0] += 1 }
        var found = 0
        for item in items where counts[item, default: 0] > 0 {
            counts[item]! -= 1
            found += 1
        }
        return Double(found) / Double(items.count)
    }
}

/// The VLM's own ways of writing a table and a chart, as rows of cells.
public enum TableText {
    /// OTSL, as PaddleOCR-VL writes a table: `<fcel>` before a cell's text, `<ecel>` an empty cell, `<lcel>`, `<ucel>`,
    /// and `<xcel>` a cell merged with the one to its left, above, or both (empty here: a merged cell appears once, at its
    /// first row and column), `<nl>` the end of a row. Rows are padded to the widest.
    public static func rows(otsl text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<") {
            guard let close = rest[open...].firstIndex(of: ">") else { break }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            let content = rest.prefix { $0 != "<" }
            switch tag {
            case "fcel":
                row.append(unwrapped(content.trimmingCharacters(in: .whitespacesAndNewlines)))
                rest = rest.dropFirst(content.count)
            case "ecel", "lcel", "ucel", "xcel":
                row.append("")
            case "nl":
                rows.append(row)
                row = []
            default:
                // Markup inside a cell (a line break): the text goes on in the cell.
                if !row.isEmpty {
                    let more = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !more.isEmpty { row[row.count - 1] += row[row.count - 1].isEmpty ? more : " " + more }
                    rest = rest.dropFirst(content.count)
                }
            }
        }
        if !row.isEmpty { rows.append(row) }
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    /// A cell's text with the line breaks the model writes inside it (a backslash and an n: a cell drawn on two lines,
    /// "940" over "(est.)", came back as `940\n(est.)`) made spaces. One at the cell's start or end, after a backslash,
    /// or in brackets or quotes is the text's own (a table of escape sequences: `\n`, `(\n)`) and stays.
    static func unwrapped(_ text: String) -> String {
        guard text.contains("\\n") else { return text }
        let characters = Array(text)
        var result = ""
        var index = 0
        while index < characters.count {
            if characters[index] == "\\", index > 0, index + 2 < characters.count, characters[index + 1] == "n",
               !"\\([{\"'`".contains(characters[index - 1]), !")]}\"'`".contains(characters[index + 2]) {
                result += " "
                index += 2
                continue
            }
            result.append(characters[index])
            index += 1
        }
        return result.replacing(/\ {2,}/, with: " ")
    }

    /// A chart's data as PaddleOCR-VL writes it: a line a row, cells apart by " | " (a Markdown table's outer bars and
    /// rule line allowed). Rows are padded to the widest.
    public static func rows(chart text: String) -> [[String]] {
        let rows = text.split(whereSeparator: \.isNewline).compactMap { line -> [String]? in
            var line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("|") { line.removeFirst() }
            if line.hasSuffix("|") { line.removeLast() }
            let cells = line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard !cells.allSatisfy({ $0.isEmpty || $0.allSatisfy { "-:".contains($0) } }) else { return nil }
            return cells
        }
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }
}

extension TextAnalysis {
    /// The analysis with the tables and charts that bear themselves out in place of Vision's lines there (`TableMerge`):
    /// its text assembled again as `assembly` says, and the tables Vision found where they lie replaced by those read
    /// (a chart's data is a table too); and what the merge did. With the `picture`'s bounds, a row its edge cuts through is
    /// left to Vision.
    public func withTables(
        _ read: [TableMerge.Table], in picture: CGRect? = nil, assembly: TextAssembler.Options
    ) -> (analysis: TextAnalysis, merge: TableMerge.Merged) {
        let merge = TableMerge.merged(result.lines, with: read, in: picture)
        guard !merge.taken.isEmpty else { return (self, merge) }
        var analysis = self
        analysis.result.lines = merge.lines
        analysis.result.text = TextAssembler.assemble(merge.lines, options: assembly)
        analysis.tables = TableMerge.tables(tables, after: merge)
        return (analysis, merge)
    }
}
