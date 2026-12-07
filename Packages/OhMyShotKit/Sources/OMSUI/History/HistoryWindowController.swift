import AppKit
import Foundation
import Observation
import OMSCore
import SwiftUI

/// What the history window can do with an item.
public struct HistoryActions {
    public var restore: (HistoryItem) -> Void
    public var copy: (HistoryItem) -> Void
    /// Async copy hook reporting whether copying actually succeeded before showing UI confirmation.
    public var copyAsync: ((HistoryItem) async -> Bool)?
    /// Puts several captures' files on the clipboard, as Finder's Copy does with a selection.
    public var copyFiles: ([HistoryItem]) -> Void = { _ in }
    /// Async multi-file copy hook reporting whether copying succeeded.
    public var copyFilesAsync: (([HistoryItem]) async -> Bool)?
    public var save: (HistoryItem) -> Void
    /// Asks where and how to save a copy of the capture.
    public var saveAs: (HistoryItem) -> Void = { _ in }
    public var open: (HistoryItem) -> Void
    /// Opens the capture in the annotation editor, or a recording in the recording window.
    public var annotate: (HistoryItem) -> Void
    public var reveal: (HistoryItem) -> Void
    /// Opens the capture in the OCR panel.
    public var recognizeText: (HistoryItem) -> Void
    /// Reads the text in a screenshot and copies it (`TextCopier`).
    public var copyText: (HistoryItem) async -> TextCopy = { _ in .noText }
    /// Opens the capture in the OCR panel with translation enabled.
    public var translate: ((HistoryItem) -> Void)?
    /// Keeps the capture on screen as a pin.
    public var pin: (HistoryItem) -> Void
    /// Prints a screenshot through the print panel, as a sheet on the window.
    public var print: (HistoryItem, NSWindow?) -> Void = { _, _ in }
    /// Lays two or more screenshots out together in the Collage window, in the order given.
    public var combine: ([HistoryItem]) -> Void = { _ in }
    /// Asks where to save, then writes the screenshots as one PDF, a page each, in the order given.
    public var exportPDF: ([HistoryItem], NSWindow?) -> Void = { _, _ in }
    /// Moves the capture's file to the Trash, or erases it with Settings › General › Deleting; its record, marks, and
    /// text leave the history with it.
    public var moveToTrash: (HistoryItem) throws -> Void
    public var isBeingEdited: (HistoryItem) -> Bool = { _ in false }
    /// The file to hand to another app when a capture is dragged out or shared: the capture's own, or a copy in the format
    /// Settings choose; nil when that copy could not be made, which the app says, and then nothing goes. Left out, the
    /// capture's own file goes.
    public var fileToHandOver: ((HistoryItem) -> URL?)?
    /// Several captures' files to hand over at once, made off the main actor: each as `fileToHandOver` makes it, and none
    /// when one of them could not be made, which the app says. Left out, they are made one by one by `fileToHandOver`.
    public var filesToHandOver: (([HistoryItem]) async -> [URL]?)?
    /// Uploading, for a person who set up a destination. Left as it is, the window offers none of it.
    public var sharing = Sharing()

    public struct Sharing {
        /// What the menu offers; read each time a menu opens, so a destination added or removed shows at once.
        public var menu: () -> UploadMenu = { .hidden }
        /// Uploads to a destination, or to the default for nil. The window does not wait for it.
        public var upload: (HistoryItem, UUID?) -> Void = { _, _ in }
        /// Whether the capture is being uploaded now.
        public var isUploading: (HistoryItem) -> Bool = { _ in false }
        public var uploadCenter: UploadCenter?
        public var retry: ((HistoryItem) -> Void)?
        public var cancel: (HistoryItem) -> Void = { _ in }
        /// Whether an earlier upload of the capture left a link that still works.
        public var hasLink: (HistoryItem) -> Bool = { _ in false }
        public var copyLink: (HistoryItem) -> Void = { _ in }
        /// Whether the capture's upload can be removed from its storage.
        public var canDeleteFromStorage: (HistoryItem) -> Bool = { _ in false }
        /// Asks, then removes the capture's upload from its storage.
        public var deleteFromStorage: (HistoryItem) -> Void = { _ in }

        public init() {}
    }

    public init(
        restore: @escaping (HistoryItem) -> Void,
        copy: @escaping (HistoryItem) -> Void,
        save: @escaping (HistoryItem) -> Void,
        open: @escaping (HistoryItem) -> Void,
        annotate: @escaping (HistoryItem) -> Void,
        reveal: @escaping (HistoryItem) -> Void,
        recognizeText: @escaping (HistoryItem) -> Void,
        pin: @escaping (HistoryItem) -> Void,
        moveToTrash: @escaping (HistoryItem) throws -> Void
    ) {
        self.restore = restore
        self.copy = copy
        self.save = save
        self.open = open
        self.annotate = annotate
        self.reveal = reveal
        self.recognizeText = recognizeText
        self.pin = pin
        self.moveToTrash = moveToTrash
    }
}

/// Capture History: every recent capture, restorable to Quick Access, and found by the text in it. Created
/// when opened and released when closed.
public final class HistoryWindowController: NSWindowController, NSWindowDelegate {
    public var onClose: (() -> Void)?

    /// Optional direct hook to translate a screenshot from Capture History (overrides `HistoryActions.translate`).
    public var onTranslate: ((HistoryItem) -> Void)? {
        get { model.onTranslate }
        set { model.onTranslate = newValue }
    }

    private let model: HistoryModel
    private let textReader: HistoryTextReader?
    private var windowLease: ActiveResources.Lease?
    private var readingShown: Task<Void, Never>?
    private var terminateObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - retentionPreview: how many captures a retention would delete now, including how many favorites,
    ///     so the window can ask before shortening it.
    ///   - textReader: what reads the captures' text, so the window can say while it does.
    public init(
        store: HistoryStore, settings: SettingsStore, actions: HistoryActions, textReader: HistoryTextReader?,
        retentionPreview: @escaping RetentionPreview
    ) {
        model = HistoryModel(store: store, settings: settings, actions: actions, retentionPreview: retentionPreview)
        self.textReader = textReader
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        window.title = String(localized: "Capture History", bundle: .module)
        // The toolbar's room goes to the filter and the search field; the title stays in the Window menu.
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        super.init(window: window)
        model.window = window
        model.onRetryIndexing = { [weak self] in
            guard settings.historyRetention != .never else { return }
            self?.textReader?.readNow(retryingFailed: true)
        }
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.commitPendingTrash()
            }
        }
        let content = NSHostingController(rootView: HistoryView(model: model))
        // The SwiftUI toolbar becomes the window's toolbar; the view sets only the minimum size.
        content.sceneBridgingOptions = [.toolbars]
        content.sizingOptions = [.minSize]
        window.contentViewController = content
        window.setContentSize(CGSize(width: 920, height: 640))
        window.setFrameAutosaveName("CaptureHistory")
        window.delegate = self
    }

    isolated deinit {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    #if DEBUG
    /// Prints the selected screenshot as File › Print… does, for scripted checks, which cannot make the window key.
    public func debugPrintSelection() -> Bool {
        guard let item = model.focusedItem, item.kind == .screenshot else { return false }
        model.print(item)
        return true
    }
    #endif

    public func show() {
        model.reload()
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        showReading()
        if window?.isVisible == false { window?.center() }
        showWindow(nil)
        AppActivation.bringForward(window)
    }

    /// Picks up captures taken while the window is open.
    public func reload() {
        model.reload()
    }

    /// Picks up new pictures of existing captures (marked up, or put back as taken).
    public func reload(changed ids: Set<UUID>) {
        model.reload(changed: ids)
    }

    /// Picks up the text just read in a capture, for searching it.
    public func textRead(_ id: UUID) {
        model.loadText(of: [id])
    }

    /// While captures are being read, the floating indexing bar shows progress, and checks for failures when a pass ends.
    private func showReading() {
        guard readingShown == nil, let textReader else { return }
        readingShown = Task { [weak self] in
            var wasReading = false
            for await count in observeValues({ textReader.reading }) {
                guard let self else { break }
                self.model.reading = count
                if count > 0 {
                    wasReading = true
                    self.model.failedIndexingCount = 0
                } else if wasReading {
                    wasReading = false
                    self.model.refreshFailedIndexingCount()
                }
            }
        }
    }

    #if DEBUG
    /// Raises the confirmation that choosing `retention` would, or dismisses it with nil, without
    /// changing anything: for scripted checks of the dialog.
    public func previewRetentionChange(to retention: HistoryRetention?) {
        if let retention {
            model.retention.select(retention, previewOnly: true)
        } else {
            model.retention.cancel()
        }
    }

    /// Searches for `query` as if it were typed into the search field.
    public func previewSearch(_ query: String) {
        model.query = query
    }

    /// Chooses All, Screenshots, or Recordings in the Show filter by name.
    public func previewFilter(_ name: String) {
        if let filter = HistoryModel.Filter(rawValue: name) { model.filter = filter }
    }
    #endif

    public func windowWillClose(_ notification: Notification) {
        // A closed window can be kept alive after its controller is gone, and with it everything its views hold:
        // the thumbnails loaded among it, some 55 MB once a long history has been scrolled through. They go now,
        // with the views, for left to SwiftUI they stayed a minute or more in one close of three. The window closes
        // at once, as it would show empty while it faded.
        window?.animationBehavior = .none
        if let terminateObserver {
            NotificationCenter.default.removeObserver(terminateObserver)
            self.terminateObserver = nil
        }
        model.release()
        window?.contentViewController = nil
        readingShown?.cancel()
        readingShown = nil
        windowLease?.end()
        windowLease = nil
        onClose?()
    }
}
