import Darwin
import Foundation
import Synchronization

final class TextReaderProcesses: Sendable {
    static let shared = TextReaderProcesses()

    private struct Entry {
        var process: Process?
        let temporaryInput: URL?
        let cancel: @Sendable () -> Void
    }

    private struct State {
        var entries: [String: Entry] = [:]
        var vlm: String?
        var waiting: [(id: String, continuation: CheckedContinuation<Void, Error>)] = []
        var shuttingDown = false
    }

    private let state = Mutex(State())
    private let currentPressure: @Sendable () -> MemoryPressure

    init(currentPressure: @escaping @Sendable () -> MemoryPressure = MemoryPressure.current) {
        self.currentPressure = currentPressure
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

    func finished(_ id: String) {
        let file = state.withLock { state in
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
        if let file { try? FileManager.default.removeItem(at: file) }
    }

    func terminateAll() {
        let entries = state.withLock { state in
            state.shuttingDown = true
            for waiter in state.waiting { waiter.continuation.resume(throwing: CancellationError()) }
            state.waiting.removeAll()
            return Array(state.entries.values)
        }
        for entry in entries {
            if let process = entry.process, process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            if let file = entry.temporaryInput { try? FileManager.default.removeItem(at: file) }
            entry.cancel()
        }
    }
}
