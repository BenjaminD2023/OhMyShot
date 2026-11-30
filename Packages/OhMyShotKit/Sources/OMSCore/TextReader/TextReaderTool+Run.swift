import Darwin
import Foundation
import Synchronization

extension TextReaderTool {
    /// Runs the reader on `job`. A line telling how far it got (`Answer.progress`) goes to `progress`; the answer is the
    /// last other line for the job.
    static func run(
        _ job: TextReaderWire.Job, helper: URL, priority: QualityOfService, resources: ActiveResources, timeout: Duration,
        temporaryInput: URL? = nil, progress: (@Sendable (Found) -> Void)? = nil
    ) async throws -> TextReaderWire.Answer {
        let deadline = ContinuousClock.now + timeout
        let processes = TextReaderProcesses.shared
        let (events, event) = AsyncStream.makeStream(of: RunEvent.self)
        let id = job.id
        try processes.register(id, temporaryInput: temporaryInput) { event.yield(.cancelled) }
        var launched = false
        defer { if !launched { processes.finished(id) } }
        try Task.checkCancellation()
        let job = try await admittedJob(job, by: processes, until: deadline)
        var jobLine = try JSONEncoder().encode(job)
        jobLine.append(0x0A)
        let run = try launch(helper, priority: priority, resources: resources, id: id, processes: processes, event: event)
        launched = true

        let closeOutput = readOutput(run.output.fileHandleForReading, event: event)
        let timer = Task {
            do {
                try await Task.sleep(until: deadline, clock: .continuous)
                event.yield(.timedOut)
            } catch {}
        }
        defer {
            timer.cancel()
            closeOutput()
            event.finish()
        }
        write(jobLine, to: run.input.fileHandleForWriting)
        return try await withTaskCancellationHandler {
            var output = RunOutput(job: job, progress: progress)
            for await next in events {
                try output.take(next, process: run.process)
                if let answer = try output.completedAnswer() { return answer }
            }
            // A cancelled iterator may end before its queued cancellation event is delivered.
            stop(run.process)
            throw CancellationError()
        } onCancel: {
            event.yield(.cancelled)
        }
    }

    private static func admittedJob(
        _ job: TextReaderWire.Job, by processes: TextReaderProcesses, until deadline: ContinuousClock.Instant
    ) async throws -> TextReaderWire.Job {
        guard let vlm = job.vlm else { return job }
        let pressure = try await processes.admitVLM(job.id, until: deadline)
        var job = job
        job.pressure = max(job.pressure ?? .normal, pressure)
        guard job.task == "ocr" else { return job }
        guard job.pressure == .normal else { throw Failure.memoryPressure }
        let folder = URL(filePath: vlm, directoryHint: .isDirectory)
        guard ["model.safetensors", "config.json", "vocabulary.json", "prompts.json"].allSatisfy({
            FileManager.default.isReadableFile(atPath: folder.appending(path: $0).path(percentEncoded: false))
        }) else { throw Failure.invalidPack(folder) }
        return job
    }

    private static func launch(
        _ helper: URL, priority: QualityOfService, resources: ActiveResources, id: String,
        processes: TextReaderProcesses, event: AsyncStream<RunEvent>.Continuation
    ) throws -> (process: Process, input: Pipe, output: Pipe) {
        let process = Process()
        process.executableURL = helper
        process.qualityOfService = priority
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let lease = resources.acquire(.helperProcess)
        process.terminationHandler = { process in
            // Keep counting the actual helper, even after its caller stopped waiting.
            lease.end()
            processes.finished(id)
            event.yield(.exited(process.terminationStatus))
        }
        do {
            try Task.checkCancellation()
            try processes.launch(process, for: id)
        } catch is CancellationError {
            lease.end()
            throw CancellationError()
        } catch {
            lease.end()
            throw Failure.unavailable(error.localizedDescription)
        }
        return (process, input, output)
    }

    private static func readOutput(_ reader: FileHandle, event: AsyncStream<RunEvent>.Continuation) -> () -> Void {
        let descriptor = reader.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        let closed = Mutex(false)
        reader.readabilityHandler = { handle in
            // Cancellation can close the handle while a dispatched callback is still queued. Guard
            // the descriptor and use a nonblocking read: neither a closed handle nor a stale readiness
            // notification can trap in Foundation or delay the caller's cleanup.
            let next = closed.withLock { closed in closed ? nil : RunEvent.read(from: descriptor) }
            guard let next else { return }
            event.yield(next)
            if case .eof = next { handle.readabilityHandler = nil }
        }
        return {
            reader.readabilityHandler = nil
            closed.withLock { closed in
                closed = true
                try? reader.close()
            }
        }
    }

    private static func write(_ bytes: Data, to writer: FileHandle) {
        // Job paths can exceed the pipe's capacity; writing must not hold up the deadline either.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        Task.detached(priority: .utility) {
            try? writer.write(contentsOf: bytes)
            try? writer.close()
        }
    }

    // A hung native prediction may ignore SIGTERM. A separate, short grace period then ends this
    // one-shot helper for good; its caller never waits for the helper or its stdout descendants.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        Task.detached {
            try? await Task.sleep(for: .milliseconds(250))
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
    }

    private enum RunEvent: Sendable {
        case bytes(Data)
        case eof
        case exited(Int32)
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

    private struct RunOutput {
        let job: TextReaderWire.Job
        let progress: (@Sendable (Found) -> Void)?
        var buffered = Data()
        var answer: TextReaderWire.Answer?
        var ended = false
        var status: Int32?

        mutating func take(_ next: RunEvent, process: Process) throws {
            switch next {
            case .bytes(let bytes):
                append(bytes)
            case .eof:
                finishReading()
            case .exited(let code): status = code
            case .timedOut:
                TextReaderTool.stop(process)
                throw Failure.timedOut
            case .cancelled:
                TextReaderTool.stop(process)
                throw CancellationError()
            }
        }

        private mutating func finishReading() {
            if !buffered.isEmpty { receive(buffered); buffered.removeAll() }
            ended = true
        }

        private mutating func append(_ bytes: Data) {
            buffered.append(bytes)
            while let newline = buffered.firstIndex(of: 0x0A) {
                receive(Data(buffered[..<newline]))
                buffered.removeSubrange(...newline)
            }
        }

        private mutating func receive(_ data: Data) {
            guard let decoded = try? JSONDecoder().decode(TextReaderWire.Answer.self, from: data), decoded.id == job.id else { return }
            if let found = decoded.progress { progress?(found) } else { answer = decoded }
        }

        func completedAnswer() throws -> TextReaderWire.Answer? {
            guard ended, let status else { return nil }
            try Task.checkCancellation()
            guard let answer else { throw Failure.noAnswer(status: status) }
            if let path = answer.invalidPack, [job.pack, job.vlm, job.formula, job.formulas].contains(path), answer.error != nil {
                throw Failure.invalidPack(URL(filePath: path, directoryHint: .isDirectory))
            }
            if answer.memoryPressure == true { throw Failure.memoryPressure }
            return answer
        }
    }
}
