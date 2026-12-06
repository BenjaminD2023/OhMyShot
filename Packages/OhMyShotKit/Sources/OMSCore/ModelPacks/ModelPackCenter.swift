import Foundation
import Observation
import OSLog

/// The model packs this build offers, what is on this Mac of each, and the downloads under way.
///
/// The center reads nothing until it is asked to (`refresh`, when Settings shows the packs, or a reader looking
/// for a pack), so it costs the app nothing at launch. A download runs as one task, holding the downloader's
/// lease while it transfers; pausing or cancelling it ends the task, so nothing runs between downloads.
@MainActor
@Observable
public final class ModelPackCenter {
    public enum LoadState: Sendable {
        case unloaded, loading, loaded
    }

    public private(set) var loadState: LoadState = .unloaded
    private var repairable = Set<String>()

    public func needsRepair(_ pack: ModelPack) -> Bool { repairable.contains(pack.id) }

    public enum State: Equatable, Sendable {
        /// Nothing of it on this Mac.
        case available
        /// An earlier version was installed and the catalog moved to a newer version; `carried` bytes were kept from it.
        case updateAvailable(from: String, carried: Int64)
        /// Part of it downloaded, nothing running: `done` of its bytes.
        case paused(done: Int64)
        case downloading(done: Int64)
        /// Downloaded and verified; compiling / warming models before first use.
        case preparing(ModelPackStore.Receipt)
        case installed(ModelPackStore.Receipt)
        /// The last download failed, `done` of its bytes kept.
        case failed(message: String, done: Int64)
    }

    public private(set) var packs: [ModelPack]
    public private(set) var states: [String: State] = [:]

    /// Optional async preparation (compiling / warming models) run after download finishes and before `.installed`.
    @ObservationIgnored public var prepareInstalled: (@MainActor (ModelPack, URL) async -> Void)?
    /// Told once a pack is installed (and prepared, if `prepareInstalled` is set), with its folder.
    @ObservationIgnored public var onInstalled: ((ModelPack, URL) -> Void)?
    /// Told when a download fails (not when it is paused or cancelled), with why.
    @ObservationIgnored public var onFailed: ((ModelPack, String) -> Void)?
    /// Told once installed files are gone: a pack removed, an old version or a pack no longer offered cleared away.
    /// What was made from them elsewhere (Core ML's cache in the reader) can go too.
    @ObservationIgnored public var onRemoved: (() -> Void)?

    /// Optional custom mirror provider (e.g. `https://hf-mirror.com`), tried before `huggingface.co`.
    @ObservationIgnored public var customMirror: (@Sendable () -> String?)?

    @ObservationIgnored private let store: ModelPackStore
    @ObservationIgnored private let downloader: ModelPackDownloader
    @ObservationIgnored private var downloads: [String: Download] = [:]
    @ObservationIgnored private var preparingTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var stateGeneration: [String: UInt64] = [:]
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var cleaning = Set<String>()

    private func bumpGeneration(_ id: String) -> UInt64 {
        let next = (stateGeneration[id] ?? 0) &+ 1
        stateGeneration[id] = next
        return next
    }

    private final class Download {
        var task: Task<Void, Never>?
        /// How the task was asked to end, if it was.
        var ending: Ending?

        enum Ending {
            case pause, cancel, remove
        }
    }

    /// - Parameters:
    ///   - packs: what the build offers; packs whose listing has a problem are left out.
    ///   - customMirror: optional custom mirror provider used for license previews and downloads.
    public init(
        packs: [ModelPack] = ModelPackCatalog.packs,
        store: ModelPackStore,
        downloader: ModelPackDownloader,
        customMirror: (@Sendable () -> String?)? = nil
    ) {
        self.packs = packs.filter { pack in
            guard let problem = pack.problem else { return true }
            Log.modelPacks.error("Model pack \(pack.id, privacy: .public) left out: \(problem, privacy: .public)")
            return false
        }
        self.store = store
        self.downloader = downloader
        self.customMirror = customMirror
    }

    /// Whether the build offers any pack; with none, the app says nothing about them.
    public var isEmpty: Bool { packs.isEmpty }

    public func state(of pack: ModelPack) -> State {
        states[pack.id] ?? .available
    }

    /// Reads what is on this Mac of each pack, and removes what no listed pack uses (old versions, packs no longer
    /// offered), off the main actor. Downloads under way keep the state they have, and a failed one its reason.
    public func refresh() async {
        if let refreshTask { return await refreshTask.value }
        if loadState == .unloaded { loadState = .loading }
        let task = Task { await refreshFromDisk() }
        refreshTask = task
        await task.value
    }

    private func refreshFromDisk() async {
        let store = store, packs = packs
        let generations = stateGeneration
        let (found, repairs, removed) = await Self.read(packs, in: store)
        if removed { onRemoved?() }
        for pack in packs where canRefresh(pack.id, generation: generations[pack.id]) {
            if repairs.contains(pack.id) { repairable.insert(pack.id) } else { repairable.remove(pack.id) }
            let state = found[pack.id] ?? .available
            states[pack.id] = refreshedState(state, previous: states[pack.id])
        }
        refreshTask = nil
        loadState = .loaded
    }

    private func canRefresh(_ id: String, generation: UInt64?) -> Bool {
        guard stateGeneration[id] == generation, !cleaning.contains(id) else { return false }
        return downloads[id] == nil && preparingTasks[id] == nil
    }

    private func refreshedState(_ state: State, previous: State?) -> State {
        guard case .failed(let message, _) = previous else { return state }
        switch state {
        case .paused(let done), .updateAvailable(_, let done): return .failed(message: message, done: done)
        default: return state
        }
    }

    /// An update of a pack on this Mac that no download has been started for (`ModelPackStore.waitingUpdate`).
    public struct WaitingUpdate: Equatable, Sendable {
        public let pack: ModelPack
        /// The version installed before.
        public let from: String
        /// Whether that version goes on reading until the update is installed (`ModelPackStore.standIn`).
        public let readsMeanwhile: Bool

        public init(pack: ModelPack, from: String, readsMeanwhile: Bool) {
            self.pack = pack
            self.from = from
            self.readsMeanwhile = readsMeanwhile
        }

        /// The updates a reminder still asks about: each version of a pack once, `reminded` giving the version of a pack
        /// (by its id) last asked about.
        public static func due(_ updates: [Self], reminded: (String) -> String?) -> [Self] {
            updates.filter { reminded($0.pack.id) != $0.pack.version }
        }
    }

    /// The packs an update waits for, read off the main actor without changing anything on disk: unlike `refresh`, which
    /// carries files over and clears old versions away, cheap enough for a reminder at launch.
    public func waitingUpdates() async -> [WaitingUpdate] {
        await Self.waiting(packs, in: store)
    }

    @concurrent
    private static func waiting(_ packs: [ModelPack], in store: ModelPackStore) async -> [WaitingUpdate] {
        packs.compactMap { pack in
            store.waitingUpdate(of: pack).map { WaitingUpdate(pack: pack, from: $0, readsMeanwhile: store.standIn(for: pack) != nil) }
        }
    }

    /// What is on this Mac of each pack, and whether anything installed was removed as unused.
    @concurrent
    private static func read(_ packs: [ModelPack], in store: ModelPackStore) async -> (states: [String: State], repairs: Set<String>, removed: Bool) {
        let removed = await removedUnused(keeping: packs, in: store)
        var states: [String: State] = [:]
        var repairs = Set<String>()
        for pack in packs {
            let receipt = store.receipt(of: pack)
            let incomplete = receipt == nil
                ? FileManager.default.fileExists(atPath: store.folder(of: pack).path(percentEncoded: false))
                : pack.files.contains { ModelPackStore.size(of: store.url(of: $0, in: pack)) != $0.size }
            if store.needsRepair(pack) || incomplete {
                repairs.insert(pack.id)
                states[pack.id] = .failed(message: Self.repairMessage, done: store.downloaded(pack))
            } else if let receipt {
                states[pack.id] = .installed(receipt)
            } else if let origin = store.updateOrigin(of: pack) {
                states[pack.id] = .updateAvailable(from: origin, carried: store.downloaded(pack))
            } else if store.downloadStarted(pack) {
                states[pack.id] = .paused(done: store.downloaded(pack))
            } else {
                // At most the license, read before agreeing to the download: not started.
                states[pack.id] = .available
            }
        }
        return (states, repairs, removed)
    }

    /// The installed pack's folder, or nil when this version isn't installed or is still preparing. Meanwhile an earlier
    /// version the build still reads stands in for it, when one is installed (`ModelPackStore.standIn`): the pack keeps
    /// working while its update downloads, or if it never does.
    public func installedFolder(of pack: ModelPack) -> URL? {
        guard !cleaning.contains(pack.id) else { return nil }
        guard !needsRepair(pack) else { return store.standIn(for: pack) }
        switch state(of: pack) {
        case .installed: return store.folder(of: pack)
        case .preparing: return store.standIn(for: pack)
        default: return store.receipt(of: pack) == nil ? store.standIn(for: pack) : store.folder(of: pack)
        }
    }

    private nonisolated static var repairMessage: String {
        String(localized: "The installed model pack couldn’t be loaded. Repair it to check and replace its files.", bundle: .module)
    }

    public func invalidateInstalledPack(_ pack: ModelPack) {
        guard packs.contains(pack), !cleaning.contains(pack.id) else { return }
        // An earlier version standing in that can't be read goes: the update takes its place.
        if let earlier = store.standIn(for: pack), installedFolder(of: pack) == earlier {
            do {
                try FileManager.default.removeItem(at: earlier)
                Log.modelPacks.notice("Removed \(pack.id, privacy: .public)'s earlier version, which couldn't be read")
                onRemoved?()
            } catch {
                onFailed?(pack, error.localizedDescription)
            }
            return
        }
        guard downloads[pack.id] == nil else { return }
        switch state(of: pack) {
        case .installed, .preparing: break
        default: guard store.receipt(of: pack) != nil else { return }
        }
        _ = bumpGeneration(pack.id)
        preparingTasks.removeValue(forKey: pack.id)?.cancel()
        repairable.insert(pack.id)
        do {
            try store.invalidateInstalledPack(pack)
            states[pack.id] = .failed(message: Self.repairMessage, done: 0)
            onRemoved?()
        } catch {
            states[pack.id] = .failed(message: error.localizedDescription, done: 0)
            onFailed?(pack, error.localizedDescription)
        }
    }

    /// The license of an installed pack, read from its folder, or nil when the pack isn't installed.
    public func installedLicense(of pack: ModelPack) async -> String? {
        guard let folder = installedFolder(of: pack) else { return nil }
        return await Self.text(at: ModelPackStore.place(pack.license.file, under: folder))
    }

    @concurrent
    private static func text(at file: URL) async -> String? {
        (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The text of the pack's license, fetched on its own (a few kilobytes) to be read before the download starts.
    public func license(of pack: ModelPack, customMirror overrideMirror: String? = nil) async throws -> String {
        try await downloader.license(of: pack, customMirror: overrideMirror ?? customMirror?())
    }

    /// Fetches the pack's own `LICENSE.txt`, falling back to the bundled license text when the host is unreachable.
    /// The pack's own `LICENSE.txt` is still downloaded and verified by SHA-256 during download.
    public func licenseOrFallback(of pack: ModelPack, customMirror overrideMirror: String? = nil) async throws -> (text: String, isFallback: Bool) {
        do {
            return (try await license(of: pack, customMirror: overrideMirror), false)
        } catch let error as ModelPackError {
            if case .unreachable = error, let fallback = pack.fallbackLicenseText {
                return (fallback, true)
            }
            throw error
        }
    }

    /// Downloads the pack, or goes on with a download paused, update-available, or failed. Asking for one under way does nothing.
    public func download(_ pack: ModelPack, customMirror overrideMirror: String? = nil) {
        guard packs.contains(pack), !cleaning.contains(pack.id), downloads[pack.id] == nil, preparingTasks[pack.id] == nil else { return }
        switch state(of: pack) {
        case .installed, .preparing: return
        default: break
        }
        _ = bumpGeneration(pack.id)
        let download = Download()
        downloads[pack.id] = download
        states[pack.id] = .downloading(done: done(of: pack))
        let downloader = downloader, store = store, id = pack.id
        let mirror = overrideMirror ?? customMirror?()
        let repairing = needsRepair(pack)
        download.task = Task { [weak self] in
            let outcome: Result<ModelPackStore.Receipt, Error>
            do {
                try await Self.removing {
                    if repairing { try store.invalidateInstalledPack(pack) }
                    store.clearUpdateOrigin(of: pack)
                }
                let receipt = try await downloader.download(pack, customMirror: mirror) { done in
                    Task { @MainActor in self?.moved(id, to: done) }
                }
                outcome = .success(receipt)
            } catch {
                outcome = .failure(error)
            }
            await self?.ended(pack, download, outcome)
        }
    }

    /// Stops the download and keeps what came, to go on later.
    public func pause(_ pack: ModelPack) {
        stop(pack, .pause)
    }

    /// Stops the download and throws away what came.
    public func cancel(_ pack: ModelPack) {
        if downloads[pack.id] != nil {
            stop(pack, .cancel)
        } else {
            guard preparingTasks[pack.id] == nil else { return }
            beginRemoval(pack, installed: false)
        }
    }

    /// Removes the pack from this Mac, a download or preparation under way included.
    public func remove(_ pack: ModelPack) {
        preparingTasks.removeValue(forKey: pack.id)?.cancel()
        if downloads[pack.id] != nil {
            stop(pack, .remove)
        } else {
            beginRemoval(pack, installed: true)
        }
    }

    private func beginRemoval(_ pack: ModelPack, installed: Bool) {
        guard packs.contains(pack), cleaning.insert(pack.id).inserted else { return }
        _ = bumpGeneration(pack.id)
        let store = store
        Task {
            defer { cleaning.remove(pack.id) }
            do {
                try await Self.removing {
                    if installed { try store.remove(pack) } else { try store.removeDownload(of: pack) }
                }
                if !installed, store.receipt(of: pack) == nil, store.standIn(for: pack) != nil {
                    // An update cancelled: the earlier version standing in leaves its files to the next try, as it did to
                    // this one, and the update is offered again.
                    let packs = packs
                    _ = await Self.removedUnused(keeping: packs, in: store)
                    if let origin = store.updateOrigin(of: pack) {
                        states[pack.id] = .updateAvailable(from: origin, carried: store.downloaded(pack))
                        return
                    }
                }
                if store.needsRepair(pack) {
                    repairable.insert(pack.id)
                    states[pack.id] = .failed(message: Self.repairMessage, done: 0)
                } else {
                    repairable.remove(pack.id)
                    states[pack.id] = store.receipt(of: pack).map(State.installed) ?? .available
                }
                if installed { onRemoved?() }
            } catch {
                if FileManager.default.fileExists(atPath: store.folder(of: pack).path(percentEncoded: false)) {
                    repairable.insert(pack.id)
                }
                states[pack.id] = .failed(message: error.localizedDescription, done: store.downloaded(pack))
                onFailed?(pack, error.localizedDescription)
            }
        }
    }

    private func stop(_ pack: ModelPack, _ ending: Download.Ending) {
        guard let download = downloads[pack.id] else { return }
        download.ending = ending
        download.task?.cancel()
    }

    private func done(of pack: ModelPack) -> Int64 {
        switch state(of: pack) {
        case .updateAvailable(_, let carried): carried
        case .paused(let done), .downloading(let done), .failed(_, let done): done
        case .available, .preparing, .installed: 0
        }
    }

    private func moved(_ id: String, to done: Int64) {
        guard downloads[id] != nil, case .downloading = states[id] else { return }
        states[id] = .downloading(done: done)
    }

    private func ended(_ pack: ModelPack, _ download: Download, _ outcome: Result<ModelPackStore.Receipt, Error>) async {
        guard downloads[pack.id] === download else { return }
        let store = store
        if download.ending == .cancel || download.ending == .remove {
            downloads[pack.id] = nil
            beginRemoval(pack, installed: download.ending == .remove)
            return
        }
        switch outcome {
        case .success(let receipt):
            downloads[pack.id] = nil
            repairable.remove(pack.id)
            if let task = prepare(pack, receipt: receipt, folder: store.folder(of: pack)) { await task.value }
            let packs = packs
            let removed = await Self.removedUnused(keeping: packs, in: store)
            if removed { onRemoved?() }
        case .failure(let error):
            let progress = await Self.downloaded(pack, in: store)
            finishFailedDownload(pack, download: download, error: error, progress: progress)
        }
    }

    private func prepare(_ pack: ModelPack, receipt: ModelPackStore.Receipt, folder: URL) -> Task<Void, Never>? {
        guard let prepareInstalled else {
            states[pack.id] = .installed(receipt)
            onInstalled?(pack, folder)
            return nil
        }
        let gen = bumpGeneration(pack.id)
        states[pack.id] = .preparing(receipt)
        let task = Task { @MainActor [weak self] in
            await prepareInstalled(pack, folder)
            guard let self, !Task.isCancelled, stateGeneration[pack.id] == gen else { return }
            preparingTasks[pack.id] = nil
            if states[pack.id] == .preparing(receipt) {
                states[pack.id] = .installed(receipt)
                onInstalled?(pack, folder)
            }
        }
        preparingTasks[pack.id] = task
        return task
    }

    private func finishFailedDownload(_ pack: ModelPack, download: Download, error: Error, progress: (started: Bool, done: Int64)) {
        downloads[pack.id] = nil
        if download.ending == .cancel || download.ending == .remove {
            beginRemoval(pack, installed: download.ending == .remove)
        } else if error is CancellationError || download.ending == .pause {
            states[pack.id] = progress.started ? .paused(done: progress.done) : .available
        } else {
            states[pack.id] = .failed(message: error.localizedDescription, done: progress.done)
            onFailed?(pack, error.localizedDescription)
        }
    }

    @concurrent
    private static func downloaded(_ pack: ModelPack, in store: ModelPackStore) async -> (started: Bool, done: Int64) {
        (store.downloadStarted(pack), store.downloaded(pack))
    }

    /// Clears away what no listed pack uses; whether anything installed went (not only downloads under way).
    @concurrent
    private static func removedUnused(keeping packs: [ModelPack], in store: ModelPackStore) async -> Bool {
        store.removeUnused(keeping: packs).contains { !$0.hasSuffix(".download") }
    }

    @concurrent
    private static func removing(_ work: @Sendable () throws -> Void) async throws {
        try work()
    }

    #if DEBUG
    /// Offers a pack the build doesn't list, for scripted checks against a server on this Mac.
    public func debugOffer(_ pack: ModelPack) {
        guard pack.problem == nil else {
            Log.modelPacks.error("debug pack \(pack.id, privacy: .public) left out: \(pack.problem ?? "", privacy: .public)")
            return
        }
        packs.removeAll { $0.id == pack.id }
        packs.append(pack)
    }

    public func debugWithdraw(id: String) {
        packs.removeAll { $0.id == id }
        states[id] = nil
    }
    #endif
}
