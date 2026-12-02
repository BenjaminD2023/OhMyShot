import AppKit
import CoreGraphics
import Foundation
import OMSCore
import QuartzCore
import Testing
@testable import OMSUI

@MainActor
@Suite(.serialized)
struct PostCaptureAuditTests {
    private func folder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "PostCaptureAudit-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func image(_ side: Int = 32) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try #require(context.makeImage())
    }

    private func item(in folder: URL, ext: String = "png") throws -> QuickAccessItem {
        let file = folder.appending(path: "\(UUID()).\(ext)")
        try Data([1, 2, 3]).write(to: file)
        return QuickAccessItem(id: UUID(), kind: ext == "png" ? .screenshot : .recording, fileURL: file, thumbnail: try image(),
                               pixelWidth: 32, pixelHeight: 32, displayID: 0)
    }

    private func actions() -> QuickAccessController.Actions {
        .init(copy: { _ in false }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled }, open: { _ in }, annotate: { _ in },
              reveal: { _ in }, recognizeText: { _ in }, pin: { _ in false }, moveToTrash: { _ in }, closed: { _ in })
    }

    @Test func aReplacementWithTheSameSizeAndDateIsNotOwnedOrTrashed() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let capture = try item(in: folder), saved = folder.appending(path: "saved.png")
        try Data([1, 2, 3]).write(to: saved)
        var received: QuickAccessItem?
        var callbacks = actions()
        callbacks.moveToTrash = { item in
            received = item
            if let owned = item.ownSavedURL { try FileManager.default.removeItem(at: owned) }
        }
        let cards = QuickAccessController(actions: callbacks)
        cards.insertIntoStack(capture)
        cards.markSaved(capture.id, at: saved, byCard: true)
        let owned = try #require(cards.item(capture.id))
        #expect(owned.validatedSavedURL == saved && owned.validatedOwnSavedURL == saved)
        cards.perform(.moveToTrash, on: owned, keyed: false)
        let date = try #require(saved.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        try Data([4, 5, 6]).write(to: saved, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: saved.path())
        #expect(owned.validatedSavedURL == nil && owned.validatedOwnSavedURL == nil)
        cards.finishTrashingNow()
        #expect(received?.id == capture.id && received?.ownSavedURL == nil)
        #expect(try Data(contentsOf: saved) == Data([4, 5, 6]))
    }

    @Test(arguments: [false, true])
    func missingSavedFileIsRewrittenBeforeTheCardCloses(automatically: Bool) async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let capture = try item(in: folder), saved = folder.appending(path: "missing.png")
        try Data([2]).write(to: saved)
        var callbacks = actions(), writes = 0
        let (events, sink) = AsyncStream<UUID>.makeStream()
        let reader = AsyncEventReader(events)
        callbacks.preferences = { .init(closeAfter: 1, closeAction: .saveAndClose) }
        callbacks.save = { _, _ in
            do { try Data([3]).write(to: saved); writes += 1; return .saved(saved) }
            catch { return .failed(.saving(error, into: folder)) }
        }
        callbacks.closed = { sink.yield($0.id) }
        let cards = QuickAccessController(actions: callbacks)
        cards.add(capture)
        defer { cards.dismissAll(); sink.finish() }
        cards.markSaved(capture.id, at: saved, byCard: true)
        try FileManager.default.removeItem(at: saved)
        if automatically { cards.closeDueCards(at: .greatestFiniteMagnitude) }
        else { cards.perform(.save, on: capture, keyed: false) }
        #expect(await waitForEvent(from: reader) == capture.id)
        #expect(writes == 1 && cards.isEmpty)
        #expect(try Data(contentsOf: saved) == Data([3]))
    }

    @Test func fittingReselectsALiveCardAndDeferredDragReadSurvivesClosing() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let oldest = try item(in: folder), newest = try item(in: folder)
        var callbacks = actions()
        callbacks.closed = { try? FileManager.default.removeItem(at: $0.fileURL) }
        let cards = QuickAccessController(actions: callbacks)
        cards.insertIntoStack(oldest)
        cards.insertIntoStack(newest)
        cards.select(oldest.id)
        cards.fitStack(to: 1, size: .large)
        #expect(cards.selectedID == newest.id && cards.itemIDs == [oldest.id, newest.id])
        #expect(cards.visibleItems.map(\.id) == [newest.id] && cards.overflowItems.map(\.id) == [oldest.id])
        let exported = try #require(cards.handover(newest, forDrag: true, in: folder.appending(path: "Cache")))
        cards.dismiss(newest.id)
        #expect(!FileManager.default.fileExists(atPath: newest.fileURL.path()))
        #expect(exported.lastPathComponent == newest.fileURL.lastPathComponent)
        #expect(try Data(contentsOf: exported) == Data([1, 2, 3]))
        cards.dismissAll()
    }

    @Test func voiceOverOffersTheSameMediaCommandsAsTheCardMenu() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        for ext in ["mp4", "gif", "png"] {
            let capture = try item(in: folder, ext: ext), card = CaptureCardView(item: capture, size: .small)
            let menu = try #require(card.menu(for: event))
            let names = try #require(card.accessibilityCustomActions()).map(\.name)
            #expect(names.contains(capture.openMenuTitle) && menu.items.contains { $0.title == capture.openMenuTitle })
            let prints = names.contains { $0.contains("Print") }
            #expect(prints == (capture.kind == .screenshot))
        }
    }

    @Test func thumbnailBytesStayBoundedAndAVisibleCardSurvivesEviction() throws {
        let thumbnail = try image(), cost = thumbnail.bytesPerRow * thumbnail.height
        var cache = HistoryThumbnailCache(byteLimit: cost * 3)
        let visible = UUID()
        cache.setVisible(visible, true)
        cache[visible] = thumbnail
        for _ in 0..<50 { cache[UUID()] = thumbnail }
        #expect(cache.byteCount == 3 * cost && cache[visible] != nil)
        cache.setVisible(visible, false)
        cache[UUID()] = thumbnail
        #expect(cache[visible] == nil && cache.byteCount == 3 * cost)
    }

    @Test func historyRetryUsesTheFailedUploadsDestinationEvenAfterTheDefaultChanges() async throws {
        let folder = try folder(), suite = "PostCaptureHistory-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: suite) }
        let store = HistoryStore(directory: folder)
        let entry = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 8, pixelHeight: 8, appName: nil)
        let secrets = InMemorySecretStore(), destinations = UploadDestinationStore(defaults: defaults, secrets: secrets)
        let home = UploadDestination(name: "Home", configuration: .s3(.init(endpoint: URL(string: "https://fixture.test")!, bucket: "shots")))
        let work = UploadDestination(name: "Work", configuration: home.configuration)
        try destinations.save(home)
        try destinations.save(work)
        let center = UploadCenter(store: destinations, uploader: Uploader(secrets: secrets))
        let (events, sink) = AsyncStream<String>.makeStream()
        let reader = AsyncEventReader(events)
        center.onChange = { _, status, name in if case .failed = status { sink.yield(name) } }
        var actions = HistoryActions(restore: { _ in }, copy: { _ in }, save: { _ in }, open: { _ in }, annotate: { _ in },
                                     reveal: { _ in }, recognizeText: { _ in }, pin: { _ in }, moveToTrash: { _ in })
        actions.sharing.uploadCenter = center
        actions.sharing.menu = { destinations.menu }
        let model = HistoryModel(store: store, settings: SettingsStore(defaults: defaults), actions: actions)
        let card = HistoryCard(item: entry, model: model, isSelected: false)
        #expect(center.start(captureID: entry.id, fileURL: store.fileURL(for: entry), originalName: nil, destinationID: work.id) { _, _ in })
        #expect(await waitForEvent(from: reader) == "Work")
        destinations.setDefault(id: home.id)
        #expect(card.sharingEntries == [.retryUpload, .copyError])
        card.run(.retryUpload)
        #expect(await waitForEvent(from: reader) == "Work")
        destinations.remove(id: work.id)
        #expect(card.sharingEntries == [.copyError])
        sink.finish()
    }

    @Test func pinArchiveRestoresTheExactImageRevisionIncludingAfterAnotherTransform() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = PinArchive(folder: folder)
        let picture = try image()
        let pin = PinController.Pin(id: UUID(), content: .image(picture, scale: 2), origin: .clipboard,
                                    pinnedAt: .distantPast, imageRevision: 7)
        let record = try #require(PinArchive.Record(pin, frame: .zero, zoom: 1, opacity: 1, locked: false, isTransformed: true))
        archive.save(.init(hidden: false, pins: [record]), pictures: [pin.id: picture], waits: true)
        let (manifest, images, _) = try #require(archive.loadNow())
        let restored = try #require(manifest.pins.first?.pin(picture: images[pin.id]))
        #expect(restored.id == pin.id && restored.imageRevision == 7)
        let window = PinWindow(pin: restored, frame: CGRect(x: 2, y: 2, width: 20, height: 20), zoom: 1,
                               appearance: .init(cornerRadius: 0, shadow: false, border: false),
                               actions: .init(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in }))
        defer { window.tearDown() }
        window.transformImage(.rotateRight)
        #expect(window.pin.imageRevision != restored.imageRevision && window.pin.imageRevision != 1)
        var legacy = record
        legacy.imageRevision = nil
        #expect(try #require(legacy.pin(picture: picture)).imageRevision != 0)
    }

    @Test func closedPinUndoKeepsCompressedBytesAndRestoresTheirPixels() async throws {
        let suite = "PostCapturePin-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.pinsComeBack = false
        let pins = PinController(settings: settings, actions: .init(copy: { _ in }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in }))
        defer { pins.closeAll() }
        let picture = try image(192)
        let (events, sink) = AsyncStream<Int>.makeStream()
        let reader = AsyncEventReader(events)
        pins.onChange = { [weak pins] in if let pins, pins.closedBytes > 0 { sink.yield(pins.closedBytes) } }
        let id = pins.pin(picture, scale: 2, origin: .clipboard)
        #expect(pins.close(id: id))
        let bytes = try #require(await waitForEvent(from: reader))
        #expect(bytes < picture.bytesPerRow * picture.height && bytes <= PinController.closedByteLimit)
        #expect(pins.restoreLastClosedPin())
        let pin = try #require(pins.newestWindow?.pin)
        guard case .image(let back, let scale) = pin.content else { Issue.record("Undo lost the picture."); return }
        #expect(back.width == picture.width && back.height == picture.height && scale == 2)
        let oversized = pins.pin(picture, scale: 1, origin: .clipboard, onBackground: Data(count: PinController.closedByteLimit + 1))
        #expect(pins.close(id: oversized))
        #expect(!pins.canRestoreClosedPin && pins.closedBytes == 0)
        sink.finish()
    }

    @Test func pinCopyShowsTheActualAsyncResultAndNeverReportsAnUnconfirmedLegacyWrite() async throws {
        let pin = PinController.Pin(id: UUID(), content: .image(try image(), scale: 1), origin: .clipboard)
        let (completion, writer) = AsyncStream<Bool>.makeStream()
        let reader = AsyncEventReader(completion)
        var legacyCalls = 0
        var callbacks = PinController.Actions(copy: { _ in legacyCalls += 1 }, save: { _ in }, saveAs: { _ in }, annotate: { _ in }, recognizeText: { _ in })
        func make(_ actions: PinController.Actions) -> PinWindow {
            PinWindow(pin: pin, frame: CGRect(x: 0, y: 0, width: 32, height: 32), zoom: 1,
                      appearance: .init(cornerRadius: 1, shadow: false, border: false), actions: actions)
        }
        func texts(_ layer: CALayer?) -> [String] {
            guard let layer else { return [] }
            return [(layer as? CATextLayer)?.string as? String].compactMap { $0 } + (layer.sublayers ?? []).flatMap(texts)
        }
        let legacy = make(callbacks)
        legacy.copyPin()
        #expect(legacyCalls == 1 && !texts(legacy.contentView?.layer).contains("Copied"))
        callbacks.copyAsync = { _ in await reader.next() ?? false }
        let window = make(callbacks)
        defer { legacy.tearDown(); window.tearDown(); writer.finish() }
        let layer = window.contentView?.layer
        for (result, label) in [(false, "Couldn’t copy"), (true, "Copied")] {
            window.copyPin()
            #expect(!texts(layer).contains(label))
            writer.yield(result)
            let deadline = ContinuousClock.now + .seconds(3)
            while !texts(layer).contains(label), ContinuousClock.now < deadline { await Task.yield() }
            #expect(texts(layer).contains(label))
        }
    }

    @Test func recordingCloseAndQuitStayPendingUntilSaveOrExplicitDiscard() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "movie.mp4")
        try Data([1]).write(to: file)
        let controller = RecordingWindowController(fileURL: file, title: "Test", pixelWidth: 1, pixelHeight: 1, pixelsPerPoint: nil, hasOriginal: false,
            actions: .init(keep: { _ in throw CocoaError(.fileWriteOutOfSpace) }, revert: { file }, makeGIF: { _ in }, save: { _ in nil }, copy: { _ in }))
        let window = try #require(controller.window)
        controller.setScale(0.5)
        controller.setQuality(.high)
        let pendingEdit = controller.edit
        var didClose = 0, prompts = 0
        controller.onClose = { didClose += 1 }
        controller.confirmDiscard = { _, error in
            #expect((error as? CocoaError)?.code == .fileWriteOutOfSpace)
            prompts += 1
            return prompts == 2
        }
        #expect(controller.windowShouldClose(window) == false)
        let first = await withCheckedContinuation { continuation in controller.closeIfSaved { continuation.resume(returning: $0) } }
        #expect(!first && didClose == 0 && prompts == 1 && controller.hasUnkeptEdits)
        #expect(controller.edit == pendingEdit)
        let second = await withCheckedContinuation { continuation in controller.closeIfSaved { continuation.resume(returning: $0) } }
        #expect(second && didClose == 1 && prompts == 2)
    }
}
