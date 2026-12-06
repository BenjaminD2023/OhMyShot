import CoreGraphics
import Foundation

/// Turns recognized lines into the text a person would have typed: code with ASCII punctuation and its
/// indentation, punctuation in the width its language uses, no stray spaces inside Chinese or Japanese.
public enum TextAssembler {
    public struct Options: Sendable {
        /// Joins lines that wrap inside a paragraph, instead of keeping every line break.
        public var joinsWrappedLines: Bool

        public init(joinsWrappedLines: Bool = false) {
            self.joinsWrappedLines = joinsWrappedLines
        }
    }

    /// Assembled text, with where each line ended up in it.
    public struct Assembly: Sendable, Equatable {
        public var text: String
        /// Each line's range in `text`, in UTF-16 units, in the order the lines were given.
        public var lineRanges: [NSRange]
        /// The lines read as a code listing: kept line for line, never joined.
        public var isCode: Bool

        public init(text: String = "", lineRanges: [NSRange] = [], isCode: Bool = false) {
            self.text = text
            self.lineRanges = lineRanges
            self.isCode = isCode
        }
    }

    public static func assemble(_ lines: [OCRLine], options: Options = .init()) -> String {
        assembly(lines, options: options).text
    }

    /// The text, and each line's range in it, worked out while the text is built: the post-processing
    /// removes characters (spaces between CJK, a hyphen at a line break), so ranges cannot be found
    /// afterwards.
    ///
    /// On a page turned in the picture the lines are assembled as they lie on it turned level (`PageSlant`).
    public static func assembly(_ lines: [OCRLine], options: Options = .init()) -> Assembly {
        guard !lines.isEmpty else { return Assembly() }
        let lines = PageSlant.leveled(lines) ?? lines
        let isCode = isCodeListing(lines)
        // In code, a piece on the same row as the line before continues it: Vision sometimes returns one
        // line of code as two pieces side by side. Elsewhere the pieces are the fields of a row (`rowPieces`).
        let continuations: [Int?] = isCode ? rowContinuations(lines) : rowPieces(lines)
        let starts = lines.indices.filter { continuations[$0] == nil }
        var indents = Array(repeating: 0, count: lines.count)
        if isCode {
            for (index, indent) in zip(starts, indentation(starts.map { lines[$0] })) { indents[index] = indent }
        }
        let texts = zip(lines, indents).map { line, indent in
            let text = line.math != nil ? withMath(line.text)
                : line.isExact ? line.text
                : isCode || isCodeLike(line.text) ? asCode(line.text) : asProse(line.text)
            return String(repeating: " ", count: indent) + text
        }
        let guesses = options.joinsWrappedLines && !isCode ? inferredWraps(lines) : []
        let joins: [Join] = lines.indices.map { index in
            guard index + 1 < lines.count else { return .newLine }
            if let spaces = continuations[index + 1] { return .spaces(spaces) }
            guard !guesses.isEmpty, lines[index].math != .display, lines[index + 1].math != .display,
                  !lines[index].isTableRow, !lines[index + 1].isTableRow else { return .newLine }
            return lines[index].wrapsToNextLine ?? guesses[index] ? .wrap : .newLine
        }
        var assembly = build(texts, joins: joins)
        assembly.isCode = isCode
        return assembly
    }

    /// For each line, the spaces that join it to the line before when it continues that line's row (its
    /// middle within half a line of the other's, starting to its right), or nil when it starts a row.
    static func rowContinuations(_ lines: [OCRLine]) -> [Int?] {
        let characterWidth = medianCharacterWidth(lines) ?? 1
        return lines.indices.map { index in
            guard index > 0 else { return nil }
            let previous = lines[index - 1].box
            let box = lines[index].box
            guard abs(box.midY - previous.midY) < min(box.height, previous.height) / 2,
                  box.minX >= previous.maxX - characterWidth else { return nil }
            return max(1, Int(((box.minX - previous.maxX) / characterWidth).rounded()))
        }
    }

    /// Outside code, a space for each line that continues the row of the line before, or nil when it starts a row.
    /// Vision returns a row field by field (the columns of `ls -l`, a table's cells, a setting's label and its
    /// value), and a field a line loses which fields belonged together. One space whatever the gap: spaces counted
    /// from the gap put a window's width of them between a label and its value. A table's row and a formula are
    /// whole already, and vertical text has no rows.
    ///
    /// Captions under a row of pictures share a row as well, and each belongs to its picture. There the text above
    /// and below is a picture away, so pieces are joined only where text is stacked as lines are, another line
    /// within three line heights above or below them, or where the row is all the text there is (one row of a
    /// listing, captured alone).
    ///
    /// Two columns of a few lines each come here row by row as well (`ReadingOrder` looks for columns from five lines
    /// up), and the lines of two columns are not one line. Pieces that both read as running text (`isRunningText`),
    /// further apart than a line is tall, stay apart where a row within three line heights is apart at the same
    /// place: two blocks of text. One such row with no other like it is a label and its value ("Allow accessories to
    /// connect", "Ask for New Accessories"), and one line. Closer, two pieces are one line Vision returned in two.
    static func rowPieces(_ lines: [OCRLine]) -> [Int?] {
        let continuations = rowContinuations(lines)
        let isOneRow = continuations.dropFirst().allSatisfy { $0 != nil }
        // Where a piece and the one before it both read as running text, further apart than a line is tall: the row
        // they make and the gap between them.
        let breaks: [(row: CGRect, gap: ClosedRange<CGFloat>)?] = lines.indices.map { index in
            guard continuations[index] != nil else { return nil }
            let line = lines[index].box, previous = lines[index - 1].box
            let row = previous.union(line)
            guard line.minX - previous.maxX > row.height, isRunningText(lines[index - 1].text), isRunningText(lines[index].text) else { return nil }
            return (row, previous.maxX...line.minX)
        }
        return lines.indices.map { index in
            guard continuations[index] != nil else { return nil }
            let line = lines[index], previous = lines[index - 1]
            guard !line.isTableRow, !previous.isTableRow, line.math == nil, previous.math == nil,
                  !ReadingOrder.isVertical(line), !ReadingOrder.isVertical(previous) else { return nil }
            let row = previous.box.union(line.box)
            let isBetweenBlocks = breaks[index].map { apart in
                breaks.indices.contains { other in
                    guard other != index, let its = breaks[other] else { return false }
                    return max(its.row.minY - row.maxY, row.minY - its.row.maxY) < row.height * 3 && its.gap.overlaps(apart.gap)
                }
            } ?? false
            if isBetweenBlocks { return nil }
            let isStacked = lines.contains { other in
                let gap = max(other.box.minY - row.maxY, row.minY - other.box.maxY)
                return gap > -row.height / 2 && gap < row.height * 3 && other.box.maxX > row.minX && other.box.minX < row.maxX
            }
            return isOneRow || isStacked ? 1 : nil
        }
    }

    /// Whether a piece of a row reads as running text rather than as a field or two: four words or more that are three
    /// in four of what it holds, or eight characters of Chinese or Japanese. "384 Nov 12 09:41 Assets" holds two words,
    /// and "Built-in Liquid Retina XDR" three.
    static func isRunningText(_ text: String) -> Bool {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        let words = tokens.count { token in
            let word = token.trimmingCharacters(in: .punctuationCharacters)
            return !word.isEmpty && word.allSatisfy(\.isLetter)
        }
        return words >= 4 && words * 4 >= tokens.count * 3 || text.count(where: Script.isCJK) >= 8
    }

    private static func medianCharacterWidth(_ lines: [OCRLine]) -> CGFloat? {
        let widths = lines
            .filter { !Script.containsCJK($0.text) && $0.text.count >= 4 }
            .map { $0.box.width / CGFloat($0.text.count) }
            .sorted()
        return widths.isEmpty ? nil : widths[widths.count / 2]
    }

    // MARK: Code

    /// A screenshot of code: most of its lines read as code. A formula's LaTeX is no code: only the text around it
    /// counts; nor is a table's row.
    static func isCodeListing(_ lines: [OCRLine]) -> Bool {
        let lines = lines.filter { !$0.isTableRow }
        let codeLines = lines.filter { isCodeLike(withoutMath($0)) }.count
        return lines.count >= 2 && Double(codeLines) >= Double(lines.count) * 0.4
    }

    /// A formula in a line's text, as `FormulaMerge` writes it.
    nonisolated(unsafe) static let mathSpan = /\$\$[^$]+\$\$|\$[^$]+\$/

    /// The line's text, each formula it holds a space.
    static func withoutMath(_ line: OCRLine) -> String {
        line.math == nil ? line.text : line.text.replacing(mathSpan, with: " ")
    }

    /// A line holding formulas: the text around them as prose, the LaTeX as it is.
    static func withMath(_ text: String) -> String {
        var result = ""
        var rest = text[...]
        while let span = rest.firstMatch(of: mathSpan) {
            result += asProse(String(rest[..<span.range.lowerBound])) + span.output
            rest = rest[span.range.upperBound...]
        }
        return result + asProse(String(rest))
    }

    /// Lines of YAML: a key and its value, the key looking like code (lowercase, or with _ . -); a key alone; an entry
    /// of a sequence, "- key: value".
    static let yaml = [
        #"^([a-z_][\w.-]*|[A-Za-z_]\w*[_.-][\w.-]*):(\s|$)"#,
        #"^[A-Za-z_][\w.-]*:$"#,
        #"^-\s+[A-Za-z_][\w.-]*:"#,
    ]

    static func isCodeLike(_ text: String) -> Bool {
        let trimmed = String(text.trimmingCharacters(in: .whitespaces).map { Punctuation.halfWidth[$0] ?? $0 })
        guard !trimmed.isEmpty else { return false }
        // A lone bracket is a line of code; comment lines belong to their code, even in Chinese.
        if trimmed.count <= 2, trimmed.allSatisfy({ "{}[]()".contains($0) }) { return true }
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") { return true }
        let ascii = Double(trimmed.filter(\.isASCII).count) / Double(trimmed.count)
        guard ascii > 0.8 else { return false }
        var score = ["{", "}", "[", "]", ";", "=", "->", "=>", "::", "()", "&&", "||", "</", "/>"].filter { trimmed.contains($0) }.count
        let patterns: [(String, Int)] = [
            (#"^(func|let|var|const|if|else|for|while|return|guard|def|class|struct|enum|import|from|public|private|static|switch|case|try|catch|fn|pub|package|#include)\b"#, 2),
            (#"\w\("#, 1),
            // key: value, as in YAML, when the key looks like code (lowercase, or with _ . -) or stands
            // alone; a capitalized label with a value ("Phone: +1 …") is as likely prose and counts half,
            // so a contact card is not a code listing, while "Type: AWS::S3::Bucket" still is.
            (#"^[A-Z]\w*:\s"#, 1),
        ] + yaml.map { ($0, 2) }
        for (pattern, weight) in patterns where trimmed.range(of: pattern, options: .regularExpression) != nil {
            score += weight
        }
        return score >= 2
    }

    /// Code punctuation back to ASCII, except next to CJK, as in a Chinese comment.
    static func asCode(_ text: String) -> String {
        let characters = Array(text)
        return String(characters.indices.map { index -> Character in
            let character = characters[index]
            guard let ascii = Punctuation.halfWidth[character] else { return character }
            let previous = index > 0 ? characters[index - 1] : nil
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if previous.map(Script.isCJK) == true || next.map(Script.isCJK) == true { return character }
            return ascii
        })
    }

    /// Leading spaces for each line of a code listing, rebuilt from where each line starts and the width
    /// of a character, then snapped to steps of 4 or 2 when every line allows it.
    static func indentation(_ lines: [OCRLine]) -> [Int] {
        guard let characterWidth = medianCharacterWidth(lines) else { return Array(repeating: 0, count: lines.count) }
        let left = lines.map(\.box.minX).min() ?? 0
        let raw = lines.map { max(0, Int((($0.box.minX - left) / characterWidth).rounded())) }
        for step in [4, 2] where raw.allSatisfy({ abs($0 - Int((Double($0) / Double(step)).rounded()) * step) <= 1 }) {
            return raw.map { Int((Double($0) / Double(step)).rounded()) * step }
        }
        return raw
    }

    // MARK: Prose

    /// Punctuation in the width its language uses, and no spaces between Chinese or Japanese characters.
    ///
    /// A line that is mostly Latin (each CJK character counted as two letters, about a word) is written
    /// with half-width punctuation, except between two CJK characters: "Last file: 设计稿.png". In a
    /// mostly CJK line, half-width marks between two CJK characters become full-width, and full-width
    /// ones stay. "。" is never changed in a line with CJK: unlike a colon or a bracket, it looks nothing
    /// like its half-width twin, so Vision reports what the image shows. Korean keeps its spaces: it
    /// separates words with them.
    static func asProse(_ text: String) -> String {
        var characters = Array(text)
        let hasCJK = characters.contains(where: Script.isCJK)
        let mostlyLatin = characters.filter(Script.isLatinOrDigit).count > characters.filter(Script.isCJK).count * 2
        // Only the nearest letter/digit's script matters. Read it once in each direction instead of
        // rescanning a long run of punctuation and whitespace for every character in that run.
        var nextIsSquare = Array(repeating: false, count: characters.count)
        var nearestIsSquare = false
        for index in characters.indices.reversed() {
            nextIsSquare[index] = nearestIsSquare
            let character = characters[index]
            if character.isLetter || character.isNumber { nearestIsSquare = Script.isHanOrKana(character) }
        }
        var previousIsSquare = false
        for index in characters.indices {
            let character = characters[index]
            let betweenCJK = previousIsSquare && nextIsSquare[index]
            if character.isLetter || character.isNumber { previousIsSquare = Script.isHanOrKana(character) }
            if mostlyLatin {
                if let half = Punctuation.halfWidth[character], !betweenCJK, !(character == "。" && hasCJK) {
                    characters[index] = half
                }
            } else if let full = Punctuation.fullWidth[character], betweenCJK {
                characters[index] = full
            }
        }
        var result: [Character] = []
        for (index, character) in characters.enumerated() {
            if character == " ", let last = result.last, Script.isHanOrKana(last), index + 1 < characters.count, Script.isHanOrKana(characters[index + 1]) {
                continue
            }
            result.append(character)
        }
        return String(result)
    }

    // MARK: Paragraphs

    /// Whether each line runs on into the next, judged from the layout, for engines that do not say
    /// (Vision's line recognizer never does). A line wraps when it reaches across nearly its whole
    /// paragraph, does not end a sentence, and the next line starts at the same left edge without extra
    /// space between them; an indented next line starts a new paragraph.
    ///
    /// A list item (`items`, from `Bullets`: a bullet read at the line's start or seen just left of it) always starts
    /// a paragraph of its own, and its text may run on into lines indented under it, past the bullet: up to three line
    /// heights right of the item's left edge, never more than one left of the line before.
    static func inferredWraps(_ lines: [OCRLine], items: [Bool]? = nil) -> [Bool] {
        guard lines.count > 1 else { return lines.map { _ in false } }
        let items = items ?? Bullets.items(lines)
        let heights = lines.map(\.box.height).sorted()
        let lineHeight = heights[heights.count / 2]
        let enders: Set<Character> = ["。", "！", "？", ".", "!", "?", "：", ":", "；", ";", "…"]
        let closers: Set<Character> = ["”", "」", "』", "\"", "'", ")", "）"]
        // The left edge of the list item a line belongs to, as the lines are gone through.
        var itemLeft: CGFloat?
        return lines.indices.map { index in
            if items[index] { itemLeft = lines[index].box.minX }
            let wraps = wraps(index)
            if !wraps { itemLeft = nil }
            return wraps
        }

        func wraps(_ index: Int) -> Bool {
            guard index + 1 < lines.count, !items[index + 1] else { return false }
            let line = lines[index]
            let next = lines[index + 1]
            let sameLeft = abs(next.box.minX - line.box.minX) < lineHeight * 0.8
            let hanging = itemLeft.map { left in
                next.box.minX > left - lineHeight * 0.8 && next.box.minX <= left + lineHeight * 3 && next.box.minX >= line.box.minX - lineHeight
            } ?? false
            let gap = next.box.minY - line.box.maxY
            guard sameLeft || hanging, gap >= -lineHeight * 0.3, gap < lineHeight * 0.9 else { return false }
            // The paragraph's right edge: the widest of the neighboring lines that share this left edge (a table's rows,
            // boxed across the whole table, aren't the paragraph's).
            let neighbors = (max(0, index - 3)..<min(lines.count, index + 4))
                .filter { abs(lines[$0].box.minX - line.box.minX) < lineHeight * 0.8 && !lines[$0].isTableRow }
            let rightEdge = neighbors.map { lines[$0].box.maxX }.max() ?? line.box.maxX
            let width = rightEdge - line.box.minX
            guard width > 0, line.box.maxX - line.box.minX >= width * 0.85 else { return false }
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            var last = trimmed.last
            if let character = last, closers.contains(character) { last = trimmed.dropLast().last }
            return !(last.map(enders.contains) ?? true)
        }
    }

    /// Joins each line that wraps onto the next: nothing between CJK, a space between words, and a word
    /// broken with a hyphen put back together.
    static func joinWrapped(_ texts: [String], wraps: [Bool]) -> String {
        build(texts, joins: wraps.map { $0 ? .wrap : .newLine }).text
    }

    /// What comes between a line and the next.
    private enum Join {
        case newLine
        /// The line wraps onto the next.
        case wrap
        /// The next continues this line's row, this many spaces along.
        case spaces(Int)
    }

    private static func build(_ texts: [String], joins: [Join]) -> Assembly {
        let output = NSMutableString()
        var ranges: [NSRange] = []
        for (index, text) in texts.enumerated() {
            ranges.append(NSRange(location: output.length, length: (text as NSString).length))
            output.append(text)
            guard index + 1 < texts.count else { break }
            switch joins[index] {
            case .newLine:
                output.append("\n")
                continue
            case .spaces(let count):
                output.append(String(repeating: " ", count: count))
                continue
            case .wrap:
                break
            }
            let next = texts[index + 1]
            if output.hasSuffix("-"), let first = next.first, first.isLowercase {
                output.deleteCharacters(in: NSRange(location: output.length - 1, length: 1))
                ranges[index].length = max(0, ranges[index].length - 1)
            } else if let last = (output as String).last, let first = next.first, !(Script.isCJK(last) || Script.isCJK(first)) {
                output.append(" ")
            }
        }
        return Assembly(text: output as String, lineRanges: ranges)
    }
}
