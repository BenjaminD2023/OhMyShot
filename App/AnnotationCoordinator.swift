import AppKit
import Darwin
import Foundation
import OMSAnnotate
import OMSCore
import OSLog

/// Opens captures in the annotation editor and keeps what is drawn on them: the capture's file then
/// shows the marks, while the original and the marks stay beside it in the history, so opening the
/// capture again picks up where the editing left off. One editor per capture.
final class AnnotationCoordinator {
    private let history: HistoryStore
    private var editors: [UUID: AnnotationEditorWindowController] = [:]
    /// Captures whose picture and marks are being read for an editor: held already, so a card that closes by
    /// itself cannot take its capture while the editor is on its way.
    private var opening: [UUID: Task<Bool, Never>] = [:]
    private var openingPresentations: [UUID: AnnotationEditorWindowController.Presentation] = [:]
    /// Editors of project files, by file.
    private var projectEditors: [URL: AnnotationEditorWindowController] = [:]
    /// Saves a copy of a project's picture to the export location, with the scale it was made at; returns where it went.
    var saveFile: ((URL, Double) async -> URL?)?
    /// A capture's picture changed: its record, and the picture's encoded data.
    var onChange: ((HistoryItem, Data) -> Void)?
    var onAdded: ((HistoryItem) -> Void)?
    /// The editor is loading or holding a capture (true), or has released it (false).
    var onEditing: ((UUID, Bool) -> Void)?
    /// A capture's editor is on screen and owns the capture, so its Quick Access card can close.
    var onOpen: ((UUID) -> Void)?
    /// Saves a copy of a capture's file to the export location; returns where it went.
    var saveCopy: ((HistoryItem, URL) async -> URL?)?
    /// Asks where and how to save a copy of an editor's picture: its file, the capture it is (nil for a project's), and
    /// its scale (nil when unknown). Returns where it went.
    var saveAs: ((URL, HistoryItem?, Double?) async -> URL?)?
    /// The file to hand to another app when an editor's picture is dragged out, from the picture's file and its scale
    /// (nil when unknown); nil when it could not be made, and then nothing goes.
    var fileToHandOver: ((URL, Double?) -> URL?)?
    /// Puts an editor's picture on the clipboard and reports success: the picture, its PNG, its name, and its scale (nil when unknown).
    var copyPicture: ((CGImage, Data, String, Double?) async -> Bool)?
    /// As copyPicture, with the capture's id when it has one so its output profile follows it into the editor.
    var copyCapturePicture: ((UUID?, CGImage, Data, String, Double?) async -> Bool)?
    /// Pins an editor's picture as it looks now: the picture, its pixels per point, and the capture it is (nil for a project's).
    var pinPicture: ((CGImage, CGFloat, HistoryItem?) -> Void)?
    /// What an editor offers for uploading: the destinations as cards list them.
    var uploadMenu: (() -> UploadMenu)?
    /// Uploads an editor's picture file as a card's Upload does: the upload's identity (the capture's, or one of the
    /// project's editor), the file, the destination (nil for the default), and its scale (nil when unknown).
    var uploadFile: ((UUID, URL, UUID?, Double?) -> Void)?
    /// Whether the upload of that identity is under way.
    var isUploading: ((UUID) -> Bool)?
    /// Opens text recognition on an editor's rendered capture: the picture, its pixels per point, and its title.
    var recognizeText: ((CGImage, CGFloat, String) -> Void)?
    /// Says by the pointer why an editor could not do what was asked (copy, save, pin, upload, share, print).
    var tell: ((String) -> Void)?

    init(history: HistoryStore) {
        self.history = history
        // What an earlier run left of projects' pictures: every project opened from now on has a newer folder. Not while
        // another copy still runs (a relaunch that went ahead while it waited on an editor's sheet): its open editors'
        // pictures are there, and what it leaves goes at the next launch.
        guard !Relauncher.otherInstancesAreRunning else { return }
        let start = Date.now
        Task.detached(priority: .background) { ProjectPicture.removeLeftovers(before: start) }
    }

    /// Opens `entry` in the editor, or brings its editor forward. `scale` is pixels per point of the
    /// screen it was captured on; the scale the capture itself has (marks kept with one, or a screenshot
    /// brought down to one pixel per point) comes first.
    func annotate(_ entry: HistoryItem, scale: CGFloat) {
        open(entry, scale: scale, presentation: .editor)
    }

    /// A compact preview with the same editable document, copy path, and history retention as the editor.
    func preview(_ entry: HistoryItem, scale: CGFloat) {
        open(entry, scale: scale, presentation: .preview)
    }

    private func open(_ entry: HistoryItem, scale: CGFloat, presentation: AnnotationEditorWindowController.Presentation) {
        if let editor = editors[entry.id], !editor.didClose {
            if presentation == .editor { editor.expandToFullEditor() }
            editor.show()
            onOpen?(entry.id)
            return
        }
        guard entry.kind == .screenshot else { return }
        if let pending = openingPresentations[entry.id] {
            if pending == .preview, presentation == .editor { openingPresentations[entry.id] = .editor }
            return
        }
        let id = entry.id
        openingPresentations[id] = presentation
        // Loading also holds the capture: a three-second card must not expire while its image is read.
        let history = history
        opening[id] = Task { [weak self] in
            guard let self else { return false }
            defer {
                opening[id] = nil
                if editors[id]?.didClose != false { onEditing?(id, false) }
                openingPresentations[id] = nil
            }
            let loaded = await AnnotationCaptureSource.load(entry, from: history)
            if bringOpenEditorForward(id) { return true }
            guard let loaded else {
                Log.capture.error("Could not read \(entry.fileName, privacy: .private) to annotate it")
                NSApp.activate()
                NSAlert(error: CocoaError(.fileReadCorruptFile)).runModal()
                return false
            }
            if loaded.requiresFlattenedCopy {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = String(localized: "The saved marks couldn’t be opened.")
                alert.informativeText = String(localized: "You can edit a copy of the picture as it appears in History. Its existing marks can’t be changed. The original capture will be left alone.")
                alert.addButton(withTitle: String(localized: "Edit a Flattened Copy"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                NSApp.activate()
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            do {
                let item = try await loaded.itemForEditing(entry, in: history)
                if item.id != id {
                    onEditing?(item.id, true)
                    onAdded?(item)
                }
                if !bringOpenEditorForward(item.id) {
                    showEditor(for: item, source: loaded, scale: scale, presentation: openingPresentations[id] ?? presentation)
                }
                onOpen?(id)
                return true
            } catch {
                NSAlert(error: error).runModal()
                return false
            }
        }
        onEditing?(id, true)
    }

    /// Reports whether the editor opened, including a flattened copy the user accepted.
    func annotateAndWait(_ entry: HistoryItem, scale: CGFloat) async -> Bool {
        annotate(entry, scale: scale)
        if editors[entry.id]?.didClose == false { return true }
        return await opening[entry.id]?.value ?? false
    }

    private func bringOpenEditorForward(_ id: UUID) -> Bool {
        guard let editor = editors[id], !editor.didClose else { return false }
        editor.show()
        return true
    }

    private func releaseEditor(_ editor: AnnotationEditorWindowController?, id: UUID, inHistory: Bool) {
        guard let editor, editors[id] === editor else { return }
        editors[id] = nil
        if inHistory, opening[id] == nil { onEditing?(id, false) }
    }

    private func showEditor(for entry: HistoryItem, source loaded: AnnotationCaptureSource, scale: CGFloat, presentation: AnnotationEditorWindowController.Presentation) {
        let id = entry.id
        let editor = AnnotationEditorWindowController(
            image: loaded.image,
            scale: loaded.document?.scale ?? entry.pixelsPerPoint.map { CGFloat($0) } ?? scale,
            document: loaded.document,
            title: (entry.fileName as NSString).deletingPathExtension,
            fileURL: history.fileURL(for: entry),
            actions: Self.editorActions(
                keep: { [weak self] document, png, image in self?.keep(id, document: document, png: png, image: image) },
                save: { [weak self] file in
                    guard let self, let entry = self.history.item(id: id) else { return nil }
                    return await self.saveCopy?(entry, file)
                },
                coordinator: self, name: (entry.fileName as NSString).deletingPathExtension, scale: { [weak self] in self?.history.item(id: id)?.pixelsPerPoint },
                entry: { [weak self] in self?.history.item(id: id) }, uploadID: { id }
            ),
            presentation: presentation
        )
        editor.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak editor] in
            self?.releaseEditor(editor, id: id, inHistory: true)
            MemoryRelief.endEventWait()
        }
        cascadeIfNeeded(editor)
        editors[id] = editor
        editor.show()
    }

    /// Cascades a newly opened editor window from the frontmost existing open editor so multiple windows stay visible.
    private func cascadeIfNeeded(_ editor: AnnotationEditorWindowController) {
        guard let newWindow = editor.window else { return }
        let existing = (Array(editors.values) + Array(projectEditors.values))
            .compactMap(\.window)
            .filter { $0 !== newWindow && $0.isVisible }
        let reference = NSApp.orderedWindows.first { candidate in existing.contains { $0 === candidate } } ?? existing.last
        if let reference {
            editor.cascade(from: reference)
        }
    }

    /// Opens a capture History couldn't take in the editor all the same, so what was drawn on it is not lost with it:
    /// `image` as it was taken, `document` its marks and background, its pixels per point, the name it was to have,
    /// `record`, History's record of it as it was taken when History took that much, and `add`, which tries again to add
    /// it to History as it was taken and returns its record. The editor holds the only copy of the marks. They stay unkept
    /// until History has them, which every keep tries again (Copy, Save, a drag, closing, and the Retry of closing's
    /// alert), adding the capture first when History has no record of it. Until then nothing that needs the capture's file
    /// goes, and closing or quitting asks first, as for edits that can't be kept.
    func annotate(notKept image: CGImage, document: AnnotationDocument?, scale: CGFloat, title: String, record: HistoryItem?, add: @escaping () throws -> HistoryItem) {
        // The capture's id from the start when History has its record, so Keep captures doesn't remove it from under the
        // editor; without one a key of its own, so quitting asks about this editor too, until History has the capture.
        var id = record?.id ?? UUID()
        var inHistory = record != nil
        if inHistory { onEditing?(id, true) }
        let editor = AnnotationEditorWindowController(
            image: image, scale: scale, document: document, title: title, fileURL: nil,
            actions: Self.editorActions(
                keep: { [weak self] document, png, picture in
                    guard let self else { return nil }
                    if !inHistory {
                        do {
                            let entry = try add()
                            editors[entry.id] = editors.removeValue(forKey: id)
                            id = entry.id
                            inHistory = true
                            onEditing?(id, true)
                            Log.capture.notice("Added \(entry.fileName, privacy: .private) to the history from its editor")
                        } catch {
                            Log.capture.error("Adding a capture to the history from its editor failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                            return nil
                        }
                    }
                    return keep(id, document: document, png: png, image: picture)
                },
                save: { [weak self] file in
                    guard let self, let entry = history.item(id: id) else { return nil }
                    return await saveCopy?(entry, file)
                },
                coordinator: self, name: title, scale: { [weak self] in self?.history.item(id: id)?.pixelsPerPoint ?? Double(scale) },
                entry: { [weak self] in self?.history.item(id: id) }, uploadID: { id }
            )
        )
        editor.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak editor] in
            self?.releaseEditor(editor, id: id, inHistory: inHistory)
            MemoryRelief.endEventWait()
        }
        cascadeIfNeeded(editor)
        editors[id] = editor
        editor.show()
    }

    /// The editor's actions: keeping and saving as given, and dragging out, copying, pinning, and uploading as a card
    /// does them. `uploadID` names the editor's uploads: the capture's own, or one a project's editor keeps.
    private static func editorActions(
        keep: @escaping (AnnotationDocument, Data, CGImage) -> URL?, save: @escaping (URL) async -> URL?,
        coordinator: AnnotationCoordinator, name: String, scale: @escaping () -> Double?, entry: @escaping () -> HistoryItem?, uploadID: @escaping () -> UUID
    ) -> AnnotationEditorWindowController.Actions {
        var actions = AnnotationEditorWindowController.Actions(keep: keep, save: save)
        actions.saveAs = { [weak coordinator] file in await coordinator?.saveAs?(file, entry(), scale()) }
        actions.fileToHandOver = { [weak coordinator] file in
            guard let fileToHandOver = coordinator?.fileToHandOver else { return file }
            return fileToHandOver(file, scale())
        }
        actions.copy = { [weak coordinator] image, png, pictureScale in
            // The picture copied is rendered now, before it is kept: its own scale, not the last kept one, which
            // differs after an undone resize. A capture whose scale is unknown stays unknown.
            let pixelsPerPoint = scale().map { _ in Double(pictureScale) }
            if let copy = coordinator?.copyCapturePicture { return await copy(entry()?.id, image, png, name, pixelsPerPoint) }
            if let copy = coordinator?.copyPicture { return await copy(image, png, name, pixelsPerPoint) }
            return PasteboardWriter.write(png: png, image: image)
        }
        // A picture whose edits couldn't be kept is the pin's own: the capture's file, which its Save and a drag would take,
        // doesn't show them, a redaction among them.
        actions.pin = { [weak coordinator] image, pixelsPerPoint, kept in coordinator?.pinPicture?(image, pixelsPerPoint, kept ? entry() : nil) }
        actions.uploadMenu = { [weak coordinator] in coordinator?.uploadMenu?() ?? .hidden }
        actions.upload = { [weak coordinator] file, destination in coordinator?.uploadFile?(uploadID(), file, destination, scale()) }
        actions.isUploading = { [weak coordinator] in coordinator?.isUploading?(uploadID()) ?? false }
        if coordinator.tell != nil {
            actions.tell = { [weak coordinator] sentence in coordinator?.tell?(sentence) }
        }
        if coordinator.recognizeText != nil {
            actions.recognizeText = { [weak coordinator] image, scale, title in
                coordinator?.recognizeText?(image, scale, title)
            }
        }
        return actions
    }

    /// The captures open in an editor: never expired from under it.
    var openCaptureIDs: Set<UUID> { Set(editors.keys).union(opening.keys) }

    var openEditors: [AnnotationEditorWindowController] { Array(editors.values) + Array(projectEditors.values) }

    var retainedPictureNames: Set<String> {
        openEditors.reduce(into: Set<String>()) { $0.formUnion($1.session.retainedPictureNames) }
    }

    /// Whether an editor is open or on its way, a project's too.
    var isEditing: Bool { !editors.isEmpty || !opening.isEmpty || !projectEditors.isEmpty }

    func closeBeforeQuitting() async -> Bool {
        while let editor = editors.values.first(where: { !$0.didClose }) ?? projectEditors.values.first(where: { !$0.didClose }) {
            guard await editor.closeBeforeQuitting() else { return false }
        }
        return true
    }

    /// Opens a project file in the editor, or brings its editor forward. Edits are kept in the project
    /// when the window closes and whenever the picture leaves it, as a capture's are kept in the history;
    /// the picture itself is kept in the app's caches, in a folder of this editor's own (`ProjectPicture`), for
    /// dragging out and saving copies.
    func openProject(at url: URL) {
        let file = url.standardizedFileURL
        if let editor = projectEditors[file] {
            editor.show()
            return
        }
        Task { [weak self] in
            let opened: (project: AnnotationProject, picture: URL)
            do {
                opened = try await Self.loadProject(file)
            } catch {
                Log.capture.error("Could not open the project \(file.lastPathComponent, privacy: .private): \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                NSApp.activate()
                NSAlert(error: error).runModal()
                return
            }
            guard let self else {
                ProjectPicture.remove(opened.picture, after: .zero)
                return
            }
            if let editor = projectEditors[file] {
                // Opened twice at once: the editor already open is the one, and nothing has this picture.
                ProjectPicture.remove(opened.picture, after: .zero)
                editor.show()
                return
            }
            let capture = opened.project.capture
            let capturePNG = opened.project.capturePNG
            let picture = opened.picture
            // Image Size changes the document's scale, so read the live document scale rather than waiting for a keep.
            let fallbackScale = opened.project.document.scale
            let currentScale: () -> Double = { [weak self] in
                Double(self?.projectEditors[file]?.session.document.scale ?? fallbackScale)
            }
            // A project is in no history, so its uploads go under an identity of their own.
            let uploadID = UUID()
            let editor = AnnotationEditorWindowController(
                image: capture,
                scale: opened.project.document.scale,
                document: opened.project.document,
                title: file.deletingPathExtension().lastPathComponent,
                fileURL: picture,
                actions: Self.editorActions(
                    keep: { document, png, _ in
                        do {
                            let preview = try AnnotationProject(capture: capture, document: document, capturePNG: capturePNG)
                                .keep(at: file, preview: png, previewURL: picture)
                            Log.capture.notice("Kept the marks in the project \(file.lastPathComponent, privacy: .private): \(document.items.count, privacy: .public) mark(s)")
                            return preview
                        } catch {
                            Log.capture.error("Keeping the project failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                            return nil
                        }
                    },
                    save: { [weak self] picture in await self?.saveFile?(picture, currentScale()) },
                    coordinator: self, name: file.deletingPathExtension().lastPathComponent, scale: currentScale, entry: { nil }, uploadID: { uploadID }
                )
            )
            editor.confirmsSaveOnClose = true
            editor.onClose = MemoryRelief.releasingOnNextTurn { [weak self] in
                self?.projectEditors[file] = nil
                ProjectPicture.remove(picture)
                MemoryRelief.endEventWait()
            }
            cascadeIfNeeded(editor)
            projectEditors[file] = editor
            // The title bar shows the project's icon, to drag or to find in Finder.
            editor.window?.representedURL = file
            editor.show()
        }
    }

    /// Reads a project and renders its picture into the caches, off the main actor.
    @concurrent
    private static func loadProject(_ file: URL) async throws -> (project: AnnotationProject, picture: URL) {
        let project = try AnnotationProject.read(from: file)
        return (project, try await ProjectPicture.make(for: project, from: file))
    }

    #if DEBUG
    /// The editor showing `id`, for scripted checks.
    func editor(for id: UUID) -> AnnotationEditorWindowController? {
        editors[id]
    }
    #endif

    private func keep(_ id: UUID, document: AnnotationDocument, png: Data, image: CGImage) -> URL? {
        guard let entry = history.item(id: id) else { return nil }
        do {
            // The document's scale is the picture's: a resize scales it with the pixels, and undoing one scales it back. A
            // capture that had no scale (a picture from a file that gave none) is not given the one the editor guessed.
            let scale = entry.pixelsPerPoint == nil ? nil : Double(document.scale)
            let updated = try history.keepAnnotatedImage(
                of: entry, with: png, pixelWidth: image.width, pixelHeight: image.height,
                annotations: document.isEmpty ? nil : try JSONEncoder().encode(document), pixelsPerPoint: scale
            )
            let file = history.fileURL(for: updated)
            if let onChange {
                onChange(updated, document.isEmpty ? (try? Data(contentsOf: file)) ?? png : png)
            }
            Log.capture.notice("Kept the marks on \(entry.fileName, privacy: .private): \(document.items.count, privacy: .public) mark(s)")
            return file
        } catch {
            Log.capture.error("Keeping the marks failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }

}

extension HistoryStore {
    /// Removes the previous marks before changing the visible picture and restores them only after rolling its pixels back.
    /// Nil annotations put the capture back as taken.
    @MainActor func keepAnnotatedImage(
        of item: HistoryItem, with png: Data, pixelWidth: Int, pixelHeight: Int, annotations: Data?, pixelsPerPoint: Double? = nil
    ) throws -> HistoryItem {
        let files = AnnotationFiles(picture: fileURL(for: item), original: originalURL(for: item), marks: annotationsURL(for: item))
        let hadOriginal = try files.hasFile(at: files.original)
        guard annotations != nil || hadOriginal else { return item }
        return try files.withBackup(hadOriginal: hadOriginal, restoringOriginal: annotations == nil) {
            if let annotations {
                return try replaceImage(
                    of: item, with: png, pixelWidth: pixelWidth, pixelHeight: pixelHeight, annotations: annotations, pixelsPerPoint: pixelsPerPoint
                )
            }
            return try restoreOriginal(of: item, pixelsPerPoint: pixelsPerPoint)
        }
    }
}

@MainActor
private struct AnnotationFiles {
    let picture: URL
    let original: URL
    let marks: URL

    func hasFile(at url: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return false
        }
    }

    func withBackup(hadOriginal: Bool, restoringOriginal: Bool, write: () throws -> HistoryItem) throws -> HistoryItem {
        let manager = FileManager.default
        let hadMarks = try hasFile(at: marks)
        let directory = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: picture, create: true)
        var canRemoveBackup = true
        defer {
            if canRemoveBackup { try? manager.removeItem(at: directory) }
            else { Log.capture.error("Restoring an annotation save failed; recovery files remain at \(directory.path, privacy: .private)") }
        }
        let backup = AnnotationFiles(picture: directory.appending(path: "picture"), original: directory.appending(path: "original"), marks: directory.appending(path: "marks"))
        try manager.copyItem(at: picture, to: backup.picture)
        if restoringOriginal { try manager.copyItem(at: original, to: backup.original) }
        if hadMarks { try manager.moveItem(at: marks, to: backup.marks) }
        do {
            return try write()
        } catch {
            canRemoveBackup = false
            try rollBack(from: backup, hadOriginal: hadOriginal, hadMarks: hadMarks, restoringOriginal: restoringOriginal)
            canRemoveBackup = true
            throw error
        }
    }

    private func rollBack(from backup: AnnotationFiles, hadOriginal: Bool, hadMarks: Bool, restoringOriginal: Bool) throws {
        let manager = FileManager.default
        if try hasFile(at: marks) { try manager.removeItem(at: marks) }
        try restore(backup.picture, to: picture)
        if restoringOriginal {
            try restore(backup.original, to: original)
        } else if !hadOriginal, try hasFile(at: original) {
            try manager.removeItem(at: original)
        }
        if hadMarks { try manager.moveItem(at: backup.marks, to: marks) }
    }

    private func restore(_ saved: URL, to url: URL) throws {
        let source = saved.path(percentEncoded: false), destination = url.path(percentEncoded: false)
        guard !FileManager.default.contentsEqual(atPath: source, andPath: destination) else { return }
        guard Darwin.rename(source, destination) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
