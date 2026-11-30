import AppKit
import OMSCore

extension QuickAccessController {
    /// With history off, a displaced card needs its capture until it leaves Recently Closed.
    /// With timed history, the restore offer lasts only as long as the file does.
    public func heldCaptureIDs(for retention: HistoryRetention) -> Set<UUID> {
        guard retention == .never else { return itemIDs }
        return itemIDs.union(recentlyClosed.compactMap { $0.evicted ? $0.item.id : nil })
    }

    private func rememberSavedCopies(for item: QuickAccessItem) {
        setSavedCopies(SavedCopies(saved: item.savedFile, owned: item.ownedFile), for: item.id)
    }

    private func setSavedCopies(_ copies: SavedCopies, for id: UUID) {
        if copies.saved == nil && copies.owned == nil {
            savedCopiesByID[id] = nil
        } else {
            savedCopiesByID[id] = copies
        }
    }

    func pruneSavedCopiesIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard savedCopiesPrunedAt.map({ now - $0 >= Self.savedCopiesPruneInterval }) ?? true else { return }
        savedCopiesPrunedAt = now
        if let history {
            savedCopiesByID = savedCopiesByID.filter { history.item(id: $0.key) != nil }
        } else {
            var trackedIDs = Set(items.map(\.id))
            trackedIDs.formUnion(recentlyClosed.map { $0.item.id })
            trackedIDs.formUnion(trashing.map(\.id))
            savedCopiesByID = savedCopiesByID.filter { trackedIDs.contains($0.key) }
        }
    }

    /// Whether two copies are one file: the same address, or the same file now however its folders are written, and in
    /// either letter case on a disk that ignores case.
    private static func sameFileURL(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs == rhs || AtomicFileCopy.isSameFile(lhs, rhs)
    }

    private func visibleOrRecentlyClosedItem(_ id: UUID) -> QuickAccessItem? {
        item(id) ?? recentlyClosed.first { $0.item.id == id }?.item
    }

    public var canRestoreRecentlyClosed: Bool {
        !trashing.isEmpty || recentlyClosed.reversed().contains { canRestore($0.item) }
    }

    /// Alias matching settings/menu queries for whether a live recently-closed card can be restored.
    public var hasRecentlyClosed: Bool { canRestoreRecentlyClosed }

    private func canRestore(_ item: QuickAccessItem) -> Bool {
        if let history {
            return history.item(forFileAt: item.fileURL)?.id == item.id
        }
        return FileManager.default.fileExists(atPath: item.fileURL.path(percentEncoded: false))
    }

    /// History may have finished loading before the file was replaced. Check its record before showing
    /// anything, and register a new card before decoding so a subsequent edit supersedes that decoding.
    public func restore(_ entry: HistoryItem, on displayID: CGDirectDisplayID) {
        guard let history else { return }
        let url = history.fileURL(for: entry)
        guard let current = history.item(forFileAt: url), current.id == entry.id else { return }
        pruneSavedCopiesIfNeeded()
        if let card = visibleOrRecentlyClosedItem(entry.id) {
            add(card)
        } else {
            add(QuickAccessItem(current, fileURL: url, thumbnail: Self.hiddenThumbnail, displayID: displayID))
            pictureChanged(current, savedCopyIsStale: false) {
                await HistoryStore.cardThumbnail(of: url, maxPixels: QuickAccessItem.thumbnailPixels)
            }
        }
    }

    func restoreSavedCopies(for item: QuickAccessItem) -> QuickAccessItem {
        pruneSavedCopiesIfNeeded()
        var item = item
        if let copies = savedCopiesByID[item.id] {
            let cachedSavedIsExternal = copies.saved.map { saved in
                copies.owned.map { !Self.sameFileURL(saved.url, $0.url) } ?? true
            } ?? false
            if cachedSavedIsExternal || item.savedFile == nil { item.savedFile = copies.saved }
            item.ownedFile = item.ownedFile ?? copies.owned
            if cachedSavedIsExternal, let saved = copies.saved, let own = item.ownedFile,
               Self.sameFileURL(saved.url, own.url) {
                item.ownedFile = nil
            }
        }
        rememberSavedCopies(for: item)
        return item
    }

    /// Shows a capture's new picture (marked up, or put back as taken) on its card, where it is. When `keepsSaved` is
    /// false, its old export no longer counts as saved and the card offers Save again; ownership of that export remains.
    private func update(_ item: QuickAccessItem, keepsSaved: Bool = true) {
        var item = item
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            updateRecentlyClosed(item, keepsSaved: keepsSaved)
            return
        }
        if keepsSaved {
            item.savedFile = item.savedFile ?? items[index].savedFile
            item.ownedFile = item.ownedFile ?? items[index].ownedFile
        } else {
            item.savedURL = nil
            item.ownedFile = item.ownedFile ?? items[index].ownedFile
            stack?.markUnsaved(item.id)
        }
        rememberSavedCopies(for: item)
        replaceVisibleCard(item, at: index)
    }

    private func updateRecentlyClosed(_ item: QuickAccessItem, keepsSaved: Bool) {
        guard let index = recentlyClosed.firstIndex(where: { $0.item.id == item.id }) else { return }
        var item = item
        item.savedFile = keepsSaved ? item.savedFile ?? recentlyClosed[index].item.savedFile : nil
        item.ownedFile = item.ownedFile ?? recentlyClosed[index].item.ownedFile
        recentlyClosed[index].item = item
        rememberSavedCopies(for: item)
    }

    /// The old pixels must not be restored while the edited thumbnail is decoding, even if decoding fails.
    @discardableResult
    public func pictureChanged(_ entry: HistoryItem, savedCopyIsStale: Bool, thumbnail: @escaping () async -> CGImage?) -> Task<Void, Never>? {
        pruneSavedCopiesIfNeeded()
        // A capture without a card forgets its saved copy too, so a card restored later offers Save again.
        if savedCopyIsStale, var copies = savedCopiesByID[entry.id] {
            copies.saved = nil
            setSavedCopies(copies, for: entry.id)
        }
        guard let card = visibleOrRecentlyClosedItem(entry.id) else { return nil }
        update(QuickAccessItem(entry, fileURL: card.fileURL, thumbnail: Self.hiddenThumbnail, displayID: card.displayID), keepsSaved: !savedCopyIsStale)
        thumbnailUpdates[entry.id]?.cancel()
        let task = Task { [weak self] in
            let image = await thumbnail()
            guard !Task.isCancelled, let self else { return }
            thumbnailUpdates[entry.id] = nil
            guard let image, let current = visibleOrRecentlyClosedItem(entry.id) else { return }
            update(QuickAccessItem(entry, fileURL: current.fileURL, thumbnail: image, displayID: current.displayID))
        }
        thumbnailUpdates[entry.id] = task
        return task
    }

    /// Marks a capture saved on its card: a copy of it is at `url`, so the card is not saved again when it closes by itself.
    /// `byCard`: the card saved it itself, and its Move to Trash takes it with the capture. A copy saved elsewhere (from the
    /// editor or Capture History) is not the card's to take: its Trash leaves it, and takes only a copy of its own, if any.
    /// A stale external copy never marks the capture saved or clears a failure; it invalidates a matching saved URL and relinquishes matching card ownership.
    public func markSaved(_ id: UUID, at url: URL, byCard: Bool = false, isCurrent: Bool = true) {
        pruneSavedCopiesIfNeeded()
        if let history, history.item(id: id) == nil {
            savedCopiesByID[id] = nil
            return
        }
        let currentItem = visibleOrRecentlyClosedItem(id)
        let currentOwned = currentItem?.ownedFile ?? savedCopiesByID[id]?.owned
        if !isCurrent {
            guard !byCard else { return }
            let currentSaved = currentItem?.savedFile ?? savedCopiesByID[id]?.saved
            invalidateReplacedCopies(at: url, for: id, previous: .init(saved: currentSaved, owned: currentOwned))
            return
        }
        let saved = QuickAccessItem.SavedFile(url)
        var copies = SavedCopies(saved: saved, owned: byCard ? saved : currentOwned)
        if !byCard, let owned = copies.owned, Self.sameFileURL(url, owned.url) {
            copies.owned = nil
        }
        recordCurrentCopies(copies, for: id, at: url)
    }

    private func recordCurrentCopies(_ copies: SavedCopies, for id: UUID, at url: URL) {
        setSavedCopies(copies, for: id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].savedFile = copies.saved
            items[index].ownedFile = copies.owned
            stack?.markSaved(id, at: url)
            clearFailure(for: id)
        } else if let index = recentlyClosed.firstIndex(where: { $0.item.id == id }) {
            recentlyClosed[index].item.savedFile = copies.saved
            recentlyClosed[index].item.ownedFile = copies.owned
        }
    }

    private func invalidateReplacedCopies(at url: URL, for id: UUID, previous: SavedCopies) {
        let replacesSavedCopy = previous.saved.map { Self.sameFileURL(url, $0.url) } ?? false
        let replacesOwnedCopy = previous.owned.map { Self.sameFileURL(url, $0.url) } ?? false
        guard replacesSavedCopy || replacesOwnedCopy else { return }
        let copies = SavedCopies(
            saved: replacesSavedCopy ? nil : previous.saved,
            owned: replacesOwnedCopy ? nil : previous.owned
        )
        setSavedCopies(copies, for: id)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].savedFile = copies.saved
            items[index].ownedFile = copies.owned
            if replacesSavedCopy { stack?.markUnsaved(id) }
        }
        if let index = recentlyClosed.firstIndex(where: { $0.item.id == id }) {
            recentlyClosed[index].item.savedFile = copies.saved
            recentlyClosed[index].item.ownedFile = copies.owned
        }
    }

    /// Brings back the card moved to the Trash last while it waits to go, or else the most recently closed card
    /// whose capture still exists (clearing a saved URL whose file was removed from disk).
    public func restoreRecentlyClosed() {
        if undoTrash() { return }
        guard var item = takeRecentlyClosed() else { return }
        if item.savedFile != nil, item.validatedSavedURL == nil {
            item.savedURL = nil
            if var copies = savedCopiesByID[item.id] {
                copies.saved = nil
                setSavedCopies(copies, for: item.id)
            }
        }
        add(item)
    }

    func takeRecentlyClosed() -> QuickAccessItem? {
        while let entry = recentlyClosed.popLast() {
            if canRestore(entry.item) {
                return entry.item
            }
            if entry.evicted { actions.closed(entry.item) }
        }
        return nil
    }
}
