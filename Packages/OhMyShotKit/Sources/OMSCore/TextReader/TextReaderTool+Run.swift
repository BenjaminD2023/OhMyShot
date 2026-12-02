import Darwin
import Foundation
import Synchronization

extension TextReaderTool {
    /// Runs the reader on `job`, reusing a warm resident worker when `job.keepAlive == true` and the helper confirms
    /// keep-alive, or running one-shot otherwise. A line telling how far it got (`Answer.progress`) goes to `progress`;
    /// the answer is the last other line for the job.
    static func run(
        _ job: TextReaderWire.Job, helper: URL, priority: QualityOfService, resources: ActiveResources, timeout: Duration,
        temporaryInput: URL? = nil, progress: (@Sendable (Found) -> Void)? = nil,
        processes: TextReaderProcesses = .shared
    ) async throws -> TextReaderWire.Answer {
        let deadline = ContinuousClock.now + timeout
        let id = job.id
        let cancelSink = Mutex<(@Sendable () -> Void)?>(nil)
        try processes.register(id, temporaryInput: temporaryInput) {
            cancelSink.withLock { $0 }?()
        }
        var cleanupRequired = true
        defer { if cleanupRequired { processes.finished(id) } }
        try Task.checkCancellation()
        let job = try await admittedJob(job, by: processes, until: deadline)
        var jobLine = try JSONEncoder().encode(job)
        jobLine.append(0x0A)

        // Try an idle warm worker first when keep-alive is requested. If a pooled worker died between jobs before
        // producing any output, discard it and transparently retry once on a freshly launched worker.
        for attempt in 0..<2 {
            try Task.checkCancellation()
            let checkedOut = attempt == 0
                ? try processes.checkoutWorker(for: job, id: id, helper: helper, priority: priority, resources: resources)
                : nil
            let reused = checkedOut != nil
            let worker: TextReaderProcessWorker
            if let checkedOut {
                worker = checkedOut
            } else {
                worker = TextReaderProcessWorker(
                    helper: helper, priority: priority, resources: resources,
                    onIdleFailure: { [weak processes] failed in processes?.workerFailedWhileIdle(failed) },
                    onTerminated: { [weak processes] terminated in processes?.workerDidExit(terminated) }
                )
                do {
                    try Task.checkCancellation()
                    try processes.launchWorker(worker, for: id)
                } catch is CancellationError {
                    worker.launchFailed()
                    throw CancellationError()
                } catch {
                    throw Failure.unavailable(error.localizedDescription)
                }
            }

            let (events, event) = AsyncStream.makeStream(of: TextReaderProcessWorker.Event.self)
            cancelSink.withLock { $0 = { event.yield(.cancelled) } }
            let attached = worker.attach(sink: event)
            if reused, !attached {
                worker.detach()
                cancelSink.withLock { $0 = nil }
                event.finish()
                processes.detachFailedWorker(worker, for: id)
                continue
            }

            let timer = Task {
                do {
                    try await Task.sleep(until: deadline, clock: .continuous)
                    event.yield(.timedOut)
                } catch {}
            }

            worker.write(jobLine, closeAfter: job.keepAlive != true, sink: event)

            var output = RunOutput(job: job, progress: progress)
            var retryFresh = false
            var completedAnswer: TextReaderWire.Answer?
            var failure: (any Error)?

            do {
                try await withTaskCancellationHandler {
                    for await next in events {
                        if reused, output.canRetryOnStaleWorker(next) {
                            retryFresh = true
                            return
                        }
                        try output.take(next, worker: worker)
                        if let answer = try output.completedAnswer() {
                            completedAnswer = answer
                            return
                        }
                    }
                    // A cancelled iterator may end before its queued cancellation event is delivered.
                    worker.stop()
                    throw CancellationError()
                } onCancel: {
                    event.yield(.cancelled)
                }
            } catch {
                failure = error
            }

            timer.cancel()
            worker.detach()
            cancelSink.withLock { $0 = nil }
            event.finish()

            if retryFresh {
                processes.detachFailedWorker(worker, for: id)
                continue
            }

            if let answer = completedAnswer {
                if output.canReuseAnswer {
                    cleanupRequired = false
                    processes.parkOrRetire(worker, for: id, job: job, answer: answer)
                } else {
                    worker.closeOutput()
                    cleanupRequired = false
                    processes.finished(id)
                }
                return answer
            }

            worker.closeOutput()
            // Once a process has been launched, `workerDidExit` owns releasing the VLM admission slot and temporary
            // input when the process actually terminates (preserving the 2.6 GB serialization guarantee on timeout/cancel).
            cleanupRequired = false
            if output.status != nil {
                processes.finished(id)
            }
            if let failure {
                if case Failure.memoryPressure = failure {
                    processes.evictIdleWorkers()
                }
                throw failure
            }
        }
        throw Failure.unavailable("The text reader could not start.")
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

    private struct RunOutput {
        let job: TextReaderWire.Job
        let progress: (@Sendable (Found) -> Void)?
        var buffered = Data()
        var receivedAnyBytes = false
        var answer: TextReaderWire.Answer?
        var ended = false
        var status: Int32?
        private var closedInputAfterAnswer = false

        var canReuseAnswer: Bool {
            job.keepAlive == true
                && answer?.keepAlive == true
                && answer?.error == nil
                && answer?.invalidPack == nil
                && answer?.memoryPressure != true
                && buffered.isEmpty
        }

        func canRetryOnStaleWorker(_ next: TextReaderProcessWorker.Event) -> Bool {
            guard !receivedAnyBytes, answer == nil else { return false }
            switch next {
            case .writeFailed, .eof, .exited: return true
            case .bytes, .timedOut, .cancelled: return false
            }
        }

        mutating func take(_ next: TextReaderProcessWorker.Event, worker: TextReaderProcessWorker) throws {
            switch next {
            case .bytes(let bytes):
                receivedAnyBytes = true
                append(bytes)
                if answer != nil, !canReuseAnswer, !closedInputAfterAnswer {
                    closedInputAfterAnswer = true
                    worker.closeInput()
                }
            case .eof:
                finishReading()
            case .exited(let code):
                status = code
            case .writeFailed:
                break
            case .timedOut:
                worker.stop()
                throw Failure.timedOut
            case .cancelled:
                worker.stop()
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
            if canReuseAnswer, let answer {
                try Task.checkCancellation()
                return answer
            }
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
