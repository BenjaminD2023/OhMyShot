import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
@testable import OMSOCR
@testable import OMSUI
import Testing
import SwiftUI

@MainActor
struct SettingsAndTextUIAuditTests {
    private actor CloudReader {
        private(set) var calls = 0

        func read() -> CloudReading {
            calls += 1
            return .init(text: "Network result", model: "example", isComplete: true)
        }
    }

    private final class Document {
        let suite = "TextUIAudit-\(UUID())"
        let defaults: UserDefaults
        let pasteboard = NSPasteboard.withUniqueName()
        let reader = CloudReader()
        let settings: SettingsStore
        let model: TextRecognitionModel

        init(automaticCloud: Bool = false) throws {
            defaults = try #require(UserDefaults(suiteName: suite))
            settings = SettingsStore(defaults: defaults)
            let store = CloudModelStore(defaults: defaults, secrets: InMemorySecretStore())
            store.choose(.anthropic)
            try store.setKey("fixture")
            store.readsInPanel = automaticCloud
            let reader = reader
            model = TextRecognitionModel(
                settings: settings, translator: Translator(),
                cloud: .init(store: store) { _, _, _ in await reader.read() }, pasteboard: pasteboard
            )
        }

        isolated deinit {
            pasteboard.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
        }
    }

    private static func image() throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    private static func analysis(_ text: String, tables: [OCRTable] = []) -> @Sendable (CGImage) async throws -> TextAnalysis {
        let line = OCRLine(text: text, box: CGRect(x: 10, y: 10, width: 80, height: 12), confidence: 1)
        return { _ in TextAnalysis(result: .init(lines: [line], text: text, duration: .zero), tables: tables, codes: []) }
    }

    private func until(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    @Test func cancelledReplacementCannotSeedAnUnrelatedImage() async throws {
        let doc = try Document()
        let first = try Self.image()
        let rejected = try Self.image()
        let unrelated = try Self.image()
        let seed = CloudReading(text: "Only for the second image", model: "example", isComplete: true)
        doc.model.load(image: first, scale: 2, analyze: Self.analysis("First"))
        try await until { doc.model.phase == .ready }
        doc.model.textEdited("Unsaved")
        doc.model.confirmDiscardEdits = { false }
        #expect(!doc.model.load(image: rejected, scale: 2, analyze: Self.analysis("Second"), seededCloudReading: seed))
        #expect(doc.model.image === first && doc.model.text == "Unsaved" && doc.model.cloud == .idle)
        doc.model.confirmDiscardEdits = { true }
        doc.model.load(image: unrelated, scale: 2, analyze: Self.analysis("Third"))
        try await until { doc.model.text == "Third" }
        #expect(doc.model.source == .device && doc.model.cloud == .idle)
        doc.model.load(image: rejected, scale: 2, analyze: Self.analysis("Second"), seededCloudReading: seed)
        #expect(doc.model.source == .cloud && doc.model.text == seed.text)
        #expect(await doc.reader.calls == 0)
    }

    @Test func importErrorsLeaveTextTablesAndTheOriginalImageIntact() async throws {
        let doc = try Document()
        let image = try Self.image()
        let grid = OCRTable(rows: [["Year", "Value"], ["2026", "5"]])
        doc.model.load(image: image, scale: 2, analyze: Self.analysis("Text", tables: [grid]))
        try await until { doc.model.phase == .ready }
        doc.model.textEdited("Hand edited")
        doc.model.updateTableCell(row: 1, column: 1, value: "9")
        doc.model.pane = .table
        let revision = doc.model.revision
        doc.model.confirmDiscardEdits = { Issue.record("A failed import shouldn't prompt to discard edits"); return true }

        #expect(!doc.model.pasteImage(from: doc.pasteboard))
        #expect(doc.model.notice != nil)
        doc.model.notice = nil
        #expect(!doc.model.openDroppedFile(at: URL(filePath: "/not-an-image.txt")))
        #expect(doc.model.notice != nil)
        doc.model.notice = nil
        doc.model.openDroppedImageData(Data([1, 2, 3]), source: "Drop")
        try await until { doc.model.notice != nil }
        doc.model.notice = nil
        doc.pasteboard.setData(Data([1, 2, 3]), forType: .png)
        #expect(doc.model.pasteImage(from: doc.pasteboard))
        try await until { doc.model.notice != nil }
        #expect(doc.model.image === image && doc.model.phase == .ready && doc.model.pane == .table)
        #expect(doc.model.edited && doc.model.tableEdited && doc.model.revision == revision)
        #expect(doc.model.text == "Hand edited" && doc.model.currentTable?.rows[1][1] == "9")
        doc.model.unload()
        doc.model.fail(.unreadableFile)
        guard case .failed(_, _, canRetry: false) = doc.model.phase else { Issue.record("An initial failed import needs a full empty state"); return }
        #expect(doc.model.image == nil && doc.model.notice == nil)
    }

    @Test func automationImageAndItsTransformsOnlyReadInCloudAfterAnExplicitClick() async throws {
        let doc = try Document(automaticCloud: true)
        doc.model.freshAnalyzer = { Self.analysis("Transformed") }
        doc.model.load(image: try Self.image(), scale: 2, analyze: Self.analysis("Local"), allowsCloud: false)
        try await until { doc.model.phase == .ready }
        #expect(!doc.model.allowsCloud && !doc.model.readsInCloud)
        doc.model.cropImage(to: CGRect(x: 8, y: 8, width: 80, height: 60))
        try await until { doc.model.phase == .ready && doc.model.isCropped }
        doc.model.restoreFullImage()
        try await until { doc.model.phase == .ready && !doc.model.isCropped }
        doc.model.rotateImage(clockwise: true)
        try await until { doc.model.phase == .ready }
        #expect(!doc.model.allowsCloud && !doc.model.readsInCloud)
        #expect(await doc.reader.calls == 0)
        doc.model.readsInCloud = true
        try await until { doc.model.source == .cloud }
        #expect(await doc.reader.calls == 1)
        doc.model.load(image: try Self.image(), scale: 2, analyze: Self.analysis("Interactive"))
        try await until { doc.model.source == .cloud }
        #expect(doc.model.allowsCloud && doc.model.readsInCloud)
        #expect(await doc.reader.calls == 2)
    }

    @Test func structuredHandoffKeepsChartExportFormulaCopyAndUncollapsedTranslationLines() async throws {
        let doc = try Document()
        let formula = FormulaMerge.Formula(kind: .display, box: CGRect(x: 5, y: 4, width: 70, height: 20), latex: #"x^2"#)
        let math = OCRLine(text: "$$x^2$$", box: formula.box, confidence: 1, math: .display)
        let heading = OCRLine(text: "Region Q1", box: CGRect(x: 10, y: 40, width: 200, height: 20), confidence: 1)
        let value = OCRLine(text: "North 100", box: CGRect(x: 10, y: 70, width: 200, height: 20), confidence: 1)
        let original = [math, heading, value]
        let chart = TableMerge.Table(kind: .chart, box: CGRect(x: 8, y: 36, width: 210, height: 58),
                                     rows: [["Region", "Q1"], ["North", "100"]], isWhole: true)
        let merge = TableMerge.merged(original, with: [chart])
        try #require(merge.taken == [0])
        let overlapped = OCRTable(rows: [["North 100"]], cellBoxes: [[value.box]])
        let separate = OCRTable(rows: [["Count", "2"]], cellBoxes: [[CGRect(x: 260, y: 100, width: 40, height: 20)]])
        let result = TextAnalysis(result: .init(lines: merge.lines, text: "", duration: .zero), tables: [], codes: [])
        let pack = TextRecognitionWindowController.Elements(
            read: { _, _ in Issue.record("A seeded chart must not restart the pack"); return .init() },
            merge: { lines, _, _ in lines }
        )
        doc.model.load(
            image: try Self.image(), scale: 2, analyze: { _ in result }, elements: pack,
            secondReadingRefiner: { _, lines in Issue.record("A late refiner would flatten the seed"); return lines },
            recognizedElements: .init(formulas: [formula], visionTables: [overlapped, separate], tableMerge: merge, translationLines: original)
        )
        try await until { doc.model.phase == .ready }
        #expect(doc.model.formulas == [formula])
        #expect(doc.model.lines == merge.lines && doc.model.translationLines == original)
        #expect(doc.model.tables == [separate, OCRTable(rows: chart.rows)])
        doc.model.tableIndex = 1
        doc.model.copyTable(as: .csv)
        #expect(doc.pasteboard.string(forType: .string) == "Region,Q1\r\nNorth,100")
        doc.settings.formulaDelimiter = .inlineParen
        doc.model.copyFormula(formula.latex)
        #expect(doc.pasteboard.string(forType: .string) == #"\(x^2\)"#)
    }

    @Test func rereadRebuildsLanguagesAndPacksOnBothSuccessfulAndFailedLocalCaptures() async throws {
        let doc = try Document(automaticCloud: true)
        let image = try Self.image()
        var packChecks = 0
        var refinerChecks = 0
        doc.model.freshAnalyzer = { Self.analysis(doc.settings.ocrLanguages.joined(separator: ", ")) }
        defer { doc.model.freshAnalyzer = nil }
        doc.model.freshElements = { packChecks += 1; return nil }
        doc.model.freshSecondReadingRefiner = { refinerChecks += 1; return nil }
        doc.model.load(image: image, scale: 2, analyze: Self.analysis("Cached Capture Text"), allowsCloud: false)
        try await until { doc.model.phase == .ready }
        doc.settings.ocrLanguages = ["de-DE"]
        doc.model.rereadOnThisMac()
        try await until { doc.model.text == "de-DE" }
        doc.model.load(image: image, scale: 2, analyze: { _ in throw OCRError.timedOut }, allowsCloud: false)
        try await until { if case .failed = doc.model.phase { return true }; return false }
        doc.settings.ocrLanguages = ["fr-FR"]
        doc.model.rereadOnThisMac()
        try await until { doc.model.phase == .ready && doc.model.text == "fr-FR" }
        #expect(packChecks == 2 && refinerChecks == 2 && doc.model.image === image)
        #expect(await doc.reader.calls == 0)
        doc.model.load(image: image, scale: 2, analyze: Self.analysis("Another image"))
        try await until { doc.model.source == .cloud }
        doc.model.rereadOnThisMac()
        try await until { doc.model.text == "fr-FR" }
        #expect(await doc.reader.calls == 1)
    }

    @Test func handwritingIsExplicitLocalAndNeverOverwritesEditsOnFailureOrCancellation() async throws {
        let doc = try Document(automaticCloud: true)
        doc.model.localHandwritingReader = { _ in "Dear Sam,\nThank you." }
        doc.model.load(image: try Self.image(), scale: 2, analyze: Self.analysis("Vision"), allowsCloud: false)
        try await until { doc.model.phase == .ready }
        #expect(doc.model.text == "Vision")
        doc.model.textEdited("Keep my edits")
        doc.model.confirmDiscardEdits = { false }
        doc.model.readHandwritingOnThisMac()
        try await until { !doc.model.isReadingHandwriting }
        #expect(doc.model.edited && doc.model.text == "Keep my edits")
        doc.model.localHandwritingReader = { _ in throw OCRError.timedOut }
        doc.model.readHandwritingOnThisMac()
        try await until { doc.model.notice != nil }
        #expect(doc.model.edited && doc.model.text == "Keep my edits")
        doc.model.confirmDiscardEdits = { true }
        doc.model.localHandwritingReader = { _ in "Dear Sam,\nThank you." }
        doc.model.readHandwritingOnThisMac()
        try await until { doc.model.source == .handwriting }
        #expect(doc.model.displayedLineCount == 2 && !doc.model.edited)
        doc.model.copyText()
        #expect(doc.pasteboard.string(forType: .string) == "Dear Sam,\nThank you.")
        #expect(await doc.reader.calls == 0)
        doc.model.load(image: try Self.image(), scale: 1, analyze: Self.analysis("Other"), allowsCloud: false)
        try await until { doc.model.text == "Other" }
        #expect(doc.model.source == .device)
    }

    @Test func keyboardEntryHandsFocusToTheTableEditorAndReturnCommits() async throws {
        let doc = try Document()
        let table = OCRTable(rows: [["City", "Total"], ["London", "10"]])
        doc.model.load(image: try Self.image(), scale: 1, analyze: Self.analysis("Report", tables: [table]))
        try await until { doc.model.phase == .ready }
        let host = NSHostingController(rootView: TablePreview(model: doc.model, table: table))
        let panel = NSPanel(contentRect: CGRect(x: 40, y: 40, width: 480, height: 300), styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.contentViewController = host
        panel.setContentSize(CGSize(width: 480, height: 300))
        panel.orderBack(nil)
        defer { panel.close() }

        func key(_ code: UInt16, _ characters: String) async throws {
            try await Task.sleep(for: .milliseconds(100))
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
                panel.sendEvent(event)
            }
        }
        host.view.layoutSubtreeIfNeeded()
        try await until { host.view.nextValidKeyView != nil }
        panel.makeFirstResponder(nil)
        panel.selectNextKeyView(nil)
        try await until { panel.firstResponder != nil && panel.firstResponder !== panel }
        try await key(120, String(UnicodeScalar(NSF2FunctionKey)!))
        try await until { panel.firstResponder is NSTextView }
        let editor = try #require(panel.firstResponder as? NSTextView)
        #expect(editor.string == "City")
        editor.insertText("Region", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try await key(36, "\r")
        try await until { doc.model.currentTable?.rows[0][0] == "Region" && !(panel.firstResponder is NSTextView) }
        try await key(36, "\r")
        try await until { panel.firstResponder is NSTextView }
        try await key(53, "\u{1b}")
        try await until { !(panel.firstResponder is NSTextView) }
        #expect(doc.model.currentTable?.rows[0][0] == "Region")
    }

    @Test func mathMLContainsRealMathNodesAndUnsupportedInputLeavesTheClipboardAlone() throws {
        let doc = try Document()
        doc.model.copyFormulaAsMathML(#"$$\frac{x_i^2}{\sqrt[3]{\pi}} < \text{a & b}$$"#)
        let markup = try #require(doc.pasteboard.string(forType: .string))
        let xml = try XMLDocument(xmlString: markup)
        #expect(xml.rootElement()?.uri == "http://www.w3.org/1998/Math/MathML")
        #expect(markup.contains("<mfrac><msubsup><mi>x</mi><mi>i</mi><mn>2</mn></msubsup><mroot><mi>π</mi><mn>3</mn></mroot></mfrac>"))
        #expect(markup.contains("<mo>&lt;</mo><mtext>a &amp; b</mtext>"))
        let change = doc.pasteboard.changeCount
        doc.model.copyFormulaAsMathML(#"\unknown{x}"#)
        #expect(doc.model.notice != nil && doc.pasteboard.changeCount == change)
        #expect(FormulaMathML.convert(#"\frac{x}{"#) == nil)
        #expect(FormulaMathML.convert("x^2^3") == nil)
    }

    @Test func lensUsesLargestOverlapAndKeepsTheImageExactWhileControlsAvoidTheNotchAndDock() throws {
        let tall = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let short = CGRect(x: 1000, y: 100, width: 800, height: 650)
        let visible = CGRect(x: 1010, y: 135, width: 776, height: 615)
        let safe = LensLayout.controlBounds(frame: short, visible: visible, safeTop: 32)
        #expect(safe.maxY == 718 && safe.minY == visible.minY)
        let spansDisplays = CGRect(x: 962.5, y: 101.5, width: 746, height: 898)
        #expect(LensLayout.displayIndex(for: spansDisplays, frames: [tall, short]) == 1)
        #expect(LensLayout.displayIndex(for: .init(x: 2800, y: 100, width: 10, height: 10), frames: [tall, short]) == nil)
        for area in [spansDisplays, CGRect(x: 1730.5, y: 677.5, width: 90, height: 65), CGRect(x: 987.5, y: 130, width: 170, height: 45)] {
            expectLensLayout(for: area, in: safe)
        }
    }

    private func expectLensLayout(for area: CGRect, in safe: CGRect) {
        let layout = LensLayout(lens: area, screen: safe, extraControlWidth: 84)
        let globalControls = layout.buttons.offsetBy(dx: layout.window.minX, dy: layout.window.minY)
        #expect(safe.contains(globalControls))
        #expect(layout.window.contains(area))
        #expect(layout.window.contains(globalControls))
        #expect(layout.lens.offsetBy(dx: layout.window.minX, dy: layout.window.minY) == area)
    }

    @Test func emptyDestinationSearchLandsOnAddDestinationWithoutHidingOtherScreenshotActions() {
        let hidden: Set<String> = ["Upload"]
        let matches = SettingsTab.found(" Upload ", hiding: hidden)
        #expect(matches.first?.tab == .sharing && matches.first?.rows == ["Add Destination"])
        #expect(SettingsTab.sharing.row(matching: "upload", hiding: hidden) == "Destinations")
        #expect(SettingsTab.screenshots.matches("Upload", hiding: hidden) == nil)
        #expect(SettingsTab.screenshots.row(matching: "Quick Access", hiding: hidden) == "After screenshot")
        #expect(SettingsTab.screenshots.matches("Upload") == ["Upload"])
    }

    @Test func recordingAConflictingShortcutDoesNotChangeEitherLiveAssignment() async throws {
        let doc = try Document()
        let existing = CustomCaptureShortcut(name: "Edited capture")
        let other = CustomCaptureShortcut(name: "Conflict owner")
        let oldKey = KeyboardShortcuts.Shortcut(.p, modifiers: [.control, .command, .option])
        let newKey = KeyboardShortcuts.Shortcut(.q, modifiers: [.control, .command, .option])
        KeyboardShortcuts.setShortcut(oldKey, for: existing.keyboardShortcutName)
        KeyboardShortcuts.setShortcut(newKey, for: other.keyboardShortcutName)
        defer {
            KeyboardShortcuts.setShortcut(nil, for: existing.keyboardShortcutName)
            KeyboardShortcuts.setShortcut(nil, for: other.keyboardShortcutName)
        }
        let store = CustomCaptureShortcutStore(defaults: doc.defaults)
        store.save(existing)
        store.save(other)
        let host = NSHostingController(rootView: CustomCaptureShortcutEditor(
            initial: existing, isNew: false, settings: doc.settings, store: store, hasDestination: false,
            backgrounds: .init(presets: { [] }, automatic: { nil }, setAutomatic: { _ in }),
            onSaved: { _, _ in Issue.record("Nothing was saved") }, close: {}
        ))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.setContentSize(CGSize(width: 540, height: 590))
        host.view.layoutSubtreeIfNeeded()
        func recorder(in view: NSView) -> KeyboardShortcuts.RecorderCocoa? {
            (view as? KeyboardShortcuts.RecorderCocoa) ?? view.subviews.lazy.compactMap { recorder(in: $0) }.first
        }
        let control = try #require(recorder(in: host.view))
        #expect(control.shortcut == oldKey)
        control.shortcut = newKey
        #expect(KeyboardShortcuts.getShortcut(for: existing.keyboardShortcutName) == oldKey)
        #expect(KeyboardShortcuts.getShortcut(for: other.keyboardShortcutName) == newKey)
    }

    @Test func launcherSubmenusSetTheSameNativeBadgeForSavedPresetsAndNestedEntries() throws {
        let preset = CustomCaptureShortcut(name: "A saved preset")
        let key = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .shift, .option])
        KeyboardShortcuts.setShortcut(key, for: preset.keyboardShortcutName)
        defer { KeyboardShortcuts.setShortcut(nil, for: preset.keyboardShortcutName) }
        let command = StatusItemController.Entry(title: preset.name, shortcutName: preset.keyboardShortcutName, perform: {})
        let group = StatusItemController.Entry(title: "Nested") { [command] }
        let parent = StatusItemController.Entry(title: "Presets") { [command, group] }
        let controller = StatusItemController(captureEntries: [parent], openSettings: {}, editShortcut: { _ in }, quit: {})
        let menu = try #require(controller.launcherMenu(for: parent))
        let expected = NSMenuItem()
        expected.setShortcut(key)
        let direct = try #require(menu.items.first)
        #expect(!direct.keyEquivalent.isEmpty)
        expectSameShortcut(on: direct, as: expected)
        let nestedMenu = try #require(menu.items.last?.submenu)
        nestedMenu.delegate?.menuNeedsUpdate?(nestedMenu)
        let nested = try #require(nestedMenu.items.first)
        expectSameShortcut(on: nested, as: direct)
    }

    private func expectSameShortcut(on item: NSMenuItem, as other: NSMenuItem) {
        #expect(item.keyEquivalent == other.keyEquivalent)
        #expect(item.keyEquivalentModifierMask == other.keyEquivalentModifierMask)
    }

    @Test func programmaticHighlightCancellationIsSilentAndIdempotentEvenDuringFade() {
        let highlight = TextSelectionHighlight()
        var callbacks = 0
        highlight.onCancel = { callbacks += 1 }
        let area = CGRect(x: -300, y: -300, width: 80, height: 24)
        highlight.show(area, status: "Reading")
        highlight.cancel()
        highlight.cancel()
        #expect(!highlight.takesEscape && highlight.currentStatus == nil && callbacks == 0)
        highlight.show(area)
        highlight.finish(copied: "Read", announces: false)
        highlight.cancel()
        #expect(!highlight.takesEscape && !highlight.simulateEscape() && callbacks == 0)
    }
}
