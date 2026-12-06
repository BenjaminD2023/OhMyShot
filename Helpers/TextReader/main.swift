// OhMyShot Text Reader: reads the text in pictures for Capture History's search, in a process of its own.
//
// Vision keeps its models and the memory a recognition used for as long as the process lives, and has no way
// to let them go (Docs/perf.md, M2). Reading every capture inside the app would keep a menu bar app that is
// otherwise 40 MB at 70 MB or more for good; this process takes that memory with it when it exits.
//
// The Shortcuts action Recognize Text in Image reads here too, for the same reason: the app then stays as small
// after it as before. So do Capture Formula and the formulas found among text: the formula pack's models take about
// 290 MB while they read.
//
// Input, on standard input: one JSON object per line, {"id": "…", "path": "/…/picture.png"}, and for a reading
// assembled as Capture Text assembles it, "joinsWrappedLines": true or false (without it, the text kept for the
// history's search). With "pack": "/…/Model Packs/<id>/<version>", a PP-OCR model pack reads beside Vision where the
// picture holds Chinese or Japanese (L2 beside L1, Docs/ocr.md › L2 beside L1); its models are loaded once a run, and
// a pack that won't load leaves Vision's reading alone. With "lines": true as well, the pack reads the picture alone
// and the answer holds its lines, for the app to put beside its own reading. With "warm": true and a pack (no path),
// the pack's models are loaded and nothing is read: their first load compiles them for the Neural Engine. With
// "formula": "/…/Model Packs/<id>/<version>" instead, the formula pack reads the picture as one formula (Capture Formula;
// Docs/ocr.md › The formula pack), and with "warm" its models are compiled. With "formulas": the formula pack's folder,
// the pack finds the formulas in the picture and reads each (Docs/ocr.md › Formulas among text): the answer holds them,
// after a line {"id": "…", "found": 3} saying how many there are to read; with "joinsWrappedLines" as well, the text is
// read as above and the formulas put into it, as LaTeX. With "tidy": true, nothing is read: what Core ML keeps in this
// process's Caches folder of models that are gone is removed (CompiledModelCache). With "vlm": the VLM pack's folder,
// alone or beside "formulas", the tables and charts the layout model finds are read with the VLM too (Docs/ocr.md › The
// VLM pack), one layout run serving both packs: the answer holds them as rows of cells, and with "joinsWrappedLines"
// the text holds those that bear themselves out against Vision's reading, a row a line; "seconds" is how long the VLM
// may read before what is left stays as Vision read it. With the system's memory pressure past normal (or "pressure":
// "warning" or "critical" said for it), the VLM isn't loaded and the tables and charts stay as Vision read them, the
// answer saying how many with "tablesLeft". With "vlm" and "task": "ocr", "table", "formula", or "chart",
// the VLM reads the picture as that. "ocr" is the bounded handwriting mode; with "warm" nothing is read.
// Output, on standard output: one JSON object per line as each picture is read, in order,
// {"id": "…", "text": "…"}, {"id": "…", "lines": [{"text": "…", "box": [[x, y], [width, height]], "confidence": 0.9}]},
// {"id": "…", "latex": "…", "ending": "end"} (or "repeats", "cacheFull", "deadline": not a whole formula),
// {"id": "…", "found": 3, "foundTables": 1} first for those, {"id": "…", "formulas": [{"kind": "inline", "box": [[x, y], [width, height]], "latex": "…"}], "tables": [{"kind":
// "table", "box": …, "rows": [["…"]], "whole": true}], "tablesLeft": 1},
// {"id": "…", "removed": 2}, {"id": "…", "text": "…", "ending": "end"} (or "length", "repeats", "stopped") for the VLM pack, or
// {"id": "…", "error": "…"}. The process exits once its input ends and every picture is
// read.
//
// The messages are OMSCore's (`TextReaderWire`), which the app sends and reads with: the fields of a job and an answer
// are declared once, there, for both sides.

import CoreGraphics
import Foundation
import ImageIO
import OMSCore
import OMSOCR
import OMSVLM

typealias Job = TextReaderWire.Job
typealias Answer = TextReaderWire.Answer

extension TextReaderWire.Ending {
    /// How the formula pack's reading ended, by the same name.
    nonisolated init(_ ending: FormulaReading.Ending) {
        switch ending {
        case .end: self = .end
        case .repeats: self = .repeats
        case .cacheFull: self = .cacheFull
        case .deadline: self = .deadline
        }
    }

    /// How the VLM pack's reading ended, by the same name.
    nonisolated init(_ ending: PaddleOCRVL.Ending) {
        switch ending {
        case .end: self = .end
        case .length: self = .length
        case .repeats: self = .repeats
        case .stopped: self = .stopped
        }
    }
}

extension TextReaderTool.FoundFormula.Kind {
    /// A formula's region kind: only display and inline regions are read as formulas (`Kind.isFormula`).
    nonisolated init(_ kind: LayoutFinder.Region.Kind) {
        self = kind == .display ? .display : .inline
    }
}

extension TextReaderTool.FoundTable.Kind {
    nonisolated init(_ kind: TableMerge.Table.Kind) {
        switch kind {
        case .table: self = .table
        case .chart: self = .chart
        }
    }
}

var pipelines: [[String]: VisionPipeline] = [:]

func pipeline(for languages: [String]?) -> VisionPipeline {
    let key = languages ?? []
    if let existing = pipelines[key] { return existing }
    var options = key.isEmpty ? VisionPipeline.Options.preferred() : VisionPipeline.Options.configured(key)
    // A model's first use on this Mac can take seconds; nothing waits on this process.
    options.timeout = .seconds(60)
    let created = VisionPipeline(options: options)
    pipelines[key] = created
    return created
}

/// The packs' readers, loaded the first time a job names them.
var packReaders: [String: PPOCRReader] = [:]

struct UnloadablePack: Error {
    let path: String
}

func reader(for pack: String) async throws -> PPOCRReader {
    if let reader = packReaders[pack] { return reader }
    let reader: PPOCRReader
    do { reader = try await PPOCRReader.load(from: URL(filePath: pack, directoryHint: .isDirectory)) }
    catch { throw UnloadablePack(path: pack) }
    packReaders[pack] = reader
    return reader
}

/// The formula packs' readers, loaded the first time a job names them.
var formulaReaders: [String: FormulaReader] = [:]

func formulaReader(for pack: String) async throws -> FormulaReader {
    if let reader = formulaReaders[pack] { return reader }
    let reader: FormulaReader
    do { reader = try await FormulaReader.load(from: URL(filePath: pack, directoryHint: .isDirectory)) }
    catch { throw UnloadablePack(path: pack) }
    formulaReaders[pack] = reader
    return reader
}

/// The VLM packs' readers, loaded the first time a job names them.
var vlmReaders: [String: PaddleOCRVLReader] = [:]

func vlmReader(for pack: String) throws -> PaddleOCRVLReader {
    if let reader = vlmReaders[pack] { return reader }
    let reader: PaddleOCRVLReader
    do { reader = try PaddleOCRVLReader.load(from: URL(filePath: pack, directoryHint: .isDirectory)) }
    catch { throw UnloadablePack(path: pack) }
    vlmReaders[pack] = reader
    return reader
}

/// The VLM pack's layout model: the formula pack's own (the same file) with its kinds, as `layout.json` says them.
struct VLMLayout: Decodable {
    let layout: FormulaConfiguration.Layout
    let computeUnits: String
}

/// The layout models, keyed by pack folder + model file + compute units so toggling table/chart classes on or off
/// (e.g. terminal vs non-terminal captures, or `warmFormula` followed by `elements`) reuses the already-loaded Core ML
/// model instead of loading a second 145 MB copy.
var layoutModels: [String: LayoutFinder] = [:]

private struct LayoutSource {
    let folder: String
    var layout: FormulaConfiguration.Layout
    let units: String

    static func formula(at path: String) throws -> Self {
        do {
            let configuration = try FormulaConfiguration.load(from: URL(filePath: path, directoryHint: .isDirectory))
            return Self(folder: path, layout: configuration.layout, units: configuration.computeUnits)
        } catch { throw UnloadablePack(path: path) }
    }

    static func vlm(at path: String) throws -> Self {
        do {
            let data = try Data(contentsOf: URL(filePath: path).appending(path: "layout.json"))
            let configuration = try JSONDecoder().decode(VLMLayout.self, from: data)
            return Self(folder: path, layout: configuration.layout, units: configuration.computeUnits)
        } catch { throw UnloadablePack(path: path) }
    }

    static func resolve(formulas: String?, vlm: String?) throws -> Self {
        let formulaSource = try formulas.map(Self.formula(at:))
        let vlmSource = try vlm.map(Self.vlm(at:))
        guard var source = formulaSource else {
            guard let vlmSource else { throw OCRError.unreadableImage }
            return vlmSource
        }
        if let vlmSource { source.layout.classes.merge(vlmSource.layout.classes) { formula, _ in formula } }
        return source
    }
}

func layoutFinder(formulas: String?, vlm: String?) async throws -> LayoutFinder {
    let source = try LayoutSource.resolve(formulas: formulas, vlm: vlm)
    let key = "\(source.folder)\n\(source.layout.file)\n\(source.units)"
    if let existing = layoutModels[key] {
        return existing.withConfiguration(source.layout)
    }
    let finder: LayoutFinder
    do { finder = try await LayoutFinder.load(from: URL(filePath: source.folder, directoryHint: .isDirectory), layout: source.layout, units: source.units) }
    catch { throw UnloadablePack(path: source.folder) }
    layoutModels[key] = finder
    return finder
}

/// The formulas the formula pack reads and the tables and charts the VLM pack reads in the picture in `file`, as one
/// layout run finds them, `found` told how many formulas and how many tables there are to read; none in a picture too large to look in
/// (`LayoutFinder.finds`), which isn't decoded for it. The VLM reads until `seconds` have gone, and tables and charts
/// still waiting then are left out; with the system's memory `pressure` past normal, the VLM isn't loaded at all and
/// every table and chart is left out (`left`).
func elements(
    inPictureAt file: URL, formulas formulaPack: String?, vlm vlmPack: String?, seconds: Double?, pressure: MemoryPressure,
    found: @escaping @Sendable (Int, Int) -> Void
) async throws -> (image: CGImage, formulas: [FormulaMerge.Formula], tables: [TableMerge.Table], left: Int, vlmUsed: Bool)? {
    let started = ContinuousClock.now
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
          LayoutFinder.finds(width: width, height: height)
    else {
        found(0, 0)
        return nil
    }
    let image = try PictureText.image(at: file)
    let regions = try await layoutFinder(formulas: formulaPack, vlm: vlmPack).regions(in: image)
    let formulaRegions = formulaPack == nil ? [] : regions.filter(\.kind.isFormula)
    var tableRegions = vlmPack == nil ? [] : regions.filter { !$0.kind.isFormula }
    // The VLM's 2.6 GB would push other apps' memory out to disk when the system is short of it already.
    let left = pressure > .normal ? tableRegions.count : 0
    if left > 0 { tableRegions = [] }
    found(formulaRegions.count, tableRegions.count)
    // The formula models, 185 MB, are loaded only for a picture that holds a formula; the VLM, 1.1 GB, for one that holds a
    // table or chart.
    var formulas: [FormulaMerge.Formula] = []
    if let formulaPack, !formulaRegions.isEmpty {
        formulas = try await formulaReader(for: formulaPack).formulas(in: image, regions: formulaRegions)
    }
    var tables: [TableMerge.Table] = []
    var vlmUsed = false
    if let vlmPack, !tableRegions.isEmpty {
        guard MemoryPressure.current() == .normal else { return (image, formulas, [], tableRegions.count, false) }
        let deadline = seconds.map { started + .milliseconds(Int($0 * 1000)) }
        if deadline.map({ ContinuousClock.now < $0 }) ?? true {
            vlmUsed = true
            tables = try readTables(in: image, regions: tableRegions, pack: vlmPack, deadline: deadline)
        }
    }
    return (image, formulas, tables, left, vlmUsed)
}

private func readTables(
    in image: CGImage, regions: [LayoutFinder.Region], pack: String, deadline: ContinuousClock.Instant?
) throws -> [TableMerge.Table] {
    guard deadline.map({ ContinuousClock.now < $0 }) ?? true else { return [] }
    let reader = try vlmReader(for: pack)
    var tables: [TableMerge.Table] = []
    for region in regions {
        if let deadline, ContinuousClock.now >= deadline { break }
        if let table = readTable(in: image, region: region, reader: reader, deadline: deadline) { tables.append(table) }
    }
    return tables
}

private func readTable(
    in image: CGImage, region: LayoutFinder.Region, reader: PaddleOCRVLReader, deadline: ContinuousClock.Instant?
) -> TableMerge.Table? {
    let chart = region.kind == .chart
    do {
        guard let reading = try reader.read(image, region: region.box, task: chart ? .chart : .table, deadline: deadline) else { return nil }
        let rows = chart ? TableText.rows(chart: reading.text) : TableText.rows(otsl: reading.text)
        return TableMerge.Table(kind: chart ? .chart : .table, box: region.box, rows: rows, isWhole: reading.ending == .end)
    } catch {
        FileHandle.standardError.write(Data("The VLM skipped a \(chart ? "chart" : "table") region: \(error)\n".utf8))
        return nil
    }
}

/// The picture in `file` put straight as `how` says, in a PNG of its own for the layout model to find its tables and
/// formulas in, and the picture itself; nil when it can't be.
func straightened(_ file: URL, _ how: Straightening) -> (file: URL, original: CGImage)? {
    guard let image = try? PictureText.image(at: file), let picture = how.picture(from: image) else { return nil }
    let url = FileManager.default.temporaryDirectory.appending(path: "straightened-\(UUID().uuidString).png")
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, picture, nil)
    return CGImageDestinationFinalize(destination) ? (url, image) : nil
}

/// The system's memory pressure, or what the job says to take it to be.
func pressure(for job: Job) -> MemoryPressure {
    max(job.pressure ?? .normal, MemoryPressure.current())
}

/// The picture the job names, for a job that reads one.
func picture(of job: Job) throws -> URL {
    guard let path = job.path else { throw OCRError.unreadableImage }
    return URL(filePath: path)
}

/// L1, with the pack beside it when it loads.
func reading(with pack: String?, languages: [String]?) async -> (engine: any OCREngine, invalidPack: String?) {
    let vision = pipeline(for: languages)
    guard let pack else { return (vision, nil) }
    do {
        return (PairedReading(first: vision, second: try await reader(for: pack)), nil)
    } catch {
        FileHandle.standardError.write(Data("The pack at \(pack) didn't load: \(error)\n".utf8))
        return (vision, pack)
    }
}

let encoder = JSONEncoder()
encoder.outputFormatting = [.withoutEscapingSlashes]
let output = FileHandle.standardOutput

/// A line written at once, from whatever is running: how many formulas and tables there are to read goes out before
/// they are read, while the VLM keeps this actor busy.
nonisolated func sendNow(_ answer: Answer) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    guard var line = try? encoder.encode(answer) else { return }
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

func send(_ value: Answer) {
    var answer = value
    if answer.progress == nil && currentJobReusesProcess && (!formulaReaders.isEmpty || !vlmReaders.isEmpty) { answer.retire = true }
    guard var line = try? encoder.encode(answer) else { return }
    line.append(0x0A)
    output.write(line)
}

var currentJobReusesProcess = false
func sendFinal(_ answer: Answer, for job: Job, vlmUsed: Bool = false, allowKeepAlive: Bool = true) {
    var answer = answer
    let warming: Bool
    switch job.mode {
    case .warmFormula, .warmVLM: warming = true
    default: warming = false
    }
    // Heavy readers stay warm only until their first answer, then release with the process.
    if allowKeepAlive, answer.error == nil, job.keepAlive == true, job.mode != .tidy,
       warming || (formulaReaders.isEmpty && vlmReaders.isEmpty) {
        answer.keepAlive = true
        if !vlmReaders.isEmpty { answer.vlmLoaded = true }
        if vlmUsed { answer.vlmUsed = true }
    }
    send(answer)
}

for try await line in FileHandle.standardInput.bytes.lines {
    guard let job = try? JSONDecoder().decode(Job.self, from: Data(line.utf8)) else { continue }
    let activity = job.reusesProcess == true
        ? ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Recognize selected text") : nil
    defer { if let activity { ProcessInfo.processInfo.endActivity(activity) } }
    do {
        currentJobReusesProcess = job.reusesProcess == true
        if let compatibility = job.visionCompatibility {
            guard let path = job.path else { throw OCRError.unreadableImage }
            var options = VisionPipeline.Options.preferred()
            options.timeout = .seconds(30)
            options.overallTimeout = .seconds(30)
            options.prefersCompatibilityRecognition = compatibility
            let recovery = VisionPipeline(options: options)
            let lines: [OCRLine]
            if let formulas = job.visionFormulas, !formulas.isEmpty {
                let image = try PictureText.image(at: URL(filePath: path))
                let input: [OCRLine]
                if let encoded = job.visionInputLines {
                    input = try JSONDecoder().decode([OCRLine].self, from: encoded)
                } else {
                    input = try await recovery.recognize(image).lines
                }
                lines = await recovery.lines(input, with: formulas.map { formula in
                    FormulaMerge.Formula(kind: formula.kind == .display ? .display : .inline, box: formula.box, latex: formula.latex)
                }, in: image)
            } else {
                lines = try await recovery.recognize(fileAt: URL(filePath: path)).lines
            }
            send(Answer(id: job.id, visionLines: try JSONEncoder().encode(lines)))
            continue
        }
        switch job.mode {
        case .tidy:
            // Core ML keeps its cache under the process's bundle identifier, which the Info.plist in this binary names.
            let removed = Bundle.main.bundleIdentifier.map { CompiledModelCache.removeStale(in: CompiledModelCache.folder(forBundleIdentifier: $0)) }
            sendFinal(Answer(id: job.id, removed: removed?.count ?? 0), for: job, allowKeepAlive: false)
        case .warmVLM(let pack):
            guard pressure(for: job) == .normal else {
                sendFinal(Answer(id: job.id, memoryPressure: true), for: job, allowKeepAlive: false)
                continue
            }
            _ = try vlmReader(for: pack)
            sendFinal(Answer(id: job.id, text: ""), for: job, vlmUsed: true)
        case .vlm(let pack, let task):
            guard pressure(for: job) == .normal else {
                sendFinal(Answer(id: job.id, memoryPressure: true), for: job, allowKeepAlive: false)
                continue
            }
            let file = try picture(of: job)
            guard let task = PaddleOCRVLReader.Task(rawValue: task) else { throw OCRError.unreadableImage }
            let deadline = task == .ocr ? ContinuousClock.now + PaddleOCRVLReader.handwritingTimeLimit : nil
            let reading = try vlmReader(for: pack).read(fileAt: file, task: task, deadline: deadline)
            sendFinal(Answer(id: job.id, text: reading.text, ending: .init(reading.ending)), for: job, vlmUsed: true)
        case .warmFormula(let pack):
            _ = try await formulaReader(for: pack)
            _ = try await layoutFinder(formulas: pack, vlm: nil)
            sendFinal(Answer(id: job.id, text: ""), for: job)
        case .formula(let pack):
            let reader = try await formulaReader(for: pack)
            let reading = try await reader.read(fileAt: picture(of: job))
            sendFinal(Answer(id: job.id, latex: reading.latex, ending: .init(reading.ending)), for: job)
        case .warmPack(let pack):
            _ = try await reader(for: pack)
            sendFinal(Answer(id: job.id, text: ""), for: job)
        case .lines(let pack):
            let file = try picture(of: job)
            let lines = try await reader(for: pack).recognize(fileAt: file).lines
            sendFinal(Answer(id: job.id, lines: lines.map { TextReaderTool.Line(text: $0.text, box: $0.box, confidence: $0.confidence) }), for: job)
        case .elements:
            let id = job.id
            let found = try await elements(
                inPictureAt: picture(of: job), formulas: job.formulas, vlm: job.vlm, seconds: job.seconds, pressure: pressure(for: job)
            ) { formulas, tables in
                sendNow(.found(id: id, formulas: formulas, tables: tables))
            }
            sendFinal(Answer(
                id: job.id,
                formulas: (found?.formulas ?? []).map { TextReaderTool.FoundFormula(kind: .init($0.kind), box: $0.box, latex: $0.latex) },
                tables: (found?.tables ?? []).map { TextReaderTool.FoundTable(kind: .init($0.kind), box: $0.box, rows: $0.rows, whole: $0.isWhole) },
                tablesLeft: found.map { $0.left > 0 ? $0.left : nil } ?? nil
            ), for: job, vlmUsed: found?.vlmUsed == true)
        case .text:
            let file = try picture(of: job)
            let vision = pipeline(for: job.languages)
            let primary = await reading(with: job.pack, languages: job.languages)
            var result = try await primary.engine.recognize(fileAt: file)
            var invalidPack = primary.invalidPack
            var vlmUsed = false
            // Formulas and tables only add to the text: when finding them fails, the text goes as Vision read it.
            if job.formulas != nil || job.vlm != nil {
                do {
                    // A photograph of a page Vision read put straight: its tables and formulas are read on it straightened too.
                    let straight = result.straightening.flatMap { straightened(file, $0) }
                    defer { if let straight { try? FileManager.default.removeItem(at: straight.file) } }
                    if var found = try await elements(
                        inPictureAt: straight?.file ?? file, formulas: job.formulas, vlm: job.vlm, seconds: job.seconds,
                        pressure: pressure(for: job), found: { _, _ in }
                    ) {
                        if let straight, let how = result.straightening {
                            found.image = straight.original
                            found.formulas = found.formulas.map { FormulaMerge.Formula(kind: $0.kind, box: how.original($0.box), latex: $0.latex) }
                            found.tables = found.tables.map { $0.original(through: how) }
                        }
                        vlmUsed = found.vlmUsed
                        if !found.formulas.isEmpty { result.lines = await vision.lines(result.lines, with: found.formulas, in: found.image) }
                        if !found.tables.isEmpty {
                            let picture = CGRect(x: 0, y: 0, width: found.image.width, height: found.image.height)
                            result.lines = TableMerge.merged(result.lines, with: found.tables, in: picture).lines
                        }
                    }
                } catch let failure as UnloadablePack {
                    invalidPack = invalidPack ?? failure.path
                } catch {}
            }
            let text = job.joinsWrappedLines.map { TextAssembler.assemble(result.lines, options: .init(joinsWrappedLines: $0)) } ?? result.text
            sendFinal(Answer(id: job.id, text: text, invalidPack: invalidPack), for: job, vlmUsed: vlmUsed, allowKeepAlive: invalidPack == nil)
        }
    } catch let failure as UnloadablePack {
        sendFinal(Answer(id: job.id, error: "invalidModelPack", invalidPack: failure.path), for: job, allowKeepAlive: false)
    } catch {
        sendFinal(Answer(id: job.id, error: String(describing: error)), for: job)
    }
    if job.reusesProcess == true && (!formulaReaders.isEmpty || !vlmReaders.isEmpty) { break }
}
