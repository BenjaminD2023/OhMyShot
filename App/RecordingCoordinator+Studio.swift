import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import OMSAnnotate
import OMSCore
import OMSDesign
import OMSRecording
import OMSStudio
import OMSUI
import OSLog

extension RecordingCoordinator {
    /// Hands a kept recording on as a capture is: copied, saved, uploaded, and given a card as the choices Settings has
    /// for recordings say.
    func present(_ entry: HistoryItem, displayID: CGDirectDisplayID, copiesToClipboard: Bool = true) async {
        guard studioDeliveries[entry.id]?.isCancelled != true else { return }
        let url = history.fileURL(for: entry)
        let after = settings.afterCapture(for: .recording)
        if copiesToClipboard, after.copies, !leavesClipboard {
            PasteboardWriter.write(fileURL: url)
            copiedToClipboard?(entry.id)
        }
        let thumbnail = await HistoryStore.thumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels) ?? Self.blankThumbnail
        guard studioDeliveries[entry.id]?.isCancelled != true else { return }
        var item = QuickAccessItem(entry, fileURL: url, thumbnail: thumbnail, displayID: displayID)
        let saved = after.saves ? files.saveRecording(fileAt: url) : nil
        item.savedURL = saved?.url
        item.ownSavedURL = saved?.url
        if after.uploads { uploadKept?(entry) }
        presentSavedRecording(item, entry: entry, saved: saved)
        if let failure = saved?.failure { saveFailed?(failure, entry.id) }
    }

    private func presentSavedRecording(_ item: QuickAccessItem, entry: HistoryItem, saved: SaveOutcome?) {
        if saved?.failure != nil, settings.historyRetention == .never, !settings.afterCapture(for: .recording).showsQuickAccess {
            if let onRecordingSaveRecovery {
                onRecordingSaveRecovery(item)
            } else {
                open(entry)
                onRecorded?(item)
            }
        } else {
            onRecorded?(item)
        }
    }

    /// Saves a copy of a recording from its window or Studio, which beep when it is not saved; why is said by the pointer.
    private func saveCopy(of url: URL) -> URL? {
        let saved = files.saveRecording(fileAt: url)
        if let failure = saved.failure { saveFailed?(failure, nil) }
        return saved.url
    }

    /// Stops a recording before the app quits, and keeps the edits in open recording windows; `done` runs
    /// once every recording is kept. Returns false when there was nothing to wait for.
    func finishBeforeQuitting(_ done: @escaping (Bool) -> Void) -> Bool {
        switch phase {
        case .countingDown: cancelCountdown()
        case .starting, .recording: stop()
        case .idle: break
        }
        guard finishing > 0 || !openCaptureIDs.isEmpty else { return false }
        Task {
            await waitForFinishing()
            guard await closeSavedWindows(Array(windows.values), close: { $0.closeIfSaved(then: $1) }) else { return done(false) }
            guard await closeSavedWindows(Array(studioWindows.values), close: { $0.closeIfSaved(then: $1) }) else { return done(false) }
            await waitForFinishing()
            done(openCaptureIDs.isEmpty && !isRecording && !isCountingDown)
        }
        return true
    }

    private func closeSavedWindows<Window>(_ windows: [Window], close: (Window, @escaping (Bool) -> Void) -> Void) async -> Bool {
        for window in windows {
            let saved: Bool = await withCheckedContinuation { continuation in
                close(window) { continuation.resume(returning: $0) }
            }
            guard saved else { return false }
        }
        return true
    }

    func releaseWindowIfClosed(_ id: UUID) {
        if !openCaptureIDs.contains(id) { windowClosed?(id) }
    }

    /// Opens a kept recording in the recording window: to play, trim, leave the sound out, make smaller, or
    /// make a GIF of; a GIF only plays.
    func open(_ entry: HistoryItem) {
        if let window = windows[entry.id] { return window.show() }
        if let window = studioWindows[entry.id] { return window.show() }
        if preparingStudio.contains(entry.id) { return }
        if openingStudio[entry.id] != nil || history.hasStudioProject(entry) {
            _ = beginOpeningStudio(entry, shows: true)
            return
        }
        makeWindow(for: entry).show()
    }

    /// Opens an external video or animated GIF directly in standalone video-player mode without copying it into
    /// Capture History or modifying the file on close. Returns false when the file cannot be read as a video.
    func openExternalVideo(at url: URL) async -> Bool {
        let key = url.standardizedFileURL
        if let existing = playerWindows[key] {
            existing.show()
            return true
        }
        guard let dimensions = await Self.externalVideoDimensions(at: key) else { return false }
        if let existing = playerWindows[key] {
            existing.show()
            return true
        }
        let path = key.path(percentEncoded: false)
        let title = FileManager.default.displayName(atPath: path)
        let controller = RecordingWindowController(
            fileURL: key,
            title: title.isEmpty ? key.lastPathComponent : title,
            pixelWidth: dimensions.pixelWidth,
            pixelHeight: dimensions.pixelHeight,
            pixelsPerPoint: nil,
            hasOriginal: false,
            defaultGIFFrameRate: settings.recordingGIFFrameRate,
            sourcePath: path,
            appName: nil,
            mode: .player,
            actions: playerActions(for: key)
        )
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller, playerWindows[key] === controller else { return }
            playerWindows[key] = nil
            MemoryRelief.releasingOnNextTurn { withExtendedLifetime(controller) {} }()
        }
        playerWindows[key] = controller
        controller.show()
        return true
    }

    private func playerActions(for url: URL) -> RecordingWindowController.Actions {
        .init(
            keep: { _, _ in url },
            revert: { url },
            makeGIF: { _, _ in },
            save: { [weak self] fileURL in self?.saveCopy(of: fileURL) },
            copy: { [weak self] fileURL in self?.files.copy(fileAt: fileURL) },
            exportCopy: { edit, destination, progress in
                let ext = destination.pathExtension.isEmpty ? (url.pathExtension.isEmpty ? "mp4" : url.pathExtension) : destination.pathExtension
                let temporary = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
                defer { try? FileManager.default.removeItem(at: temporary) }
                let movie = try await RecordingFinisher.export(url, to: temporary, edits: Self.edits(edit), progress: progress)
                try Task.checkCancellation()
                let outcome = await AtomicFileCopy.save(movie.url, as: destination)
                if case .failed(let failure) = outcome { throw failure }
            }
        )
    }

    @concurrent
    private nonisolated static func externalVideoDimensions(at url: URL) async -> (pixelWidth: Int, pixelHeight: Int)? {
        if CaptureMedia(recordingAt: url) == .gif {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
                  let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
                  width.intValue > 0, height.intValue > 0 else {
                return nil
            }
            return (width.intValue, height.intValue)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (naturalSize, transform) = try? await track.load(.naturalSize, .preferredTransform) else {
            return nil
        }
        let oriented = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let width = Int(abs(oriented.width).rounded())
        let height = Int(abs(oriented.height).rounded())
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// Opens a Studio recording in the Studio window: its telemetry and project from beside it, the recording
    /// as it was made (in the project once a movie has taken its place in the history). `shows` false makes
    /// the window without showing it, for scripted checks.
    func openStudio(_ entry: HistoryItem, shows: Bool = true) async {
        await beginOpeningStudio(entry, shows: shows)?.value
    }

    func beginOpeningStudio(_ entry: HistoryItem, shows: Bool, fallback: StudioProject? = nil) -> Task<Void, Never>? {
        let id = entry.id
        if showExistingWindow(id, shows: shows) { return nil }
        if let opening = openingStudio[id] {
            if shows { openingStudio[id]?.shows = true }
            return opening.task
        }
        finishing += 1
        let task = Task {
            defer {
                openingStudio[id] = nil
                releaseWindowIfClosed(id)
                finished()
            }
            await loadStudio(entry, fallback: fallback)
            if openingStudio[id]?.shows == true {
                _ = showExistingWindow(id, shows: true)
            }
        }
        openingStudio[id] = (task, shows)
        windowOpened?(id)
        return task
    }

    private func showExistingWindow(_ id: UUID, shows: Bool) -> Bool {
        if let window = studioWindows[id] {
            if shows { window.show() }
            return true
        }
        guard let window = windows[id] else { return false }
        if shows { window.show() }
        return true
    }

    private func loadStudio(_ entry: HistoryItem, fallback: StudioProject?) async {
        guard let (folder, telemetry, saved, source) = readStudioAssets(for: entry) else { return }
        guard let (duration, size) = await studioMovieDimensions(at: source) else { return }
        let project = saved ?? fallback ?? StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration))
        // The movie in the history is the project's own while it was made with the project as it is: a change
        // made while the last one was being made, then closed on, isn't in it.
        let made = history.studioMovieProject(of: entry).flatMap { try? JSONDecoder().decode(StudioProject.self, from: $0) }
        // Compared as Studio opens them: the times the camera filled what was recorded are stretches by then.
        let hasBeenExported = made?.opened(for: telemetry, duration: duration) == project.opened(for: telemetry, duration: duration)
        let document = StudioDocument(
            source: source, telemetry: telemetry, project: project, duration: duration, recordingSize: size, folder: folder,
            hasBeenExported: hasBeenExported,
            background: { name, size in BackdropGradient(rawValue: name)?.image(width: Int(size.width), height: Int(size.height)) }
        )
        installStudioWindow(for: entry, document: document, hasBeenExported: hasBeenExported)
    }

    private func readStudioAssets(for entry: HistoryItem) -> (folder: URL, telemetry: StudioTelemetry, saved: StudioProject?, source: URL)? {
        let folder = history.studioURL(for: entry)
        guard
            let data = try? Data(contentsOf: folder.appending(path: StudioFiles.telemetry)),
            let telemetry = try? JSONDecoder().decode(StudioTelemetry.self, from: data)
        else {
            Log.recording.error("The Studio project has no telemetry; opening the recording window")
            _ = makeWindow(for: entry)
            return nil
        }
        let saved = (try? Data(contentsOf: folder.appending(path: StudioFiles.project))).flatMap { try? JSONDecoder().decode(StudioProject.self, from: $0) }
        do {
            return (folder, telemetry, saved, try history.studioSource(for: entry))
        } catch {
            Log.recording.error("The Studio project has lost the recording as it was made; opening the recording window: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            _ = makeWindow(for: entry)
            return nil
        }
    }

    private func studioMovieDimensions(at source: URL) async -> (TimeInterval, CGSize)? {
        let asset = AVURLAsset(url: source)
        guard
            let duration = try? await asset.load(.duration).seconds,
            let size = try? await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        else {
            // Said by the pointer, as a recording that couldn't start is: a beep alone left Edit… looking dead.
            NSSound.beep()
            notice.show(String(localized: "The recording couldn’t be read. It may have been moved or damaged."), near: NSEvent.mouseLocation)
            return nil
        }
        return (duration, size)
    }

    private func installStudioWindow(for entry: HistoryItem, document: StudioDocument, hasBeenExported: Bool) {
        let swatches = BackdropGradient.allCases.compactMap { gradient in
            gradient.image(width: 88, height: 60).map { StudioWindowController.Swatch(name: gradient.rawValue, title: gradient.title, picture: $0) }
        }
        let id = entry.id
        let controller = StudioWindowController(
            document: document, title: (entry.fileName as NSString).deletingPathExtension, swatches: swatches,
            movie: hasBeenExported ? history.fileURL(for: entry) : nil,
            sourcePath: entry.sourcePath, appName: entry.appName,
            actions: studioActions(for: id),
            retainsInHistory: settings.historyRetention != .never
        )
        controller.onDiscard = { [weak self] in
            guard let self else { return }
            studioDeliveries[id]?.cancel()
            studioDisplays[id] = nil
            if let entry = history.item(id: id) { history.delete(entry) }
            onStudioDiscarded?(id)
        }
        controller.onSaved = { [weak self] destination, isCurrent in self?.onSaved?(id, destination, isCurrent) }
        controller.onClose = { [weak self] in
            self?.studioWindows[id] = nil
            self?.releaseWindowIfClosed(id)
            MemoryRelief.returnFreedPages()
        }
        studioWindows[id] = controller
    }

    private func studioActions(for id: UUID) -> StudioWindowController.Actions {
        .init(
            keep: { [weak self] movie, project in
                guard let self else { throw CocoaError(.userCancelled) }
                return try keepStudioMovie(movie, madeWith: project, of: id)
            },
            copy: { [weak self] url in self?.files.copy(fileAt: url) },
            save: { [weak self] url in self?.saveCopy(of: url) },
            progress: { [weak self] fraction in self?.showStudioExport(fraction) },
            makeGIF: { [weak self] movie, progress in
                guard let self, let entry = history.item(id: id) else { throw CocoaError(.userCancelled) }
                // As large as things were on screen, as a GIF recorded is: the movie is filmed at the recording's pixels.
                let options = GIFMaker.Options(framesPerSecond: settings.recordingGIFFrameRate, scale: 1 / max(entry.pixelsPerPoint ?? 1, 1))
                try await keepGIF(of: movie, as: options, madeFrom: entry, displayID: studioDisplays[id], progress: progress)
            }
        )
    }

    /// Keeps a movie exported from Studio in the recording's place. The first one brings the recording's
    /// card and goes to the clipboard, as a stopped recording would; later ones refresh the card.
    private func keepStudioMovie(_ movie: StudioExporter.Movie, madeWith project: StudioProject, of id: UUID) throws -> URL {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        var first = !history.hasStudioMovie(entry)
        #if DEBUG
        // The demo's movie brings no card, and so nothing on the clipboard and no saved copy.
        if id == debugStudioDemoID { first = false }
        #endif
        let updated = try history.replaceStudioMovie(
            of: entry, withFileAt: movie.url, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight, duration: movie.duration,
            project: try JSONEncoder().encode(project)
        )
        let releaseDelivery = first ? acquireDeliveryLease?(id) : nil
        Log.recording.notice("Kept a Studio movie: \(movie.duration, format: .fixed(precision: 2), privacy: .public) s, \(movie.pixelWidth, privacy: .public)x\(movie.pixelHeight, privacy: .public), \(movie.byteCount, privacy: .public) bytes")
        if first {
            let displayID = studioDisplays[id] ?? displays.layout.pointerDisplay?.id ?? 0
            finishing += 1
            studioDeliveries[id] = Task {
                defer {
                    studioDeliveries[id] = nil
                    releaseWindowIfClosed(id)
                    releaseDelivery?()
                    finished()
                }
                await present(updated, displayID: displayID)
            }
        } else {
            onChanged?(updated)
        }
        return history.fileURL(for: updated)
    }

    /// Whether a Studio movie is being exported after its window closed.
    var isExportingStudio: Bool {
        studioWindows.values.contains { $0.isExportingAfterClosing }
    }

    /// Stops the Studio exports running after their windows closed: the history keeps the movies it had.
    func cancelStudioExports() {
        for window in studioWindows.values where window.isExportingAfterClosing {
            window.cancelExport()
        }
        VoiceOver.announce(String(localized: "Studio export cancelled."))
    }

    /// How far along a Studio export is while its window is gone, in the menu bar; nil when it is done.
    private func showStudioExport(_ fraction: Double?) {
        guard case .idle = phase else { return }
        guard let fraction else { return showStatusAfterRecording() }
        report(.exportingStudio(progress: fraction))
    }

    /// Imports a standalone `.omsstudio` project package into Capture History and opens it in Studio.
    func importStudioPackage(at packageURL: URL) async {
        finishing += 1
        defer { finished() }
        let staging = FileManager.default.temporaryDirectory.appending(path: "omsstudio-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        let stagedMovie = staging.appending(path: "movie.mp4")
        let stagedStudio = staging.appending(path: "studio", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            let imported = try await Self.stageStudioPackageImport(from: packageURL, movieURL: stagedMovie, studioFolder: stagedStudio)
            let asset = AVURLAsset(url: stagedMovie)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0,
                  let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw StudioPackage.PackageError.missingMovie
            }
            let size = try await videoTrack.load(.naturalSize)
            guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
                throw StudioPackage.PackageError.missingMovie
            }
            let pixelWidth = max(2, Int(size.width.rounded()))
            let pixelHeight = max(2, Int(size.height.rounded()))
            let name = packageURL.deletingPathExtension().lastPathComponent
            let entry = try history.add(
                movingFileAt: stagedMovie, name: name.isEmpty ? "Studio Recording" : name, kind: .recording,
                pixelWidth: pixelWidth, pixelHeight: pixelHeight, appName: nil, duration: duration,
                pixelsPerPoint: imported.telemetry.pixelsPerPoint
            )
            let releaseDelivery = acquireDeliveryLease?(entry.id)
            defer { releaseDelivery?() }
            let studioDestination = history.studioURL(for: entry)
            if FileManager.default.fileExists(atPath: studioDestination.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: studioDestination)
            }
            try FileManager.default.moveItem(at: stagedStudio, to: studioDestination)
            onKept?(entry)
            await openStudio(entry)
        } catch {
            Log.recording.error("Importing Studio package \(packageURL.lastPathComponent, privacy: .private) failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            NSSound.beep()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "The Studio project couldn’t be opened")
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @concurrent
    private nonisolated static func stageStudioPackageImport(
        from packageURL: URL, movieURL: URL, studioFolder: URL
    ) async throws -> (telemetry: StudioTelemetry, project: StudioProject) {
        try StudioPackage.importPackage(at: packageURL, toMovieURL: movieURL, studioFolder: studioFolder)
    }

    func makeWindow(for entry: HistoryItem) -> RecordingWindowController {
        let id = entry.id
        if let window = windows[id] { return window }
        let controller = RecordingWindowController(
            fileURL: history.fileURL(for: entry), title: (entry.fileName as NSString).deletingPathExtension,
            pixelWidth: entry.pixelWidth, pixelHeight: entry.pixelHeight, pixelsPerPoint: entry.pixelsPerPoint,
            hasOriginal: history.hasOriginal(entry),
            defaultGIFFrameRate: settings.recordingGIFFrameRate,
            sourcePath: entry.sourcePath, appName: entry.appName,
            actions: recordingActions(for: id)
        )
        controller.onSaved = { [weak self] destination, isCurrent in self?.onSaved?(id, destination, isCurrent) }
        controller.onClose = { [weak self, weak controller] in
            guard let self, let controller, windows[id] === controller else { return }
            windows[id] = nil
            releaseWindowIfClosed(id)
            MemoryRelief.releasingOnNextTurn { withExtendedLifetime(controller) {} }()
        }
        windows[id] = controller
        if openingStudio[id] == nil { windowOpened?(id) }
        return controller
    }

    private func recordingActions(for id: UUID) -> RecordingWindowController.Actions {
        .init(
            keep: { [weak self] edit, progress in
                guard let self else { throw CocoaError(.userCancelled) }
                return try await keepEdit(edit, of: id, progress: progress)
            },
            revert: { [weak self] in
                guard let self, let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
                let restored = try await history.restoreRecording(of: entry)
                onChanged?(restored)
                return history.fileURL(for: restored)
            },
            makeGIF: { [weak self] edit, progress in
                guard let self else { throw CocoaError(.userCancelled) }
                try await makeGIF(of: id, edit: edit, progress: progress)
            },
            save: { [weak self] url in self?.saveCopy(of: url) },
            copy: { [weak self] url in self?.files.copy(fileAt: url) }
        )
    }

    /// Makes the recording with `edit` and keeps it in place of the recording.
    private func keepEdit(_ edit: RecordingEdit, of id: UUID, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        let probe = LatencyProbe("recording.edit")
        // Written in the recording's own container: a MOV opened from Finder stays a QuickTime movie.
        let edited = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\((entry.fileName as NSString).pathExtension)")
        do {
            try Task.checkCancellation()
            let movie = try await RecordingFinisher.export(history.fileURL(for: entry), to: edited, edits: Self.edits(edit), progress: progress)
            try Task.checkCancellation()
            let updated = try history.replaceRecording(
                of: entry, withFileAt: movie.url, pixelWidth: movie.pixelWidth, pixelHeight: movie.pixelHeight, duration: movie.duration
            )
            probe.end()
            Log.recording.notice("Edited a recording: \(movie.duration, format: .fixed(precision: 2), privacy: .public) s, \(movie.pixelWidth, privacy: .public)x\(movie.pixelHeight, privacy: .public), audio \(movie.hasAudio, privacy: .public), \(movie.byteCount, privacy: .public) bytes")
            onChanged?(updated)
            return history.fileURL(for: updated)
        } catch {
            try? FileManager.default.removeItem(at: edited)
            if !(error is CancellationError), !Task.isCancelled {
                Log.recording.error("Editing the recording failed: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            }
            throw error
        }
    }

    /// Makes a GIF of the recording with `edit` (its part and size; a GIF has no sound) and keeps it as a
    /// recording of its own, with a card. The GIF is never larger than things were on screen.
    private func makeGIF(of id: UUID, edit: RecordingEdit, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let entry = history.item(id: id) else { throw CocoaError(.fileNoSuchFile) }
        let onScreen = 1 / max(entry.pixelsPerPoint ?? 1, 1)
        let gifFrameRate = edit.gifOptions?.framesPerSecond ?? settings.recordingGIFFrameRate
        let gifScale = min(edit.scale, onScreen) * (edit.gifOptions?.scale ?? 1.0)
        let options = GIFMaker.Options(
            framesPerSecond: gifFrameRate, scale: gifScale, timeRange: edit.timeRange, adjustments: edit.adjustments
        )
        try await keepGIF(of: history.fileURL(for: entry), as: options, madeFrom: entry, progress: progress)
    }

    /// Makes a GIF of `movie` with `options` and keeps it as a recording of its own beside `entry`, the recording it was
    /// made from, with a card on `displayID` (the pointer's display when nil).
    private func keepGIF(
        of movie: URL, as options: GIFMaker.Options, madeFrom entry: HistoryItem, displayID: CGDirectDisplayID? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let destination = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gif")
        do {
            try Task.checkCancellation()
            let gif = try await GIFMaker.make(from: movie, to: destination, options: options, progress: progress)
            // Cancelled as it was finished: nothing is kept.
            try Task.checkCancellation()
            let displayID = displayID ?? displays.layout.pointerDisplay?.id ?? 0
            let file = KeptFile(url: gif.url, pixelWidth: gif.pixelWidth, pixelHeight: gif.pixelHeight, duration: gif.duration, byteCount: gif.byteCount)
            let made = try await deliver(file, startedAt: entry.createdAt, appName: entry.appName, pixelsPerPoint: entry.pixelsPerPoint, displayID: displayID)
            Log.recording.notice("Made a GIF of a recording: \(gif.frameCount, privacy: .public) frames, \(gif.pixelWidth, privacy: .public)x\(gif.pixelHeight, privacy: .public), \(gif.byteCount, privacy: .public) bytes as \(made.fileName, privacy: .private)")
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private static func edits(_ edit: RecordingEdit) -> RecordingFinisher.Edits {
        RecordingFinisher.Edits(
            timeRange: edit.timeRange, keepsAudio: edit.keepsAudio, scale: edit.scale, volume: edit.volume,
            quality: edit.quality, adjustments: edit.adjustments
        )
    }

    #if DEBUG
    /// Puts a copy of `movie` in the history as a recording and opens it in the recording window behind the
    /// desktop picture, nothing shown. Returns the window.
    func debugOpenDemo(movie: URL, dark: Bool) async -> NSWindow? {
        debugRemoveDemo()
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(movie.pathExtension)")
        do {
            try FileManager.default.copyItem(at: movie, to: copy)
            let asset = AVURLAsset(url: copy)
            let duration = try await asset.load(.duration).seconds
            let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero
            let entry = try history.add(
                movingFileAt: copy, name: "Demo Recording", kind: .recording, pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                appName: "Demo", duration: duration, pixelsPerPoint: 2
            )
            debugDemoID = entry.id
            let controller = makeWindow(for: entry)
            controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            controller.showBehindWallpaper()
            return controller.window
        } catch {
            Log.app.error("debug.record-window could not open the demo: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Opens the demo in the recording window again, behind the desktop picture.
    func debugReopenDemo() -> NSWindow? {
        guard let id = debugDemoID, let entry = history.item(id: id) else { return nil }
        let controller = windows[id] ?? makeWindow(for: entry)
        controller.showBehindWallpaper()
        return controller.window
    }

    /// The recording window on the demo, while it is open.
    var debugDemoWindow: RecordingWindowController? {
        debugDemoID.flatMap { windows[$0] }
    }

    /// The demo's record as the history has it now.
    var debugDemoState: String {
        guard let id = debugDemoID, let entry = history.item(id: id) else { return "no demo" }
        return "\(entry.pixelWidth)x\(entry.pixelHeight), \(String(format: "%.2f", entry.duration ?? 0)) s, original kept \(history.hasOriginal(entry)), window open \(windows[id] != nil)"
    }

    /// Puts a copy of `movie` in the history as a Studio recording with `telemetry` and opens it in the Studio
    /// window behind the desktop picture, nothing shown. Returns the window.
    func debugOpenStudioDemo(movie: URL, telemetry: StudioTelemetry, dark: Bool, camera: URL? = nil) async -> NSWindow? {
        debugRemoveStudioDemo()
        let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        do {
            try FileManager.default.copyItem(at: movie, to: copy)
            let asset = AVURLAsset(url: copy)
            let duration = try await asset.load(.duration).seconds
            let size = try await asset.loadTracks(withMediaType: .video).first?.load(.naturalSize) ?? .zero
            let entry = try history.add(
                movingFileAt: copy, name: "Demo Studio Recording", kind: .recording, pixelWidth: Int(size.width), pixelHeight: Int(size.height),
                appName: "Demo", duration: duration, pixelsPerPoint: 2
            )
            debugStudioDemoID = entry.id
            var project = StudioProject(zooms: AutoZoom.zooms(for: telemetry, duration: duration), showsCursor: settings.recordingShowsCursor)
            project.camera = telemetry.camera?.bubble ?? StudioProject.Camera()
            _ = saveStudioProject(telemetry, project: project, camera: camera, for: entry)
            await openStudio(entry, shows: false)
            guard let controller = studioWindows[entry.id] else { return nil }
            controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            controller.showBehindWallpaper()
            return controller.window
        } catch {
            Log.app.error("debug.studio-window could not open the demo: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Closes the Studio demo's window without exporting and opens the demo again, as Edit… on its card
    /// would, behind the desktop picture. Returns the window.
    func debugReopenStudioDemo(dark: Bool) async -> NSWindow? {
        guard let id = debugStudioDemoID, let entry = history.item(id: id) else { return nil }
        studioWindows[id]?.debugCloseWithoutExporting()
        studioWindows[id] = nil
        await openStudio(entry, shows: false)
        guard let controller = studioWindows[id] else { return nil }
        controller.window?.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        controller.showBehindWallpaper()
        return controller.window
    }

    var debugStudioDemoWindow: StudioWindowController? {
        debugStudioDemoID.flatMap { studioWindows[$0] }
    }

    var debugStudioDemoState: String {
        guard let id = debugStudioDemoID, let entry = history.item(id: id) else { return "no demo" }
        return "\(entry.pixelWidth)x\(entry.pixelHeight), \(String(format: "%.2f", entry.duration ?? 0)) s, movie kept \(history.hasStudioMovie(entry)), source kept \(FileManager.default.fileExists(atPath: history.studioSourceURL(for: entry).path(percentEncoded: false))), window open \(studioWindows[id] != nil), preview \(studioWindows[id]?.studio.composition.map { "\(Int($0.renderer.layout.canvas.width))x\(Int($0.renderer.layout.canvas.height))" } ?? "none"), player \(studioWindows[id]?.debugPlayerState ?? "none"), frames asked \(StudioComposition.debugCompositorCounts.asked) drawn \(StudioComposition.debugCompositorCounts.drawn)"
    }

    /// Closes the Studio demo's window and removes the demo, its project too, from the history.
    func debugRemoveStudioDemo() {
        guard let id = debugStudioDemoID else { return }
        debugStudioDemoID = nil
        studioWindows[id]?.debugCloseWithoutExporting()
        studioWindows[id] = nil
        if let entry = history.item(id: id) { history.delete(entry) }
    }

    /// Closes the demo's window without keeping edits and removes the demo from the history.
    func debugRemoveDemo() {
        guard let id = debugDemoID else { return }
        debugDemoID = nil
        windows[id]?.debugDiscardAndClose()
        if let entry = history.item(id: id) { history.delete(entry) }
    }
    #endif

    private var leavesClipboard: Bool {
        #if DEBUG
        debugLeavesClipboard
        #else
        false
        #endif
    }
}
