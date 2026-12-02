import Darwin
import Dispatch
import Foundation
import Synchronization

final class TextReaderProcesses: Sendable {
    static let shared = TextReaderProcesses()

    static let defaultIdleTimeout: Duration = .seconds(120)
    static let defaultVLMIdleTimeout: Duration = .seconds(60)
    static let defaultMaxIdleWorkers = 2

    private struct Entry {
        var process: Process?
        var worker: TextReaderProcessWorker?
        let temporaryInput: URL?
        let cancel: @Sendable () -> Void
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var idleWorkers: [TextReaderProcessWorker] = []
        var vlm: String?
        var waiting: [(id: String, continuation: CheckedContinuation<Void, Error>)] = []
        var shuttingDown = false
    }

    private let state = Mutex(State())
    private let currentPressure: @Sendable () -> MemoryPressure
    private let idleTimeout: Duration
    private let vlmIdleTimeout: Duration
    private let maxIdleWorkers: Int
    private let pressureSource: (any DispatchSourceMemoryPressure)?

    init(
        currentPressure: @escaping @Sendable () -> MemoryPressure = MemoryPressure.current,
        idleTimeout: Duration = TextReaderProcesses.defaultIdleTimeout,
        vlmIdleTimeout: Duration = TextReaderProcesses.defaultVLMIdleTimeout,
        maxIdleWorkers: Int = TextReaderProcesses.defaultMaxIdleWorkers,
        monitorsSystemPressure: Bool = true
    ) {
        self.currentPressure = currentPressure
        self.idleTimeout = idleTimeout
        self.vlmIdleTimeout = vlmIdleTimeout
        self.maxIdleWorkers = max(0, maxIdleWorkers)
        if monitorsSystemPressure {
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
            self.pressureSource = source
            source.setEventHandler { [weak self] in
                self?.evictIdleWorkers()
            }
            source.resume()
        } else {
            self.pressureSource = nil
        }
    }

    deinit {
        pressureSource?.cancel()
    }

    var idleWorkerCount: Int {
        state.withLock { $0.idleWorkers.count }
    }

    func register(_ id: String, temporaryInput: URL?, cancel: @escaping @Sendable () -> Void) throws {
        let registered = state.withLock { state in
            guard !state.shuttingDown else { return false }
            state.entries[id] = Entry(temporaryInput: temporaryInput, cancel: cancel)
            return true
        }
        if !registered {
            if let temporaryInput { try? FileManager.default.removeItem(at: temporaryInput) }
            throw CancellationError()
        }
    }

    func admitVLM(_ id: String, until deadline: ContinuousClock.Instant) async throws -> MemoryPressure {
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            reject(id, with: TextReaderTool.Failure.timedOut)
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock { state in
                    if Task.isCancelled || state.shuttingDown {
                        continuation.resume(throwing: CancellationError())
                    } else if ContinuousClock.now >= deadline {
                        continuation.resume(throwing: TextReaderTool.Failure.timedOut)
                    } else if state.vlm == nil {
                        state.vlm = id
                        continuation.resume()
                    } else {
                        state.waiting.append((id, continuation))
                    }
                }
            }
        } onCancel: {
            self.reject(id, with: CancellationError())
        }
        try Task.checkCancellation()
        return currentPressure()
    }

    private func reject(_ id: String, with error: any Error) {
        state.withLock { state in
            guard let index = state.waiting.firstIndex(where: { $0.id == id }) else { return }
            state.waiting.remove(at: index).continuation.resume(throwing: error)
        }
    }

    func launch(_ process: Process, for id: String) throws {
        try state.withLock { state in
            guard !state.shuttingDown else { throw CancellationError() }
            try process.run()
            state.entries[id]?.process = process
        }
    }

    /// Checks out a compatible warm idle worker for `job`, preferring workers that already hold its requested packs.
    /// Enforces that pure non-VLM jobs never borrow a VLM-loaded worker and that at most one VLM worker exists.
    func checkoutWorker(
        for job: TextReaderWire.Job,
        id: String,
        helper: URL,
        priority: QualityOfService,
        resources: ActiveResources
    ) throws -> TextReaderProcessWorker? {
        guard job.keepAlive == true, maxIdleWorkers > 0 else { return nil }
        let targetHelper = helper.standardizedFileURL
        let result: (worker: TextReaderProcessWorker?, stale: [TextReaderProcessWorker], evictedVLM: [TextReaderProcessWorker]) = try state.withLock { state in
            guard !state.shuttingDown else { throw CancellationError() }
            var stale: [TextReaderProcessWorker] = []
            var bestIndex: Int?
            var bestScore = Int.min
            var bestLastUsed: ContinuousClock.Instant?

            var index = 0
            while index < state.idleWorkers.count {
                let candidate = state.idleWorkers[index]
                let snap = candidate.snapshot
                guard snap.isReusable else {
                    stale.append(state.idleWorkers.remove(at: index))
                    continue
                }
                defer { index += 1 }
                guard candidate.helper == targetHelper,
                      candidate.resources === resources,
                      candidate.priority.rawValue >= priority.rawValue
                else { continue }
                // Non-VLM jobs never borrow a VLM-loaded worker so at most one VLM helper ever runs.
                if job.vlm == nil, snap.vlmLoaded { continue }

                let score = Self.affinityScore(of: snap, for: job)
                if bestIndex == nil || score > bestScore || (score == bestScore && snap.lastUsed > (bestLastUsed ?? snap.lastUsed)) {
                    bestIndex = index
                    bestScore = score
                    bestLastUsed = snap.lastUsed
                }
            }

            if let bestIndex {
                let worker = state.idleWorkers.remove(at: bestIndex)
                worker.cancelIdleTimer()
                worker.activeJobID = id
                state.entries[id]?.worker = worker
                state.entries[id]?.process = worker.process
                return (worker, stale, [])
            }

            // Before launching a fresh worker for a VLM job, evict any incompatible idle VLM worker so two VLM
            // processes cannot coexist.
            var evictedVLM: [TextReaderProcessWorker] = []
            if job.vlm != nil {
                var i = 0
                while i < state.idleWorkers.count {
                    if state.idleWorkers[i].snapshot.vlmLoaded {
                        evictedVLM.append(state.idleWorkers.remove(at: i))
                    } else {
                        i += 1
                    }
                }
            }
            return (nil, stale, evictedVLM)
        }
        for worker in result.stale { worker.retireGracefully() }
        for worker in result.evictedVLM { worker.retireGracefully() }
        return result.worker
    }

    func launchWorker(_ worker: TextReaderProcessWorker, for id: String) throws {
        do {
            try state.withLock { state in
                guard !state.shuttingDown else { throw CancellationError() }
                try worker.process.run()
                worker.activeJobID = id
                state.entries[id]?.worker = worker
                state.entries[id]?.process = worker.process
            }
        } catch {
            worker.launchFailed()
            throw error
        }
    }

    /// Detaches a reused worker that died before producing any output so the caller can retry on a fresh worker
    /// without losing its registration, temporary input file, or VLM admission slot.
    func detachFailedWorker(_ worker: TextReaderProcessWorker, for id: String) {
        state.withLock { state in
            worker.activeJobID = nil
            if state.entries[id]?.worker === worker {
                state.entries[id]?.worker = nil
                state.entries[id]?.process = nil
            }
        }
        worker.stop()
    }

    /// Returns a healthy persistent worker to the idle pool (releasing the job's registration and VLM slot atomically
    /// so queued waiters immediately reuse it), or retires it when ineligible or under memory pressure.
    func parkOrRetire(
        _ worker: TextReaderProcessWorker,
        for id: String,
        job: TextReaderWire.Job,
        answer: TextReaderWire.Answer
    ) {
        let now = ContinuousClock.now
        let vlmLoaded = answer.vlmLoaded == true
        let vlmUsed = answer.vlmUsed == true || (vlmLoaded && {
            if case .warmVLM = job.mode { return true }
            if case .vlm = job.mode { return true }
            return false
        }())
        worker.updateAfterJob(
            loadedKeys: Self.loadedKeys(for: job, answer: answer),
            vlmLoaded: vlmLoaded,
            vlmUsed: vlmUsed,
            now: now
        )
        let snap = worker.snapshot
        let pressure = max(currentPressure(), job.pressure ?? .normal)
        let remainingTTL: Duration? = {
            guard job.keepAlive == true,
                  answer.keepAlive == true,
                  answer.invalidPack == nil,
                  answer.memoryPressure != true,
                  pressure == .normal,
                  maxIdleWorkers > 0,
                  snap.isReusable
            else { return nil }
            if snap.vlmLoaded {
                let vlmDeadline = (snap.lastVLMUsed ?? now) + vlmIdleTimeout
                let remaining = vlmDeadline - now
                guard remaining > .zero else { return nil }
                return min(idleTimeout, remaining)
            }
            return idleTimeout
        }()

        let outcome: (temporaryInput: URL?, retired: [TextReaderProcessWorker], parkedTTL: Duration?) = state.withLock { state in
            worker.activeJobID = nil
            var retired: [TextReaderProcessWorker] = []
            var parkedTTL: Duration?
            if !state.shuttingDown, let ttl = remainingTTL {
                // Enforce at most one idle VLM worker.
                if snap.vlmLoaded {
                    var i = 0
                    while i < state.idleWorkers.count {
                        if state.idleWorkers[i].snapshot.vlmLoaded {
                            retired.append(state.idleWorkers.remove(at: i))
                        } else {
                            i += 1
                        }
                    }
                }
                while state.idleWorkers.count >= maxIdleWorkers {
                    retired.append(state.idleWorkers.removeFirst())
                }
                state.idleWorkers.append(worker)
                parkedTTL = ttl
            } else {
                retired.append(worker)
            }
            let file = finishLocked(&state, id: id)
            return (file, retired, parkedTTL)
        }

        if let ttl = outcome.parkedTTL {
            worker.scheduleIdleRetirement(after: ttl) { [weak self] expired in
                self?.retireIdleWorker(expired)
            }
        }
        if let file = outcome.temporaryInput { try? FileManager.default.removeItem(at: file) }
        for doomed in outcome.retired { doomed.retireGracefully() }
        if answer.memoryPressure == true || pressure > .normal {
            evictIdleWorkers()
        }
    }

    func workerFailedWhileIdle(_ worker: TextReaderProcessWorker) {
        retireIdleWorker(worker)
    }

    func workerDidExit(_ worker: TextReaderProcessWorker) {
        let file: URL? = state.withLock { state in
            state.idleWorkers.removeAll { $0 === worker }
            guard let id = worker.activeJobID else { return nil }
            worker.activeJobID = nil
            guard state.entries[id]?.worker === worker else { return nil }
            return finishLocked(&state, id: id)
        }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func hasWarmWorker(
        loadedKey: String,
        helper: URL,
        priority: QualityOfService = .userInitiated,
        resources: ActiveResources = .shared
    ) -> Bool {
        let targetHelper = helper.standardizedFileURL
        return state.withLock { state in
            state.idleWorkers.contains { worker in
                let snap = worker.snapshot
                return snap.isReusable
                    && worker.helper == targetHelper
                    && worker.resources === resources
                    && worker.priority.rawValue >= priority.rawValue
                    && snap.loadedKeys.contains(loadedKey)
            }
        }
    }

    func evictIdleWorkers() {
        let workers = state.withLock { state -> [TextReaderProcessWorker] in
            let current = state.idleWorkers
            state.idleWorkers.removeAll()
            return current
        }
        for worker in workers {
            worker.retireGracefully()
        }
    }

    func finished(_ id: String) {
        let file = state.withLock { state in finishLocked(&state, id: id) }
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func terminateAll() {
        pressureSource?.cancel()
        let (entries, idle) = state.withLock { state -> ([Entry], [TextReaderProcessWorker]) in
            state.shuttingDown = true
            for waiter in state.waiting { waiter.continuation.resume(throwing: CancellationError()) }
            state.waiting.removeAll()
            let entries = Array(state.entries.values)
            let idle = state.idleWorkers
            state.idleWorkers.removeAll()
            return (entries, idle)
        }
        for worker in idle {
            worker.killImmediately()
        }
        for entry in entries {
            if let worker = entry.worker {
                worker.killImmediately()
            } else if let process = entry.process, process.isRunning {
                _ = kill(process.processIdentifier, SIGKILL)
            }
            if let file = entry.temporaryInput { try? FileManager.default.removeItem(at: file) }
            entry.cancel()
        }
    }

    private func retireIdleWorker(_ worker: TextReaderProcessWorker) {
        let removed: Bool = state.withLock { state in
            guard let index = state.idleWorkers.firstIndex(where: { $0 === worker }) else { return false }
            state.idleWorkers.remove(at: index)
            return true
        }
        if removed {
            worker.retireGracefully()
        }
    }

    private func finishLocked(_ state: inout State, id: String) -> URL? {
        if state.vlm == id {
            if state.waiting.isEmpty {
                state.vlm = nil
            } else {
                let next = state.waiting.removeFirst()
                state.vlm = next.id
                next.continuation.resume()
            }
        }
        return state.entries.removeValue(forKey: id)?.temporaryInput
    }

    private static func affinityScore(of snapshot: TextReaderProcessWorker.Snapshot, for job: TextReaderWire.Job) -> Int {
        var score = 0
        if let vlm = job.vlm, snapshot.loadedKeys.contains("vlm:\(vlm)") { score += 100 }
        if let formula = job.formula, snapshot.loadedKeys.contains("formula:\(formula)") { score += 60 }
        if let formulas = job.formulas, snapshot.loadedKeys.contains("formula:\(formulas)") { score += 40 }
        if let pack = job.pack, snapshot.loadedKeys.contains("pack:\(pack)") { score += 35 }
        if let layoutPack = job.formulas ?? job.vlm, snapshot.loadedKeys.contains("layout:\(layoutPack)") { score += 25 }
        if job.mode == .text, snapshot.loadedKeys.contains("vision") { score += 10 }
        return score
    }

    private static func loadedKeys(for job: TextReaderWire.Job, answer: TextReaderWire.Answer) -> Set<String> {
        var keys: Set<String> = []
        if let pack = job.pack { keys.insert("pack:\(pack)") }
        if let formula = job.formula {
            keys.insert("formula:\(formula)")
            if case .warmFormula = job.mode { keys.insert("layout:\(formula)") }
        }
        if let formulas = job.formulas {
            keys.insert("layout:\(formulas)")
            if let found = answer.formulas, !found.isEmpty { keys.insert("formula:\(formulas)") }
        }
        if let vlm = job.vlm {
            if job.formulas == nil, job.mode == .elements || job.mode == .text {
                keys.insert("layout:\(vlm)")
            }
            if answer.vlmLoaded == true || answer.vlmUsed == true {
                keys.insert("vlm:\(vlm)")
            }
        }
        if job.mode == .text { keys.insert("vision") }
        return keys
    }
}
