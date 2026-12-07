import AppKit
import Foundation
import Observation
import OMSCapture
import OMSCore
import OMSOCR
import OMSUI
import OSLog
import UniformTypeIdentifiers

private typealias CloudTextReader = (model: CloudModel, read: @Sendable (CGImage, Bool) async throws -> CloudReading)
private typealias ElementsTask = Task<TextRecognitionWindowController.Elements.Found, Never>

private struct TextDelivery {
    let selection: CGRect
    let joinLines: Bool
    let copiesToClipboard: Bool
    let clipboard: Int
    let usesCloud: Bool
    let done: ((String?) -> Void)?

    var clipboardChanged: Bool {
        usesCloud && copiesToClipboard && NSPasteboard.general.changeCount != clipboard
    }
}

extension TextCaptureCoordinator {
    /// The URL API's `capture-text` with a file: its text goes to the clipboard as a selection's does, the card (when
    /// it is on) by the pointer. Nothing is highlighted: the picture is not on screen.
    /// - Parameter copiesToClipboard: false for a shortcut's action, which hands the text on instead.
    func recognize(fileAt url: URL, joinLines: Bool, copiesToClipboard: Bool = true, done: ((String?) -> Void)? = nil) async {
        await runReading(done: done) { [self] in
            let loaded = await Self.load(.file(url), fallbackScale: 1)
            guard !Task.isCancelled else { done?(nil); return }
            guard let loaded else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to recognize its text")
                highlight.finish(copied: nil, announces: true)
                done?(nil)
                return
            }
            await recognize(
                loaded.image, selection: CGRect(origin: NSEvent.mouseLocation, size: .zero),
                joinLines: joinLines, copiesToClipboard: copiesToClipboard, done: done
            )
        }
    }

    /// A picture's text as Capture Text puts it together, or nil when it has none; nothing is copied or shown. For a
    /// shortcut's Recognize Text in Image.
    func text(in image: CGImage, joinLines: Bool) async -> String? {
        do {
            let lines = try await pipeline.recognize(image).lines
            let text = TextAssembler.assemble(lines, options: .init(joinsWrappedLines: joinLines))
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            if !Task.isCancelled { onTextRecognized?() }
            return text
        } catch {
            Log.capture.error("Recognizing a shortcut's picture failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// A picture file's text as Capture Text puts it together, or nil when it has none; nothing is copied or shown. It is
    /// read on this Mac, never by the cloud model: in the text reader, with the second reading, formula, and VLM packs
    /// installed, so the app is no larger after it (Docs/perf.md, M5 — power gate), or here while the reader isn't in
    /// the app. For a shortcut's Recognize Text in Image, and Copy Text on a Quick Access card or in Capture History.
    func text(ofPictureAt url: URL, joinLines: Bool, ownsTemporaryInput: Bool = false) async throws -> String? {
        guard let reader = readers?() else {
            defer { if ownsTemporaryInput { try? FileManager.default.removeItem(at: url) } }
            guard let loaded = await Self.load(.file(url), fallbackScale: 1) else { return nil }
            return await text(in: loaded.image, joinLines: joinLines)
        }
        do {
            let text = try await TextReaderTool.text(
                ofPictureAt: url, joinsWrappedLines: joinLines, pack: reader.second?.folder,
                formulas: reader.formula, vlm: reader.vlm, seconds: reader.vlm != nil ? Self.panelTableWait : nil,
                languages: settings.ocrLanguages,
                helper: reader.helper, ownsTemporaryInput: ownsTemporaryInput, onInvalidPack: reader.onInvalidPack
            )
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        } catch let failure as TextReaderTool.Failure {
            if case .invalidPack(let folder) = failure { reader.onInvalidPack?(folder) }
            // As Capture Text's own reading does: no text, rather than an error.
            Log.capture.error("Recognizing a picture's text failed: \(String(describing: failure), privacy: .public)")
            return nil
        }
    }

    private var showsCard: Bool { settings.showTextResult }

    /// With the formula pack installed, the formulas in the picture are found and read in the text reader beside Vision's
    /// reading, and the text copied holds each as LaTeX (Docs/ocr.md › Formulas among text); with the VLM pack, its tables
    /// and charts, a row a line, where they bear themselves out (Docs/ocr.md › The VLM pack); the highlight stays on until
    /// they are in. While Settings has Capture Text read with the cloud model (and `allowsCloud`), the picture goes
    /// to it beside them, and its text is copied once it comes; when it can't read the picture (or takes over
    /// `cloudWait`), this Mac's reading is copied, and the card says so even when it is off.
    ///
    /// While Settings says so, the app under `place` (where the picture was on screen) is asked for the text it shows
    /// where Vision read its lines, and the lines it shows alike take its characters (L0, Docs/ocr.md › Text from apps);
    /// the card then says the text came from that app. The cloud model's text, when it comes, is copied as it reads.
    func recognize(
        _ image: CGImage, selection: CGRect, place: AppTextPlace? = nil, joinLines: Bool, copiesToClipboard: Bool, allowsCloud: Bool = false,
        capturedScale: CGFloat? = nil,
        done: ((String?) -> Void)? = nil
    ) async {
        guard !Task.isCancelled else { done?(nil); return }
        let capturedScale = capturedScale ?? (selection.width > 0 ? CGFloat(image.width) / selection.width : 1)
        var snapshot = CapturedSnapshot(
            image: image, scale: capturedScale, source: String(localized: "Screen Area"), place: place, allowsCloud: allowsCloud
        )
        let probe = LatencyProbe("ocr.recognize")
        let clipboard = NSPasteboard.general.changeCount
        let cloud = allowsCloud ? captureTextCloud?() : nil
        let delivery = TextDelivery(selection: selection, joinLines: joinLines, copiesToClipboard: copiesToClipboard,
                                    clipboard: clipboard, usesCloud: cloud != nil, done: done)
        let cloudReading = startCloudReading(cloud, image: image, delivery: delivery)
        waitingForCloud = cloudReading
        let reader = readers?()
        let second = settings.usesSecondReadingInCaptureText ? reader?.second : nil
        var formulas = startElementReading(reader, image: image, place: place)
        defer {
            cloudReading?.cancel()
            formulas?.cancel()
        }
        let currentPipeline = pipeline
        let localDeadline = ContinuousClock.now + .seconds(60)
        let vision = await readVisionLines(image, deadline: localDeadline)
        let visionLines = vision.lines
        guard !Task.isCancelled else { done?(nil); return }
        // A photograph of a page Vision read put straight: its tables and formulas are read on it straightened too.
        if let how = vision.lines?.compactMap(\.straightening).first, formulas != nil, let picture = await how.drawn(from: image) {
            formulas?.cancel()
            formulas = startElementReading(reader, image: picture, place: place, straightening: how)
        }
        if let visionLines {
            snapshot.cachedLines = visionLines
        }
        // Asked at once, while the screen still shows what the picture does: before any wait for the cloud model.
        let appText = Self.appText(for: visionLines, in: settings.readsAppText ? place : nil, layout: displays.layout)

        var note: String?
        if let cloud, let cloudReading {
            guard let fallback = await finishCloudReading(cloudReading, cloud: cloud, snapshot: &snapshot,
                                                          formulas: formulas, probe: probe, delivery: delivery) else { return }
            note = fallback
        }
        guard var lines = visionLines else {
            formulas?.cancel()
            finishEmptyReading(snapshot, note: note ?? vision.failure, delivery: delivery)
            return
        }
        await refineSecondReading(&lines, image: image, reader: reader, second: second, snapshot: &snapshot)
        let appNote = await mergeAppReading(appText, into: &lines)
        if let formulas, !(await mergeElements(formulas, lines: &lines, image: image, pipeline: currentPipeline, reader: vision.reader, deadline: localDeadline, snapshot: &snapshot)) {
            done?(nil)
            return
        }
        snapshot.cachedLines = lines
        probe.end()

        guard !Task.isCancelled else { done?(nil); return }
        await presentRecognizedLines(lines, snapshot: snapshot, note: note, appNote: appNote, delivery: delivery)
    }

    private func startCloudReading(
        _ cloud: CloudTextReader?, image: CGImage, delivery: TextDelivery
    ) -> Task<CloudReading, any Error>? {
        let selection = delivery.selection
        if let cloud, !cloud.model.isLocal, selection.width > 0, selection.height > 0 {
            let host = cloud.model.host ?? cloud.model.displayName
            highlight.updateStatus(String(localized: "Sending to \(host)… · Esc"))
        }
        let joinLines = delivery.joinLines
        return cloud.map { cloud in Task { try await cloud.read(image, joinLines) } }
    }

    /// - Parameter straightening: how `image` was put straight from the picture captured, whose pixels what is found is
    ///   handed back in.
    private func startElementReading(
        _ reader: TextReaderPacks.Installed?, image: CGImage, place: AppTextPlace?, straightening: Straightening? = nil
    ) -> ElementsTask? {
        let vlm = reader?.vlm.flatMap { isTerminal(place) ? nil : $0 }
        if reader?.vlm != nil, vlm == nil, straightening == nil { Log.capture.notice("Capture Text leaves the tables to Vision: the picture is of a terminal") }
        return reader.flatMap { reader in
            guard reader.formula != nil || vlm != nil else { return nil }
            return Task {
                let found = await Self.elements(in: image, formulas: reader.formula, vlm: vlm, seconds: vlm != nil ? Self.tableWait : nil,
                                                helper: reader.helper, worker: elementTextReader, onInvalidPack: reader.onInvalidPack)
                return straightening.map { found.original(through: $0) } ?? found
            }
        }
    }

    private func readVisionLines(
        _ image: CGImage, deadline: ContinuousClock.Instant
    ) async -> (lines: [OCRLine]?, reader: (worker: TextReaderWorker, compatibility: Bool)?, failure: String?) {
        let probe = LatencyProbe("ocr.vision")
        defer { probe.end() }
        do {
            #if DEBUG
            if let stall = debugStall { try await Task.sleep(for: stall) }
            #endif
            let result = try await captureTextLines(in: image, deadline: deadline)
            return (result.lines, result.reader, nil)
        } catch {
            if !Task.isCancelled { Log.capture.error("Capture Text failed to recognize: \(String(describing: error), privacy: .public)") }
            let failure: String?
            if error as? OCRError == .timedOut || error as? TextReaderTool.Failure == .timedOut {
                failure = String(localized: "Text recognition took too long. Try the selection again.")
            } else if !(error is CancellationError) {
                failure = String(localized: "Text recognition failed. Try the selection again.")
            } else { failure = nil }
            return (nil, nil, failure)
        }
    }

    private func finishCloudReading(
        _ cloudReading: Task<CloudReading, any Error>, cloud: CloudTextReader, snapshot: inout CapturedSnapshot,
        formulas: ElementsTask?, probe: LatencyProbe, delivery: TextDelivery
    ) async -> String? {
        let selection = delivery.selection
        if cloud.model.isLocal, selection.width > 0, selection.height > 0 {
            let host = cloud.model.host ?? cloud.model.displayName
            highlight.updateStatus(String(localized: "Sending to \(host)… · Esc"))
        }
        let started = ContinuousClock.now
        let outcome = await Self.first(cloudReading, within: Self.cloudWait)
        guard !Task.isCancelled else { delivery.done?(nil); return nil }
        waitingForCloud = nil
        let note: String
        switch outcome {
        case .success(let cloudText)? where !cloudText.isComplete:
            snapshot.cachedCloud = cloudText
            note = String(localized: "\(cloud.model.displayName) stopped before the end of the text. Using this Mac’s reading instead.")
        case .success(let cloudText)?:
            snapshot.cachedCloud = cloudText
            let text = cloudText.text
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                deliverCloudText(text, cloud: cloud, snapshot: snapshot, started: started, formulas: formulas, probe: probe, delivery: delivery)
                return nil
            }
            note = String(localized: "\(cloud.model.displayName) found no text, so this Mac’s reading was copied.")
        case .failure(let error)?:
            note = String(localized: "\(cloud.model.displayName) couldn’t read it, so this Mac’s reading was copied: \(error.localizedDescription)")
        case nil:
            cloudReading.cancel()
            note = String(localized: "\(cloud.model.displayName) took too long, so this Mac’s reading was copied.")
        }
        highlight.updateStatus(nil)
        Log.capture.notice("Capture Text falls back to this Mac's reading: the cloud model gave no complete text")
        return note
    }

    private func deliverCloudText(
        _ text: String, cloud: CloudTextReader, snapshot: CapturedSnapshot, started: ContinuousClock.Instant,
        formulas: ElementsTask?, probe: LatencyProbe, delivery: TextDelivery
    ) {
        onTextRecognized?()
        formulas?.cancel()
        probe.end()
        last = nil
        let readBy = String(localized: "Read by \(cloud.model.displayName)")
        Log.capture.notice("Capture Text read \(text.count, privacy: .public) characters with the cloud model, \(String(describing: ContinuousClock.now - started), privacy: .public) after Vision's reading")
        if delivery.clipboardChanged {
            keepUncopied(text, note: readBy, near: delivery.selection, openInPanel: openInPanel(for: snapshot))
            delivery.done?(nil)
            return
        }
        if delivery.copiesToClipboard { copy(text) }
        highlight.finish(copied: text, announces: !showsCard)
        if showsCard {
            presentCard(.copied(text: text, joined: delivery.joinLines, canJoin: false), near: delivery.selection,
                        note: readBy, openInPanel: openInPanel(for: snapshot))
        }
        delivery.done?(text)
    }

    private func refineSecondReading(
        _ lines: inout [OCRLine], image: CGImage, reader: TextReaderPacks.Installed?, second: TextReaderPack?, snapshot: inout CapturedSnapshot
    ) async {
        guard let reader, let second, SecondReading.wanted(lines),
              let secondLines = await Self.secondReading(of: image, beside: lines, with: second, helper: reader.helper, onInvalidPack: reader.onInvalidPack)
        else { return }
        lines = SecondReading.merged(lines, with: secondLines)
        snapshot.secondReadingDone = true
    }

    private func mergeAppReading(_ appText: Task<AppTextReading, Never>?, into lines: inout [OCRLine]) async -> String? {
        guard let appText else { return nil }
        let reading = await appText.value
        let merge = AppTextMerge.merged(lines, with: reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) })
        Self.log(reading, merge, of: lines.count, in: "Capture Text")
        let appNote = merge.source.map { String(localized: "Text from \($0)") }
        lines = merge.lines
        return appNote
    }

    private func mergeElements(
        _ formulas: ElementsTask, lines: inout [OCRLine], image: CGImage, pipeline currentPipeline: VisionPipeline,
        reader: (worker: TextReaderWorker, compatibility: Bool)?, deadline: ContinuousClock.Instant, snapshot: inout CapturedSnapshot
    ) async -> Bool {
        let started = ContinuousClock.now
        // Its own task: Escape reaches it through this wait, and ends the run of the text reader.
        let found = await withTaskCancellationHandler {
            await formulas.value
        } onCancel: {
            formulas.cancel()
        }
        guard !Task.isCancelled else { return false }
        if !found.formulas.isEmpty {
            let remaining = ContinuousClock.now.duration(to: deadline)
            if remaining > .zero {
                if let reader {
                    // Repair in the same isolated backend instead of returning to a failed native context.
                    if let repaired = try? await Self.isolatedTextLines(
                        in: image, worker: reader.worker, compatibility: reader.compatibility, timeout: remaining,
                        formulas: found.formulas, inputLines: lines
                    ) { lines = repaired }
                } else {
                    var repair = currentPipeline
                    repair.options.overallTimeout = remaining
                    lines = await repair.lines(lines, with: found.formulas, in: image)
                }
            }
            Log.capture.notice("Capture Text put \(found.formulas.count, privacy: .public) formulas into its text, \(String(describing: ContinuousClock.now - started), privacy: .public) after Vision's reading")
        }
        let merge = found.tables.isEmpty ? nil : TableMerge.merged(
            lines, with: found.tables, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        )
        await cacheElements(found, merge: merge, lines: lines, image: image, pipeline: currentPipeline, snapshot: &snapshot)
        if let merge {
            lines = merge.lines
            Self.log(merge, of: found.tables, in: "Capture Text", after: ContinuousClock.now - started)
        }
        return true
    }

    private func cacheElements(
        _ found: TextRecognitionWindowController.Elements.Found, merge: TableMerge.Merged?, lines: [OCRLine], image: CGImage,
        pipeline currentPipeline: VisionPipeline, snapshot: inout CapturedSnapshot
    ) async {
        guard !found.formulas.isEmpty || merge != nil else { return }
        if showsCard {
            snapshot.cachedAnalysis = try? await currentPipeline.analysis(reusing: lines, in: image)
        }
        snapshot.recognizedElements = .init(
            formulas: found.formulas, visionTables: snapshot.cachedAnalysis?.tables, tableMerge: merge, translationLines: lines
        )
    }

    private func presentRecognizedLines(
        _ lines: [OCRLine], snapshot: CapturedSnapshot, note: String?, appNote: String?, delivery: TextDelivery
    ) async {
        let selection = delivery.selection, joinLines = delivery.joinLines, copiesToClipboard = delivery.copiesToClipboard
        // The card says where the text came from only when it shows anyway.
        var recognition = Recognition(lines: lines, selection: selection, joined: joinLines, copiesToClipboard: copiesToClipboard, note: note ?? (showsCard ? appNote : nil))
        let text = assemble(recognition)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await presentCodes(in: snapshot, note: note, delivery: delivery)
            return
        }
        onTextRecognized?()
        // After a wait for the cloud model, something copied meanwhile stays on the clipboard.
        if delivery.clipboardChanged {
            last = nil
            keepUncopied(text, note: note, near: selection, openInPanel: openInPanel(for: snapshot))
            delivery.done?(nil)
            return
        }
        if copiesToClipboard { copy(text) }
        recognition.joined = joinLines
        last = recognition
        highlight.finish(copied: text, announces: !showsCard)
        Log.capture.notice("Capture Text copied \(text.count, privacy: .public) characters in \(lines.count, privacy: .public) lines")
        // The cloud model's failure is said even with the card off: Capture Text would otherwise read differently
        // without a word.
        if showsCard || note != nil {
            presentCard(.copied(text: text, joined: joinLines, canJoin: canJoin(recognition)), near: selection, note: recognition.note, openInPanel: openInPanel(for: snapshot))
        }
        delivery.done?(text)
    }

    private func presentCodes(in snapshot: CapturedSnapshot, note: String?, delivery: TextDelivery) async {
        let detectedCodes = (try? await VisionPipeline.selectionCodes(in: snapshot.image)) ?? []
        guard !Task.isCancelled else { delivery.done?(nil); return }
        var seenPayloads = Set<String>()
        let uniqueCodes = detectedCodes.filter { seenPayloads.insert($0.payload).inserted }
        guard !uniqueCodes.isEmpty else {
            last = nil
            Log.capture.notice("Capture Text found no text")
            finishEmptyReading(snapshot, note: note, delivery: delivery)
            return
        }
        let copiedText = uniqueCodes.map(\.payload).joined(separator: "\n")
        let foundCodes = uniqueCodes.map { FoundCode(payload: $0.payload, isMatrix: $0.kind.isMatrix, box: $0.box) }
        let codeSummary = summary(of: foundCodes)
        onTextRecognized?()
        if delivery.clipboardChanged {
            last = nil
            keepUncopied(copiedText, note: note ?? codeSummary, near: delivery.selection, openInPanel: openInPanel(for: snapshot))
            delivery.done?(nil)
            return
        }
        if delivery.copiesToClipboard { copy(copiedText) }
        last = nil
        let announcement = foundCodes.count == 1
            ? String(localized: "Copied \(foundCodes[0].displaySummary)")
            : codeSummary
        highlight.finish(copied: copiedText, announces: !showsCard, announcement: announcement)
        Log.capture.notice("Capture Text fell back to \(uniqueCodes.count, privacy: .public) code(s), copied \(copiedText.count, privacy: .public) characters")
        if showsCard || note != nil {
            presentCard(.copied(text: copiedText, joined: false, canJoin: false), near: delivery.selection, note: note ?? codeSummary, openInPanel: openInPanel(for: snapshot))
        }
        delivery.done?(copiedText)
    }

    private func summary(of foundCodes: [FoundCode]) -> String {
        guard foundCodes.count == 1 else { return String(localized: "Copied \(foundCodes.count) codes") }
        let code = foundCodes[0]
        let summary = code.displaySummary
        return summary == code.payload
            ? (code.isMatrix ? String(localized: "Copied QR code") : String(localized: "Copied barcode"))
            : summary
    }

    private func finishEmptyReading(_ snapshot: CapturedSnapshot, note: String?, delivery: TextDelivery) {
        highlight.finish(copied: nil, announces: !showsCard)
        if showsCard || note != nil { presentCard(.empty, near: delivery.selection, note: note, openInPanel: openInPanel(for: snapshot)) }
        delivery.done?(nil)
    }

    /// The apps' text at the lines' places (L0), being read for `budget` at most; nil while Settings leaves it off (no
    /// `place`), while Accessibility is off for OhMyShot, or with no lines to ask about.
    private nonisolated static func appText(
        for lines: [OCRLine]?, in place: AppTextPlace?, layout: DisplayLayout, within budget: Duration = .milliseconds(150)
    ) -> Task<AppTextReading, Never>? {
        guard let place, let lines, !lines.isEmpty, AppText.isAllowed else { return nil }
        let boxes = lines.map(\.box)
        return Task { await AppText.read(boxes, in: place, layout: layout, within: budget) }
    }

    /// What the apps said, in numbers alone: never their text.
    private nonisolated static func log(_ reading: AppTextReading, _ merge: AppTextMerge.Merged, of count: Int, in reader: String) {
        let apps = Set(reading.lines.map(\.app)).count
        var extra = ""
        if merge.dropped > 0 { extra += ", \(merge.dropped) scraps dropped" }
        if reading.outOfTime { extra += ", out of time after \(reading.asked) lines" }
        if reading.secure > 0 { extra += ", \(reading.secure) over password fields" }
        Log.capture.notice("\(reader, privacy: .public) took \(merge.taken.count, privacy: .public) of \(count, privacy: .public) lines from \(apps, privacy: .public) apps (\(merge.changed, privacy: .public) changed); \(reading.lines.count, privacy: .public) answered at \(reading.points, privacy: .public) points in \(String(describing: reading.duration), privacy: .public)\(extra, privacy: .public)")
    }

    /// The task's outcome, or nil when it takes longer than `limit` (the task goes on; the caller may cancel it).
    nonisolated static func first<Value: Sendable, Failure: Error>(_ task: Task<Value, Failure>, within limit: Duration) async -> Result<Value, Failure>? {
        let (outcomes, outcome) = AsyncStream.makeStream(of: Result<Value, Failure>?.self)
        let waiting = Task {
            outcome.yield(await task.result)
            outcome.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            outcome.yield(nil)
            outcome.finish()
        }
        defer {
            waiting.cancel()
            timer.cancel()
        }
        for await first in outcomes { return first }
        return nil
    }

    /// Shows text read but not copied, because the clipboard changed while the cloud model read it: the card, with Copy,
    /// shows even while it is off.
    private func keepUncopied(_ text: String, note: String?, near selection: CGRect, openInPanel: (() -> Void)?) {
        uncopied = (text, note, selection)
        highlight.finish(copied: text, announces: false)
        presentCard(.notCopied(text: text), near: selection, note: String(localized: "You copied something else while it was read."), openInPanel: openInPanel)
        Log.capture.notice("Capture Text left \(text.count, privacy: .public) characters off the clipboard, which changed meanwhile")
    }

    /// The card's Copy, for text that wasn't copied.
    func copyUncopied() {
        guard let uncopied else { return }
        copy(uncopied.text)
        self.uncopied = nil
        presentCard(.copied(text: uncopied.text, joined: false, canJoin: false), near: uncopied.selection, note: uncopied.note, openInPanel: hud.onOpenInPanel)
    }

    /// The card's switch: copies the text again with the other line-break choice.
    func toggleJoin() {
        guard var recognition = last else { return }
        recognition.joined.toggle()
        let text = assemble(recognition)
        if recognition.copiesToClipboard { copy(text) }
        last = recognition
        presentCard(.copied(text: text, joined: recognition.joined, canJoin: true), near: recognition.selection, note: recognition.note, openInPanel: hud.onOpenInPanel)
    }

    private func assemble(_ recognition: Recognition) -> String {
        TextAssembler.assemble(recognition.lines, options: .init(joinsWrappedLines: recognition.joined))
    }

    /// Whether joining lines would change the text at all.
    private func canJoin(_ recognition: Recognition) -> Bool {
        var other = recognition
        other.joined.toggle()
        return assemble(other) != assemble(recognition)
    }

    func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: OCR panel

    /// Opens the OCR panel on `image`, read in full: text, tables, links, and codes. `scale` is the
    /// image's pixels per point; `source` names it under the title.
    ///
    /// With a model pack installed, a picture whose text holds Chinese or Japanese is read again with it in the text
    /// reader asynchronously (`TextRecognitionWindowController.secondReadingRefiner`) once Vision's reading shows.
    ///
    /// With the formula pack installed, the formulas in the picture are found and read in the text reader beside
    /// Vision's reading, and come into the text as LaTeX once read.
    ///
    /// A picture of the screen (`place`) takes the characters of the apps there for the lines they show alike, while
    /// Settings says so (L0, Docs/ocr.md › Text from apps); they are asked as soon as Vision has read, and their
    /// characters go over the second reading's.
    func openPanel(
        image: CGImage, scale: CGFloat, source: String, translating: Bool = false, place: AppTextPlace? = nil,
        cachedLines: [OCRLine]? = nil, secondReadingDone: Bool = false, newWindow: Bool = false, allowsCloud: Bool = true
    ) {
        openPanel(.init(image: image, scale: scale, source: source, place: place, allowsCloud: allowsCloud,
                        cachedLines: cachedLines, secondReadingDone: secondReadingDone),
                  translating: translating, newWindow: newWindow)
    }

    func openPanel(
        _ snapshot: CapturedSnapshot, translating: Bool = false, newWindow: Bool = false,
        in target: TextRecognitionWindowController? = nil
    ) {
        cancelTranslatorRelease()
        let controller: TextRecognitionWindowController
        if let target {
            controller = target
        } else if newWindow, panel != nil {
            let extra = makePanel(isExtra: true)
            if let previousFrame = (extraPanels.last ?? panel)?.window?.frame, let window = extra.window {
                let cascaded = window.cascadeTopLeft(from: NSPoint(x: previousFrame.minX, y: previousFrame.maxY))
                window.setFrameTopLeftPoint(cascaded)
            }
            extraPanels.append(extra)
            controller = extra
        } else {
            controller = panel ?? makePanel(isExtra: false)
            panel = controller
        }
        let refiner = makeSecondReadingRefiner(
            place: snapshot.place,
            skip: snapshot.recognizedElements != nil || snapshot.secondReadingDone
        )
        let analyze: @Sendable (CGImage) async throws -> TextAnalysis
        if let cached = snapshot.cachedAnalysis {
            analyze = { _ in cached }
        } else {
            analyze = analyzer(for: snapshot.place, cachedLines: snapshot.recognizedElements?.translationLines ?? snapshot.cachedLines)
        }
        controller.show(
            image: snapshot.image, scale: snapshot.scale, source: snapshot.source, translating: translating,
            elements: panelElements(readsTables: !isTerminal(snapshot.place)), secondReadingRefiner: refiner,
            seededCloudReading: snapshot.cachedCloud, allowsCloud: snapshot.allowsCloud,
            recognizedElements: snapshot.recognizedElements, analyze: analyze
        )
    }

    private func makeSecondReadingRefiner(
        place: AppTextPlace?, skip: Bool
    ) -> (@Sendable (CGImage, [OCRLine]) async -> [OCRLine])? {
        guard !skip, let reader = readers?(), let second = reader.second else { return nil }
        let placeForL2 = settings.readsAppText ? place : nil
        let layout = displays.layout
        return { @Sendable image, visionLines in
            guard SecondReading.wanted(visionLines) else { return visionLines }
            let started = ContinuousClock.now
            guard let l2Lines = await Self.secondReading(of: image, beside: visionLines, with: second, helper: reader.helper, onInvalidPack: reader.onInvalidPack) else {
                return visionLines
            }
            var merged = SecondReading.merged(visionLines, with: l2Lines)
            if let asking = Self.appText(for: merged, in: placeForL2, layout: layout, within: .milliseconds(500)) {
                let reading = await asking.value
                let appMerge = AppTextMerge.merged(merged, with: reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) })
                merged = appMerge.lines
            }
            Log.capture.notice("Second reading (async): \(l2Lines.count, privacy: .public) lines merged in \(String(describing: ContinuousClock.now - started), privacy: .public)")
            return merged
        }
    }

    /// How the panel reads a picture: Vision (or cached OCR lines from Capture Text) and, for a picture of the
    /// screen (`place`), the apps' characters while Settings says so. L2 runs asynchronously via
    /// `TextRecognitionWindowController.secondReadingRefiner` so Vision shows immediately without a 3 s block.
    func analyzer(for place: AppTextPlace?, cachedLines: [OCRLine]? = nil) -> @Sendable (CGImage) async throws -> TextAnalysis {
        let pipeline = pipeline
        let place = settings.readsAppText ? place : nil
        let layout = displays.layout
        return { image in
            if let cachedLines, !cachedLines.isEmpty {
                return try await pipeline.analysis(reusing: cachedLines, in: image)
            }
            let analysis = try await pipeline.analyze(image)
            // Longer than Capture Text: the window shows Vision's reading meanwhile.
            let asking = Self.appText(for: analysis.result.lines, in: place, layout: layout, within: .milliseconds(500))
            var shown = analysis
            if let asking {
                let reading = await asking.value
                let (merged, merge) = shown.withAppText(
                    reading.lines.map { AppTextLine(box: $0.box, pieces: $0.pieces, app: $0.app) }, assembly: pipeline.options.assembly
                )
                Self.log(reading, merge, of: shown.result.lines.count, in: "The Recognized Text window")
                shown = merged
            }
            return shown
        }
    }

    /// How the panel gets the formulas, tables, and charts into its text; nil while neither the formula pack nor the VLM
    /// pack is installed. Asked as each panel opens.
    func panelElements(readsTables: Bool = true) -> TextRecognitionWindowController.Elements? {
        guard let found = readers?() else { return nil }
        let vlm = readsTables ? found.vlm : nil
        guard found.formula != nil || vlm != nil else { return nil }
        let pipeline = pipeline
        return .init(
            read: { image, progress in
                await Self.elements(
                    in: image, formulas: found.formula, vlm: vlm, seconds: vlm != nil ? Self.panelTableWait : nil,
                    helper: found.helper, found: progress, onInvalidPack: found.onInvalidPack
                )
            },
            merge: { lines, formulas, image in await pipeline.lines(lines, with: formulas, in: image) }
        )
    }

    func makePanel(isExtra: Bool = false) -> TextRecognitionWindowController {
        let controller = TextRecognitionWindowController(settings: settings, translator: translator, cloud: cloud?())
        controller.onTextRecognized = { [weak self] in self?.onTextRecognized?() }
        controller.onOpenImage = { [weak self, weak controller] image, scale, source in
            guard let self, let controller else { return }
            self.openPanel(.init(image: image, scale: scale, source: source, place: nil, allowsCloud: true), in: controller)
        }
        controller.freshAnalyzer = { [weak self] in
            self?.analyzer(for: nil, cachedLines: nil) ?? { image in
                try await VisionPipeline().analyze(image)
            }
        }
        controller.freshSecondReadingRefiner = { [weak self] in
            self?.makeSecondReadingRefiner(place: nil, skip: false)
        }
        controller.freshElements = { [weak self] in self?.panelElements() }
        let packAvailability = watchHandwritingReader(for: controller)
        controller.formulaDelimiter = { [weak self] in
            self?.settings.formulaDelimiter ?? .raw
        }
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            packAvailability.cancel()
            guard let self else { return }
            if isExtra {
                self.extraPanels.removeAll { $0 === controller }
            } else if self.panel === controller {
                self.panel = nil
            }
            if self.panel == nil && self.extraPanels.isEmpty {
                // Keep translation sessions warm briefly so consecutive panels or Translate Area calls skip reloading
                // the on-device model (~0.8 s), then release them once idle.
                self.scheduleTranslatorRelease()
            }
        }
        return controller
    }

    private func watchHandwritingReader(for controller: TextRecognitionWindowController) -> Task<Void, Never> {
        Task { [weak self, weak controller] in
            for await available in observeValues({ [weak self] in self?.installedHandwritingReader != nil }) {
                guard !Task.isCancelled, let controller else { return }
                if available {
                    controller.localHandwritingReader = { [weak self] image in
                        guard let reader = await self?.installedHandwritingReader else { throw TextReaderTool.Failure.packUnavailable }
                        return try await Self.handwriting(in: image, reader: reader)
                    }
                } else {
                    controller.localHandwritingReader = nil
                }
            }
        }
    }

    private var installedHandwritingReader: TextReaderPacks.Installed? {
        guard let reader = readers?(), reader.vlm != nil else { return nil }
        return reader
    }

    /// Opens an image file. `fallbackScale` applies when the file does not record its resolution.
    func openPanel(forFileAt url: URL, fallbackScale: CGFloat = 1, source: String? = nil, translating: Bool = false) async {
        guard let loaded = await Self.load(.file(url), fallbackScale: fallbackScale) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to recognize its text")
            showFailure(.unreadableFile, source: source ?? url.lastPathComponent)
            return
        }
        openPanel(image: loaded.image, scale: loaded.scale, source: source ?? url.lastPathComponent, translating: translating)
    }

    func showFailure(_ failure: TextRecognitionWindowController.OpenFailure, source: String) {
        let controller = panel ?? makePanel()
        panel = controller
        controller.show(failure, source: source)
    }

    /// Opens the image on a pasteboard: an image file, or image data named `source`. Returns whether
    /// there was one; a drop without one is refused, as the drop target already checked.
    @discardableResult
    func openPanel(from pasteboard: NSPasteboard, source: String) -> Bool {
        guard let content = PasteboardImage.read(pasteboard) else { return false }
        Task {
            let fallbackScale = displays.layout.sharpestPixelsPerPoint ?? 1
            guard let loaded = await Self.load(content, fallbackScale: fallbackScale) else {
                Log.capture.error("Could not read the image on the pasteboard to recognize its text")
                if case .file(let url) = content {
                    showFailure(.unreadableFile, source: url.lastPathComponent)
                } else {
                    showFailure(.unreadableFile, source: source)
                }
                return
            }
            if case .file(let url) = content {
                openPanel(image: loaded.image, scale: loaded.scale, source: url.lastPathComponent)
            } else {
                openPanel(image: loaded.image, scale: loaded.scale, source: source)
            }
        }
        return true
    }

    /// The clipboard's image. Read only now that it was asked for; the menu looks at its types alone.
    func openClipboardImage() {
        let source = String(localized: "Clipboard")
        if !openPanel(from: .general, source: source) {
            showFailure(.noImageOnClipboard, source: source)
        }
    }

    /// Alias for `openClipboardImage()`, used by the Recognize Text from Clipboard shortcut.
    func recognizeClipboard() {
        openClipboardImage()
    }

    /// Asks for an image file to open.
    func openImageFile() {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.image]
        chooser.message = String(localized: "Choose an image to recognize its text.")
        chooser.prompt = String(localized: "Recognize Text")
        NSApp.activate()
        chooser.begin { [weak self] response in
            guard response == .OK, let url = chooser.url else { return }
            Task { await self?.openPanel(forFileAt: url) }
        }
        chooser.orderFrontRegardless()
    }

    /// Decodes off the main thread: a large photo takes a while.
    @concurrent nonisolated static func load(_ content: PasteboardImage.Content, fallbackScale: CGFloat) async -> ImageLoader.Loaded? {
        switch content {
        case .file(let url): ImageLoader.load(contentsOf: url, fallbackScale: fallbackScale)
        case .data(let data): ImageLoader.load(data: data, fallbackScale: fallbackScale)
        }
    }
}
