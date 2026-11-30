import Darwin
import Foundation
import Observation
import OSLog

/// Reads the text in the history's screenshots, for searching them, and keeps it beside each one.
///
/// The reading is done by the text reader, a tool inside the app that runs only while there is something to
/// read: Vision keeps what a recognition used for as long as its process lives (Docs/perf.md, M2), so reading
/// in the app would leave it at 70 MB or more for good. One run reads every screenshot waiting, one after
/// another, and exits; one asked for while another runs follows it.
/// The first reading and a changed model revision check the whole history. Between them, only captures added,
/// edited, or left unread by a previous run are checked.
///
/// With a model pack installed (`pack`), the reader reads it beside Vision where a capture holds Chinese or Japanese
/// (L2 beside L1, Docs/ocr.md › L2 beside L1), and the captures read before it was there that hold either are read
/// again.
@MainActor
@Observable
public final class HistoryTextReader {
    /// Screenshots being read now, for the History window to say so.
    public private(set) var reading = 0
    public private(set) var generation: UInt64 = 0

    /// Told each time a screenshot's text is kept.
    @ObservationIgnored public var onRead: ((UUID) -> Void)?
    @ObservationIgnored public var onInvalidPack: ((URL) -> Void)?

    @ObservationIgnored private let store: HistoryStore
    @ObservationIgnored private let helper: URL?
    @ObservationIgnored private let resources: ActiveResources
    @ObservationIgnored private let pack: () -> TextReaderPack?
    @ObservationIgnored private let languages: () -> [String]
    @ObservationIgnored private var run: Run?
    /// While the screenshots waiting are being found, before a run starts.
    @ObservationIgnored private(set) var starting = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var runsAgain: QualityOfService?
    @ObservationIgnored private var pending: [UUID: HistoryItem] = [:]
    @ObservationIgnored private var needsScan = true
    @ObservationIgnored private var scannedReading: String?
    /// How often each screenshot was sent and not read this time the app runs: the reader answered with an error (a
    /// reading that timed out while Vision compiled its models, say), or stopped while it had the screenshot. Tried
    /// again at the next reading until `attempts` reach `maxAttempts`, so a picture that stops the reader every time
    /// isn't sent after every capture; opening History tries them all once more.
    @ObservationIgnored private var attempts: [UUID: Int] = [:]
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var soonLease: ActiveResources.Lease?

    /// How long `readSoon()` waits, so captures taken one after another are read in one run.
    static let delay: Duration = .seconds(3)

    /// Maximum silence per item before the helper is assumed hung and terminated.
    static var itemTimeout: Duration = .seconds(90)
    @ObservationIgnored var exitTimeout: Duration = .seconds(2)

    /// How many readings a screenshot is sent to before it waits for History to open.
    static let maxAttempts = 3

    private final class Run {
        let process: Process
        let priority: QualityOfService
        let generation: UInt64
        let folder: URL?
        /// The pack the run reads beside Vision, kept with what it reads.
        let reading: String?
        /// What was sent, by id: the record and its file as it was when sent.
        var sent: [String: (item: HistoryItem, stamp: HistoryText.Stamp)]
        /// The ids in the order they were sent, which the reader reads and answers them in.
        let order: [String]
        var stopped = false
        var watchdog: Task<Void, Never>?

        init(
            process: Process, priority: QualityOfService, generation: UInt64, pack: TextReaderPack?,
            sent: [String: (item: HistoryItem, stamp: HistoryText.Stamp)], order: [String]
        ) {
            self.process = process
            self.priority = priority
            self.generation = generation
            self.reading = pack?.reading
            self.folder = pack?.folder
            self.sent = sent
            self.order = order
        }
    }

    /// - Parameters:
    ///   - helper: the text reader; nil reads nothing (a build without it).
    ///   - pack: the model pack to read beside Vision, asked as each run starts; nil while none is installed.
    ///   - languages: explicit OCR recognition languages from Settings; empty uses automatic preferred languages.
    public init(
        store: HistoryStore, helper: URL?, pack: @escaping () -> TextReaderPack? = { nil },
        languages: @escaping () -> [String] = { [] }, resources: ActiveResources = .shared
    ) {
        self.store = store
        self.helper = helper
        self.resources = resources
        self.pack = pack
        self.languages = languages
    }

    public func enqueue(_ item: HistoryItem, immediately: Bool) {
        guard item.kind == .screenshot, helper != nil, !stopped else { return }
        pending[item.id] = item
        attempts[item.id] = nil
        if immediately { readNow() } else { readSoon() }
    }

    /// Reads, in a few seconds and at background priority, every screenshot waiting: after a capture. Not in
    /// Low Power Mode; the History window reads them when it opens.
    public func readSoon(rescanning: Bool = false) {
        if rescanning { needsScan = true }
        guard helper != nil, !stopped, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        soon?.cancel()
        soonLease = soonLease ?? resources.acquire(.timer)
        soon = Task { [weak self] in
            try? await Task.sleep(for: Self.delay)
            guard !Task.isCancelled, let self else { return }
            soonLease?.end()
            soonLease = nil
            soon = nil
            read(priority: .background)
        }
    }

    /// Reads every screenshot waiting now, at utility priority: the History window is open, and its search
    /// waits on them. `retryingFailed` (History opening) sends the screenshots the reader failed on again.
    public func readNow(retryingFailed: Bool = false) {
        if retryingFailed { attempts.removeAll() }
        soon?.cancel()
        soon = nil
        soonLease?.end()
        soonLease = nil
        read(priority: .utility)
    }

    /// Stops reading (the app is quitting); what was read is kept.
    public func stop() {
        stopped = true
        cancelPendingAndIncrementGeneration()
    }

    @discardableResult
    public func cancelPendingAndIncrementGeneration() -> UInt64 {
        generation += 1
        soon?.cancel()
        soon = nil
        soonLease?.end()
        soonLease = nil
        runsAgain = nil
        scanTask?.cancel()
        scanTask = nil
        starting = false
        pending.removeAll()
        attempts.removeAll()
        needsScan = true
        scannedReading = nil
        reading = 0
        if let run {
            self.run = nil
            run.stopped = true
            run.watchdog?.cancel()
            run.watchdog = nil
            Self.terminate(run.process)
        }
        return generation
    }

    func read(priority: QualityOfService) {
        guard run == nil, !starting else {
            // After the run going, at the higher of the two priorities.
            runsAgain = runsAgain.map { $0.rawValue >= priority.rawValue ? $0 : priority } ?? priority
            // A run at a lower priority is stopped and started again at this one: what it read is kept, and
            // History waits on the rest. Reading on the efficiency cores takes three times as long.
            if let run, !run.stopped, run.priority.rawValue < priority.rawValue {
                run.stopped = true
                run.watchdog?.cancel()
                run.watchdog = nil
                Self.terminate(run.process)
            }
            return
        }
        guard let helper, !stopped else { return }
        let store = store, failed = Set(attempts.filter { $0.value >= Self.maxAttempts }.keys), pack = pack()
        let configuredLanguages = languages()
        let scan = needsScan || scannedReading != pack?.reading
        let due = pending.filter { !failed.contains($0.key) }
        guard scan || !due.isEmpty else { return }
        for id in due.keys { pending[id] = nil }
        starting = true
        needsScan = false
        scannedReading = pack?.reading
        let generation = generation
        scanTask = Task {
            let waiting = try? await Self.waiting(
                in: store, candidates: scan ? nil : Array(due.values), except: failed, pack: pack,
                languages: configuredLanguages.isEmpty ? nil : configuredLanguages
            )
            guard self.generation == generation, !stopped, !Task.isCancelled else { return }
            scanTask = nil
            starting = false
            guard let waiting else {
                needsScan = true
                return runAgainIfAsked()
            }
            start(helper, reading: waiting, with: pack, priority: priority)
        }
    }

    /// The screenshots waiting to be read, with their files as they are now, and the reader's input for them.
    @concurrent
    private static func waiting(
        in store: HistoryStore, candidates: [HistoryItem]?, except failed: Set<UUID>, pack: TextReaderPack?,
        languages: [String]?
    ) async throws -> (sent: [String: (item: HistoryItem, stamp: HistoryText.Stamp)], order: [String], jobs: Data) {
        var sent: [String: (item: HistoryItem, stamp: HistoryText.Stamp)] = [:]
        var order: [String] = []
        var jobs = Data()
        let items: [HistoryItem]
        if let candidates {
            items = candidates.filter { store.item(fileName: $0.fileName)?.id == $0.id }.sorted { $0.createdAt > $1.createdAt }
        } else {
            items = try store.readItems().filter { !failed.contains($0.id) }
        }
        for item in store.needingText(items, reading: pack?.reading) {
            try Task.checkCancellation()
            let job = TextReaderWire.Job(
                id: item.id.uuidString, path: store.fileURL(for: item).path(percentEncoded: false),
                pack: pack?.folder.path(percentEncoded: false), languages: languages
            )
            guard let stamp = store.stamp(of: item), var line = try? JSONEncoder().encode(job) else { continue }
            line.append(0x0A)
            jobs.append(line)
            sent[item.id.uuidString] = (item, stamp)
            order.append(item.id.uuidString)
        }
        return (sent, order, jobs)
    }

    private func start(
        _ helper: URL, reading waiting: (sent: [String: (item: HistoryItem, stamp: HistoryText.Stamp)], order: [String], jobs: Data),
        with pack: TextReaderPack?, priority requested: QualityOfService
    ) {
        let (sent, order, jobs) = waiting
        guard !sent.isEmpty else { return runAgainIfAsked() }
        // Asked again at a higher priority while the screenshots were being found: this run is that one.
        var priority = requested
        if let again = runsAgain, again.rawValue > requested.rawValue { priority = again }

        let process = Process()
        process.executableURL = helper
        process.qualityOfService = priority
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let (exited, exiting) = AsyncStream.makeStream(of: Int32.self)
        let lease = resources.acquire(.helperProcess)
        process.terminationHandler = { process in
            lease.end()
            exiting.yield(process.terminationStatus)
            exiting.finish()
        }
        do {
            try process.run()
        } catch {
            lease.end()
            for (item, _) in sent.values { putBack(item) }
            Log.history.error("The text reader didn't start: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            return runAgainIfAsked()
        }
        let run = Run(
            process: process, priority: priority, generation: generation, pack: pack, sent: sent, order: order
        )
        self.run = run
        reading = sent.count
        armWatchdog(for: run)
        Log.history.notice("Reading the text in \(sent.count, privacy: .public) capture(s)\(pack.map { " with \($0.reading)" } ?? "", privacy: .public)")

        // Written off the main actor: the pipe holds 64 KB, and the reader takes a line only when it has read
        // the picture before.
        let writer = input.fileHandleForWriting
        // A reader that stops partway closes the pipe: writing then fails, rather than the signal ending the app.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        Task.detached(priority: .utility) {
            try? writer.write(contentsOf: jobs)
            try? writer.close()
        }
        // Every answer is taken before the run counts as over: the reader can exit before the last lines are read.
        observeAnswers(from: output.fileHandleForReading, exited: exited, in: run)
    }

    private func observeAnswers(from reader: FileHandle, exited: AsyncStream<Int32>, in run: Run) {
        Task { [weak self] in
            do {
                for try await line in reader.bytes.lines {
                    self?.received(line, in: run)
                    if run.sent.isEmpty || self?.generation != run.generation { break }
                }
            } catch {}
            var status: Int32 = -1
            for await code in exited { status = code }
            self?.finished(run, status: status)
        }
    }

    private func armWatchdog(for run: Run) {
        run.watchdog?.cancel()
        let timeout = run.sent.isEmpty ? exitTimeout : Self.itemTimeout
        run.watchdog = Task { [weak self, weak run] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, let run, self.run === run, !run.stopped else { return }
            Log.history.error("The text reader made no progress for \(String(describing: timeout), privacy: .public); terminating hung helper")
            Self.terminate(run.process)
        }
    }

    private static func terminate(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        Task.detached {
            try? await Task.sleep(for: .milliseconds(250))
            if process.isRunning { _ = kill(pid, SIGKILL) }
        }
    }

    private func received(_ line: String, in run: Run) {
        guard self.run === run, generation == run.generation,
              let result = try? JSONDecoder().decode(TextReaderWire.Answer.self, from: Data(line.utf8)),
              let (item, stamp) = run.sent.removeValue(forKey: result.id)
        else { return }
        reading = run.sent.count
        armWatchdog(for: run)
        guard store.item(fileName: item.fileName)?.id == item.id, let current = store.stamp(of: item) else {
            attempts[item.id] = nil
            return
        }
        guard current == stamp else {
            putBack(item)
            return
        }
        if let text = result.text {
            attempts[item.id] = nil
            do {
                let invalid = result.invalidPack != nil && result.invalidPack == run.folder?.path(percentEncoded: false)
                try store.setText(text, of: item, readFrom: stamp, reading: invalid ? nil : run.reading)
                if invalid, let folder = run.folder { onInvalidPack?(folder) }
                onRead?(item.id)
            } catch {
                putBack(item)
                Log.history.error("Keeping the text of \(item.fileName, privacy: .private) failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            }
        } else {
            putBack(item)
            attempts[item.id, default: 0] += 1
            Log.history.error("The text reader couldn't read \(item.fileName, privacy: .private) (try \(self.attempts[item.id] ?? 0, privacy: .public)): \(result.error ?? "", privacy: .private)")
        }
    }

    private func finished(_ run: Run, status: Int32) {
        guard self.run === run else { return }
        run.watchdog?.cancel()
        run.watchdog = nil
        self.run = nil
        Log.history.notice("The text reader finished with status \(status, privacy: .public)")
        // It stopped partway: the first capture it hadn't answered for is the one it had, which counts as a try; the
        // ones after it were never tried, and are sent again at the next reading.
        if !run.stopped, let had = run.order.first(where: { run.sent[$0] != nil }), let item = run.sent[had]?.item {
            attempts[item.id, default: 0] += 1
            Log.history.error("The text reader stopped with status \(status, privacy: .public) on \(item.fileName, privacy: .private), \(run.sent.count, privacy: .public) capture(s) unread")
        }
        for (item, _) in run.sent.values { putBack(item) }
        reading = 0
        runAgainIfAsked()
    }

    private func putBack(_ item: HistoryItem) {
        if pending[item.id] == nil { pending[item.id] = item }
    }

    private func runAgainIfAsked() {
        guard let again = runsAgain else { return }
        runsAgain = nil
        read(priority: again)
    }
}
