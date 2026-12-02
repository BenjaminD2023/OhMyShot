import Darwin
import Foundation
import Synchronization

/// A running `OhMyShot Text Reader` helper process that can serve one job or stay resident between consecutive jobs
/// with its Core ML / MLX models already loaded in memory.
final class TextReaderProcessWorker: Sendable {
    enum Event: Sendable {
        case bytes(Data)
        case eof
        case exited(Int32)
        case writeFailed
        case timedOut
        case cancelled

        static func read(from descriptor: Int32) -> Self? {
            var bytes = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.read(descriptor, &bytes, bytes.count)
            if count > 0 { return .bytes(Data(bytes.prefix(count))) }
            if count == 0 { return .eof }
            if errno == EAGAIN || errno == EINTR { return nil }
            return .eof
        }
    }

    struct Snapshot: Sendable {
        var loadedKeys: Set<String>
        var vlmLoaded: Bool
        var lastVLMUsed: ContinuousClock.Instant?
        var lastUsed: ContinuousClock.Instant
        var isReusable: Bool
    }

    private struct State {
        var loadedKeys: Set<String> = []
        var vlmLoaded = false
        var lastVLMUsed: ContinuousClock.Instant?
        var lastUsed = ContinuousClock.now
        var activeJobID: String?
        var sink: AsyncStream<Event>.Continuation?
        var idleTimer: Task<Void, Never>?
        var eofReached = false
        var exitStatus: Int32?
        var outputClosed = false
        var retired = false

        var isReusable: Bool {
            !retired && !eofReached && exitStatus == nil && !outputClosed
        }
    }

    let id = UUID()
    let helper: URL
    let priority: QualityOfService
    let process: Process
    let resources: ActiveResources
    private let input: FileHandle
    private let output: FileHandle
    private let lease: ActiveResources.Lease
    private let state = Mutex(State())
    private let inputLock = Mutex(false)
    private let onIdleFailure: @Sendable (TextReaderProcessWorker) -> Void
    private let onTerminated: @Sendable (TextReaderProcessWorker) -> Void

    init(
        helper: URL,
        priority: QualityOfService,
        resources: ActiveResources,
        onIdleFailure: @escaping @Sendable (TextReaderProcessWorker) -> Void,
        onTerminated: @escaping @Sendable (TextReaderProcessWorker) -> Void
    ) {
        self.helper = helper.standardizedFileURL
        self.priority = priority
        self.resources = resources
        self.onIdleFailure = onIdleFailure
        self.onTerminated = onTerminated

        let process = Process()
        process.executableURL = helper
        process.qualityOfService = priority
        let inputPipe = Pipe(), outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        self.process = process
        self.input = inputPipe.fileHandleForWriting
        self.output = outputPipe.fileHandleForReading
        self.lease = resources.acquire(.helperProcess)

        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        let outputFD = output.fileDescriptor
        _ = fcntl(outputFD, F_SETFL, fcntl(outputFD, F_GETFL) | O_NONBLOCK)

        output.readabilityHandler = { [weak self] handle in
            self?.handleReadable(handle, descriptor: outputFD)
        }
        process.terminationHandler = { [weak self] terminated in
            self?.handleTerminated(status: terminated.terminationStatus)
        }
    }

    var activeJobID: String? {
        get { state.withLock { $0.activeJobID } }
        set { state.withLock { $0.activeJobID = newValue } }
    }

    var snapshot: Snapshot {
        state.withLock { state in
            Snapshot(
                loadedKeys: state.loadedKeys,
                vlmLoaded: state.vlmLoaded,
                lastVLMUsed: state.lastVLMUsed,
                lastUsed: state.lastUsed,
                isReusable: state.isReusable
            )
        }
    }

    func launchFailed() {
        state.withLock { state in
            state.retired = true
            state.idleTimer?.cancel()
            state.idleTimer = nil
        }
        closeOutput()
        closeInput()
        lease.end()
    }

    /// Attaches a job's event stream and cancels any idle eviction timer.
    /// Returns false if the worker has already exited or closed while idle.
    @discardableResult
    func attach(sink: AsyncStream<Event>.Continuation) -> Bool {
        let result: (usable: Bool, eof: Bool, status: Int32?) = state.withLock { state in
            state.idleTimer?.cancel()
            state.idleTimer = nil
            state.sink = sink
            return (state.isReusable, state.eofReached, state.exitStatus)
        }
        if result.eof { sink.yield(.eof) }
        if let status = result.status { sink.yield(.exited(status)) }
        return result.usable
    }

    func detach() {
        state.withLock { state in
            state.sink = nil
        }
    }

    func updateAfterJob(loadedKeys: Set<String>, vlmLoaded: Bool, vlmUsed: Bool, now: ContinuousClock.Instant) {
        state.withLock { state in
            state.loadedKeys.formUnion(loadedKeys)
            state.vlmLoaded = vlmLoaded
            state.lastUsed = now
            if vlmUsed {
                state.lastVLMUsed = now
            } else if !vlmLoaded {
                state.lastVLMUsed = nil
            }
        }
    }

    func scheduleIdleRetirement(after delay: Duration, action: @escaping @Sendable (TextReaderProcessWorker) -> Void) {
        state.withLock { state in
            state.idleTimer?.cancel()
            guard state.isReusable, state.activeJobID == nil else {
                state.idleTimer = nil
                return
            }
            state.idleTimer = Task.detached(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self else { return }
                action(self)
            }
        }
    }

    func cancelIdleTimer() {
        state.withLock { state in
            state.idleTimer?.cancel()
            state.idleTimer = nil
        }
    }

    /// Writes `bytes` to the worker's stdin off the caller's executor so a full pipe never stalls deadlines.
    /// Yields `.writeFailed` to `sink` if writing fails (e.g. a pooled worker died between jobs).
    func write(_ bytes: Data, closeAfter: Bool, sink: AsyncStream<Event>.Continuation) {
        Task.detached(priority: .utility) { [self] in
            let wrote = inputLock.withLock { closed -> Bool in
                guard !closed else { return false }
                do {
                    try input.write(contentsOf: bytes)
                    if closeAfter {
                        closed = true
                        try? input.close()
                    }
                    return true
                } catch {
                    closed = true
                    try? input.close()
                    return false
                }
            }
            if !wrote {
                sink.yield(.writeFailed)
            }
        }
    }

    func closeInput() {
        Task.detached(priority: .utility) { [self] in
            inputLock.withLock { closed in
                guard !closed else { return }
                closed = true
                try? input.close()
            }
        }
    }

    func closeOutput() {
        let output = self.output
        state.withLock { state in
            output.readabilityHandler = nil
            guard !state.outputClosed else { return }
            state.outputClosed = true
            try? output.close()
        }
    }

    /// Closes stdin so a healthy idle worker exits cleanly on EOF, with a short fallback kill guard.
    func retireGracefully() {
        let shouldGuard: Bool = state.withLock { state in
            state.retired = true
            state.idleTimer?.cancel()
            state.idleTimer = nil
            state.sink = nil
            return state.exitStatus == nil
        }
        closeOutput()
        closeInput()
        guard shouldGuard, process.isRunning else { return }
        let process = self.process
        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(1))
            guard process.isRunning else { return }
            process.terminate()
            try? await Task.sleep(for: .milliseconds(250))
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// Stops an active or hung worker immediately (SIGTERM, then SIGKILL after 250 ms).
    func stop() {
        state.withLock { state in
            state.retired = true
            state.idleTimer?.cancel()
            state.idleTimer = nil
            state.sink = nil
        }
        closeOutput()
        if process.isRunning {
            let process = self.process
            process.terminate()
            Task.detached(priority: .utility) {
                try? await Task.sleep(for: .milliseconds(250))
                if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            }
        }
        closeInput()
    }

    /// Force-kills the worker during application shutdown.
    func killImmediately() {
        state.withLock { state in
            state.retired = true
            state.idleTimer?.cancel()
            state.idleTimer = nil
            state.sink = nil
        }
        if process.isRunning {
            _ = kill(process.processIdentifier, SIGKILL)
        }
        closeOutput()
        closeInput()
    }

    private func handleReadable(_ handle: FileHandle, descriptor: Int32) {
        enum Action {
            case none
            case deliver(AsyncStream<Event>.Continuation, Event)
            case idleFailure
        }
        let action: Action = state.withLock { state in
            guard !state.outputClosed else { return .none }
            guard let next = Event.read(from: descriptor) else { return .none }
            if case .eof = next {
                state.eofReached = true
                handle.readabilityHandler = nil
            }
            if let sink = state.sink {
                return .deliver(sink, next)
            }
            // Output or EOF while parked idle means the worker died or drifted out of sync.
            state.retired = true
            handle.readabilityHandler = nil
            return .idleFailure
        }
        switch action {
        case .none:
            break
        case .deliver(let sink, let event):
            sink.yield(event)
        case .idleFailure:
            onIdleFailure(self)
        }
    }

    private func handleTerminated(status: Int32) {
        lease.end()
        let sink: AsyncStream<Event>.Continuation? = state.withLock { state in
            state.exitStatus = status
            state.retired = true
            state.idleTimer?.cancel()
            state.idleTimer = nil
            return state.sink
        }
        closeInput()
        sink?.yield(.exited(status))
        onTerminated(self)
    }
}
