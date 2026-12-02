import CoreGraphics
import Foundation

/// A PP-OCR model pack the text reader reads with beside Vision (L2 beside L1, Docs/ocr.md › L2 beside L1).
public struct TextReaderPack: Sendable, Equatable {
    /// The installed pack's folder.
    public var folder: URL
    /// What a reading with it is called where its text is kept: "<id>/<version>/merge-<revision>", the revision of the
    /// rules that put its reading beside Vision's (`SecondReading.revision`).
    public var reading: String

    public init(folder: URL, reading: String) {
        self.folder = folder
        self.reading = reading
    }
}

/// One picture read by the text reader for someone waiting on the answer (the Shortcuts action Recognize Text in
/// Image, the OCR panel's second reading, Capture Formula), in a run of its own that exits once it has answered.
///
/// Vision keeps what a recognition used for as long as its process lives (Docs/perf.md, M2 and M5 — power gate:
/// the action read in the app left it 56 MB larger for good); read in the text reader, the app stays as it was.
/// The run holds an `ActiveResources` lease while its process lasts. Every operation has a complete-run
/// `timeout` (120 seconds by default to allow first-use compilation, or the elements' budget plus a short
/// allowance to return their results); cancellation or the deadline stops
/// waiting immediately and ends the helper, forcibly if native work ignores termination.
public enum TextReaderTool {
    public enum Failure: Error, Equatable {
        /// The reader didn't start.
        case unavailable(String)
        /// The reader answered that it couldn't read the picture.
        case unreadable(String)
        /// The reader ended without answering.
        case noAnswer(status: Int32)
        /// The complete run, including model loading and process exit, exceeded its deadline.
        case timedOut
        case packUnavailable
        case invalidPack(URL)
        case memoryPressure
    }

    /// Call at application termination. Queued, active, and warm idle helpers cannot launch again after shutdown.
    public static func terminateAllActiveProcesses() {
        TextReaderProcesses.shared.terminateAll()
    }

    /// Gracefully closes any idle warm helper processes (e.g. on system sleep, pack changes, or manual memory relief).
    public static func evictIdleProcesses() {
        TextReaderProcesses.shared.evictIdleWorkers()
    }

    /// Whether an idle warm helper already has the formula pack loaded for `helper`.
    public static func hasWarmWorker(
        forFormula pack: URL, helper: URL, priority: QualityOfService = .userInitiated, resources: ActiveResources = .shared
    ) -> Bool {
        TextReaderProcesses.shared.hasWarmWorker(
            loadedKey: "formula:\(pack.path(percentEncoded: false))",
            helper: helper, priority: priority, resources: resources
        )
    }

    /// Pre-loads the formula pack into a warm resident helper while the user selects, hiding model load latency.
    @concurrent
    public static func prewarm(
        formula pack: URL, helper: URL, priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared, timeout: Duration = .seconds(30)
    ) async throws {
        guard !hasWarmWorker(forFormula: pack, helper: helper, priority: priority, resources: resources) else { return }
        let job = Job(id: UUID().uuidString, warm: true, formula: pack.path(percentEncoded: false), keepAlive: true)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout)
        if let error = answer.error { throw Failure.unreadable(error) }
    }

    public struct Handwriting: Sendable, Equatable {
        public let text: String
        public let ended: TextReaderWire.Ending
        public var isComplete: Bool { ended == .end }

        public init(text: String, ended: TextReaderWire.Ending) {
            self.text = text
            self.ended = ended
        }
    }

    /// Reads an explicitly selected picture or crop; incomplete readings are returned with their stop reason.
    @concurrent
    public static func readHandwriting(
        ofPictureAt url: URL, pack: URL?, helper: URL, priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared, timeout: Duration = .seconds(35), ownsTemporaryInput: Bool = false,
        keepAlive: Bool = true
    ) async throws -> Handwriting {
        guard let pack else {
            if ownsTemporaryInput { try? FileManager.default.removeItem(at: url) }
            throw Failure.packUnavailable
        }
        let job = Job(id: UUID().uuidString, path: url.path(percentEncoded: false), vlm: pack.path(percentEncoded: false), task: "ocr", keepAlive: keepAlive ? true : nil)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: min(timeout, .seconds(35)), temporaryInput: ownsTemporaryInput ? url : nil)
        guard let text = answer.text, let ended = answer.ending else { throw Failure.unreadable(answer.error ?? "") }
        return Handwriting(text: text, ended: ended)
    }

    /// A line a model pack read, in the picture's pixels with a top-left origin.
    public struct Line: Codable, Sendable, Equatable {
        public var text: String
        public var box: CGRect
        public var confidence: Float

        public init(text: String, box: CGRect, confidence: Float) {
            self.text = text
            self.box = box
            self.confidence = confidence
        }
    }

    /// The text in the picture at `url`, assembled as Capture Text assembles it.
    ///
    /// - Parameters:
    ///   - joinsWrappedLines: whether lines a paragraph wraps onto are joined into one.
    ///   - pack: an installed PP-OCR model pack's folder, to read with it beside Vision (L2 beside L1).
    ///   - formulas: the installed formula pack's folder, to put the formulas in the picture into the text as LaTeX
    ///     (Docs/ocr.md › Formulas among text).
    ///   - vlm: the installed VLM pack's folder, to put the tables and charts in the picture into the text, a row a line
    ///     (Docs/ocr.md › The VLM pack), reading them for `seconds` at most.
    ///   - helper: the text reader.
    @concurrent
    public static func text(
        ofPictureAt url: URL, joinsWrappedLines: Bool, pack: URL? = nil, formulas: URL? = nil, vlm: URL? = nil, seconds: Double? = nil,
        languages: [String]? = nil,
        helper: URL, priority: QualityOfService = .userInitiated, resources: ActiveResources = .shared, timeout: Duration = .seconds(120),
        ownsTemporaryInput: Bool = false, keepAlive: Bool = true, onInvalidPack: (@Sendable (URL) -> Void)? = nil
    ) async throws -> String {
        let configuredLanguages = languages?.isEmpty == false ? languages : nil
        let job = Job(
            id: UUID().uuidString, path: url.path(percentEncoded: false), joinsWrappedLines: joinsWrappedLines, pack: pack?.path(percentEncoded: false),
            formulas: formulas?.path(percentEncoded: false), vlm: vlm?.path(percentEncoded: false), seconds: seconds,
            languages: configuredLanguages, keepAlive: keepAlive ? true : nil
        )
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout, temporaryInput: ownsTemporaryInput ? url : nil)
        if let path = answer.invalidPack, [job.pack, job.formulas, job.vlm].contains(path) {
            onInvalidPack?(URL(filePath: path, directoryHint: .isDirectory))
        }
        if let text = answer.text { return text }
        throw Failure.unreadable(answer.error ?? "")
    }

    /// A formula the formula pack found in a picture and read whole.
    public struct FoundFormula: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            /// Set apart, on a line of its own.
            case display
            /// Within a line of text.
            case inline
        }

        public var kind: Kind
        /// In the picture's pixels, top-left origin.
        public var box: CGRect
        public var latex: String

        public init(kind: Kind, box: CGRect, latex: String) {
            self.kind = kind
            self.box = box
            self.latex = latex
        }
    }

    /// A table or chart the VLM pack read in a picture, as rows of cells (a chart's data).
    public struct FoundTable: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable {
            case table
            /// A chart, read as its data.
            case chart
        }

        public var kind: Kind
        /// In the picture's pixels, top-left origin.
        public var box: CGRect
        public var rows: [[String]]
        /// Whether the model said it was done, rather than stopping at its length or the deadline.
        public var whole: Bool

        public init(kind: Kind, box: CGRect, rows: [[String]], whole: Bool) {
            self.kind = kind
            self.box = box
            self.rows = rows
            self.whole = whole
        }
    }

    /// The formulas the formula pack installed in `pack` finds in the picture at `url`, each read as LaTeX (Docs/ocr.md ›
    /// Formulas among text). `found` is told how many there are to read, before they are.
    @concurrent
    public static func formulas(
        ofPictureAt url: URL, pack: URL, helper: URL, found: (@Sendable (Int) -> Void)? = nil, priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared, timeout: Duration = .seconds(120), ownsTemporaryInput: Bool = false
    ) async throws -> [FoundFormula] {
        let counted: (@Sendable (Found) -> Void)? = found.map { found in { @Sendable counts in found(counts.formulas) } }
        return try await elements(ofPictureAt: url, formulas: pack, helper: helper, found: counted, priority: priority, resources: resources, timeout: timeout, ownsTemporaryInput: ownsTemporaryInput).formulas
    }

    /// How many formulas, and how many tables and charts, the reader found to read.
    public struct Found: Sendable, Equatable {
        public var formulas: Int
        public var tables: Int

        public init(formulas: Int, tables: Int) {
            self.formulas = formulas
            self.tables = tables
        }
    }

    /// The formulas the formula pack installed in `formulas` reads and the tables and charts the VLM pack installed in
    /// `vlm` reads in the picture at `url`, found in one run of the layout model (Docs/ocr.md › Formulas among text, ›
    /// The VLM pack); the VLM reads for `seconds` at most, and not at all while the system is short of memory, when
    /// `tablesLeft` says how many tables and charts were left to Vision (`pressure` stands in for the system's, to check
    /// that). `found` is told how many there are to read, before they are.
    ///
    /// Unless overridden, the process deadline accounts for the formula reading budget (30 seconds when `formulas` is
    /// requested) plus the VLM's `seconds` and a short allowance for startup, returning the completed elements and
    /// exiting (120 seconds when no VLM reading budget is given). Killing it at the VLM's own deadline alone would
    /// discard completed elements or terminate multi-formula runs prematurely.
    @concurrent
    public static func elements(
        ofPictureAt url: URL, formulas: URL? = nil, vlm: URL? = nil, seconds: Double? = nil, pressure: MemoryPressure? = nil, helper: URL,
        found: (@Sendable (Found) -> Void)? = nil, priority: QualityOfService = .userInitiated, resources: ActiveResources = .shared, timeout: Duration? = nil,
        ownsTemporaryInput: Bool = false, keepAlive: Bool = true
    ) async throws -> (formulas: [FoundFormula], tables: [FoundTable], tablesLeft: Int) {
        let vlmSeconds = vlm != nil ? seconds : nil
        let timeout = elementsTimeout(formulas: formulas, vlm: vlm, seconds: vlmSeconds, override: timeout)
        let job = Job(
            id: UUID().uuidString, path: url.path(percentEncoded: false), formulas: formulas?.path(percentEncoded: false),
            vlm: vlm?.path(percentEncoded: false), seconds: vlmSeconds, pressure: pressure, keepAlive: keepAlive ? true : nil
        )
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout, temporaryInput: ownsTemporaryInput ? url : nil, progress: found)
        if let formulas = answer.formulas { return (formulas, answer.tables ?? [], answer.tablesLeft ?? 0) }
        throw Failure.unreadable(answer.error ?? "")
    }

    /// Complete-run process deadline for `elements(...)`.
    static func elementsTimeout(formulas: URL?, vlm: URL?, seconds: Double?, override: Duration?) -> Duration {
        if let override { return override }
        guard vlm != nil, let seconds else { return .seconds(120) }
        if formulas != nil {
            // FormulaReader has a 30 s budget before the VLM runs; include it so Capture Text's short VLM wait
            // never hard-kills a multi-formula reading.
            return .seconds(30) + .seconds(seconds) + .seconds(5)
        }
        return .seconds(seconds) + .seconds(2)
    }

    /// The lines the pack in `pack` reads in the picture at `url`, alone, for the app to put beside its own reading.
    @concurrent
    public static func lines(
        ofPictureAt url: URL, pack: URL, helper: URL, priority: QualityOfService = .userInitiated, resources: ActiveResources = .shared, timeout: Duration = .seconds(120),
        ownsTemporaryInput: Bool = false, keepAlive: Bool = true
    ) async throws -> [Line] {
        let job = Job(id: UUID().uuidString, path: url.path(percentEncoded: false), pack: pack.path(percentEncoded: false), lines: true, keepAlive: keepAlive ? true : nil)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout, temporaryInput: ownsTemporaryInput ? url : nil)
        if let lines = answer.lines { return lines }
        throw Failure.unreadable(answer.error ?? "")
    }

    /// The compatibility Vision pipeline's complete lines, encoded by OMSOCR. Kept opaque here so
    /// OMSCore stays independent of OCR types; callers decode the payload as `[OCRLine]`.
    /// Runs in a fresh helper so stalled native work in the app cannot hold up this reading.
    /// Already recognized formulas may be merged there too, keeping adjacent-text repairs isolated;
    /// `inputLines` preserves the app's exact-text enrichment instead of reading the whole image again.
    @concurrent
    public static func visionLines(
        ofPictureAt url: URL, helper: URL, formulas: [FoundFormula]? = nil, inputLines: Data? = nil, priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared, timeout: Duration = .seconds(30)
    ) async throws -> Data {
        let job = Job(
            id: UUID().uuidString, path: url.path(percentEncoded: false), visionCompatibility: true,
            visionFormulas: formulas, visionInputLines: inputLines
        )
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout)
        if let lines = answer.visionLines { return lines }
        throw Failure.unreadable(answer.error ?? "")
    }

    /// Loads the pack in `pack` once, reading nothing: its first load compiles its models for the Neural Engine, which
    /// takes seconds, and later loads, in any run, find that done (Docs/ocr.md › The L2 pack).
    @concurrent
    public static func warm(pack: URL, helper: URL, priority: QualityOfService = .utility, resources: ActiveResources = .shared, timeout: Duration = .seconds(120)) async throws {
        let job = Job(id: UUID().uuidString, pack: pack.path(percentEncoded: false), warm: true)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout)
        if let error = answer.error { throw Failure.unreadable(error) }
    }

    /// What the formula pack read in a picture.
    public struct Formula: Sendable, Equatable {
        public var latex: String
        /// How the reading ended: `end` when the model finished the formula; `repeats`, `cacheFull`, or `deadline` when
        /// it was stopped.
        public var ended: TextReaderWire.Ending

        public init(latex: String, ended: TextReaderWire.Ending) {
            self.latex = latex
            self.ended = ended
        }

        /// Whether this is a formula to give the person: a whole reading with something in it.
        public var isFormula: Bool {
            ended == .end && !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The formula the formula pack installed in `pack` reads in the picture at `url` (Capture Formula; Docs/ocr.md ›
    /// The formula pack). Without the spaces at its ends that upstream's tidying leaves where it unwraps `\text{}`.
    @concurrent
    public static func formula(
        ofPictureAt url: URL, pack: URL, helper: URL, priority: QualityOfService = .userInitiated, resources: ActiveResources = .shared, timeout: Duration = .seconds(120),
        ownsTemporaryInput: Bool = false, keepAlive: Bool = true
    ) async throws -> Formula {
        let job = Job(id: UUID().uuidString, path: url.path(percentEncoded: false), formula: pack.path(percentEncoded: false), keepAlive: keepAlive ? true : nil)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout, temporaryInput: ownsTemporaryInput ? url : nil)
        if let latex = answer.latex, let ending = answer.ending {
            return Formula(latex: latex.trimmingCharacters(in: .whitespacesAndNewlines), ended: ending)
        }
        throw Failure.unreadable(answer.error ?? "")
    }

    /// Compiles the formula pack's models once, reading nothing, so the first Capture Formula doesn't wait on it.
    @concurrent
    public static func warm(formula pack: URL, helper: URL, priority: QualityOfService = .utility, resources: ActiveResources = .shared, timeout: Duration = .seconds(120)) async throws {
        let job = Job(id: UUID().uuidString, warm: true, formula: pack.path(percentEncoded: false))
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout)
        if let error = answer.error { throw Failure.unreadable(error) }
    }

    /// Removes what Core ML keeps in the reader's Caches folder of models that are gone (`CompiledModelCache`), after a
    /// pack was removed or replaced, reading nothing. Run in the reader, whose cache it is.
    /// - Returns: how many entries were removed.
    @concurrent
    @discardableResult
    public static func tidy(helper: URL, priority: QualityOfService = .utility, resources: ActiveResources = .shared, timeout: Duration = .seconds(120)) async throws -> Int {
        TextReaderProcesses.shared.evictIdleWorkers()
        let job = Job(id: UUID().uuidString, tidy: true)
        let answer = try await run(job, helper: helper, priority: priority, resources: resources, timeout: timeout)
        if let removed = answer.removed { return removed }
        throw Failure.unreadable(answer.error ?? "")
    }

    private typealias Job = TextReaderWire.Job
}
