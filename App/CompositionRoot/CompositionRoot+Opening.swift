import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSStudio
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// Pictures and projects opened in the editor, and movies in the recording window: from files, the Share extension, and
/// the clipboard.
extension CompositionRoot {
    /// Opens files: projects in the editor as they are; pictures in the editor and movies in the recording window, added
    /// to the history first, so a picture's marks are kept and stay editable like a capture's and a movie's edits are kept
    /// like a recording's. Files that are none of these are passed over, and said so by the pointer.
    func open(_ urls: [URL]) {
        var passedOver: [URL] = []
        for url in urls where url.isFileURL {
            if url.pathExtension.lowercased() == AnnotationProject.fileExtension {
                annotations.openProject(at: url)
            } else if url.pathExtension.lowercased() == StudioPackage.fileExtension {
                Task { await recordings.importStudioPackage(at: url) }
            } else if HistoryStore.isMovie(url) {
                Task { await editMovie(at: url) }
            } else if ImageLoader.canLoad(url) {
                Task { await annotateImage(at: url) }
            } else {
                Log.capture.notice("Passed over \(url.lastPathComponent, privacy: .private): not a picture, a movie, or a project")
                passedOver.append(url)
            }
        }
        if !passedOver.isEmpty { tellCannotOpen(passedOver) }
    }

    /// Opens a movie in the recording window, a copy of it added to the history first as a recording, as the URL API's
    /// `add-quick-access-overlay` adds one: the file itself stays as it is.
    private func editMovie(at url: URL) async {
        do {
            let entry = try await history.add(copyOf: url)
            historyWindow?.reload()
            recordings.open(entry)
        } catch {
            Log.capture.error("Could not add \(url.lastPathComponent, privacy: .private) to the history to edit it: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            tellCannotOpen([url])
        }
    }

    /// Beeps and says by the pointer, and aloud, that files could not be opened.
    private func tellCannotOpen(_ urls: [URL]) {
        NSSound.beep()
        let message = urls.count == 1
            ? String(localized: "OhMyShot can’t open “\(urls[0].lastPathComponent)”.")
            : String(localized: "OhMyShot can’t open \(urls.count) of these files.")
        openingNotice.show(message, near: NSEvent.mouseLocation)
    }

    /// The Share extension's hand-over: the pictures in its batch go to the editor, or onto the screen as pins.
    /// They are taken one at a time, each read and opened before the next is read, so a large share does not
    /// hold every picture decoded at once; the batch is removed when all are done, and batches nobody
    /// collected go with it.
    func receiveShared(_ handoff: ShareHandoff) {
        guard openingShareBatches.insert(handoff.batch).inserted else { return }
        let inbox = ShareInbox.standard()
        // A pin is shown at the size a picture with no resolution of its own had on screen; the editor takes it at one pixel
        // per point, as it does a file opened with Open With.
        let pinScale = displays.layout.displayUnderPointer?.pixelsPerPoint ?? 2
        Task {
            defer {
                openingShareBatches.remove(handoff.batch)
                inbox.discard(batch: handoff.batch)
                inbox.removeStaleBatches()
            }
            let pictures: [URL]
            do {
                pictures = try await Self.sharedPictures(in: inbox, batch: handoff.batch)
            } catch ShareInbox.Failure.noPictures {
                NSSound.beep()
                openingNotice.show(String(localized: "No readable pictures were found in the shared items."), near: NSEvent.mouseLocation)
                return
            } catch {
                Log.automation.error("Share hand-over refused: \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
                return NSSound.beep()
            }
            var opened = 0
            for url in pictures {
                if await openSharedPicture(url, action: handoff.action, pinScale: pinScale) { opened += 1 }
            }
            let failed = pictures.count - opened
            if failed > 0 {
                Log.automation.notice("Opened \(opened, privacy: .public) shared picture(s); \(failed, privacy: .public) failed")
                NSSound.beep()
                openingNotice.show(String(localized: "Couldn’t open \(failed) of \(pictures.count) shared pictures."), near: NSEvent.mouseLocation)
            }
        }
    }

    private func openSharedPicture(_ url: URL, action: ShareHandoff.Action, pinScale: CGFloat) async -> Bool {
        guard let picture = await Self.loadImage(url, fallbackScale: action == .pin ? pinScale : 1) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) shared to \(action.rawValue, privacy: .public) it")
            return false
        }
        switch action {
        case .annotate:
            return await addToEditor(image: picture.image, scale: picture.scale, pixelsPerPoint: Double(picture.scale),
                                     name: url.deletingPathExtension().lastPathComponent, waitForOpen: true)
        case .pin: pins.pin(picture.image, scale: picture.scale, origin: .clipboard)
        case .recognizeText:
            textCapture.openPanel(
                image: picture.image, scale: picture.scale, source: url.deletingPathExtension().lastPathComponent,
                newWindow: true
            )
        }
        return true
    }

    @concurrent private nonisolated static func sharedPictures(in inbox: ShareInbox, batch: UUID) async throws -> [URL] {
        try inbox.pictures(inBatch: batch)
    }

    /// Chooses pictures or projects to open in the editor, or movies to open in the recording window.
    func chooseFilesToAnnotate() {
        let chooser = NSOpenPanel()
        chooser.allowedContentTypes = [.image, AnnotationProject.contentType, StudioPackage.contentType, .mpeg4Movie, .quickTimeMovie]
        chooser.allowsMultipleSelection = true
        chooser.message = String(localized: "Choose a picture to mark up, a project to go on with, or a movie to edit.")
        chooser.prompt = String(localized: "Open")
        NSApp.activate(ignoringOtherApps: true)
        chooser.begin { [weak self] response in
            guard response == .OK else { return }
            self?.open(chooser.urls)
        }
        chooser.orderFrontRegardless()
    }

    private func annotateImage(at url: URL) async {
        if url.pathExtension.lowercased() == "gif", await Self.isAnimatedGIF(url) { return await editMovie(at: url) }
        guard let loaded = await Self.loadImage(url) else {
            Log.capture.error("Could not read \(url.lastPathComponent, privacy: .private) to annotate it")
            return tellCannotOpen([url])
        }
        await annotate(loaded, name: url.deletingPathExtension().lastPathComponent)
    }

    @concurrent private nonisolated static func isAnimatedGIF(_ url: URL) async -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source), type as String == UTType.gif.identifier else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    /// Opens a picture from a file or the clipboard in the editor. A picture whose file said nothing of its resolution
    /// (none, or 72 dpi) is one pixel per point, opened and kept in the history so: saving at 1× leaves it at its size
    /// rather than halving it on a guess, and a pin or a print shows it at its size too.
    /// `name`: what it is called in the history; nil names it from the file name pattern, as a capture is.
    func annotate(_ loaded: ImageLoader.Loaded, name: String?) async {
        let scale = loaded.usesFallbackScale ? 1 : loaded.scale
        await annotate(image: loaded.image, scale: scale, pixelsPerPoint: Double(scale), name: name)
    }

    /// Opens a picture with no capture of its own in the editor, added to the history first so its marks
    /// are kept like a capture's. `pixelsPerPoint` is the scale the history records, nil when the picture has none of its
    /// own; `scale` is what the editor opens it at.
    func annotate(image: CGImage, scale: CGFloat, pixelsPerPoint: Double?, name: String?) async {
        _ = await addToEditor(image: image, scale: scale, pixelsPerPoint: pixelsPerPoint, name: name)
    }

    func addToEditor(image: CGImage, scale: CGFloat, pixelsPerPoint: Double?, name: String?,
                     originatingPinID: UUID? = nil, profile: ScreenshotFiles.OutputProfile? = nil, waitForOpen: Bool = false) async -> Bool {
        let date = Date.now
        let fileName = name ?? settings.nextFileName(date: date, appName: nil, windowTitle: nil)
        do {
            let png = try await ImageExporter.encode(image, as: .png, pixelsPerPoint: pixelsPerPoint)
            let entry = try history.add(
                data: png, name: fileName, fileExtension: ImageExporter.Format.png.fileExtension,
                kind: .screenshot, pixelWidth: image.width, pixelHeight: image.height, appName: nil, pixelsPerPoint: pixelsPerPoint,
                isTemplateNamed: name == nil ? true : nil, date: date
            )
            if let originatingPinID { originatingPins[entry.id] = originatingPinID }
            if let profile { keepOutputProfile(profile, for: entry) }
            historyWindow?.reload()
            readTextSoon(entry)
            if waitForOpen {
                let release = retention.acquireDeliveryLease(entry.id)
                defer { release() }
                return await annotations.annotateAndWait(entry, scale: scale)
            }
            annotations.annotate(entry, scale: scale)
            return true
        } catch {
            Log.capture.error("Adding \(fileName, privacy: .private) to the history failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            if !waitForOpen { NSSound.beep() }
            return false
        }
    }

    /// Decodes off the main actor: a large photo takes a while.
    @concurrent nonisolated static func loadImage(_ url: URL, fallbackScale: CGFloat = 1) async -> ImageLoader.Loaded? {
        ImageLoader.load(contentsOf: url, fallbackScale: fallbackScale)
    }

    /// Opens a capture in the annotation editor; `displayID` is the screen it came from, for its scale.
    func annotate(_ entry: HistoryItem, displayID: CGDirectDisplayID?) {
        let layout = displays.layout
        // The display a history capture came from is not recorded; most come from the sharpest.
        let scale = displayID.flatMap { layout.display(id: $0)?.pixelsPerPoint } ?? layout.sharpestPixelsPerPoint ?? 1
        annotations.annotate(entry, scale: scale)
    }
}
