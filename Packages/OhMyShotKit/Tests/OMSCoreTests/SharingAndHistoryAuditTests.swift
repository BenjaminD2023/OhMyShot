import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import OMSCore

struct SharingAndHistoryAuditTests {
    private func temporaryFolder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "SharingHistoryAudit-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    @Test(arguments: [FileNaming.original, .random])
    func testUploadsNeverReuseARealNameAndReportCleanupSeparately(_ naming: FileNaming) async throws {
        let host = "\(UUID().uuidString.lowercased()).test"
        let target = UploadDestination(name: "DAV", fileNaming: naming, configuration: .webDAV(.init(baseURL: URL(string: "https://\(host)/home")!, username: "user")))
        let secrets = InMemorySecretStore()
        try secrets.setSecret("fixture", field: SecretField.webDAVPassword, of: target.id)
        let uploader = Uploader(secrets: secrets, sessionConfiguration: StubURLProtocol.configuration)
        StubURLProtocol.install(host: host) { $0.method == "PUT" ? (201, [:], "") : (204, [:], "") }
        let first = try await uploader.testUpload(to: target), second = try await uploader.testUpload(to: target)
        #expect(first.remoteKey != second.remoteKey)
        for result in [first, second] {
            #expect(result.fileName.hasPrefix("OhMyShot-test-") && result.fileName.hasSuffix(".png"))
            #expect(UUID(uuidString: String(result.fileName.dropFirst("OhMyShot-test-".count).dropLast(4))) != nil)
        }
        let requests = StubURLProtocol.requests(host: host)
        #expect(requests.map(\.method) == ["PUT", "DELETE", "PUT", "DELETE"])
        #expect(requests.map(\.url.lastPathComponent) == [first.fileName, first.fileName, second.fileName, second.fileName])
        #expect(requests[0].headers["If-None-Match"] == "*")
        StubURLProtocol.install(host: host) { $0.method == "PUT" ? (201, [:], "") : (403, [:], "") }
        do {
            _ = try await uploader.testUpload(to: target)
            Issue.record("A successful PUT did not remove this probe.")
        } catch let failure as Uploader.TestCleanupFailure {
            #expect(failure.uploaded.remoteKey == StubURLProtocol.requests(host: host).first?.url.lastPathComponent)
            #expect(!failure.reason.isEmpty)
        }
        StubURLProtocol.install(host: host) { _ in (412, [:], "") }
        await #expect(throws: UploadError.self) { try await uploader.testUpload(to: target) }
        #expect(StubURLProtocol.requests(host: host).map(\.method) == ["PUT"])
    }

    @MainActor @Test func remoteDeletionRequiresTheRecordedStorageAndLegacyRecordsStayReadable() async throws {
        let host = "\(UUID().uuidString.lowercased()).test"
        let url = URL(string: "https://\(host)/root")!
        let id = UUID()
        let result = UploadResult(link: url.appending(path: "photo.png"), fileName: "photo.png", remoteKey: "photo.png")
        let s3 = UploadDestination(id: id, name: "Home", configuration: .s3(.init(endpoint: url, bucket: "one")))
        let dav = UploadDestination(id: id, name: "DAV", configuration: .webDAV(.init(baseURL: url, username: "one")))
        let replacements: [(UploadDestination, UploadDestination.Configuration)] = [
            (s3, .s3(.init(endpoint: url, bucket: "two"))),
            (s3, .s3(.init(endpoint: url.appending(path: "other"), bucket: "one"))),
            (s3, .webDAV(.init(baseURL: url, username: "one"))),
            (dav, .webDAV(.init(baseURL: url.appending(path: "other"), username: "one"))),
            (dav, .webDAV(.init(baseURL: url, username: "two")))
        ]
        let uploader = Uploader(secrets: InMemorySecretStore(), sessionConfiguration: StubURLProtocol.configuration)
        StubURLProtocol.install(host: host) { _ in (204, [:], "") }
        for (old, new) in replacements {
            var changed = old
            changed.configuration = new
            let record = UploadRecord(captureID: nil, date: .now, fileName: "photo.png", destination: old, result: result)
            let current = UploadRecord(captureID: nil, date: .now, fileName: "photo.png", destination: changed, result: result)
            let store = UploadRecordStore(fileURL: nil)
            store.add(current)
            store.add(record)
            await #expect(throws: UploadError.self) { try await uploader.delete(record, from: changed) }
            #expect(store.forgetDeleted(record).map(\.id) == [record.id])
            #expect(store.records == [current])
        }
        let record = UploadRecord(captureID: nil, date: .now, fileName: "photo.png", destination: s3, result: result)
        var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        fields.removeValue(forKey: "storageIdentity")
        let legacy = try JSONDecoder().decode(UploadRecord.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(legacy.link == record.link && legacy.storageIdentity == nil && legacy.removal == nil)
        await #expect(throws: UploadError.self) { try await uploader.delete(legacy, from: s3) }
        #expect(StubURLProtocol.requests(host: host).isEmpty)
    }

    @MainActor @Test func manualQueryTemplatesAreMovedToKeychainRowsAndExistingDefaultsAreScrubbed() throws {
        var draft = UploadDestinationDraft(kind: .customHTTP)
        draft.requestURL = "https://upload.test/{filename}?token=s%2Bv%26x&name={filename}"
        let built = try #require(draft.build())
        guard case .customHTTP(let settings) = built.destination.configuration else { Issue.record("Wrong destination kind"); return }
        #expect(settings.requestURL == "https://upload.test/{filename}")
        #expect(Set(settings.parameterNames) == ["token", "name"])
        #expect(built.secrets[SecretField.parameter("token")] == "s+v&x")
        #expect(built.secrets[SecretField.parameter("name")] == "{filename}")

        let suite = "SharingHistoryMigration-\(UUID())", secrets = InMemorySecretStore()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = built.destination
        legacy.configuration = .customHTTP(.init(requestURL: draft.requestURL))
        defaults.set(try JSONEncoder().encode([legacy]), forKey: "uploadDestinations")
        let migrated = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let again = UploadDestinationStore(defaults: defaults, secrets: secrets)
        #expect(migrated.destinations == again.destinations)
        #expect(again.defaultDestinationID == legacy.id)
        #expect(secrets.secret(SecretField.parameter("token"), of: legacy.id) == "s+v&x")
        let json = try #require(defaults.data(forKey: "uploadDestinations"))
        #expect(!String(decoding: json, as: UTF8.self).contains("s%2Bv") && !String(decoding: json, as: UTF8.self).contains("s+v"))
        let redraft = UploadDestinationDraft(destination: try #require(again.defaultDestination), storedSecrets: Set(built.secrets.keys))
        #expect(redraft.parameters.allSatisfy { $0.isStored && $0.value.isEmpty })
        #expect(redraft.build()?.secrets.isEmpty == true)
    }

    @MainActor @Test func userInfoIsRejectedAndSavedWebDAVPasswordsStayOnTheirOrigin() throws {
        let suite = "SharingHistoryOrigin-\(UUID())", secrets = InMemorySecretStore()
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let original = UploadDestination(name: "DAV", configuration: .webDAV(.init(baseURL: URL(string: "https://one.test/root")!, username: "user")))
        try store.save(original, secrets: [SecretField.webDAVPassword: "old-fixture"])
        var draft = UploadDestinationDraft(destination: original, storedSecrets: [SecretField.webDAVPassword])
        let oldEditor = draft
        draft.davURL = "HTTPS://ONE.TEST:443/elsewhere"
        #expect(draft.build() != nil)
        #expect(draft.secretStore(over: secrets).secret(SecretField.webDAVPassword, of: draft.id) == "old-fixture")
        for address in ["https://two.test", "http://one.test", "https://one.test:8443"] {
            draft.davURL = address
            #expect(draft.build() == nil)
            #expect(draft.secretStore(over: secrets).secret(SecretField.webDAVPassword, of: draft.id) == nil)
            var changed = original
            changed.configuration = .webDAV(.init(baseURL: URL(string: address)!, username: "user"))
            #expect(throws: UploadError.self) { try store.save(changed) }
        }
        draft.password = "new-fixture"
        #expect(draft.secretStore(over: secrets).secret(SecretField.webDAVPassword, of: draft.id) == "new-fixture")
        let changed = try #require(draft.build())
        try store.save(changed.destination, secrets: changed.secrets)
        #expect(oldEditor.secretStore(over: secrets).secret(SecretField.webDAVPassword, of: draft.id) == nil)
        #expect(store.hasSecret(SecretField.webDAVPassword, of: original) == false)
        #expect(store.hasSecret(SecretField.webDAVPassword, of: changed.destination))
        draft.davURL = "https://user:pass@one.test/path"
        #expect(UploadDestinationDraft.httpURL(draft.davURL) == nil && draft.build() == nil)
        draft.davURL = "https://one.test"
        draft.publicBaseURL = "https://one.test/path?token=private"
        #expect(draft.build() == nil)
        var custom = UploadDestinationDraft(kind: .customHTTP)
        custom.requestURL = "https://user@one.test/{filename}?token=x"
        #expect(custom.build() == nil)
    }

    @MainActor @Test func migrationNeverUsesThePlaintextURLOrLosesItsOnlyValueWhenTheKeychainIsLocked() throws {
        struct Locked: SecretStore {
            func secret(_ field: String, of destinationID: UUID) -> String? { nil }
            func setSecret(_ value: String, field: String, of destinationID: UUID) throws { throw CocoaError(.fileWriteNoPermission) }
            func removeSecret(_ field: String, of destinationID: UUID) {}
        }
        let suite = "SharingHistoryLocked-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = UploadDestination(name: "Legacy", configuration: .customHTTP(.init(requestURL: "https://up.test?key=old-fixture")))
        let old = try JSONEncoder().encode([legacy])
        defaults.set(old, forKey: "uploadDestinations")
        let locked = UploadDestinationStore(defaults: defaults, secrets: Locked())
        guard case .customHTTP(let clean)? = locked.defaultDestination?.configuration else { Issue.record("Missing destination"); return }
        #expect(clean.requestURL == "https://up.test" && clean.parameterNames == ["key"])
        #expect(defaults.data(forKey: "uploadDestinations") == old)
        let available = InMemorySecretStore()
        _ = UploadDestinationStore(defaults: defaults, secrets: available)
        #expect(available.secret(SecretField.parameter("key"), of: legacy.id) == "old-fixture")
        #expect(!String(decoding: try #require(defaults.data(forKey: "uploadDestinations")), as: UTF8.self).contains("old-fixture"))
    }

    @Test func customHTTPDoesNotCopyServerUserInfoOrEchoUploadQueryCredentials() async throws {
        let folder = try temporaryFolder(), file = folder.appending(path: "shot.png")
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([1]).write(to: file)
        let host = "\(UUID().uuidString.lowercased()).test"
        let target = UploadDestination(name: "Server", configuration: .customHTTP(.init(
            requestURL: "https://\(host)/upload", parameterNames: ["access"], headerNames: ["Authorization"], bodyType: .binary
        )))
        let secrets = InMemorySecretStore(), uploader = Uploader(secrets: secrets, sessionConfiguration: StubURLProtocol.configuration)
        try secrets.setSecret("upload-fixture", field: SecretField.parameter("access"), of: target.id)
        try secrets.setSecret("Bearer header-fixture", field: SecretField.header("Authorization"), of: target.id)
        for unsafe in ["https://user:pass@view.test/1", "https://view.test/1?other=upload-fixture", "https://view.test/1#key=header-fixture"] {
            StubURLProtocol.install(host: host) { _ in (200, [:], unsafe) }
            await #expect(throws: UploadError.linkMissing) { try await uploader.upload(fileAt: file, to: target) }
        }
        StubURLProtocol.install(host: host) { _ in (200, [:], "https://view.test/?id=123") }
        #expect(try await uploader.upload(fileAt: file, to: target).link.query() == "id=123")
    }

    @Test func multipartPartsAndRetriesReadOneMovieRevisionEvenWhenHistoryReplacesIt() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = HistoryStore(directory: folder.appending(path: "History"))
        let original = Data(repeating: 17, count: 3100)
        let item = try history.add(data: original, fileExtension: "mp4", kind: .recording, pixelWidth: 4, pixelHeight: 4, appName: nil, duration: 1)
        let movie = history.fileURL(for: item), replacement = folder.appending(path: "edit.mp4")
        try Data(repeating: 34, count: 1500).write(to: replacement)
        let host = "\(UUID().uuidString.lowercased()).test"
        let target = UploadDestination(name: "Home", configuration: .s3(.init(endpoint: URL(string: "https://\(host)")!, bucket: "shots")))
        let secrets = InMemorySecretStore()
        try secrets.setSecret("fixture", field: SecretField.s3AccessKeyID, of: target.id)
        try secrets.setSecret("fixture", field: SecretField.s3SecretAccessKey, of: target.id)
        let uploader = Uploader(secrets: secrets, sessionConfiguration: StubURLProtocol.configuration,
                                temporaryDirectory: folder, multipartThreshold: 1000, multipartPartSize: 1024)
        let snapshot = MultipartSource()
        let requests = Mutex(0)
        StubURLProtocol.install(host: host) { req in
            if req.url.query() == "uploads=" { return (200, [:], "<UploadId>id</UploadId>") }
            if req.method == "PUT" {
                let number = requests.withLock { $0 += 1; return $0 }
                if number == 1 {
                    do { _ = try history.replaceRecording(of: item, withFileAt: replacement, pixelWidth: 3, pixelHeight: 3, duration: 1) }
                    catch { Issue.record(error) }
                }
                if number == 3 { return (503, [:], "") }
                return (200, ["ETag": "part"], "")
            }
            return (204, [:], "")
        }
        await #expect(throws: UploadError.self) { try await uploader.upload(fileAt: movie, to: target, multipartSource: snapshot) }
        _ = try await uploader.upload(fileAt: movie, to: target, multipartSource: snapshot)
        let parts = StubURLProtocol.requests(host: host).filter { $0.method == "PUT" }
        #expect(parts.prefix(3).reduce(Data()) { $0 + $1.body } == original.prefix(3072))
        #expect(parts.dropFirst(3).reduce(Data()) { $0 + $1.body } == original)
        #expect(try Data(contentsOf: movie) != original)
    }

    @Test func retentionSweepsOrphanedContentsButNotHeldOrInFlightWrites() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sweepDuringRevision = Mutex<HistoryStore?>(nil)
        let history = HistoryStore(directory: folder) { bytes, record in
            try Self.expectSidecarsDuringWrite(in: sweepDuringRevision.withLock { $0 }, record: record)
            try bytes.write(to: record, options: .atomic)
        }
        let item = try history.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 1, pixelHeight: 1, appName: nil)
        try history.setText("fixture", of: item, readFrom: try #require(history.stamp(of: item)))
        sweepDuringRevision.withLock { $0 = history }
        defer { sweepDuringRevision.withLock { $0 = nil } }
        _ = try history.replaceImage(of: item, with: Data([2]), pixelWidth: 2, pixelHeight: 2, annotations: Data([3]))
        let extra = [history.originalURL(for: item), history.annotationsURL(for: item), history.textURL(for: item)]
        #expect(extra.allSatisfy { FileManager.default.fileExists(atPath: $0.path()) })
        _ = await history.loadExpired(retention: .oneWeek, keeping: [item.id])
        #expect(extra.allSatisfy { FileManager.default.fileExists(atPath: $0.path()) })
        _ = await history.loadExpired(retention: .oneWeek)
        #expect(extra.allSatisfy { !FileManager.default.fileExists(atPath: $0.path()) })
        #expect(history.item(fileName: item.fileName) == nil)
    }

    private static func expectSidecarsDuringWrite(in history: HistoryStore?, record: URL) throws {
        guard let history, let entry = history.item(fileName: record.deletingPathExtension().lastPathComponent) else { return }
        try FileManager.default.removeItem(at: history.fileURL(for: entry))
        _ = history.removeExpired(retention: .never)
        for extra in [history.originalURL(for: entry), history.annotationsURL(for: entry), history.textURL(for: entry)] {
            #expect(FileManager.default.fileExists(atPath: extra.path()))
        }
    }

    @Test func pdfConsumerReleasesRenderedPagePixelsBeforeLoadingMorePages() throws {
        final class Lifetime: Sendable {
            let counts = Mutex((live: 0, peak: 0))
        }
        let lifetime = Lifetime(), folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appending(path: "streamed.pdf")
        let consumer = try #require(CGDataConsumer(url: pdf as CFURL))
        try PDFExport.render(to: consumer, count: 16, pageSize: .picture, title: nil) { index in
            let length = 64 * 64 * 4, bytes = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 4)
            bytes.initializeMemory(as: UInt8.self, repeating: UInt8(index + 1), count: length)
            lifetime.counts.withLock { $0.live += 1; $0.peak = max($0.peak, $0.live) }
            let owner = Unmanaged.passRetained(lifetime).toOpaque()
            let provider = try #require(CGDataProvider(dataInfo: owner, data: bytes, size: length) { info, pixels, _ in
                Unmanaged<Lifetime>.fromOpaque(info!).takeRetainedValue().counts.withLock { $0.live -= 1 }
                UnsafeMutableRawPointer(mutating: pixels).deallocate()
            })
            let image = try #require(CGImage(width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            return .init(image: image, pixelsPerPoint: 1)
        }
        #expect(lifetime.counts.withLock { $0.live == 0 && $0.peak <= 2 })
        #expect(CGPDFDocument(pdf as CFURL)?.numberOfPages == 16)
    }

    @Test func pagedPDFCommitsOnlyAfterTheLastPageAndHandoffCopiesCannotChangeTheSource() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = folder.appending(path: "source.png"), pdf = folder.appending(path: "pages.pdf")
        let source = try Uploader.testPicture()
        try source.write(to: png)
        let copy = try ExportedFiles.disposableCopy(of: png, in: folder.appending(path: "Cache"))
        let second = try ExportedFiles.disposableCopy(of: copy, in: folder.appending(path: "Cache"))
        try Data([9]).write(to: second)
        #expect(try Data(contentsOf: png) == source && Data(contentsOf: copy) == source)
        let files = [(url: png, pixelsPerPoint: Double?(2)), (png, Double?(1))]
        try await PDFExport.write(ofFiles: files, to: pdf, output: .standard, pageSize: .picture)
        let document = try #require(CGPDFDocument(pdf as CFURL))
        #expect(document.numberOfPages == 2)
        #expect(document.page(at: 1)?.getBoxRect(.mediaBox).width == 80)
        #expect(document.page(at: 2)?.getBoxRect(.mediaBox).width == 160)
        let good = try Data(contentsOf: pdf)
        await #expect(throws: PDFExport.ExportError.self) {
            try await PDFExport.write(ofFiles: files + [(folder.appending(path: "missing.png"), nil)], to: pdf, output: .standard, pageSize: .picture)
        }
        #expect(try Data(contentsOf: pdf) == good)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path()).allSatisfy { !$0.hasPrefix(".ohmyshot-export-") })
    }

    @Test func stagedCopyPreStagesOffMainReusesByRevisionAndSurvivesSourceDeletion() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appending(path: "clip.mov"), cache = folder.appending(path: "Cache")
        try Data([1, 2, 3, 4]).write(to: movie)
        let first = try await ExportedFiles.stagedCopyOffMain(of: movie, in: cache)
        let reused = try ExportedFiles.stagedCopy(of: movie, in: cache)
        #expect(reused == first)
        try Data([5, 6, 7, 8, 9]).write(to: movie)
        let updated = try ExportedFiles.stagedCopy(of: movie, in: cache)
        #expect(updated != first)
        #expect(try Data(contentsOf: updated) == Data([5, 6, 7, 8, 9]))
        try FileManager.default.removeItem(at: movie)
        #expect(try Data(contentsOf: updated) == Data([5, 6, 7, 8, 9]))
    }
}
