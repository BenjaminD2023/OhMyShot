import AppKit
import Foundation
import QuickLookUI

struct QuickLookPresentationLifecycle {
    enum Event: Equatable {
        case becameVisible
        case becameHidden
        case willClose
        case controllerChanged
    }

    enum Outcome: Equatable {
        case ignored
        case closed
        case ownershipLost
    }

    let id: UUID
    private(set) var hasBeenVisible = false
    private(set) var isPresenting = true
    private(set) var ownsPanel: Bool
    private(set) var isFinished = false

    init(id: UUID, ownsPanel: Bool) {
        self.id = id
        self.ownsPanel = ownsPanel
    }

    mutating func claimPanel() {
        ownsPanel = true
    }

    mutating func finishPresentation(isVisible: Bool) {
        guard !isFinished else { return }
        isPresenting = false
        hasBeenVisible = hasBeenVisible || isVisible
    }

    mutating func receive(_ event: Event, hasExternalOwner: Bool) -> Outcome {
        guard !isFinished, ownsPanel else { return .ignored }

        if hasExternalOwner {
            isFinished = true
            return .ownershipLost
        }

        switch event {
        case .controllerChanged:
            return .ignored
        case .becameVisible:
            hasBeenVisible = true
            return .ignored
        case .becameHidden, .willClose:
            guard hasBeenVisible, !isPresenting else { return .ignored }
            isFinished = true
            return .closed
        }
    }
}

/// Quick Look for the capture of the card that has the keyboard: the system's preview panel, which shows a
/// picture at its size with Live Text and plays a recording. The preview owns the keyboard while it shows;
/// the arrows it receives move to the card above or below and the preview follows.
final class CardQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// The file shown.
    private(set) var url: URL?
    /// The arrows: the file of the card `offset` cards on (-1 above, 1 below), or nil at the end of the stack.
    var onMove: ((Int) -> URL?)?
    /// The preview went away, by Escape, Space, or its close button.
    var onClose: (() -> Void)?
    var onOwnershipLost: (() -> Void)?
    private var visibility: NSKeyValueObservation?
    private var closing: NSObjectProtocol?
    private var presentationLifecycle: QuickLookPresentationLifecycle?
    /// What the panel did on deactivating before the preview changed it: the History window's Quick Look is the
    /// same panel.
    private var originalHidesOnDeactivate: Bool?
    var wantsPanelControl: Bool { presentationLifecycle != nil }

    /// Whether the preview is up showing a card's capture (it is one panel for the whole app: the History
    /// window's Quick Look is not this one).
    var isShowing: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return false }
        let panel: QLPreviewPanel = QLPreviewPanel.shared()
        return panel.isVisible && (panel.dataSource as AnyObject?) === self
    }

    var hasExternalOwner: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return false }
        let panel: QLPreviewPanel = QLPreviewPanel.shared()
        guard panel.isVisible, let owner = panel.dataSource as AnyObject? else { return false }
        return owner !== self
    }

    private var hasExternalDataSource: Bool {
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return false }
        let panel: QLPreviewPanel = QLPreviewPanel.shared()
        guard let owner = panel.dataSource as AnyObject? else { return false }
        return owner !== self
    }

    func show(_ url: URL) {
        let panel: QLPreviewPanel = QLPreviewPanel.shared()
        removePresentationObservers()
        let sessionID = beginPresentation(for: url, ownsPanel: false)
        observePresentation(on: panel, sessionID: sessionID)
        panel.updateController()
        panel.makeKeyAndOrderFront(nil)
        finishPresentation(for: sessionID, isVisible: panel.isVisible)
    }

    private func removePresentationObservers() {
        visibility = nil
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
    }

    private func observePresentation(on panel: QLPreviewPanel, sessionID: UUID) {
        // However the panel goes (its close button, Escape, Space), the preview is done with it.
        visibility = panel.observe(\.isVisible, options: [.new]) { [weak self] _, change in
            guard let isVisible = change.newValue else { return }
            MainActor.assumeIsolated {
                self?.receivePresentationEvent(isVisible ? .becameVisible : .becameHidden, for: sessionID)
            }
        }
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.receivePresentationEvent(.willClose, for: sessionID) }
        }
    }

    func beginControl(of panel: QLPreviewPanel) {
        guard let sessionID = presentationLifecycle?.id else { return }
        if originalHidesOnDeactivate == nil { originalHidesOnDeactivate = panel.hidesOnDeactivate }
        panel.dataSource = self
        panel.delegate = self
        claimPresentation(for: sessionID)
        // It stays up while another app is in front: the card's panel never brings this app forward.
        panel.hidesOnDeactivate = false
        panel.reloadData()
    }

    func endControl(of panel: QLPreviewPanel) {
        releasePanel(panel)
        guard let sessionID = presentationLifecycle?.id else { return }
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                self?.receivePresentationEvent(.controllerChanged, for: sessionID)
            }
        }
    }

    @discardableResult
    func beginPresentation(for url: URL, ownsPanel: Bool = true) -> UUID {
        let sessionID = UUID()
        self.url = url
        presentationLifecycle = QuickLookPresentationLifecycle(id: sessionID, ownsPanel: ownsPanel)
        return sessionID
    }

    func claimPresentation(for sessionID: UUID) {
        guard var lifecycle = presentationLifecycle, lifecycle.id == sessionID else { return }
        lifecycle.claimPanel()
        presentationLifecycle = lifecycle
    }

    func finishPresentation(for sessionID: UUID, isVisible: Bool) {
        guard var lifecycle = presentationLifecycle, lifecycle.id == sessionID else { return }
        lifecycle.finishPresentation(isVisible: isVisible)
        presentationLifecycle = lifecycle
    }

    func receivePresentationEvent(
        _ event: QuickLookPresentationLifecycle.Event,
        for sessionID: UUID,
        hasExternalOwner: Bool? = nil
    ) {
        guard var lifecycle = presentationLifecycle, lifecycle.id == sessionID else { return }
        let outcome = lifecycle.receive(event, hasExternalOwner: hasExternalOwner ?? self.hasExternalDataSource)
        presentationLifecycle = lifecycle
        guard outcome != .ignored else { return }

        url = nil
        detach()
        switch outcome {
        case .ignored:
            break
        case .closed:
            onClose?()
        case .ownershipLost:
            onOwnershipLost?()
        }
    }

    /// Shows another file in the preview that is already up, or the same file again after its contents changed
    /// (a picture turned under the preview).
    func replace(with url: URL) {
        let sameFile = self.url == url
        self.url = url
        guard isShowing else { return }
        let panel: QLPreviewPanel = QLPreviewPanel.shared()
        panel.reloadData()
        // A reload alone does not read a file again whose address has not changed.
        if sameFile { panel.refreshCurrentPreviewItem() }
    }

    func close() {
        guard isShowing else { return }
        QLPreviewPanel.shared().orderOut(nil)
    }

    /// Lets the panel go: it does not keep its data source alive, so it must not be left pointing at this, and it
    /// is as it was for the History window.
    func detach() {
        removePresentationObservers()
        presentationLifecycle = nil
        url = nil
        guard QLPreviewPanel.sharedPreviewPanelExists() else { return }
        releasePanel(QLPreviewPanel.shared())
    }

    private func releasePanel(_ panel: QLPreviewPanel) {
        defer { originalHidesOnDeactivate = nil }
        guard (panel.dataSource as AnyObject?) === self else { return }
        panel.dataSource = nil
        panel.delegate = nil
        if let originalHidesOnDeactivate { panel.hidesOnDeactivate = originalHidesOnDeactivate }
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        url == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        url.map { $0 as NSURL }
    }

    // MARK: QLPreviewPanelDelegate

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown else { return false }
        let offset: Int
        switch event.keyCode {
        case 123, 126: offset = -1
        case 124, 125: offset = 1
        default: return false
        }
        if let next = onMove?(offset) { replace(with: next) }
        return true
    }
}
