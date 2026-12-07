import AppKit
import CoreText
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSOCR
import OMSUI
import OSLog
import UniformTypeIdentifiers
import Vision

/// Capture Text: drag over text, or pick a window, and the text goes to the clipboard, any formula in it as LaTeX while
/// the formula pack is installed. The selection stays highlighted while the text is read and fades once it is copied; a
/// card with the text is optional. Unlike a screenshot there is no shutter sound and nothing goes to the history.
///
/// Also opens the OCR panel, for a closer look at an image's text: Option held when the drag ends, a
/// capture's Recognize Text, an image file, the clipboard, or an image dropped on the menu bar icon. And Capture
/// Formula: the same, for a formula, whose LaTeX goes to the clipboard.
final class TextCaptureCoordinator {
    let settings: SettingsStore
    let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let overlay: OverlayController
    /// A process's first reading after its compiled models are gone (a cache cleaner, a macOS update, a fresh install)
    /// compiles them on the Neural Engine first: about 18 s for each of the two passes, one after the other, so about
    /// 37 s in all, and longer while other apps compile. The highlight stays on meanwhile, and Escape stops the reading
    /// (Docs/ocr.md › Escape stops a reading); at 30 s nearly every such reading failed and copied nothing.
    var pipeline: VisionPipeline {
        var options = VisionPipeline.Options.configured(settings.ocrLanguages)
        options.timeout = .seconds(60)
        options.overallTimeout = .seconds(60)
        options.trace = { step in Log.performance.notice("ocr.pipeline \(step, privacy: .public)") }
        return VisionPipeline(options: options)
    }
    /// Shared by the panel and Translate Area: a language pair's first translation loads its model.
    let translator = Translator()
    let highlight = TextSelectionHighlight()
    private let lens = TranslationLens()
    /// Keep the compatibility choice after the current isolated recognizer stops answering.
    /// This is process state, not a saved preference; a relaunch tries the current recognizer again.
    var usesCompatibilityTextReader = false
    /// Keep models resident across idle periods. A separate worker keeps optional layout work out
    /// of the text reader's queue; neither runs or polls while idle.
    let primaryTextReader = Bundle.main.url(forAuxiliaryExecutable: "OhMyShot Text Reader")
        .map { TextReaderWorker(helper: $0, idleTimeout: nil) }
    let recoveryTextReader = Bundle.main.url(forAuxiliaryExecutable: "OhMyShot Text Reader")
        .map { TextReaderWorker(helper: $0, idleTimeout: nil) }
    let elementTextReader = Bundle.main.url(forAuxiliaryExecutable: "OhMyShot Text Reader")
        .map { TextReaderWorker(helper: $0, idleTimeout: nil) }
    var readerPreparation: Task<Bool, Never>?
    var recoveryPreparation: Task<Void, Never>?
    var recoveryLastUsed: ContinuousClock.Instant?
    var elementPreparation: Task<Void, Never>?
    /// What a shortcut that can't run says by the pointer.
    private lazy var notice = CopiedHUD()
    private let selection = TextSelectionSession()
    private var activeRequest: UUID?
    private var selectingRequest: UUID?
    var hud: TextResultHUD { selection.resultCard }
    private var warmup: Task<Void, Never>?
    private var formulaWarmup: Task<Void, Never>?
    private var translatorRelease: Task<Void, Never>?
    private var lensOpen = false
    /// How long loaded on-device Translation sessions stay warm after the last panel or Translation Lens closes,
    /// avoiding ~0.8 s model reloads between consecutive translations while still returning to zero idle memory.
    private static let translatorIdleTimeout: Duration = .seconds(60)
    var panel: TextRecognitionWindowController?
    /// Additional OCR panel windows opened for multi-image Share hand-overs so images never clobber one another.
    var extraPanels: [TextRecognitionWindowController] = []
    /// The last recognition, so the card can switch between kept and joined line breaks.
    var last: Recognition?
    /// The text reader and the model packs installed for it, asked as each reading starts (as each panel opens): the
    /// pack the OCR panel reads with beside Vision (L2 beside L1, Docs/ocr.md › L2 beside L1), the formula pack (Capture
    /// Formula, and the formulas among text; Docs/ocr.md › The formula pack), and the VLM pack (the tables and charts
    /// among text; Docs/ocr.md › Formulas among text, › The VLM pack). Nil while the reader isn't in the app.
    var readers: (() -> TextReaderPacks.Installed?)?
    /// How long Capture Text lets the VLM read tables and charts before it copies Vision's reading of what is left: a
    /// table takes 0.2–1.2 s once the model's files are in memory, the first after a restart about 7 s
    /// (Docs/ocr.md › The VLM pack).
    nonisolated static let tableWait: Double = 10
    /// The same in the OCR panel, which shows Vision's reading meanwhile.
    nonisolated static let panelTableWait: Double = 60
    /// The cloud model the panel's Read with sends a picture to, and how; asked as each panel window opens.
    var cloud: (() -> TextRecognitionWindowController.Cloud?)?
    /// The cloud model Capture Text reads with while Settings says so, and how (joining lines or not); nil otherwise.
    /// Asked at each capture.
    var captureTextCloud: (() -> (model: CloudModel, read: @Sendable (CGImage, _ joinsLines: Bool) async throws -> CloudReading)?)?
    /// How long Capture Text waits for the cloud model before it copies this Mac's reading instead.
    nonisolated static let cloudWait: Duration = .seconds(60)
    /// The cloud model's reading Capture Text waits for, cancelled when another Capture Text starts.
    var waitingForCloud: Task<CloudReading, any Error>?
    /// Text read but left off the clipboard, which changed while the cloud model read it; the card's Copy puts it there.
    var uncopied: (text: String, note: String?, selection: CGRect)?
    private let resultSetting: Task<Void, Never>
    /// Cached translation target languages for `TranslationLens`'s quick language switcher.
    private var cachedTranslationTargets: [Locale.Language] = []
    /// Active in-place re-translation triggered from `TranslationLens`'s quick language switcher.
    private var lensRetranslation: Task<Void, Never>?
    /// Monotonic counter so stale `TranslationLens` re-translations never replace a newer lens.
    private var lensGeneration: UInt = 0

    /// Optional hook wired by CompositionRoot to pin a rendered translated image from TranslationLens or the panel.
    var onPinImage: ((CGImage, CGFloat) -> Void)? {
        didSet {
            lens.onPinImage = onPinImage
            TextRecognitionWindowController.onPinImage = onPinImage
        }
    }

    /// The image read by Capture Text or Capture Formula, with any already-computed OCR / Cloud reading so
    /// Open in Panel reuses them without redundant re-OCR or duplicate cloud requests. Owned only by the
    /// active result card's `onOpenInPanel` closure so it is released as soon as the card closes or is disabled.
    struct CapturedSnapshot {
        let image: CGImage
        let scale: CGFloat
        let source: String
        let place: AppTextPlace?
        let allowsCloud: Bool
        var cachedLines: [OCRLine]?
        var cachedAnalysis: TextAnalysis?
        var cachedCloud: CloudReading?
        var recognizedElements: TextRecognitionWindowController.RecognizedElements?
        var secondReadingDone: Bool = false
    }

    struct Recognition {
        let lines: [OCRLine]
        let selection: CGRect
        var joined: Bool
        let copiesToClipboard: Bool
        /// The card's line under the text: why this Mac's reading was copied instead of the cloud model's.
        var note: String?
    }

    init(settings: SettingsStore, displays: DisplayTopology, capturer: ScreenCapturer, overlay: OverlayController) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.overlay = overlay
        resultSetting = Task { [weak hud = selection.resultCard] in
            for await shows in observeValues({ settings.showTextResult }) where !shows {
                hud?.setPanelAction(nil, showsResult: false)
            }
        }
        hud.onToggleJoin = { [weak self] in self?.toggleJoin() }
        hud.onCopy = { [weak self] in self?.copyUncopied() }
        highlight.onCancel = { [weak self] in self?.cancelInteractiveCapture() }
        lens.onClose = { [weak self] in
            guard let self else { return }
            self.lensOpen = false
            self.lensRetranslation?.cancel()
            self.lensRetranslation = nil
            self.lensGeneration &+= 1
            self.scheduleTranslatorRelease()
        }
    }

    deinit {
        resultSetting.cancel()
        translatorRelease?.cancel()
        formulaWarmup?.cancel()
    }

    func cancelTranslatorRelease() {
        translatorRelease?.cancel()
        translatorRelease = nil
    }

    func scheduleTranslatorRelease() {
        guard !lensOpen, panel == nil, extraPanels.isEmpty else { return }
        translatorRelease?.cancel()
        translatorRelease = Task { [weak self] in
            do { try await Task.sleep(for: Self.translatorIdleTimeout) } catch { return }
            guard let self, !self.lensOpen, self.panel == nil, self.extraPanels.isEmpty else { return }
            self.translatorRelease = nil
            await self.translator.releaseSessions()
        }
    }

    /// Releases idle on-device Translation sessions immediately (e.g. on system sleep, memory pressure, or quit).
    func releaseIdleModels(force: Bool = false) {
        translatorRelease?.cancel()
        translatorRelease = nil
        guard force || (!lensOpen && panel == nil && extraPanels.isEmpty) else { return }
        Task { [translator] in
            await translator.releaseSessions()
        }
    }

    /// Cancels an active text/formula selection overlay or in-flight reading (e.g. when a Shortcuts intent is cancelled).
    func cancelInteractiveCapture(requestID: UUID) {
        guard activeRequest == requestID else { return }
        cancelInteractiveCapture()
    }

    func cancelInteractiveCapture() {
        let cancelOverlay = selectingRequest != nil && selectingRequest == activeRequest && overlay.isActive
        activeRequest = nil
        selectingRequest = nil
        selection.cancel()
        waitingForCloud?.cancel()
        waitingForCloud = nil
        warmup?.cancel()
        warmup = nil
        formulaWarmup?.cancel()
        formulaWarmup = nil
        highlight.cancel()
        if cancelOverlay { overlay.cancel() }
    }

    private func beginRequest(_ id: UUID, selecting: Bool) {
        cancelInteractiveCapture()
        activeRequest = id
        selectingRequest = selecting ? id : nil
    }

    func runReading(
        continuing requestID: UUID? = nil, done: ((String?) -> Void)? = nil,
        _ operation: @escaping @MainActor () async -> Void
    ) async {
        let id = requestID ?? UUID()
        guard !Task.isCancelled else {
            if let requestID { cancelInteractiveCapture(requestID: requestID) }
            done?(nil)
            return
        }
        guard requestID == nil || activeRequest == id else { done?(nil); return }
        if requestID == nil { beginRequest(id, selecting: false) }
        await withTaskCancellationHandler {
            guard !Task.isCancelled, activeRequest == id else { done?(nil); return }
            await selection.run { [self] in
                guard !Task.isCancelled, activeRequest == id else { done?(nil); return }
                await operation()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelInteractiveCapture(requestID: id) }
        }
        guard activeRequest == id else { return }
        if Task.isCancelled { cancelInteractiveCapture(requestID: id) } else { activeRequest = nil }
    }

    /// Test model readiness before a shortcut selection. A failed startup request is killed with its
    /// process, so it cannot hold the app's native recognition slot or block the OCR panel.
    func prepareCaptureText(refreshIdleRecovery: Bool = true) {
        guard let primaryTextReader, let recoveryTextReader else { return }
        // Native contexts can expire while their process is idle. Check only on capture intent,
        // while the user selects text; a recently used reader needs no extra job or idle heartbeat.
        if (refreshIdleRecovery || readerPreparation == nil), recoveryPreparation == nil,
           recoveryLastUsed.map({ ContinuousClock.now - $0 >= .seconds(60) }) ?? true {
            recoveryPreparation = Task { [weak self] in
                let probe = LatencyProbe("ocr.prepare.recovery")
                defer {
                    probe.end()
                    self?.recoveryPreparation = nil
                }
                guard let image = Self.preparationImage() else { return }
                // The same bounded recovery as a real selection replaces an expired native context
                // while the user selects, without repeating a failed primary probe.
                if (try? await Self.isolatedTextLines(in: image, worker: recoveryTextReader, timeout: .seconds(30))) != nil {
                    self?.recoveryLastUsed = .now
                }
            }
        }
        guard readerPreparation == nil else { return }
        readerPreparation = Task { [weak self] in
            let probe = LatencyProbe("ocr.prepare")
            defer { probe.end() }
            guard let image = Self.preparationImage(), let file = Self.readerPicture(image, in: "Formula Readings") else { return false }
            defer { try? FileManager.default.removeItem(at: file) }
            let current = try? await primaryTextReader.visionLines(ofPictureAt: file, compatibility: false, timeout: .seconds(3))
            guard !Task.isCancelled else { return false }
            if current != nil { return false }
            // An early capture must not spend another three seconds probing the same backend;
            // its recovery job can queue behind the independent preparation within its deadline.
            self?.usesCompatibilityTextReader = true
            return true
        }
        if let reader = readers?(), reader.formula != nil || reader.vlm != nil, let elementTextReader {
            elementPreparation = Task {
                guard let image = Self.preparationImage(), let file = Self.readerPicture(image, in: "Formula Readings") else { return }
                defer { try? FileManager.default.removeItem(at: file) }
                _ = try? await elementTextReader.elements(
                    ofPictureAt: file, formulas: reader.formula, vlm: reader.vlm, seconds: Self.tableWait, timeout: .seconds(2)
                )
            }
        }
    }

    func stop() {
        selection.cancel()
        waitingForCloud?.cancel()
        readerPreparation?.cancel()
        recoveryPreparation?.cancel()
        elementPreparation?.cancel()
        let workers = [primaryTextReader, recoveryTextReader, elementTextReader].compactMap { $0 }
        Task { for worker in workers { await worker.stop() } }
    }

    /// A few real glyphs reach the recognizer, unlike a blank warmup. Nothing on screen is captured.
    private static func preparationImage() -> CGImage? {
        guard let context = CGContext(data: nil, width: 320, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
        let font = CTFontCreateUIFontForLanguage(.system, 28, "zh-Hans" as CFString) ?? CTFontCreateWithName("Helvetica" as CFString, 28, nil)
        let text = NSAttributedString(string: "文字 Text", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 16, y: 24)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        return context.makeImage()
    }
    var onTextRecognized: (() -> Void)?

    /// Where Quick Access's cards stand, for the result card to keep clear of in the bottom-left corner.
    var cardsInTheWay: () -> CGRect? {
        get { hud.cardsInTheWay }
        set { hud.cardsInTheWay = newValue }
    }

    /// Shows a result card by `selection`. The Close text card choice applies to a card the user asked for (Show the
    /// copied text); one shown only to say something (a note, or text left off the clipboard) keeps its own time.
    func presentCard(_ state: TextResultHUD.State, near selection: CGRect, note: String? = nil, openInPanel: (() -> Void)? = nil) {
        hud.setPanelAction(openInPanel, showsResult: settings.showTextResult)
        hud.show(state, near: selection, position: settings.textResultPosition,
                 closeAfter: settings.showTextResult ? settings.textResultCloseAfter : nil, note: note,
                 canOpenInPanel: openInPanel != nil)
    }

    private func panelAction(for snapshot: CapturedSnapshot) -> () -> Void {
        { [weak self] in self?.openPanel(snapshot) }
    }

    func openInPanel(for snapshot: CapturedSnapshot) -> (() -> Void)? {
        settings.showTextResult ? panelAction(for: snapshot) : nil
    }

    /// Shows the overlay for text. `joinLines` joins the lines of each paragraph. `done` is told the text copied, or
    /// nil when none was: cancelled, nothing readable, or Option opened the OCR panel instead. `allowsCloud` false
    /// keeps the reading on this Mac, for the URL API and Shortcuts.
    func captureText(joinLines: Bool, allowsCloud: Bool = true, requestID: UUID = UUID(), done: ((String?) -> Void)? = nil) {
        guard !overlay.isActive else { done?(nil); return }
        beginRequest(requestID, selecting: true)
        prepareCaptureText()
        overlay.freezesScreen = settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            // The highlight appears in the same turn the overlay closes, so no frame goes by without
            // the selection.
            guard let self, activeRequest == requestID else { done?(nil); return }
            selectingRequest = nil
            warmup?.cancel()
            warmup = nil
            switch outcome {
            case .region(let rect, _, let modifiers, let frozen) where modifiers.contains(.option):
                activeRequest = nil
                done?(nil)
                Task { await self.openPanel(region: rect, frozen: frozen, allowsCloud: allowsCloud) }
            case .window(let target, let modifiers) where modifiers.contains(.option):
                activeRequest = nil
                done?(nil)
                Task { await self.openPanel(windows: [target], allowsCloud: allowsCloud) }
            case .windows(let targets, let modifiers) where modifiers.contains(.option):
                activeRequest = nil
                done?(nil)
                Task { await self.openPanel(windows: targets, allowsCloud: allowsCloud) }
            case .region(let rect, _, _, let frozen):
                highlight.show(rect)
                Task { await self.recognize(region: rect, frozen: frozen, joinLines: joinLines, allowsCloud: allowsCloud, requestID: requestID, done: done) }
            case .window(let target, _):
                highlight.show(target.frame)
                Task { await self.recognize(windows: [target], joinLines: joinLines, allowsCloud: allowsCloud, requestID: requestID, done: done) }
            case .windows(let targets, _):
                if let union = targets.combinedFrame {
                    highlight.show(union)
                    Task { await self.recognize(windows: targets, joinLines: joinLines, allowsCloud: allowsCloud, requestID: requestID, done: done) }
                } else {
                    activeRequest = nil
                    done?(nil)
                }
            case .annotated, .color, .record, .scroll, .allInOne, .allInOneWindows, .allInOneWindowSnapshots, .cancelled:
                activeRequest = nil
                done?(nil)
            }
        }
    }

    /// Reads a region of a display, as the overlay does after a drag. Also used by scripted checks.
    /// - Parameters:
    ///   - frozen: the region as the overlay held it still; nil captures it now.
    ///   - windows: selected windows whose app supplies accessible text when they share an owner.
    ///   - copiesToClipboard: false leaves the clipboard alone, so scripted checks never replace what
    ///     the user copied.
    ///   - allowsCloud: true for a person's own drag: it reads with the cloud model while Settings says Capture Text
    ///     does. The URL API never sends a capture to one.
    ///   - done: told the text copied, or nil when there was none (also when Escape stopped the reading).
    func recognize(
        region rect: CGRect, frozen: CapturedFrame? = nil, windows: [WindowTarget] = [],
        joinLines: Bool, copiesToClipboard: Bool = true, allowsCloud: Bool = false,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        await runReading(continuing: requestID, done: done) { [self] in
            highlight.show(rect)
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                let place = windows.isEmpty ? Self.place(of: frame) : Self.place(of: frame, windows: windows)
                await recognize(
                    frame.image, selection: rect, place: place, joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                    allowsCloud: allowsCloud, capturedScale: Self.scale(of: frame), done: done
                )
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Text failed to capture: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: !settings.showTextResult)
                done?(nil)
            }
        }
    }

    /// Reads the windows picked, each captured on its own: with several, nothing between or around them is read, or
    /// sent to a cloud model.
    func recognize(
        windows targets: [WindowTarget], joinLines: Bool? = nil, copiesToClipboard: Bool = true, allowsCloud: Bool,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        guard let area = targets.combinedFrame else { done?(nil); return }
        let joinLines = joinLines ?? !settings.textRecognitionKeepsLineBreaks
        await runReading(continuing: requestID, done: done) { [self] in
            highlight.show(area)
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await recognize(
                    frame.image, selection: area, place: Self.place(of: frame, windows: targets), joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                    allowsCloud: allowsCloud, done: done
                )
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Text failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: !settings.showTextResult)
                done?(nil)
            }
        }
    }

    #if DEBUG
    /// How long Vision's reading takes longer than it does, as when the Neural Engine compiles its models first: a
    /// reading to stop with Escape. For scripted checks.
    var debugStall: Duration?

    /// Whether the highlight takes Escape now, and a press of it as its hot key delivers one. For scripted checks.
    var takesEscape: Bool { highlight.takesEscape }
    @discardableResult
    func pressEscape() -> Bool { highlight.simulateEscape() }

    /// Where a window is on screen, for asking its app for its text (the scale taken from the window's display). For
    /// scripted checks.
    func place(ofWindow target: WindowTarget) -> AppTextPlace? {
        let scale = displays.layout.display(at: CGPoint(x: target.frame.midX, y: target.frame.midY))?.pixelsPerPoint ?? 2
        guard let owner = WindowCatalog.owner(of: target.id), owner != ProcessInfo.processInfo.processIdentifier else { return nil }
        return AppTextPlace(frame: target.frame, scale: scale, pid: owner)
    }

    /// Capture Text over one window, as when it is picked, without touching the clipboard. For scripted checks.
    func previewRecognition(ofWindow target: WindowTarget, joinLines: Bool, done: @escaping (String?) -> Void) async {
        await runReading(done: done) { [self] in
            do {
                let frame = try await capturer.captureWindow(target, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await recognize(
                    frame.image, selection: target.frame, place: Self.place(of: frame, window: target), joinLines: joinLines, copiesToClipboard: false,
                    done: done
                )
            } catch {
                done(nil)
            }
        }
    }
    #endif

    func captureTextLines(in image: CGImage, deadline: ContinuousClock.Instant) async throws -> (lines: [OCRLine], reader: (worker: TextReaderWorker, compatibility: Bool)?) {
        // Revision 2 loses vertical text and too much detail on large selections. Keep the current
        // recognizer's full budget there; recovery is for the short horizontal selections it reads well.
        guard image.height <= 1024, image.width >= image.height,
              let primaryTextReader, let recoveryTextReader else {
            return (try await pipeline.recognize(image).lines, nil)
        }
        let layout = Task { try await Self.allowsTextRecovery(in: image) }
        defer { layout.cancel() }
        // Geometry of the picture alone cannot distinguish vertical text drawn on a wide canvas.
        // Unknown layout keeps the current recognizer, including its remaining full-image budget.
        let orientation = await Self.first(layout, within: .milliseconds(250))
        try Task.checkCancellation()
        guard case .success(true)? = orientation else { return (try await pipeline.recognize(image).lines, nil) }
        // The image already exists: only first-use setup belongs ahead of it, not an idle probe.
        prepareCaptureText(refreshIdleRecovery: false)
        if let readerPreparation,
           case .success(let recovery)? = await Self.first(readerPreparation, within: .seconds(4)) {
            usesCompatibilityTextReader = usesCompatibilityTextReader || recovery
        }
        try Task.checkCancellation()
        if !usesCompatibilityTextReader {
            let remaining = min(.seconds(3), ContinuousClock.now.duration(to: deadline))
            guard remaining > .zero else { throw OCRError.timedOut }
            do {
                let lines = try await Self.isolatedTextLines(in: image, worker: primaryTextReader, compatibility: false, timeout: remaining)
                return (lines, (primaryTextReader, false))
            } catch {
                try Task.checkCancellation()
            }
            usesCompatibilityTextReader = true
            Log.capture.notice("Capture Text is retrying in an isolated text reader: Vision did not answer promptly")
        }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw OCRError.timedOut }
        let lines = try await Self.isolatedTextLines(in: image, worker: recoveryTextReader, timeout: remaining)
        recoveryLastUsed = .now
        try Task.checkCancellation()
        usesCompatibilityTextReader = true
        return (lines, (recoveryTextReader, true))
    }

    @concurrent
    private nonisolated static func allowsTextRecovery(in image: CGImage) async throws -> Bool {
        let size = CGSize(width: image.width, height: image.height)
        let regions = try await DetectTextRectanglesRequest().perform(on: image)
            .map { $0.boundingBox.toImageCoordinates(size, origin: .upperLeft) }
        return OCRRecoveryLayout.allows(size: size, textRegions: regions)
    }

    @concurrent
    nonisolated static func isolatedTextLines(
        in image: CGImage, worker: TextReaderWorker, compatibility: Bool = true, timeout: Duration, formulas: [FormulaMerge.Formula]? = nil, inputLines: [OCRLine]? = nil
    ) async throws -> [OCRLine] {
        let deadline = ContinuousClock.now + timeout
        try Task.checkCancellation()
        guard let file = readerPicture(image, in: "Formula Readings") else { throw OCRError.unreadableImage }
        defer { try? FileManager.default.removeItem(at: file) }
        let remaining = ContinuousClock.now.duration(to: deadline)
        guard remaining > .zero else { throw OCRError.timedOut }
        let found = formulas.map { $0.map { TextReaderTool.FoundFormula(kind: $0.kind == .display ? .display : .inline, box: $0.box, latex: $0.latex) } }
        let base = try inputLines.map { try JSONEncoder().encode($0) }
        let data: Data
        do {
            data = try await worker.visionLines(ofPictureAt: file, compatibility: compatibility, formulas: found, inputLines: base, timeout: remaining)
        } catch TextReaderTool.Failure.unreadable(let reason) {
            // Apple's cached native context can become invalid after idle. The worker discards an
            // erroring process; retry this picture once with a fresh context, within the same budget.
            try Task.checkCancellation()
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { throw OCRError.timedOut }
            Log.capture.notice("Capture Text is replacing a failed native text reader: \(reason, privacy: .public)")
            data = try await worker.visionLines(ofPictureAt: file, compatibility: compatibility, formulas: found, inputLines: base, timeout: remaining)
        }
        return try JSONDecoder().decode([OCRLine].self, from: data)
    }

    /// Where a picture of the screen was, for asking the apps there for their text; a window's own app for a window.
    /// Nil for a window of OhMyShot's own (Settings, History, an editor): it isn't asked about its own text.
    private static func place(of frame: CapturedFrame, window: WindowTarget? = nil) -> AppTextPlace? {
        let owner = window?.pid ?? window.flatMap { WindowCatalog.owner(of: $0.id) }
        if window != nil, owner == nil || owner == ProcessInfo.processInfo.processIdentifier { return nil }
        return AppTextPlace(frame: frame.frame, scale: scale(of: frame), pid: owner)
    }

    /// Picked windows' place: their app's, when they all belong to one. Windows of several apps ask no app for its text,
    /// since the app in front at a line could be one whose window wasn't picked.
    private static func place(of frame: CapturedFrame, windows targets: [WindowTarget]) -> AppTextPlace? {
        guard let first = targets.first else { return nil }
        let owner = first.pid ?? WindowCatalog.owner(of: first.id)
        guard targets.dropFirst().allSatisfy({ ($0.pid ?? WindowCatalog.owner(of: $0.id)) == owner }) else { return nil }
        return place(of: frame, window: first)
    }

    // MARK: Capture Formula

    /// Capture Formula: drag over a formula, or pick a window, and its LaTeX goes to the clipboard, as it is (no `$`
    /// around it). The selection stays highlighted while the formula pack reads it in the text reader, on the CPU, and
    /// fades once the LaTeX is copied; the card, when it is on, shows it. Option held as the drag ends opens the area
    /// in the OCR panel instead, its text with each formula in it as LaTeX. Without the pack there is nothing to read
    /// with: a notice by the pointer says which pack. `done` is told the raw LaTeX, or nil. Scripted checks leave the clipboard alone
    /// (`copiesToClipboard`) and choose whether the screen freezes (`freezes`, else Settings').
    func captureFormula(
        copiesToClipboard: Bool = true, freezes: Bool? = nil, allowsCloud: Bool = true, requestID: UUID = UUID(),
        done: ((String?) -> Void)? = nil
    ) {
        guard !overlay.isActive else { done?(nil); return }
        guard let reader = readers?(), let formulaPack = reader.formula else {
            Log.capture.error("Capture Formula needs the formula pack, which isn't installed")
            notice.show(String(localized: "Reading formulas needs the Math Formulas model pack. Download it in OhMyShot’s Settings › Text › Model packs."), near: NSEvent.mouseLocation)
            done?(nil)
            return
        }
        beginRequest(requestID, selecting: true)
        // Load the formula pack into the warm helper while the person drags, hiding model-load latency on the first
        // capture or after idle eviction.
        if !TextReaderTool.hasWarmWorker(forFormula: formulaPack, helper: reader.helper) {
            formulaWarmup?.cancel()
            formulaWarmup = Task {
                try? await TextReaderTool.prewarm(formula: formulaPack, helper: reader.helper)
            }
        }
        overlay.freezesScreen = freezes ?? settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            guard let self, activeRequest == requestID else { done?(nil); return }
            selectingRequest = nil
            switch outcome {
            case .region(let rect, _, let modifiers, let frozen) where modifiers.contains(.option):
                activeRequest = nil
                done?(nil)
                Task { await self.openPanel(region: rect, frozen: frozen, allowsCloud: allowsCloud) }
            case .window(let target, let modifiers) where modifiers.contains(.option):
                activeRequest = nil
                done?(nil)
                Task { await self.openPanel(windows: [target], allowsCloud: allowsCloud) }
            case .region(let rect, _, _, let frozen):
                highlight.show(rect)
                Task {
                    await self.readFormula(region: rect, frozen: frozen, copiesToClipboard: copiesToClipboard,
                                           allowsCloud: allowsCloud, requestID: requestID, done: done)
                }
            case .window(let target, _):
                highlight.show(target.frame)
                Task {
                    await self.readFormula(windows: [target], copiesToClipboard: copiesToClipboard,
                                           allowsCloud: allowsCloud, requestID: requestID, done: done)
                }
            case .windows(let targets, let modifiers):
                if let union = targets.combinedFrame {
                    if modifiers.contains(.option) {
                        activeRequest = nil
                        done?(nil)
                        Task { await self.openPanel(windows: targets, allowsCloud: allowsCloud) }
                    } else {
                        highlight.show(union)
                        Task {
                            await self.readFormula(windows: targets, copiesToClipboard: copiesToClipboard,
                                                   allowsCloud: allowsCloud, requestID: requestID, done: done)
                        }
                    }
                } else {
                    formulaWarmup?.cancel()
                    formulaWarmup = nil
                    activeRequest = nil
                    done?(nil)
                }
            case .annotated, .color, .record, .scroll, .allInOne, .allInOneWindows, .allInOneWindowSnapshots, .cancelled:
                formulaWarmup?.cancel()
                formulaWarmup = nil
                activeRequest = nil
                done?(nil)
            }
        }
    }

    /// Reads the formula in a region of a display, as the overlay does after a drag; from the frozen frame, at its
    /// pixels (a formula drawn at 2x reads better than at 1x: Docs/ocr.md › L3 spike). Also the URL API's
    /// `capture-formula` with an area. `copiesToClipboard` false leaves the clipboard alone, for scripted checks.
    func readFormula(
        region rect: CGRect, frozen: CapturedFrame? = nil, copiesToClipboard: Bool = true, allowsCloud: Bool = false,
        requestID: UUID? = nil, done: ((String?) -> Void)? = nil
    ) async {
        await runReading(continuing: requestID, done: done) { [self] in
            highlight.show(rect)
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                await readFormula(frame.image, selection: rect, copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud, done: done)
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Formula failed to capture: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: !settings.showTextResult, formula: true)
                done?(nil)
            }
        }
    }

    private func readFormula(
        windows targets: [WindowTarget], copiesToClipboard: Bool, allowsCloud: Bool, requestID: UUID,
        done: ((String?) -> Void)?
    ) async {
        guard let area = targets.combinedFrame else { done?(nil); return }
        await runReading(continuing: requestID, done: done) { [self] in
            highlight.show(area)
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await readFormula(frame.image, selection: area, copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud, done: done)
            } catch {
                guard !Task.isCancelled else { done?(nil); return }
                Log.capture.error("Capture Formula failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: !settings.showTextResult, formula: true)
                done?(nil)
            }
        }
    }

    /// The URL API's `capture-formula` with a file: its LaTeX goes to the clipboard, the card (when it is on) by the
    /// pointer.
    func readFormula(fileAt url: URL, copiesToClipboard: Bool = true, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            let loaded = await Self.load(.file(url), fallbackScale: 1)
            guard !Task.isCancelled else { done?(nil); return }
            guard let loaded else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to read its formula")
                highlight.finish(copied: nil, announces: true, formula: true)
                done?(nil)
                return
            }
            await readFormula(loaded.image, selection: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                              copiesToClipboard: copiesToClipboard, allowsCloud: false, done: done)
        }
    }

    private func readFormula(
        _ image: CGImage, selection: CGRect, copiesToClipboard: Bool, allowsCloud: Bool, done: ((String?) -> Void)?
    ) async {
        guard !Task.isCancelled else { done?(nil); return }
        let capturedScale = selection.width > 0 ? CGFloat(image.width) / selection.width : 1
        let snapshot = CapturedSnapshot(
            image: image, scale: capturedScale, source: String(localized: "Screen Area"), place: nil, allowsCloud: allowsCloud
        )
        var showsCard: Bool { settings.showTextResult }
        guard let reader = readers?(), let pack = reader.formula else {
            highlight.finish(copied: nil, announces: !showsCard, formula: true)
            if showsCard { presentCard(.noFormula, near: selection, openInPanel: openInPanel(for: snapshot)) }
            done?(nil)
            return
        }
        let probe = LatencyProbe("ocr.formula")
        let started = ContinuousClock.now
        // If selection prewarming is almost finished, let it park its warm worker so this reading reuses it instead of
        // spawning a competing cold helper.
        if let pendingWarmup = formulaWarmup {
            formulaWarmup = nil
            _ = await withTaskCancellationHandler {
                await Self.first(pendingWarmup, within: .seconds(2))
            } onCancel: {
                pendingWarmup.cancel()
            }
            guard !Task.isCancelled else { done?(nil); return }
        }
        let formula = await Self.formula(in: image, pack: pack, helper: reader.helper, onInvalidPack: reader.onInvalidPack)
        probe.end()
        // Escape stopped it: the highlight has gone, and nothing is said.
        guard !Task.isCancelled else { done?(nil); return }
        guard let formula, formula.isFormula else {
            Log.capture.notice("Capture Formula found no formula (\(formula?.ended.rawValue ?? "failed", privacy: .public)) in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            highlight.finish(copied: nil, announces: !showsCard, formula: true)
            if showsCard { presentCard(.noFormula, near: selection, openInPanel: openInPanel(for: snapshot)) }
            done?(nil)
            return
        }
        onTextRecognized?()
        let formatted = settings.formulaDelimiter.wrap(formula.latex)
        if copiesToClipboard { copy(formatted) }
        highlight.finish(copied: formatted, announces: !showsCard, formula: true)
        Log.capture.notice("Capture Formula \(copiesToClipboard ? "copied" : "read", privacy: .public) \(formatted.count, privacy: .public) characters of LaTeX in \(String(describing: ContinuousClock.now - started), privacy: .public)")
        if showsCard { presentCard(.copiedFormula(latex: formatted), near: selection, openInPanel: openInPanel(for: snapshot)) }
        done?(formula.latex)
    }

    /// Warms both of Capture Text's models again, as its first reading would, for `TextModelWarmup`.
    func warmModelsAgain() async -> Bool {
        await VisionPipeline.forgetWarmups()
        return await pipeline.prewarm()
    }

    // MARK: Translate Area

    /// Translate Area: drag over text, or pick a window, and its translation covers it where it is.
    /// Option held when the drag ends opens the OCR panel, translated, instead.
    func translateArea(allowsCloud: Bool = true) {
        guard !overlay.isActive else { return }
        cancelTranslatorRelease()
        let requestID = UUID()
        beginRequest(requestID, selecting: true)
        lensRetranslation?.cancel()
        lensRetranslation = nil
        lensGeneration &+= 1
        lensOpen = false
        lens.close(animated: false)
        overlay.freezesScreen = settings.freezeScreen
        overlay.begin(mode: .area, purpose: .text) { [weak self] outcome in
            guard let self, activeRequest == requestID else { return }
            selectingRequest = nil
            warmup?.cancel()
            warmup = nil
            switch outcome {
            case .region(let rect, _, let modifiers, let frozen):
                highlight.show(rect)
                Task {
                    await self.translate(region: rect, frozen: frozen, inPanel: modifiers.contains(.option),
                                         allowsCloud: allowsCloud, requestID: requestID)
                }
            case .window(let target, let modifiers):
                highlight.show(target.frame)
                Task {
                    await self.translate(windows: [target], inPanel: modifiers.contains(.option), allowsCloud: allowsCloud, requestID: requestID)
                }
            case .windows(let targets, let modifiers):
                if let union = targets.combinedFrame {
                    highlight.show(union)
                    Task {
                        await self.translate(windows: targets, inPanel: modifiers.contains(.option), allowsCloud: allowsCloud, requestID: requestID)
                    }
                } else {
                    activeRequest = nil
                }
            case .annotated, .color, .record, .scroll, .allInOne, .allInOneWindows, .allInOneWindowSnapshots, .cancelled:
                activeRequest = nil
                break
            }
        }
    }

    func translate(
        region rect: CGRect, frozen: CapturedFrame? = nil, inPanel: Bool = false, allowsCloud: Bool = false, requestID: UUID? = nil
    ) async {
        await runReading(continuing: requestID) { [self] in
            highlight.show(rect)
            do {
                let frame = try await capture(rect, frozen: frozen)
                try Task.checkCancellation()
                await translate(frame.image, scale: Self.scale(of: frame), over: rect, source: String(localized: "Screen Area"),
                                inPanel: inPanel, allowsCloud: allowsCloud)
            } catch {
                guard !Task.isCancelled else { return }
                Log.capture.error("Translate Area failed to capture: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: true)
            }
        }
    }

    func translate(windows targets: [WindowTarget], inPanel: Bool = false, allowsCloud: Bool = false, requestID: UUID? = nil) async {
        guard let area = targets.combinedFrame else { return }
        await runReading(continuing: requestID) { [self] in
            do {
                let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
                try Task.checkCancellation()
                await translate(frame.image, scale: Self.scale(of: frame), over: area, source: targets.ownerNames,
                                inPanel: inPanel, allowsCloud: allowsCloud)
            } catch {
                guard !Task.isCancelled else { return }
                Log.capture.error("Translate Area failed to capture the windows: \(error.localizedDescription, privacy: .public)")
                highlight.finish(copied: nil, announces: true)
            }
        }
    }

    /// Reads `image`, translates it, and lays the translation over `frame`. When nothing could be
    /// translated (a language still to download, text already in the target, code), the area opens in
    /// the OCR panel, translated, which says why and offers a download or another language: a beep alone
    /// said nothing anyone could act on.
    func translate(_ image: CGImage, scale: CGFloat, over frame: CGRect, source: String, inPanel: Bool, allowsCloud: Bool = false) async {
        cancelTranslatorRelease()
        lensRetranslation?.cancel()
        lensRetranslation = nil
        lensGeneration &+= 1
        let place = AppTextPlace(frame: frame, scale: scale)
        if inPanel {
            highlight.hide()
            openPanel(image: image, scale: scale, source: source, translating: true, place: place, allowsCloud: allowsCloud)
            return
        }
        let probe = LatencyProbe("ocr.translate-area")
        do {
            async let targetOptionsTask = availableTranslationTargets()
            let lines = try await pipeline.recognize(image).lines
            try Task.checkCancellation()
            let units = TranslationUnits.group(lines, image: image)
            let targetOptions = await targetOptionsTask
            try Task.checkCancellation()
            await presentTranslation(
                image: image, lines: lines, units: units, scale: scale, over: frame,
                source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud, probe: probe, isInitial: true
            )
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Translate Area failed: \(String(describing: error), privacy: .public)")
            highlight.finish(copied: nil, announces: true)
        }
    }

    private func presentTranslation(
        image: CGImage, lines: [OCRLine], units: [TranslationUnit], scale: CGFloat, over frame: CGRect,
        source: String, place: AppTextPlace, targetOptions: [(id: String, name: String)], allowsCloud: Bool,
        probe: LatencyProbe?, isInitial: Bool, overrideTargetIdentifier: String? = nil
    ) async {
        let generation = lensGeneration
        let targetIdentifier = overrideTargetIdentifier ?? settings.translationTarget
        let target: Locale.Language? = targetIdentifier.isEmpty ? nil : Locale.Language(identifier: targetIdentifier)
        // A change of language that fails opens the area in the panel, in that language, which says why and offers
        // Try Again or the download: a beep under a lens still in the old language said nothing.
        func openPanelInstead() {
            if let overrideTargetIdentifier { settings.translationTarget = overrideTargetIdentifier }
            lensOpen = false
            lens.close(animated: false)
            openPanel(image: image, scale: scale, source: source, translating: true, place: place, cachedLines: lines, allowsCloud: allowsCloud)
        }
        do {
            let outcome = try await translator.translate(units, to: target)
            // Escape stopped it (the highlight has gone): nothing is laid over the area, nor the panel opened.
            try Task.checkCancellation()
            guard lensGeneration == generation else { return }
            if !isInitial, lens.onOpenInPanel == nil { return }
            guard !outcome.translations.isEmpty else {
                if let overrideTargetIdentifier {
                    settings.translationTarget = overrideTargetIdentifier
                }
                let skipped = Dictionary(grouping: units.compactMap(\.skip), by: { "\($0)" }).map { "\($1.count) \($0)" }.sorted().joined(separator: ", ")
                Log.capture.notice("Translate Area translated nothing into \(outcome.target.minimalIdentifier, privacy: .public): \(units.count, privacy: .public) units, skipped \(skipped, privacy: .public), \(outcome.inTarget.count, privacy: .public) already in it, to download \(outcome.needsDownload.map(\.minimalIdentifier), privacy: .public); opening the panel")
                if isInitial { highlight.hide() } else {
                    lensOpen = false
                    lens.close(animated: false)
                }
                openPanel(image: image, scale: scale, source: source, translating: true, place: place, cachedLines: lines, allowsCloud: allowsCloud)
                return
            }
            let rendering = await TranslationOverlay.render(
                image, lines: lines, units: units, translations: outcome.translations, language: outcome.target, scale: scale
            )
            try Task.checkCancellation()
            guard lensGeneration == generation else { return }
            if !isInitial, lens.onOpenInPanel == nil { return }
            guard let rendering else {
                if isInitial {
                    highlight.finish(copied: nil, announces: true)
                } else {
                    openPanelInstead()
                }
                return
            }
            if let overrideTargetIdentifier {
                settings.translationTarget = overrideTargetIdentifier
            }
            probe?.end()
            if isInitial { onTextRecognized?() }
            let (text, translated) = Translator.text(of: units, outcome)
            let sources = ListFormatter.localizedString(byJoining: outcome.sources.map { Translator.name(of: $0) })
            let options = resolvedTargetOptions(base: targetOptions)
            lens.saveDirectory = settings.exportDirectory
            lensOpen = true
            lens.show(
                rendering.image, original: image, scale: scale, over: frame, text: text, translated: translated,
                language: Translator.identifier(of: outcome.target), summary: "\(sources) → \(Translator.name(of: outcome.target))",
                shortened: !rendering.truncated.isEmpty, needsDownload: !outcome.needsDownload.isEmpty,
                targetLanguage: settings.translationLanguage,
                availableTargetLanguages: options,
                preservePinned: !isInitial,
                onChangeTargetLanguage: { [weak self] identifier in
                    self?.changeLensTargetLanguage(
                        to: identifier, image: image, lines: lines, units: units,
                        scale: scale, over: frame, source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud
                    )
                }
            )
            lens.onOpenInPanel = { [weak self] in
                self?.lensRetranslation?.cancel()
                self?.lensRetranslation = nil
                self?.openPanel(image: image, scale: scale, source: source, translating: true, place: place, cachedLines: lines, allowsCloud: allowsCloud)
            }
            if isInitial { highlight.hide() }
            Log.capture.notice("Translate Area translated \(outcome.translations.count, privacy: .public) of \(units.count, privacy: .public) units into \(outcome.target.minimalIdentifier, privacy: .public), \(rendering.truncated.count, privacy: .public) shortened")
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Translate Area failed: \(String(describing: error), privacy: .public)")
            if isInitial {
                highlight.finish(copied: nil, announces: true)
            } else {
                openPanelInstead()
            }
        }
    }

    private func changeLensTargetLanguage(
        to identifier: String, image: CGImage, lines: [OCRLine], units: [TranslationUnit],
        scale: CGFloat, over frame: CGRect, source: String, place: AppTextPlace,
        targetOptions: [(id: String, name: String)], allowsCloud: Bool
    ) {
        guard identifier != settings.translationTarget else { return }
        lensRetranslation?.cancel()
        lensGeneration &+= 1
        lens.setTranslating(true)
        lensRetranslation = Task { [weak self] in
            await self?.presentTranslation(
                image: image, lines: lines, units: units, scale: scale, over: frame,
                source: source, place: place, targetOptions: targetOptions, allowsCloud: allowsCloud, probe: nil, isInitial: false,
                overrideTargetIdentifier: identifier
            )
        }
    }

    private func availableTranslationTargets() async -> [(id: String, name: String)] {
        if cachedTranslationTargets.isEmpty {
            cachedTranslationTargets = await Translator.targets()
        }
        return cachedTranslationTargets.map {
            (id: Translator.identifier(of: $0), name: Translator.name(of: $0))
        }
    }

    private func resolvedTargetOptions(base: [(id: String, name: String)]) -> [(id: String, name: String)] {
        var options = base
        let current = settings.translationTarget
        if !current.isEmpty, !options.contains(where: { $0.id.caseInsensitiveCompare(current) == .orderedSame }) {
            let language = Locale.Language(identifier: current)
            options.insert((id: Translator.identifier(of: language), name: Translator.name(of: language)), at: 0)
        }
        return options
    }

    #if DEBUG
    func revealLensControls() { lens.revealControls() }

    func closeLens() {
        lensOpen = false
        lensRetranslation?.cancel()
        lensRetranslation = nil
        lensGeneration &+= 1
        lens.close(animated: false)
    }
    #endif

    /// The terminals whose windows keep their text as the program printed it: a listing in columns there (`ls -l`) isn't
    /// read as a table, which the layout model takes it for (Docs/ocr.md › The VLM pack).
    nonisolated static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        "com.termius-dmg.mac", "org.tabby",
    ]

    /// Whether the picture at `place` (of the screen; none for a file or the clipboard) is of a terminal: a picked
    /// window's own app, else the app whose standard window is in front at the middle of the area, OhMyShot's own left out.
    func isTerminal(_ place: AppTextPlace?) -> Bool {
        guard let place else { return false }
        let pid = place.pid ?? Optional(place.frame).flatMap { area -> pid_t? in
            let middle = displays.layout.flipped(CGPoint(x: area.midX, y: area.midY))
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            return list.lazy.compactMap { info -> pid_t? in
                guard (info[kCGWindowLayer as String] as? Int) == 0,
                      let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner != ProcessInfo.processInfo.processIdentifier,
                      let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                      CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(middle)
                else { return nil }
                return owner
            }.first
        }
        guard let pid, let identifier = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
        return Self.terminals.contains(identifier)
    }

    /// Option held when a Capture Text or Capture Formula drag ends. Also used by scripted checks.
    func openPanel(region rect: CGRect, frozen: CapturedFrame? = nil, allowsCloud: Bool = true) async {
        do {
            let frame = try await capture(rect, frozen: frozen)
            try Task.checkCancellation()
            openPanel(image: frame.image, scale: Self.scale(of: frame), source: String(localized: "Screen Area"),
                      place: Self.place(of: frame), allowsCloud: allowsCloud)
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Capture Text failed to capture: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// Opens the OCR panel on the windows picked, each captured on its own, so a cloud model chosen there never gets
    /// what lies between them.
    private func openPanel(windows targets: [WindowTarget], allowsCloud: Bool) async {
        do {
            let frame = try await capturer.captureWindows(targets, shadow: false, layout: displays.layout)
            try Task.checkCancellation()
            let title = targets.count == 1 ? targets[0].title.flatMap { $0.isEmpty ? nil : $0 } : nil
            openPanel(
                image: frame.image, scale: Self.scale(of: frame), source: title.map { "\(targets.ownerNames) – \($0)" } ?? targets.ownerNames,
                place: Self.place(of: frame, windows: targets), allowsCloud: allowsCloud
            )
        } catch {
            guard !Task.isCancelled else { return }
            Log.capture.error("Capture Text failed to capture the windows: \(error.localizedDescription, privacy: .public)")
            NSSound.beep()
        }
    }

    /// The region as the overlay held it still when the screen was frozen, else captured now, on one
    /// display or across several.
    private func capture(_ rect: CGRect, frozen: CapturedFrame?) async throws -> CapturedFrame {
        if let frozen { return frozen }
        return try await capturer.captureArea(rect, in: displays.layout)
    }

    private static func scale(of frame: CapturedFrame) -> CGFloat {
        frame.frame.width > 0 ? CGFloat(frame.image.width) / frame.frame.width : 1
    }

    // MARK: Debug

    #if DEBUG
    /// Shows the card in a given state with sample text, for screenshots of the card itself.
    func previewCard(_ state: String, near selection: CGRect) {
        switch state {
        case "highlight":
            highlight.show(selection)
        case "empty":
            presentCard(.empty, near: selection)
        case "single":
            presentCard(.copied(text: "7", joined: false, canJoin: false), near: selection)
        case "formula":
            presentCard(.copiedFormula(latex: #"\mathrm{Attention}(Q,K,V)=\mathrm{softmax}\left(\frac{QK^{T}}{\sqrt{d_{k}}}\right)V"#), near: selection)
        case "no-formula":
            presentCard(.noFormula, near: selection)
        case "not-copied":
            presentCard(.notCopied(text: "OhMyShot Release Notes\nCapture text from anything on screen."), near: selection, note: String(localized: "You copied something else while it was read."))
        case "cloud":
            presentCard(.copied(text: "OhMyShot Release Notes\nCapture text from anything on screen.", joined: false, canJoin: false), near: selection, note: String(localized: "Read by \("Claude")"))
        default:
            let sample = "截图完成后，卡片会出现在屏幕左下角，可以直接拖到其他应用里。\nPress Copy to put the capture on the clipboard.\n历史记录会保留一周，之后自动删除。\nVersion 0.1.0 (build 42)"
            presentCard(.copied(text: sample, joined: false, canJoin: true), near: selection)
        }
    }

    /// Opens the panel with a stand-in for recognition, to show the loading and failure states.
    func previewPanel(image: CGImage, scale: CGFloat, source: String, analyze: @escaping @Sendable (CGImage) async throws -> TextAnalysis) {
        let controller = panel ?? makePanel()
        panel = controller
        controller.show(image: image, scale: scale, source: source, elements: panelElements(), analyze: analyze)
    }

    /// Sets the open panel's pane, line breaks, selected or hovered line, and whether the text was edited.
    func previewPanelState(
        pane: String?, joinLines: Bool?, selectLine: Int?, hoverLine: Int?, edited: Bool, translate: Bool?, target: String?, cloud: String? = nil
    ) {
        panel?.preview(
            pane: pane, joinLines: joinLines, selectLine: selectLine, hoverLine: hoverLine, edited: edited, translate: translate, target: target,
            cloud: cloud
        )
    }

    /// Closes the panel, so the next one is made anew (with the cloud model then in place).
    func closePanel() {
        panel?.close()
    }

    /// Capture Text's reading of a picture, as after a person's drag over `selection` (the cloud model too, while
    /// Settings says so, with `allowsCloud`), without touching the clipboard.
    func previewRecognition(of image: CGImage, near selection: CGRect, joinLines: Bool, allowsCloud: Bool, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            await recognize(image, selection: selection, joinLines: joinLines, copiesToClipboard: false, allowsCloud: allowsCloud, done: done)
        }
    }

    /// Shows a failure to open, as a broken file or an empty clipboard would.
    func previewPanelFailure(_ failure: TextRecognitionWindowController.OpenFailure) {
        showFailure(failure, source: "Demo")
    }
    #endif
}

private extension [WindowTarget] {
    /// The windows' apps, each named once, as a list in the reader's language ("Safari and Notes").
    var ownerNames: String {
        var named = Set<String>()
        return ListFormatter.localizedString(byJoining: map(\.ownerName).filter { named.insert($0).inserted })
    }
}
