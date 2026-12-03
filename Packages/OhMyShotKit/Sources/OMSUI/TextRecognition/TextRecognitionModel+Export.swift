import AppKit
import Foundation
import OMSCore
import OMSDesign
import OMSOCR
import OSLog
import UniformTypeIdentifiers

extension TextRecognitionModel {
    /// Rendered translated overlay image when showing an image translation.
    var translatedImage: CGImage? {
        translates ? translation?.image : nil
    }

    var canPinImage: Bool {
        onPinImage != nil || TextRecognitionWindowController.onPinImage != nil
    }

    func copyTranslatedImage() {
        guard let image = translatedImage,
              let png = try? ImageExporter.encoded(image, as: .png, pixelsPerPoint: Double(scale))
        else {
            showNotice(String(localized: "Couldn’t copy the translated image.", bundle: .module))
            return
        }
        PasteboardWriter.write(png: png, image: image, to: pasteboard)
        flashCopied(String(localized: "Translated image copied", bundle: .module))
    }

    func saveTranslatedImage() {
        guard let image = translatedImage else { return }
        let scale = scale
        let directory = settings.exportDirectory
        Task { [weak self] in
            let url = await SavePanel.ask(
                name: String(localized: "Translated Image", bundle: .module),
                types: [.png, .jpeg, .heic],
                directory: directory
            )
            guard let url else { return }
            let format: ImageExporter.Format = switch url.pathExtension.lowercased() {
            case "jpg", "jpeg": .jpeg
            case "heic", "heif": .heic
            default: .png
            }
            do {
                try await ImageExporter.write(image, to: url, format: format, pixelsPerPoint: Double(scale))
                self?.announce(String(localized: "Translated image saved", bundle: .module))
            } catch {
                Log.capture.error("Could not save the translated image: \(error.localizedDescription, privacy: .public)")
                self?.showNotice(String(localized: "Couldn’t save the translated image.", bundle: .module))
            }
        }
    }

    func pinTranslatedImage() {
        guard let image = translatedImage, let pin = onPinImage ?? TextRecognitionWindowController.onPinImage else { return }
        pin(image, scale)
    }

    /// Formats a LaTeX formula with the configured `formulaDelimiter` and copies it to the clipboard.
    /// The row that asked shows the copy; the toolbar's Copy stays for the whole text.
    /// - Returns: whether anything was copied.
    @discardableResult
    func copyFormula(_ latex: String) -> Bool {
        let wrapped = formulaDelimiter().wrap(latex)
        guard !wrapped.isEmpty else { return false }
        write { $0.setString(wrapped, forType: .string) }
        announce(String(localized: "Copied", bundle: .module))
        return true
    }

    /// - Returns: whether anything was copied.
    @discardableResult
    func copyFormulaAsMathML(_ latex: String) -> Bool {
        guard let markup = FormulaMathML.convert(latex) else {
            showNotice(String(localized: "This formula can’t be converted to MathML. You can still copy it as LaTeX.", bundle: .module))
            return false
        }
        write { item in
            if let type = UTType(mimeType: "application/mathml+xml") {
                item.setString(markup, forType: NSPasteboard.PasteboardType(type.identifier))
            }
            item.setString(markup, forType: .string)
        }
        announce(String(localized: "Copied", bundle: .module))
        return true
    }

    /// Returns `text` formatted for clipboard copy, applying `formulaDelimiter` consistently to recognized math lines.
    func formattedTextForCopy() -> String {
        Self.formatFormulas(
            in: text, lines: lines, edited: edited || source != .device,
            delimiter: formulaDelimiter(), lineRanges: lineRanges
        )
    }

    static func formatFormulas(
        in text: String, lines: [OCRLine], edited: Bool, delimiter: FormulaDelimiter,
        lineRanges: [NSRange]? = nil
    ) -> String {
        guard !edited, lines.contains(where: { $0.math != nil }) else { return text }
        if let formatted = formatPureFormulaLines(in: text, lines: lines, delimiter: delimiter) { return formatted }
        guard delimiter != .raw else { return text }
        guard let regex = try? NSRegularExpression(pattern: #"\$\$(.+?)\$\$|\$([^$\n]+?)\$"#) else { return text }
        let ns = text as NSString
        // Only rewrite math delimiters inside recognized math lines, never prose currency like "$5 to $10".
        let mathRanges = recognizedMathRanges(in: text, lines: lines, lineRanges: lineRanges)
        let mathLineTexts = lines.filter { $0.math != nil }.map(\.text)
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var result = ""
        var cursor = 0
        for match in matches {
            let fullText = ns.substring(with: match.range)
            let isRecognizedMath: Bool
            if let mathRanges {
                isRecognizedMath = mathRanges.contains { NSIntersectionRange($0, match.range).length == match.range.length }
            } else {
                isRecognizedMath = mathLineTexts.contains { $0.contains(fullText) }
            }
            guard isRecognizedMath else { continue }
            if match.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            }
            let innerRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            let inner = ns.substring(with: innerRange)
            result += delimiter.wrap(inner)
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    private static func formatPureFormulaLines(in text: String, lines: [OCRLine], delimiter: FormulaDelimiter) -> String? {
        let nonEmpty = text.split(separator: "\n", omittingEmptySubsequences: true)
        let pureFormulaLines = !nonEmpty.isEmpty && lines.allSatisfy { $0.math != nil }
            && nonEmpty.allSatisfy { Self.unwrappedMath(String($0)) != nil }
        guard pureFormulaLines else { return nil }
        return text
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { segment -> String in
                if let inner = Self.unwrappedMath(String(segment)) {
                    return delimiter.wrap(inner)
                }
                return String(segment)
            }
            .joined(separator: "\n")
    }

    private static func recognizedMathRanges(in text: String, lines: [OCRLine], lineRanges: [NSRange]?) -> [NSRange]? {
        if let lineRanges, lineRanges.count == lines.count {
            return zip(lines, lineRanges).compactMap { $0.math != nil ? $1 : nil }
        }
        let segments = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard segments.count == lines.count else { return nil }
        var ranges: [NSRange] = []
        var offset = 0
        for (index, segment) in segments.enumerated() {
            let length = (String(segment) as NSString).length
            if lines[index].math != nil {
                ranges.append(NSRange(location: offset, length: length))
            }
            offset += length + 1
        }
        return ranges
    }

    private static func unwrappedMath(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count >= 4 {
            return String(trimmed.dropFirst(2).dropLast(2))
        }
        if trimmed.hasPrefix("$"), trimmed.hasSuffix("$"), trimmed.count >= 2,
           !trimmed.dropFirst().dropLast().contains("$") {
            return String(trimmed.dropFirst().dropLast())
        }
        if trimmed.hasPrefix(#"\("#), trimmed.hasSuffix(#"\)"#), trimmed.count >= 4 {
            return String(trimmed.dropFirst(2).dropLast(2))
        }
        return nil
    }

    func copyText() {
        guard !text.isEmpty else { return }
        let output = formattedTextForCopy()
        write { $0.setString(output, forType: .string) }
        flashCopied(String(localized: "Copied", bundle: .module))
    }

    func copyTranslation() {
        guard let translation, !translation.outcome.translations.isEmpty else { return }
        write { $0.setString(translation.text, forType: .string) }
        flashCopied(String(localized: "Translation copied", bundle: .module))
    }

    /// What the toolbar's Copy does now: the translation, the table, or the text.
    var canCopy: Bool {
        guard phase == .ready else { return false }
        if translates {
            return translation.map { !$0.outcome.translations.isEmpty } ?? false
        }
        if pane == .table {
            return currentTable != nil
        }
        return !text.isEmpty
    }

    func copyShown() {
        commitPendingTableEdit?()
        if translates {
            copyTranslation()
        } else if pane == .table {
            copyTable()
        } else {
            copyText()
        }
    }

    /// The table as spreadsheets paste it (tab-separated and HTML), with Markdown as its plain text.
    func copyTable() {
        commitPendingTableEdit?()
        guard let table = currentTable else { return }
        write { item in
            item.setString(table.tsv, forType: NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text"))
            item.setString(table.html, forType: .html)
            item.setString(table.markdown, forType: .string)
        }
        flashCopied(String(localized: "Table copied", bundle: .module))
    }

    /// One format of the table, from the buttons under it, which show the copy themselves.
    /// - Returns: whether anything was copied.
    @discardableResult
    func copyTable(as format: TableFormat) -> Bool {
        commitPendingTableEdit?()
        guard let table = currentTable else { return false }
        let output: String = switch format {
        case .markdown: table.markdown
        case .csv: table.csv
        case .tsv: table.tsv
        }
        write { item in
            if format == .tsv {
                item.setString(output, forType: NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text"))
            }
            item.setString(output, forType: .string)
        }
        announce(String(localized: "Table copied", bundle: .module))
        return true
    }

    /// Exports the current table as an RFC-4180 CSV file via `NSSavePanel`.
    func exportTableCSV() {
        commitPendingTableEdit?()
        guard let table = currentTable else { return }
        let csv = table.csv
        let directory = settings.exportDirectory
        Task { [weak self] in
            let url = await SavePanel.ask(
                name: String(localized: "Table", bundle: .module),
                types: [.commaSeparatedText],
                directory: directory
            )
            guard let url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
                self?.announce(String(localized: "Table exported as CSV", bundle: .module))
            } catch {
                Log.capture.error("Could not export table as CSV: \(error.localizedDescription, privacy: .public)")
                self?.showNotice(String(localized: "Couldn’t export the table.", bundle: .module))
            }
        }
    }

    func copy(_ string: String) {
        write { $0.setString(string, forType: .string) }
        announce(String(localized: "Copied", bundle: .module))
    }

    private func write(_ fill: (NSPasteboardItem) -> Void) {
        let item = NSPasteboardItem()
        fill(item)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    private func flashCopied(_ announcement: String) {
        copied = true
        announce(announcement)
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }
}
