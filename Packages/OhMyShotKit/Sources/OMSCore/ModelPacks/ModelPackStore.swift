import CryptoKit
import Foundation
import OSLog

/// Where model packs are kept: one folder per pack, in Application Support.
///
///     Model Packs/<id>/<version>/            an installed version: its files, and Receipt.json last
///     Model Packs/<id>/<version>.download/   a version on its way: files done, and <path>.partial for the rest
///
/// A version is installed once its folder holds its receipt. The receipt is written into the download's folder
/// after every file has been checked, and the folder is then renamed into place, so a version appears whole or
/// not at all. A download's folder outlives the app, so a download paused or cut off goes on where it stopped,
/// even after a relaunch. An installed version's folder never moves, so what is made from its files there (a
/// compiled Core ML model, whose Neural Engine compilation the system keeps by its path) stays valid.
///
/// Nothing here runs by itself: every method reads or changes the disk when called, off the main actor.
public struct ModelPackStore: Sendable {
    public let root: URL

    /// What a version's receipt records.
    public struct Receipt: Codable, Equatable, Sendable {
        public let id: String
        public let version: String
        public let size: Int64
        public let installed: Date
    }

    public init(root: URL) {
        self.root = root
    }

    /// `Model Packs` in the app's own folder in Application Support.
    public static func standard() -> ModelPackStore {
        ModelPackStore(root: AppFolders.support.appending(path: "Model Packs"))
    }

    public func folder(of pack: ModelPack) -> URL {
        root.appending(path: pack.id).appending(path: pack.version, directoryHint: .isDirectory)
    }

    public func downloadFolder(of pack: ModelPack) -> URL {
        root.appending(path: pack.id).appending(path: "\(pack.version).download", directoryHint: .isDirectory)
    }

    static let receiptName = "Receipt.json"
    static let repairMarker = "NeedsRepair.json"
    static let updateOriginName = "UpdatedFrom.txt"

    /// The previously installed version that `pack`'s staged download replaces, if an update cleared it away.
    public func updateOrigin(of pack: ModelPack) -> String? {
        let url = downloadFolder(of: pack).appending(path: Self.updateOriginName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let version = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    /// Removes the update-origin marker once a download is explicitly resumed or installed.
    public func clearUpdateOrigin(of pack: ModelPack) {
        try? FileManager.default.removeItem(at: downloadFolder(of: pack).appending(path: Self.updateOriginName))
    }

    private func recordUpdateOrigin(_ version: String, for pack: ModelPack) {
        guard let staging = try? prepareDownload(of: pack) else { return }
        try? Data(version.utf8).write(to: staging.appending(path: Self.updateOriginName), options: .atomic)
    }

    /// The receipt of the pack's version, when that version is installed.
    public func receipt(of pack: ModelPack) -> Receipt? {
        let url = folder(of: pack).appending(path: Self.receiptName)
        guard let data = try? Data(contentsOf: url), let receipt = try? JSONDecoder.records.decode(Receipt.self, from: data),
              receipt.id == pack.id, receipt.version == pack.version
        else { return nil }
        return receipt
    }

    /// The folder of an earlier version of `pack` this build still reads (`ModelPack.readsEarlier`) that is installed and
    /// whole, read in the listed version's place while that isn't installed; nil when there is none.
    public func standIn(for pack: ModelPack) -> URL? {
        for version in pack.readsEarlier ?? [] where version != pack.version {
            let folder = root.appending(path: pack.id).appending(path: version, directoryHint: .isDirectory)
            guard let data = try? Data(contentsOf: folder.appending(path: Self.receiptName)),
                  let receipt = try? JSONDecoder.records.decode(Receipt.self, from: data), receipt.id == pack.id, receipt.version == version,
                  !FileManager.default.fileExists(atPath: folder.appending(path: Self.repairMarker).path(percentEncoded: false))
            else { continue }
            return folder
        }
        return nil
    }

    /// The version an update of `pack` replaces, when an earlier version is installed (or was, and left its files to the
    /// update and its version in the marker) and the listed one isn't: what Settings › Text shows as Update available, or
    /// as a paused or failed download of it. Reads a few small files and writes nothing, so a reminder can ask at launch;
    /// nil when no update waits. An update of a pack the build doesn't read the earlier version of, once started, leaves
    /// neither behind and isn't found.
    public func waitingUpdate(of pack: ModelPack) -> String? {
        guard receipt(of: pack) == nil, !needsRepair(pack) else { return nil }
        if let origin = updateOrigin(of: pack) { return origin }
        let manager = FileManager.default
        let folder = root.appending(path: pack.id, directoryHint: .isDirectory)
        let entries = (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for entry in entries.sorted(by: >) where !entry.hasPrefix(".") && entry != pack.version && !entry.hasSuffix(".download") {
            let url = folder.appending(path: entry, directoryHint: .isDirectory).appending(path: Self.receiptName)
            guard let data = try? Data(contentsOf: url), let receipt = try? JSONDecoder.records.decode(Receipt.self, from: data),
                  receipt.id == pack.id, receipt.version == entry
            else { continue }
            return entry
        }
        return nil
    }

    func needsRepair(_ pack: ModelPack) -> Bool {
        [folder(of: pack), downloadFolder(of: pack)].contains {
            FileManager.default.fileExists(atPath: $0.appending(path: Self.repairMarker).path(percentEncoded: false))
        }
    }

    public func invalidateInstalledPack(_ pack: ModelPack) throws {
        if let problem = pack.problem { throw ModelPackError.invalid(problem) }
        let folder = folder(of: pack), manager = FileManager.default
        let receipt = folder.appending(path: Self.receiptName)
        let marker = folder.appending(path: Self.repairMarker)
        guard manager.fileExists(atPath: folder.path(percentEncoded: false)) else { return }
        if manager.fileExists(atPath: receipt.path(percentEncoded: false)) {
            try manager.moveItem(at: receipt, to: marker)
        } else if !manager.fileExists(atPath: marker.path(percentEncoded: false)) {
            try Data("{}".utf8).write(to: marker, options: .atomic)
        }
        let staging = downloadFolder(of: pack)
        if !manager.fileExists(atPath: staging.path(percentEncoded: false)) {
            try manager.moveItem(at: folder, to: staging)
        }
    }

    /// Where one of the pack's files is, once the pack is installed.
    public func url(of file: ModelPack.File, in pack: ModelPack) -> URL {
        Self.place(file.path, under: folder(of: pack))
    }

    /// How much of the pack's version is already on this Mac, downloaded or partly downloaded, in bytes.
    public func downloaded(_ pack: ModelPack) -> Int64 {
        let staging = downloadFolder(of: pack)
        return pack.files.reduce(0) { total, file in
            let done = Self.place(file.path, under: staging)
            if Self.size(of: done) == file.size { return total + file.size }
            return total + min(Self.size(of: Self.partial(of: done)) ?? 0, file.size)
        }
    }

    /// Whether a download of the pack's version was started: any of its files but the license, which is fetched
    /// on its own to be read first, is there or partly there.
    public func downloadStarted(_ pack: ModelPack) -> Bool {
        let staging = downloadFolder(of: pack)
        return pack.files.contains { file in
            guard file.path != pack.license.file else { return false }
            let done = Self.place(file.path, under: staging)
            return (Self.size(of: done) ?? 0) > 0 || (Self.size(of: Self.partial(of: done)) ?? 0) > 0
        }
    }

    /// Makes the download's folder with every folder its files go in.
    func prepareDownload(of pack: ModelPack) throws -> URL {
        let staging = downloadFolder(of: pack)
        let manager = FileManager.default
        if manager.fileExists(atPath: staging.appending(path: Self.repairMarker).path(percentEncoded: false)) {
            do { try manager.removeItem(at: staging.appending(path: "Compiled", directoryHint: .isDirectory)) }
            catch CocoaError.fileNoSuchFile {}
        }
        for file in pack.files {
            try manager.createDirectory(at: Self.place(file.path, under: staging).deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        return staging
    }

    /// Writes the receipt into the finished download's folder, then moves the folder into place. A folder
    /// already there without a receipt (left by a version cut off while it was being installed) is replaced.
    func install(_ pack: ModelPack, now: Date = .now) throws -> Receipt {
        let staging = downloadFolder(of: pack), target = folder(of: pack)
        clearUpdateOrigin(of: pack)
        let marker = staging.appending(path: Self.repairMarker)
        if FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: marker)
        }
        // To the second, as the receipt keeps it.
        let installed = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        let receipt = Receipt(id: pack.id, version: pack.version, size: pack.size, installed: installed)
        try JSONEncoder.records.encode(receipt).write(to: staging.appending(path: Self.receiptName), options: .atomic)
        let manager = FileManager.default
        if manager.fileExists(atPath: target.path(percentEncoded: false)) {
            try manager.removeItem(at: target)
        }
        try manager.moveItem(at: staging, to: target)
        return receipt
    }

    /// Removes the pack: every version, installed or on its way.
    public func remove(_ pack: ModelPack) throws {
        let folder = root.appending(path: pack.id, directoryHint: .isDirectory)
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile {}
    }

    /// Removes the pack's download in progress, and nothing installed; the pack's folder too when nothing else is in it.
    public func removeDownload(of pack: ModelPack) throws {
        let manager = FileManager.default
        let staging = downloadFolder(of: pack)
        do { try manager.removeItem(at: staging) }
        catch CocoaError.fileNoSuchFile { return }
        let folder = staging.deletingLastPathComponent()
        if try manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty {
            try manager.removeItem(at: folder)
        }
    }

    /// Removes what no pack of `catalog` uses: packs it no longer lists, and versions of its packs other than
    /// the listed one, installed or on their way. The listed version's download in progress stays, paused. An installed
    /// version that goes leaves the listed one, when that isn't installed, the files they share (`carryOver`): an update
    /// downloads only what changed. An earlier version the build still reads (`ModelPack.readsEarlier`) stays until the
    /// listed one is installed, read in its place (`standIn`); it leaves its files to the update the first time it is
    /// seen without one under way.
    ///
    /// - Returns: the folders removed, relative to the root.
    @discardableResult
    public func removeUnused(keeping catalog: [ModelPack]) -> [String] {
        let manager = FileManager.default
        let listed = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var removed: [String] = []
        for id in (try? manager.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? [] where !id.hasPrefix(".") {
            let folder = root.appending(path: id, directoryHint: .isDirectory)
            guard let pack = listed[id] else {
                if (try? manager.removeItem(at: folder)) != nil { removed.append(id) }
                continue
            }
            for entry in (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [] where !entry.hasPrefix(".") {
                guard entry != pack.version, entry != "\(pack.version).download" else { continue }
                let old = folder.appending(path: entry, directoryHint: .isDirectory)
                if !entry.hasSuffix(".download"), receipt(of: pack) == nil,
                   manager.fileExists(atPath: old.appending(path: Self.receiptName).path(percentEncoded: false)) {
                    let kept = pack.readsEarlier?.contains(entry) == true
                    if !kept || !manager.fileExists(atPath: downloadFolder(of: pack).path(percentEncoded: false)) {
                        let carried = carryOver(from: old, to: pack)
                        recordUpdateOrigin(entry, for: pack)
                        if carried > 0 { Log.modelPacks.notice("Carried \(carried, privacy: .public) files of \(id, privacy: .public) \(entry, privacy: .public) over to \(pack.version, privacy: .public)") }
                    }
                    if kept { continue }
                }
                if (try? manager.removeItem(at: old)) != nil { removed.append("\(id)/\(entry)") }
            }
        }
        if !removed.isEmpty { Log.modelPacks.notice("Removed model pack folders no pack uses: \(removed.joined(separator: ", "), privacy: .public)") }
        return removed
    }

    /// Copies into `pack`'s download the files the installed version in `folder` has as `pack` lists them (the same path,
    /// size, and SHA-256) that the download doesn't have yet. APFS clones the copies, which take no room of their own;
    /// the download takes them as done, as it does a file it fetched.
    ///
    /// - Returns: how many files were carried over.
    @discardableResult
    func carryOver(from folder: URL, to pack: ModelPack) -> Int {
        let manager = FileManager.default
        guard let staging = try? prepareDownload(of: pack) else { return 0 }
        var carried = 0
        for file in pack.files {
            let source = Self.place(file.path, under: folder), target = Self.place(file.path, under: staging)
            guard Self.contains(folder, source), Self.contains(staging, target), Self.size(of: target) == nil,
                  Self.size(of: source) == file.size, Self.sha256(of: source) == file.sha256
            else { continue }
            try? manager.removeItem(at: Self.partial(of: target))
            if (try? manager.copyItem(at: source, to: target)) != nil { carried += 1 }
        }
        return carried
    }

    /// The SHA-256 of the file at `url`, read a megabyte at a time, as lowercase hexadecimal; nil when it can't be read.
    static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                if Task.isCancelled { return nil }
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Paths

    /// `path` under `folder`, folder by folder; the path is one `ModelPack.problem` has already checked.
    static func place(_ path: String, under folder: URL) -> URL {
        var url = folder
        let components = path.split(separator: "/")
        for (index, component) in components.enumerated() {
            url.append(path: String(component), directoryHint: index == components.count - 1 ? .notDirectory : .isDirectory)
        }
        return url
    }

    /// Whether `file` lies inside `folder`, once both are standardized.
    static func contains(_ folder: URL, _ file: URL) -> Bool {
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        let path = file.standardizedFileURL.path(percentEncoded: false)
        return path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    static func partial(of file: URL) -> URL {
        file.deletingLastPathComponent().appending(path: file.lastPathComponent + ".partial")
    }

    static func size(of file: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? NSNumber)?.int64Value
    }
}
