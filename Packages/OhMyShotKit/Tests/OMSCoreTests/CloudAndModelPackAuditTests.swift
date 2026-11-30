import CryptoKit
import Darwin
import Foundation
@testable import OMSCore
import Synchronization
import Testing

struct CloudAndModelPackAuditTests {
    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "OMS-Audit-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @MainActor
    @Test func credentialsAndAutomaticSendingFollowTheNormalizedOrigin() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySecretStore()
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        store.choose(.other)
        var model = try #require(store.model)
        model.address = "https://A.example/v1"
        model.model = "vision"
        store.update(model)
        try store.setKey("first")
        store.readsCaptureText = true
        store.readsInPanel = true
        model.address = "https://a.example:443/another/path/"
        store.update(model)
        expectConsent(for: model, in: store)
        let reopened = CloudModelStore(defaults: defaults, secrets: secrets)
        expectConsent(for: model, in: reopened)

        let snapshot = store.secrets(typing: nil, for: model)
        let field = try #require(CloudModelStore.keyField(for: model))
        try store.setKey("replacement")
        #expect(snapshot.secret(field, of: model.id) == "first")
        let draft = store.secrets(typing: " verified ", for: model)
        #expect(draft.secret(field, of: model.id) == "verified")

        for changed in ["https://b.example", "https://b.example:8443", "https://localhost:8443", "http://localhost:8443"] {
            store.readsCaptureText = true
            store.readsInPanel = true
            model.address = changed
            store.update(model)
            try await expectOriginReset(for: model, in: store, secrets: secrets)
            try store.setKey("new origin")
        }
        store.readsCaptureText = true
        store.choose(.anthropic)
        #expect(!store.readsCaptureText)
    }

    @MainActor
    private func expectConsent(for model: CloudModel, in store: CloudModelStore) {
        #expect(store.hasKey && store.readsInPanel && store.captureTextModel == model)
    }

    @MainActor
    private func expectOriginReset(for model: CloudModel, in store: CloudModelStore, secrets: InMemorySecretStore) async throws {
        #expect(!store.hasKey && !store.readsInPanel && !store.readsCaptureText)
        #expect(secrets.secret(try #require(CloudModelStore.keyField(for: model)), of: model.id) == nil)
        guard model.needsKey else { return }
        let host = try #require(model.host)
        CloudStubProtocol.install(host: host, .init(status: 401, body: "unexpected request"))
        let reader = CloudReader(secrets: secrets, resources: ActiveResources(), sessionConfiguration: CloudStubProtocol.configuration)
        let picture = try #require(CloudReader.testPicture())
        await #expect(throws: CloudReadingError.keyMissing) { try await reader.read(picture, with: model) }
        #expect(CloudStubProtocol.requests(host: host).isEmpty)
    }

    @MainActor
    @Test func unscopedLegacyCredentialsAndConsentFailClosed() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = CloudModel(kind: .openAICompatible, name: "service", address: "https://changed.example", model: "reader")
        defaults.set(try JSONEncoder().encode(model), forKey: "cloudModel")
        defaults.set(true, forKey: "cloudReadsInPanel")
        defaults.set(true, forKey: "cloudReadsCaptureText")
        let secrets = InMemorySecretStore()
        try secrets.setSecret("legacy", field: CloudModelStore.keyField, of: model.id)
        let store = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(!store.hasKey && store.usableModel == nil && !store.readsInPanel && !store.readsCaptureText)
        store.readsInPanel = true
        let reopened = CloudModelStore(defaults: defaults, secrets: secrets)
        #expect(reopened.readsInPanel && !reopened.readsCaptureText)
    }

    @Test func onlyAnExplicitSuccessfulStreamEndCountsAsComplete() throws {
        func completion(_ reason: String?, done: Bool) throws -> CloudReading {
            var answer = CloudAnswer(kind: .openAICompatible, requestedModel: "m")
            _ = try answer.take(line: #"data: {"choices":[{"delta":{"content":"prefix"}}]}"#)
            if let reason { _ = try answer.take(line: "data: {\"choices\":[{\"finish_reason\":\"\(reason)\"}]}") }
            if done { #expect(try !answer.take(line: "data: [DONE]")) }
            return try answer.reading(pieces: 1, scale: 1)
        }
        #expect(try completion(nil, done: true).isComplete)
        #expect(try completion("stop", done: false).isComplete)
        #expect(try !completion("length", done: true).isComplete)
        #expect(try !completion("length", done: false).isComplete)
        #expect(try !completion("tool_calls", done: true).isComplete)
        let cut = try completion(nil, done: false)
        #expect(cut.text == "prefix" && !cut.isComplete)
        var anthropic = CloudAnswer(kind: .anthropic, requestedModel: "m")
        _ = try anthropic.take(line: #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"prefix"}}"#)
        #expect(try !anthropic.reading(pieces: 1, scale: 1).isComplete)
    }

    private func pack(in root: URL) -> (ModelPack, ModelPackStore, ModelPackDownloader, [String: Data]) {
        let host = UUID().uuidString.lowercased() + ".example"
        let url = URL(string: "https://\(host)/")!
        let files = ["LICENSE.txt": Data("license".utf8), "weights.bin": Data([1, 2, 3, 4])]
        let pack = ModelPack(
            id: "reader", version: "1", name: "Reader", summary: "",
            license: .init(name: "Apache-2.0", file: "LICENSE.txt", url: url), original: url, host: host, mirrors: [url],
            files: files.keys.sorted().map { path in
                let bytes = files[path]!
                return .init(path: path, size: Int64(bytes.count), sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
            }
        )
        PackStubProtocol.install(host: host, .init(files: files))
        let store = ModelPackStore(root: root)
        let downloader = ModelPackDownloader(store: store, resources: ActiveResources(), sessionConfiguration: PackStubProtocol.configuration, availableSpace: { _ in 1 << 40 })
        return (pack, store, downloader, files)
    }

    @MainActor
    @Test func aLicensePreviewBeforeRefreshNeverChangesThePartialDownload() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (pack, store, downloader, _) = pack(in: root)
        let stage = try store.prepareDownload(of: pack)
        let partial = stage.appending(path: "weights.bin.partial")
        try Data([1, 2]).write(to: partial)
        let center = ModelPackCenter(packs: [pack], store: store, downloader: downloader)
        #expect(center.loadState == .unloaded)
        #expect(try await center.licenseOrFallback(of: pack).text == "license")
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.path) == ["weights.bin.partial"])
        await center.refresh()
        #expect(center.loadState == .loaded && center.state(of: pack) == .paused(done: 2))
        #expect(try Data(contentsOf: partial) == Data([1, 2]))
    }

    @MainActor
    @Test func damagedSameSizeFilesAreRefetchedOnResumeAndOnRepair() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let (pack, store, downloader, files) = pack(in: root)
        let stage = try store.prepareDownload(of: pack)
        try Data([0, 0, 0, 0]).write(to: stage.appending(path: "weights.bin"))
        try files["LICENSE.txt"]!.write(to: stage.appending(path: "LICENSE.txt"))
        _ = try await downloader.download(pack)
        let weights = store.folder(of: pack).appending(path: "weights.bin")
        #expect(try Data(contentsOf: weights) == files["weights.bin"])
        #expect(PackStubProtocol.requests(host: pack.host).map(\.path) == ["/weights.bin"])

        let center = ModelPackCenter(packs: [pack], store: store, downloader: downloader)
        await center.refresh()
        try Data([4, 5, 6, 7]).write(to: weights)
        let compiled = store.folder(of: pack).appending(path: "Compiled")
        try FileManager.default.createDirectory(at: compiled, withIntermediateDirectories: false)
        try Data([9]).write(to: compiled.appending(path: "stale.mlmodelc"))
        center.invalidateInstalledPack(pack)
        #expect(center.installedFolder(of: pack) == nil && center.needsRepair(pack))
        let reopened = ModelPackCenter(packs: [pack], store: store, downloader: downloader)
        await reopened.refresh()
        #expect(reopened.needsRepair(pack) && reopened.installedFolder(of: pack) == nil)
        reopened.download(pack)
        try await eventually { if case .installed = reopened.state(of: pack) { true } else { false } }
        #expect(!reopened.needsRepair(pack))
        #expect(try Data(contentsOf: weights) == files["weights.bin"])
        #expect(!FileManager.default.fileExists(atPath: compiled.path))
        #expect(PackStubProtocol.requests(host: pack.host).map(\.path) == ["/weights.bin", "/weights.bin"])
    }

    @MainActor
    @Test func aFailedRemovalIsNotPublishedAsAvailable() async throws {
        let root = try directory()
        let (pack, store, downloader, _) = pack(in: root)
        let weights = store.folder(of: pack).appending(path: "weights.bin")
        defer {
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: weights.path)
            try? FileManager.default.removeItem(at: root)
        }
        _ = try await downloader.download(pack)
        let center = ModelPackCenter(packs: [pack], store: store, downloader: downloader)
        await center.refresh()
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: weights.path)
        var failed = false, removed = false
        center.onFailed = { _, _ in failed = true }
        center.onRemoved = { removed = true }
        center.remove(pack)
        try await eventually { failed }
        #expect(!removed && center.state(of: pack) != .available)
        #expect(FileManager.default.fileExists(atPath: weights.path))
        await center.refresh()
        #expect(center.state(of: pack) != .available)
    }

    private func helper(in folder: URL, _ body: String) throws -> URL {
        let url = folder.appending(path: "reader")
        try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private var readID: String {
        #"IFS= read -r line; id=$(printf '%s\n' "$line" | sed -E 's/.*"id":"([^"]+)".*/\1/')"#
    }

    @MainActor private func eventually(_ check: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !check() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(check())
    }

    @MainActor
    @Test func aHelperHangingAfterItsAnswerDoesNotHoldTheNextIndexingRun() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder.appending(path: "history"))
        let script = try helper(in: folder, readID + "\nprintf '{\"id\":\"%s\",\"text\":\"read\"}\\n' \"$id\"\nexec /bin/sleep 90")
        let resources = ActiveResources()
        let reader = HistoryTextReader(store: store, helper: script, resources: resources)
        reader.exitTimeout = .milliseconds(80)
        defer { reader.stop() }
        let first = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        reader.readNow()
        try await eventually { store.text(of: first) == "read" }
        let second = try store.add(data: Data([2]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        reader.enqueue(second, immediately: true)
        try await eventually { store.text(of: second) == "read" && resources.isIdle }
    }

    @MainActor
    @Test func generationCancellationDiscardsLateAnswersAndDeferredWork() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = HistoryStore(directory: folder.appending(path: "history"))
        let script = try helper(in: folder, readID + """

        trap 'printf "{\\"id\\":\\"%s\\",\\"text\\":\\"stale\\"}\\n" "$id"; touch "$0.late"; exit' TERM
        touch "$0.ready"
        while :; do /bin/sleep 0.01; done
        """)
        let resources = ActiveResources()
        let reader = HistoryTextReader(store: store, helper: script, resources: resources)
        defer { reader.stop() }
        let item = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        reader.readNow()
        try await eventually { FileManager.default.fileExists(atPath: script.path + ".ready") }
        reader.enqueue(item, immediately: false)
        let generation = reader.generation
        #expect(reader.cancelPendingAndIncrementGeneration() == generation + 1)
        try await eventually { resources.isIdle && FileManager.default.fileExists(atPath: script.path + ".late") }
        #expect(store.text(of: item) == nil && reader.reading == 0 && !reader.starting)
    }

    @Test func aBatchOfTwentyVLMJobsSharesOneActualHelperSlot() async throws {
        let folder = try directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try helper(in: folder, readID + """

        mkdir "$0.active" || exit 7
        /bin/sleep 0.025
        rmdir "$0.active"
        printf '{"id":"%s","text":"ok"}\\n' "$id"
        """)
        let resources = ActiveResources()
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await TextReaderTool.text(ofPictureAt: folder, joinsWrappedLines: false, vlm: folder, helper: script, resources: resources)
                }
            }
            for try await result in group { #expect(result == "ok") }
        }
        #expect(resources.isIdle)
    }

    @Test func handwritingReportsAbsentPacksWithoutLaunchingAndFallbackTextReportsBadWeights() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "picture.tiff")
        try Data([1]).write(to: file)
        await #expect(throws: TextReaderTool.Failure.packUnavailable) {
            try await TextReaderTool.readHandwriting(ofPictureAt: file, pack: nil, helper: root, ownsTemporaryInput: true)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let script = try helper(in: root, readID + "\nprintf '{\"id\":\"%s\",\"text\":\"Vision\",\"invalidPack\":\"/fixture/pack/\"}\\n' \"$id\"")
        let bad = URL(filePath: "/fixture/pack", directoryHint: .isDirectory)
        let reported = Mutex<URL?>(nil)
        let text = try await TextReaderTool.text(ofPictureAt: file, joinsWrappedLines: false, pack: bad, helper: script, resources: ActiveResources()) { folder in
            reported.withLock { $0 = folder }
        }
        #expect(text == "Vision" && reported.withLock { $0 } == bad)
    }

    @Test func admissionChecksCurrentPressureAndCancelsQueuedWaiters() async throws {
        let pressure = Mutex(MemoryPressure.normal)
        let processes = TextReaderProcesses { pressure.withLock { $0 } }
        let deadline = ContinuousClock.now + .seconds(4)
        #expect(try await processes.admitVLM("first", until: deadline) == .normal)
        let cancelled = Task { try await processes.admitVLM("cancelled", until: deadline) }
        let queued = Task { try await processes.admitVLM("queued", until: deadline) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        pressure.withLock { $0 = .critical }
        processes.finished("first")
        #expect(try await queued.value == .critical)
        processes.finished("queued")
    }

    @MainActor
    @Test func shutdownKillsTheActiveHelperCleansOnlyOwnedFilesAndRejectsQueuedLaunches() async throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let owned = root.appending(path: "temporary"), original = root.appending(path: "original")
        try Data().write(to: owned)
        try Data().write(to: original)
        let processes = TextReaderProcesses()
        try processes.register("running", temporaryInput: owned) {}
        try processes.register("queued", temporaryInput: nil) {}
        _ = try await processes.admitVLM("running", until: .now + .seconds(3))
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sleep")
        process.arguments = ["90"]
        process.terminationHandler = { _ in processes.finished("running") }
        try processes.launch(process, for: "running")
        let queued = Task { try await processes.admitVLM("queued", until: .now + .seconds(3)) }
        processes.terminateAll()
        await #expect(throws: CancellationError.self) { try await queued.value }
        try await eventually { !process.isRunning }
        #expect(!FileManager.default.fileExists(atPath: owned.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(throws: CancellationError.self) { try processes.register("later", temporaryInput: nil) {} }
    }
}
