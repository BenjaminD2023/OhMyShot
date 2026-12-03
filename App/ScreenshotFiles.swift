import AppKit
import Foundation
import ImageIO
import OMSCore
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// Every way a screenshot leaves the app as a file or as a picture on the clipboard, written as Settings say
/// (`ScreenshotOutput`) and named from the file name pattern; and a recording, which leaves as its own file. One for the
/// whole app, made by the composition root.
///
/// The history keeps each capture as a lossless PNG as it was taken, and this converts a copy when one is wanted:
/// saved to the export folder, saved with Save As, dragged out, uploaded, handed to a shortcut, copied.
final class ScreenshotFiles {
    private let settings: SettingsStore
    private let history: HistoryStore
    private let captureProfile: (HistoryItem) -> OutputProfile?
    /// When converted copies too old to want were last cleared: at launch, then about hourly while copies are made.
    private var lastSweep = Date.now
    /// A recording's file in the history was just put on the clipboard, which refers to the file and holds nothing else.
    var recordingCopied: ((UUID) -> Void)?
    /// A picture could not be made for the clipboard, which stays as it was: said by the pointer, where a beep said nothing.
    var copyFailed: (() -> Void)?

    init(settings: SettingsStore, history: HistoryStore, captureProfile: @escaping (HistoryItem) -> OutputProfile? = { _ in nil }) {
        self.settings = settings
        self.history = history
        self.captureProfile = captureProfile
    }

    /// Clears converted copies nobody can still want, off the main actor, at most once an hour: the app may run for weeks.
    private func sweepConvertedCopies() {
        guard Date.now.timeIntervalSince(lastSweep) > 3600 else { return }
        lastSweep = .now
        Task.detached(priority: .background) { ExportedFiles.removeOld() }
    }

    /// Output settings paired with clipboard format for a single capture or custom shortcut.
    struct OutputProfile: Equatable, Sendable {
        var output: ScreenshotOutput
        var clipboardFormat: ClipboardFormat
    }

    /// How screenshots are written now.
    var output: ScreenshotOutput { settings.screenshotOutput }

    /// The current global output and clipboard settings together.
    var defaultProfile: OutputProfile {
        OutputProfile(output: output, clipboardFormat: settings.clipboardFormat)
    }

    /// Makes the copy a drag will hand over, off the main actor and before anyone drags: when Settings change the file
    /// (another format, 1×, sRGB, a border), a drag converts on the main actor between two frames otherwise, 36–154 ms
    /// for a full-screen capture (Docs/perf.md › Main-thread work after a capture). Nothing to do while Settings leave
    /// captures as they are.
    func prepareHandOver(_ url: URL, scale: Double?, output overrideOutput: ScreenshotOutput? = nil) {
        let output = overrideOutput ?? history.item(forFileAt: url).flatMap(captureProfile)?.output ?? output
        let converts = !output.isUnchanged && ExportedFiles.isPicture(url)
        sweepConvertedCopies()
        Task(priority: .utility) {
            do {
                if converts {
                    _ = try await ExportedFiles.fileOffMain(for: url, pixelsPerPoint: scale, output: output)
                } else {
                    _ = try await ExportedFiles.stagedCopyOffMain(of: url)
                }
            } catch {
                Log.capture.notice("Staging \(url.lastPathComponent, privacy: .private) ahead of a drag failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    /// `fileToHandOver` for several captures at once (History's Copy), converted off the main actor: every file, or why
    /// one of them could not be made, and then none.
    func filesToHandOver(_ captures: [(url: URL, scale: Double?)]) async -> Result<[URL], ExportFailure> {
        defer { sweepConvertedCopies() }
        let inputs = captures.map { capture in
            (capture.url, capture.scale, history.item(forFileAt: capture.url).flatMap(captureProfile)?.output ?? output)
        }
        let result = await Self.stagedHandovers(inputs)
        return Self.logged(result, "Converting captures", captures.map(\.url.lastPathComponent).joined(separator: ", "))
    }

    @concurrent private nonisolated static func stagedHandovers(_ captures: [(URL, Double?, ScreenshotOutput)]) async -> Result<[URL], ExportFailure> {
        Result {
            try captures.map { url, scale, output in
                try Task.checkCancellation()
                return try stagedHandover(url, scale: scale, output: output)
            }
        }.mapError { .converting($0) }
    }

    private nonisolated static func stagedHandover(_ url: URL, scale: Double?, output: ScreenshotOutput) throws -> URL {
        let export = try ExportedFiles.file(for: url, pixelsPerPoint: scale, output: output)
        return export == url ? try ExportedFiles.stagedCopy(of: export) : export
    }

    /// A picture in memory, and the extended-range copy of it when the capture has one.
    struct Picture {
        var image: CGImage
        var hdr: CGImage?

        init(_ image: CGImage, hdr: CGImage? = nil) {
            self.image = image
            self.hdr = hdr
        }
    }

    /// Where a saved screenshot comes from: a capture's file, or a picture that has none (a pin from the clipboard).
    private enum Source {
        case file(URL, Picture?)
        case picture(Picture)

        var fileURL: URL? {
            if case .file(let url, _) = self { url } else { nil }
        }
    }

    // MARK: Names

    /// What a saved copy is called.
    private struct Name {
        let text: String
        /// The pattern's name, with the number it took, when the pattern gave it: the number goes back unless the
        /// file is saved under the name.
        let reserved: SettingsStore.ReservedFileName?
    }

    /// The name a copy of a capture is offered under: the pattern's, with the capture's date, app, and window and the
    /// next number, for a capture named from the pattern; else the name it has, as a picture opened from a file does.
    /// The number is taken now, before anything waits for a person, so a copy saved meanwhile takes the next.
    private func offeredName(for entry: HistoryItem?, fileURL: URL?) -> Name {
        if let entry, entry.isTemplateNamed == true {
            let reserved = settings.reserveFileName(date: entry.createdAt, appName: entry.appName, windowTitle: entry.windowTitle)
            return Name(text: reserved.name, reserved: reserved)
        }
        guard let fileURL else {
            let reserved = settings.reserveFileName(date: .now, appName: nil, windowTitle: nil)
            return Name(text: reserved.name, reserved: reserved)
        }
        return Name(text: fileURL.deletingPathExtension().lastPathComponent, reserved: nil)
    }

    /// A file is to be saved as `name`: the number the offered name took stays taken if the name is the pattern's, and
    /// goes back if it is the person's own.
    private func didName(_ name: String, offered: Name) {
        if name != offered.text { gaveUp(offered) }
    }

    /// Nothing is saved under the offered name (cancelled): the number it took goes back.
    private func gaveUp(_ offered: Name) {
        if let reserved = offered.reserved { settings.release(reserved) }
    }

    private static func folderName(_ directory: URL) -> String {
        FileManager.default.displayName(atPath: directory.path(percentEncoded: false))
    }

    // MARK: Saving

    /// Saves a copy of a capture to the export folder: a screenshot as `saveScreenshot` saves it, asking for the name
    /// first when Settings say so and `asks` is true (a save nobody waits at, as a card's closing by itself or Save All
    /// is, passes false); a recording as `saveRecording` does.
    func saveCapture(fileAt url: URL, asks: Bool = true, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        guard ExportedFiles.isPicture(url) else { return saveRecording(fileAt: url) }
        return await saveScreenshot(fileAt: url, asks: asks, output: overrideOutput)
    }

    /// Saves a copy of a recording's file, or any file that is no screenshot, to the export folder, under the file's
    /// name and kind.
    func saveRecording(fileAt url: URL) -> SaveOutcome {
        let directory = settings.exportDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let name = url.deletingPathExtension().lastPathComponent
            let destination = ImageExporter.availableURL(in: directory, name: name, fileExtension: url.pathExtension)
            try FileManager.default.copyItem(at: url, to: destination)
            return Self.logged(.saved(destination), "Saving")
        } catch {
            return Self.logged(.failed(.saving(error, into: directory)), "Saving")
        }
    }

    /// Logs how a save ended, and passes it on. A failure is not beeped for: whoever asked shows why, on the card or
    /// by the pointer.
    private static func logged(_ outcome: SaveOutcome, _ kind: String) -> SaveOutcome {
        switch outcome {
        case .saved(let url): Log.capture.notice("\(kind, privacy: .public) saved \(url.lastPathComponent, privacy: .private)")
        case .cancelled: Log.capture.notice("\(kind, privacy: .public) cancelled")
        case .failed(let failure):
            Log.capture.error("\(kind, privacy: .public) failed: \(String(describing: failure.cause), privacy: .public), \(failure.detail, privacy: .private)")
        }
        return outcome
    }

    /// Asks where to save a copy of a capture. A screenshot is saved in the format of the name typed, else the one
    /// Settings choose; a recording as the kind of file it is.
    func saveCaptureAs(fileAt url: URL, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        guard ExportedFiles.isPicture(url) else { return await saveRecordingAs(url) }
        return await saveScreenshotAs(fileAt: url, output: overrideOutput)
    }

    /// Saves a screenshot to the export folder, in the format Settings choose and named from the pattern.
    /// - Parameters:
    ///   - scale: the capture's pixels per point, which 1× needs; the history's record of it by default.
    ///   - picture: the capture in memory, when it is at hand: an HDR copy of it makes a HEIC with a gain map.
    ///   - asks: asks for the name first, when Settings say to; a save nobody is waiting at (the URL API's, a
    ///     shortcut's) passes false.
    /// - Returns: where it went, that it was cancelled, or why it failed, which the caller shows.
    func saveScreenshot(
        fileAt url: URL, entry: HistoryItem? = nil, scale: Double? = nil, picture: Picture? = nil, asks: Bool,
        output overrideOutput: ScreenshotOutput? = nil
    ) async -> SaveOutcome {
        let entry = entry ?? history.item(forFileAt: url)
        return await save(.file(url, picture), entry: entry, scale: scale ?? entry?.pixelsPerPoint, asks: asks,
                          output: overrideOutput ?? entry.flatMap(captureProfile)?.output)
    }

    /// The same for a picture that has no file of its own.
    func saveScreenshot(_ picture: Picture, scale: Double?, asks: Bool, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        await save(.picture(picture), entry: nil, scale: scale, asks: asks, output: overrideOutput)
    }

    private func save(
        _ source: Source, entry: HistoryItem?, scale: Double?, asks: Bool, output overrideOutput: ScreenshotOutput? = nil
    ) async -> SaveOutcome {
        guard !Task.isCancelled else { return .cancelled }
        let output = overrideOutput ?? output
        // A capture left as it is, a PNG, is copied: what the history holds is what is saved.
        let copied: URL? = if case .file(let url, _) = source, output.isUnchanged { url } else { nil }
        let fileExtension = copied?.pathExtension ?? output.format.fileExtension
        let directory = settings.exportDirectory
        let offered = offeredName(for: entry, fileURL: source.fileURL)
        guard let name = await saveName(offering: offered.text, asks: asks, fileExtension: fileExtension, directory: directory) else {
            gaveUp(offered)
            return Self.logged(.cancelled, "Saving")
        }
        guard !Task.isCancelled else { gaveUp(offered); return .cancelled }
        let encodedData: Data?
        do {
            encodedData = copied == nil ? try await Self.encoded(source, scale: scale, output: output).data : nil
        } catch {
            gaveUp(offered)
            if Task.isCancelled { return .cancelled }
            return Self.logged(.failed(.converting(error)), "Saving")
        }
        let outcome = await SaveOutcome.saving(into: directory) {
            try Self.writeScreenshot(copied: copied, encodedData: encodedData, directory: directory, name: name, fileExtension: fileExtension)
        }
        if outcome.url == nil { gaveUp(offered) } else { didName(name, offered: offered) }
        return Self.logged(outcome, "Saving")
    }

    private func saveName(offering name: String, asks: Bool, fileExtension: String, directory: URL) async -> String? {
        guard asks && settings.asksForFileName else { return name }
        return await FileNamePrompt.ask(offering: name, fileExtension: fileExtension, folder: Self.folderName(directory))
    }

    private static func writeScreenshot(copied: URL?, encodedData: Data?, directory: URL, name: String, fileExtension: String) throws -> URL {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appending(path: ".ohmyshot-save-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        if let copied {
            try FileManager.default.copyItem(at: copied, to: staging)
        } else if let encodedData {
            try ImageExporter.write(encodedData, to: staging)
        }
        let destination = ImageExporter.availableURL(in: directory, name: name, fileExtension: fileExtension)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    private static func encoded(_ source: Source, scale: Double?, output: ScreenshotOutput) async throws -> PictureExport.Encoded {
        switch source {
        case .file(_, let picture?), .picture(let picture):
            try await PictureExport.encoded(picture.image, pixelsPerPoint: scale, hdr: picture.hdr, output: output)
        case .file(let url, nil):
            try await PictureExport.encoded(fileAt: url, pixelsPerPoint: scale, output: output)
        }
    }

    /// Asks where to save a screenshot and how, and saves it there. The panel opens in the export folder with the
    /// format and picture options Settings choose, which the person may change for this file; a name typed with
    /// another format's extension saves in that format. Says where it went, that it was cancelled, or why it failed.
    func saveScreenshotAs(fileAt url: URL, entry: HistoryItem? = nil, scale: Double? = nil, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        let entry = entry ?? history.item(forFileAt: url)
        let sourceFormat = ImageExporter.Format(fileExtension: url.pathExtension)
        var offeredOutput = overrideOutput ?? entry.flatMap(captureProfile)?.output ?? output
        // A capture left as it is is offered as the kind of file it is.
        if offeredOutput.isUnchanged { offeredOutput.format = sourceFormat ?? .png }
        return await saveAs(.file(url, nil), entry: entry, scale: scale ?? entry?.pixelsPerPoint, offering: offeredOutput, sourceFormat: sourceFormat)
    }

    /// Save As for a picture that has no file of its own (a pin from the clipboard).
    func saveScreenshotAs(_ picture: Picture, scale: Double?, output overrideOutput: ScreenshotOutput? = nil) async -> SaveOutcome {
        await saveAs(.picture(picture), entry: nil, scale: scale, offering: overrideOutput ?? output, sourceFormat: nil)
    }

    private func saveAs(_ source: Source, entry: HistoryItem?, scale: Double?, offering: ScreenshotOutput, sourceFormat: ImageExporter.Format?) async -> SaveOutcome {
        let offered = offeredName(for: entry, fileURL: source.fileURL)
        let configuredWatermark = Watermark(
            text: settings.watermarkText, tone: settings.watermarkTone,
            opacity: settings.watermarkOpacity, size: settings.watermarkSize
        )
        let availableWatermark = offering.watermark ?? (configuredWatermark.isBlank ? nil : configuredWatermark)
        guard let (chosen, output) = await SavePanel.askForPicture(
            name: offered.text, output: offering, directory: settings.exportDirectory, availableWatermark: availableWatermark
        ) else {
            gaveUp(offered)
            return Self.logged(.cancelled, "Save As")
        }
        // The capture's own file in History is no place for its copy: nothing is saved, so the number the offered name
        // took goes back.
        do {
            try AtomicFileCopy.refuseSaving(over: source.fileURL, at: chosen)
        } catch {
            gaveUp(offered)
            return Self.logged(.failed(.saving(error, into: chosen.deletingLastPathComponent())), "Save As")
        }
        didName(chosen.deletingPathExtension().lastPathComponent, offered: offered)
        return Self.logged(await SaveOutcome.saving(into: chosen.deletingLastPathComponent()) {
            // Written atomically over a file the person agreed to replace: if reading or encoding fails, it stays as it was.
            if case .file(let url, _) = source, output.isUnchanged, output.format == sourceFormat {
                try ImageExporter.write(try Data(contentsOf: url), to: chosen)
            } else {
                try ImageExporter.write(try await Self.encoded(source, scale: scale, output: output).data, to: chosen)
            }
            return chosen
        }, "Save As")
    }

    /// Asks where to save a copy of a recording, as the kind of file it is. A file the person agreed to replace stays as
    /// it was until the copy is whole, and choosing the recording's own file leaves it as it is.
    func saveRecordingAs(_ file: URL) async -> SaveOutcome {
        let types = [UTType(filenameExtension: file.pathExtension) ?? .data]
        guard let url = await SavePanel.ask(name: file.deletingPathExtension().lastPathComponent, types: types, directory: settings.exportDirectory) else {
            return Self.logged(.cancelled, "Save As")
        }
        return Self.logged(await AtomicFileCopy.save(file, as: url), "Save As")
    }

    // MARK: Handing over

    /// The file to hand to another app when a capture is dragged out of a card, History, the editor, or a pin, or shared:
    /// independently staged when unchanged, otherwise converted to the chosen format. A deferred drop never needs
    /// the original to survive the card's close or a change to Never retention.
    func fileToHandOver(_ url: URL, scale: Double? = nil, output overrideOutput: ScreenshotOutput? = nil) -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        let entry = history.item(forFileAt: url)
        let output = overrideOutput ?? entry.flatMap(captureProfile)?.output ?? output
        let result = Result { try Self.stagedHandover(url, scale: scale ?? entry?.pixelsPerPoint, output: output) }
        return Self.logged(result.mapError { .converting($0) }, "Converting", url.lastPathComponent)
    }

    /// The same for a capture's pin whose capture's file no longer holds its picture (gone from the history, or changed
    /// since it was pinned): `picture`, the pin's own as it leaves the app, written as Settings say and named from the
    /// file name pattern. The pin's copy for the way Settings write it is kept, so a second drag is quick, and `picture`
    /// is drawn only when there is none; why it could not be made, and then nothing goes.
    func fileToHandOver(pin id: UUID, revision: UInt64 = 0, scale: Double, output overrideOutput: ScreenshotOutput? = nil,
                        picture: () throws -> CGImage) -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        let name = settings.nextFileName(date: .now, appName: nil, windowTitle: nil)
        let result = Result { try ExportedFiles.file(forPin: id, revision: revision, named: name, pixelsPerPoint: scale, output: overrideOutput ?? output, picture: picture) }
        return Self.logged(result.mapError { .converting($0) }, "Converting", name)
    }

    /// The same where nobody drags, for a capture whose bytes are in hand: an upload, which must not depend on the
    /// capture's file staying. Converted off the main actor; why it could not be, when the bytes are no picture or
    /// the copy cannot be written.
    func exportedFile(forPictureData data: Data, named name: String, scale: Double?, output overrideOutput: ScreenshotOutput? = nil) async -> Result<URL, ExportFailure> {
        defer { sweepConvertedCopies() }
        return Self.logged(await ExportedFiles.handOver(pictureData: data, named: name, pixelsPerPoint: scale, output: overrideOutput ?? output), "Converting", name)
    }

    /// Logs a copy of `name` that could not be made to hand over, and passes the result on.
    private static func logged<Value>(_ result: Result<Value, ExportFailure>, _ what: String, _ name: String) -> Result<Value, ExportFailure> {
        if case .failure(let failure) = result {
            Log.capture.error(
                "\(what, privacy: .public) \(name, privacy: .private) failed: \(String(describing: failure.cause), privacy: .public), \(failure.detail, privacy: .private)"
            )
        }
        return result
    }

    /// What a shortcut is handed for a capture: the picture as Settings write it, read now.
    func shortcutFile(for entry: HistoryItem) async throws -> (data: Data, name: String, type: UTType) {
        let url = history.fileURL(for: entry)
        let output = captureProfile(entry)?.output ?? output
        let stem = (entry.fileName as NSString).deletingPathExtension
        guard !output.isUnchanged, ExportedFiles.isPicture(url) else {
            let data = try Data(contentsOf: url)
            return (data, entry.fileName, UTType(filenameExtension: url.pathExtension) ?? .png)
        }
        let encoded = try await PictureExport.encoded(fileAt: url, pixelsPerPoint: entry.pixelsPerPoint, output: output)
        return (encoded.data, "\(stem).\(encoded.fileExtension)", encoded.format.type)
    }

    // MARK: Clipboard

    /// Copies a capture from its file: a card's and History's Copy. By default the picture alone, no file: some apps paste
    /// a file reference instead of the picture when both are offered. A recording, a movie or a GIF, goes as its
    /// file, as Finder's Copy does: a GIF's picture alone would paste as its first frame.
    func copy(fileAt url: URL) {
        let profile = history.item(forFileAt: url).flatMap(captureProfile) ?? defaultProfile
        if copyImmediately(fileAt: url, profile: profile) != nil { return }
        Task { await copyToClipboard(fileAt: url, profile: profile) }
    }

    /// The fast paths retain their synchronous behavior for capture and automation callers.
    /// Nil means the picture needs asynchronous conversion.
    private func copyImmediately(fileAt url: URL, profile overrideProfile: OutputProfile? = nil) -> Bool? {
        guard !Task.isCancelled else { return false }
        guard !HistoryStore.isRecording(url) else {
            guard PasteboardWriter.write(fileURL: url) else { return false }
            // After the write, which the clipboard's change count then tells apart from a later copy.
            if let entry = history.item(forFileAt: url) { recordingCopied?(entry.id) }
            return true
        }
        let profile = overrideProfile ?? defaultProfile
        // As it has always been: the capture's PNG, as it is. Non-PNG history files (JPEG/HEIC) fall through
        // to async PNG re-encoding so raw JPEG/HEIC bytes are never tagged as `public.png`.
        let isPNG = url.pathExtension.lowercased() == "png"
        if isPNG, !profile.output.changesPicture, profile.clipboardFormat == .pictureOnly {
            guard
                let data = try? Data(contentsOf: url),
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else {
                Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to copy it")
                return false
            }
            return !Task.isCancelled && PasteboardWriter.write(png: data, image: image)
        }
        return nil
    }

    /// Returns only once the clipboard owns the capture, so its card can safely close.
    func copyToClipboard(fileAt url: URL, profile overrideProfile: OutputProfile? = nil) async -> Bool {
        let entry = history.item(forFileAt: url)
        let profile = overrideProfile ?? entry.flatMap(captureProfile) ?? defaultProfile
        if let copied = copyImmediately(fileAt: url, profile: profile) { return copied }
        guard let loaded = await Self.load(url) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to copy it")
            return false
        }
        let png = url.pathExtension.lowercased() == "png" ? loaded.data : nil
        return await copy(
            Picture(loaded.image), png: png, name: url.deletingPathExtension().lastPathComponent,
            scale: entry?.pixelsPerPoint, historyFile: url, profile: profile
        )
    }

    /// Puts a picture on the clipboard: its PNG, scaled, converted, and given a border as Settings say, and with
    /// Settings' file beside it when they say so.
    /// - Parameters:
    ///   - png: the picture already encoded, as it is, if it is.
    ///   - name: the file's name, if one is made.
    ///   - historyFile: the capture's file in the history, which is the clipboard's file when Settings leave it as it is
    ///     and the history keeps captures.
    ///   - withFile: false for a picture that is to go alone (a pin's).
    @discardableResult
    func copy(
        _ picture: Picture, png: Data?, name: String, scale: Double?, historyFile: URL? = nil, withFile: Bool = true,
        profile overrideProfile: OutputProfile? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let profile = overrideProfile ?? defaultProfile
        let output = profile.output
        var shown = picture.image
        var data = png
        if output.changesPicture {
            guard let processed = await PictureExport.clipboardPicture(shown, pixelsPerPoint: scale, output: output) else {
                copyFailed?()
                return false
            }
            shown = processed.image
            data = processed.png
        }
        if data == nil { data = try? await ImageExporter.encode(shown, as: .png, pixelsPerPoint: scale) }
        guard let data else { copyFailed?(); return false }
        var file: URL?
        if withFile, profile.clipboardFormat == .fileAndPicture {
            // The history's file only where it stays: with History off, a capture leaves it when its card closes.
            if output.isUnchanged, let historyFile, settings.historyRetention != .never {
                file = historyFile
            } else {
                file = try? await ExportedFiles.fileOffMain(forClipboard: picture.image, hdr: picture.hdr, named: name, pixelsPerPoint: scale, output: output)
                sweepConvertedCopies()
            }
        }
        return !Task.isCancelled && PasteboardWriter.write(png: data, image: shown, fileURL: file)
    }

    /// Reads a picture file with its bytes, off the main actor.
    @concurrent private static func load(_ url: URL) async -> (image: CGImage, data: Data)? {
        guard
            let data = try? Data(contentsOf: url),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = ImageLoader.orientedImage(from: source)
        else { return nil }
        return (image, data)
    }
}
