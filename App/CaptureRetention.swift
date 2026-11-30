import AppKit
import Foundation
import OMSAnnotate
import OMSCore
import OSLog

/// How long captures stay in the history. Settings' Keep Captures takes the old ones away; with history off a capture
/// lives as long as something holds it (`heldCaptureIDs`: a card, an editor or a recording's window, an upload, the
/// clipboard, a shortcut) and goes once nothing does. The desktop pictures' pieces kept for window screenshots go with the last
/// capture that used them.
final class CaptureRetention {
    private let settings: SettingsStore
    private let history: HistoryStore
    private let cards: (HistoryRetention) -> Set<UUID>
    /// The captures open in the editor, including those still opening.
    private let editors: () -> Set<UUID>
    private let retainedPictureNames: () -> Set<String>
    /// The recordings with a window open (a Studio one included).
    private let recordingWindows: () -> Set<UUID>
    /// The captures being uploaded.
    private let uploads: () -> Set<UUID>
    /// Captures were removed from the history: Capture History shows it.
    private let historyChanged: ([UUID]) -> Void
    private var pictureSweep: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var deliveryHolds: [UUID: Int] = [:]
    /// The captures shortcuts hold until they have read their files.
    private(set) lazy var shortcutHolds = ShortcutCaptureHolds(released: { [weak self] in self?.releaseIfUnheld($0) })
    private lazy var clipboard = RecordingClipboardHold(
        changeCount: { NSPasteboard.general.changeCount },
        released: { [weak self] in self?.releaseIfUnheld($0) }
    )

    init(
        settings: SettingsStore, history: HistoryStore, cards: @escaping (HistoryRetention) -> Set<UUID>, editors: @escaping () -> Set<UUID>,
        recordingWindows: @escaping () -> Set<UUID>, uploads: @escaping () -> Set<UUID>,
        retainedPictureNames: @escaping () -> Set<String> = { [] }, historyChanged: @escaping ([UUID]) -> Void
    ) {
        self.settings = settings
        self.history = history
        self.cards = cards
        self.editors = editors
        self.retainedPictureNames = retainedPictureNames
        self.recordingWindows = recordingWindows
        self.uploads = uploads
        self.historyChanged = historyChanged
    }

    /// Captures something still needs the file of: a card, an open editor, an open recording window (a Studio one
    /// included), an upload on its way, the clipboard, a shortcut that has yet to read it.
    private func heldCaptureIDs(for retention: HistoryRetention) -> Set<UUID> {
        cards(retention)
            .union(editors())
            .union(recordingWindows())
            .union(uploads())
            .union(clipboard.heldIDs)
            .union(shortcutHolds.heldIDs)
            .union(deliveryHolds.keys)
    }

    func holdForDelivery(_ id: UUID) {
        deliveryHolds[id, default: 0] += 1
    }

    func acquireDeliveryLease(_ id: UUID) -> () -> Void {
        holdForDelivery(id)
        var released = false
        return { [weak self] in
            guard !released else { return }
            released = true
            self?.releaseDelivery(id)
        }
    }

    func releaseDelivery(_ id: UUID) {
        guard let count = deliveryHolds[id] else { return }
        if count > 1 {
            deliveryHolds[id] = count - 1
            return
        }
        deliveryHolds[id] = nil
        releaseIfUnheld(id)
    }

    /// With history off, a capture lives as long as something holds it (`heldCaptureIDs`); deletes it once nothing does.
    func releaseIfUnheld(_ id: UUID) {
        clipboard.check()
        guard settings.historyRetention == .never, !heldCaptureIDs(for: .never).contains(id), let entry = history.item(id: id) else { return }
        history.delete(entry)
        historyChanged([id])
        sweepWallpaperPictures()
    }

    /// A recording went to the clipboard as a reference to its file in the history, which is all the clipboard has of it.
    /// With history off, the file stays until the clipboard holds something else, or until the next launch.
    func recordingCopied(_ id: UUID) {
        clipboard.copied(id, retention: settings.historyRetention)
    }

    /// Several recordings went to the clipboard together as file references (History multi-selection Copy).
    func recordingsCopied(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        clipboard.copied(ids, retention: settings.historyRetention)
    }

    /// Takes away the captures older than Settings keep them, but those something holds. The history is listed off the
    /// main actor, as it runs after every capture (Docs/perf.md › Main-thread work after a capture); a newer request
    /// takes over from one under way.
    func removeExpired() {
        expiry?.cancel()
        let retention = settings.historyRetention
        clipboard.updatePolling(for: retention)
        clipboard.check()
        let keeping = heldCaptureIDs(for: retention), now = Date.now
        expiry = Task { [weak self, history] in
            let expired = await history.loadExpired(retention: retention, keeping: keeping, now: now)
            guard let self, !Task.isCancelled, settings.historyRetention == retention else { return }
            // Back on the main actor, and the listing took a while: a capture taken since is newer than `now`, one a
            // card, an editor, or the clipboard took up since is held now, and one added to Favorites since is kept;
            // none of them goes. With history off, that is every capture but the ones still in use.
            let current = history.stillExpired(expired, retention: retention, now: now)
            let removable = HistoryStore.removable(current, held: heldCaptureIDs(for: retention), checkedAt: now)
            removable.forEach(history.delete)
            if !removable.isEmpty {
                Log.capture.notice("Removed \(removable.count, privacy: .public) expired capture(s) from the history")
            }
            historyChanged(removable.map(\.id))
            sweepWallpaperPictures()
        }
    }

    /// How many unheld captures would go, including how many favorites: one listing off the main actor.
    func preview(for retention: HistoryRetention) async -> RetentionPreviewCounts? {
        await history.loadRetentionPreview(retention: retention, keeping: { self.heldCaptureIDs(for: retention) })
    }

    /// Sweeps wallpaper pieces and imported pictures not used by History, presets, or open editors (including Undo).
    func sweepWallpaperPictures() {
        pictureSweep?.cancel()
        pictureSweep = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, !Relauncher.otherInstancesAreRunning else { return }
            var used = retainedPictureNames()
            guard let fromHistory = try? await Self.historyPictureNames(in: history.directory), !Task.isCancelled else { return }
            used.formUnion(fromHistory)
            used.formUnion(retainedPictureNames())
            used.formUnion(BackdropPresets.shared.pictureNames)
            let store = PictureStore.shared
            let removed = store.removeUnusedImported(keeping: used)
                + store.removeUnused(prefix: CaptureBackground.wallpaperPrefix, used: used, olderThan: 10 * 60)
            if removed > 0 {
                Log.capture.notice("Removed \(removed, privacy: .public) unused annotation picture(s)")
            }
        }
    }

    /// A failed listing or an unreadable document is not evidence that its pictures are unused.
    @concurrent private nonisolated static func historyPictureNames(in directory: URL) async throws -> Set<String> {
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let decoder = JSONDecoder()
        var names = Set<String>()
        for url in urls where url.pathExtension == "annotations" {
            try Task.checkCancellation()
            let document = try decoder.decode(AnnotationDocument.self, from: Data(contentsOf: url))
            names.formUnion(AnnotationProject.pictureNames(of: document))
        }
        return names
    }
}
