import AppKit
import OMSCore
import OSLog

/// Tells the person once that a model pack they have has an update, and keeps a row for it at the top of the status menu
/// until the update is installed (but while it downloads). An update is never fetched unasked (Tables and Charts is a gigabyte), and Settings ›
/// Text, the one place it is offered, is a pane few open again.
@MainActor
final class ModelPackUpdateReminder {
    private let center: ModelPackCenter
    /// Whether the person has a pack (by its id) turned on in Settings; a pack turned off isn't asked about.
    var isEnabled: (String) -> Bool = { _ in true }
    /// Whether nothing is going on that an alert would interrupt, and no update of the app itself waits to be asked about.
    var canPresent: () -> Bool = { true }
    /// Opens Settings › Text on its model packs.
    var showPacks: () -> Void = {}
    /// Downloads a pack's update, as Settings' Update does.
    var download: (ModelPack) -> Void = { _ in }

    /// What the look at launch found, before Settings has read the packs' states itself.
    private var found: [ModelPackCenter.WaitingUpdate] = []
    private var alert: NSAlert?
    private static let remindedKey = "modelPacks.updateReminded."

    init(center: ModelPackCenter) {
        self.center = center
    }

    /// The updates waiting now, of packs turned on: as the center has them once Settings has read them (one downloading,
    /// installed, or removed waits no more; one paused or failed still does), else as the look at launch found them.
    var waiting: [ModelPackCenter.WaitingUpdate] {
        found.filter { update in
            guard isEnabled(update.pack.id) else { return false }
            guard center.loadState == .loaded else { return true }
            switch center.state(of: update.pack) {
            case .updateAvailable, .paused, .failed: return true
            case .available, .downloading, .preparing, .installed: return false
            }
        }
    }

    /// Reads what is on this Mac without changing it, then asks if it may.
    func look() async {
        found = await center.waitingUpdates()
        for update in found {
            Log.modelPacks.notice("Update of \(update.pack.id, privacy: .public) from \(update.from, privacy: .public) to \(update.pack.version, privacy: .public) waits; earlier version reads meanwhile: \(update.readsMeanwhile, privacy: .public)")
        }
        presentIfNeeded()
    }

    /// The status menu row's title: the pack by name, or the packs together when several wait.
    var menuTitle: String {
        let waiting = waiting
        if waiting.count == 1, let pack = waiting.first?.pack {
            return String(localized: "Update “\(pack.name)”…")
        }
        return String(localized: "Update Model Packs…")
    }

    /// Asks once about each version of a pack, when the app is idle: called once the look at launch is done, when the
    /// person comes back to the app, and when a capture ends. `preview` asks about what waits, or else about Tables and
    /// Charts, without remembering it was asked.
    func presentIfNeeded(preview: Bool = false) {
        guard alert == nil, canPresent() else { return }
        let due: [ModelPackCenter.WaitingUpdate]
        if preview {
            let sample = center.packs.last.map { ModelPackCenter.WaitingUpdate(pack: $0, from: "1", readsMeanwhile: true) }
            due = waiting.isEmpty ? sample.map { [$0] } ?? [] : waiting
        } else {
            due = ModelPackCenter.WaitingUpdate.due(waiting) { UserDefaults.standard.string(forKey: Self.remindedKey + $0) }
            for update in due { UserDefaults.standard.set(update.pack.version, forKey: Self.remindedKey + update.pack.id) }
        }
        guard !due.isEmpty else { return }

        let alert = makeAlert(for: due)
        self.alert = alert
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        self.alert = nil
        guard answer == .alertFirstButtonReturn else { return }
        // Settings shows the download going.
        showPacks()
        if !preview { startUpdates(due) }
    }

    /// Downloads the updates as Settings' Update or Resume does, once the center has read the packs, as Settings does
    /// first, so each is offered.
    func startUpdates(_ due: [ModelPackCenter.WaitingUpdate]) {
        Task { [center, download] in
            await center.refresh()
            for update in due {
                switch center.state(of: update.pack) {
                case .updateAvailable, .paused, .failed: download(update.pack)
                default: break
                }
            }
        }
    }

    /// The alert asking about `due`: a pack by name, or several together with their sizes added up.
    func makeAlert(for due: [ModelPackCenter.WaitingUpdate]) -> NSAlert {
        let alert = NSAlert()
        let size = ByteCountFormatter.string(fromByteCount: due.reduce(0) { $0 + $1.pack.size }, countStyle: .file)
        let meanwhile = due.allSatisfy(\.readsMeanwhile)
        if due.count == 1, let pack = due.first?.pack {
            alert.messageText = String(localized: "“\(pack.name)” Has an Update")
            alert.informativeText = meanwhile
                ? String(localized: "The download is up to \(size). The version you have keeps working until the update is installed.")
                : String(localized: "The download is up to \(size). Until it’s installed, text is read without this pack.")
        } else {
            alert.messageText = String(localized: "Model Packs Have Updates")
            alert.informativeText = meanwhile
                ? String(localized: "The downloads are up to \(size) in all. The versions you have keep working until the updates are installed.")
                : String(localized: "The downloads are up to \(size) in all. Until they’re installed, text is read without these packs.")
        }
        alert.addButton(withTitle: String(localized: "Update"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        return alert
    }
}
