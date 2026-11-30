import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// The pictures the app makes itself go again once nothing uses them; the user's own never do.
struct PictureStoreTests {
    private let folder = URL.temporaryDirectory.appending(path: "OhMyShotKit Pictures \(UUID().uuidString)", directoryHint: .isDirectory)

    @Test func unusedPicturesTheAppMadeGoAndTheUsersStay() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PictureStore(directory: folder)
        let own = try store.add(Data("the user's".utf8), fileExtension: "png")
        let used = try store.add(Data("in a capture".utf8), fileExtension: "jpg", prefix: "wallpaper-")
        let unused = try store.add(Data("in nothing".utf8), fileExtension: "jpg", prefix: "wallpaper-")
        #expect(used.hasPrefix("wallpaper-") && !own.hasPrefix("wallpaper-"))

        // Just made: kept, as it may not be in use yet.
        #expect(store.removeUnused(prefix: "wallpaper-", used: [used], olderThan: 600) == 0)
        let later = Date.now.addingTimeInterval(601)
        #expect(store.removeUnused(prefix: "wallpaper-", used: [used], olderThan: 600, now: later) == 1)
        #expect(store.contains(own) && store.contains(used) && !store.contains(unused))
        // No prefix sweeps nothing.
        #expect(store.removeUnused(prefix: "", used: [], olderThan: 0, now: later) == 0)
        #expect(store.contains(own))
    }

    /// Kept again, a picture counts as just made.
    @Test func aPictureAddedAgainIsNewAgain() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PictureStore(directory: folder)
        let name = try store.add(Data("piece".utf8), fileExtension: "jpg", prefix: "wallpaper-")
        try FileManager.default.setAttributes(
            [.modificationDate: Date.now.addingTimeInterval(-3600)], ofItemAtPath: store.url(named: name).path(percentEncoded: false)
        )
        #expect(try store.add(Data("piece".utf8), fileExtension: "jpg", prefix: "wallpaper-") == name)
        #expect(store.removeUnused(prefix: "wallpaper-", used: [], olderThan: 600) == 0)
    }

    @Test func importedCleanupProtectsActiveUndoPresetAndUnmanagedPictures() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PictureStore(directory: folder)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let base = makeBase()
        let png = try ImageExporter.encoded(base, as: .png)
        pasteboard.setData(png, forType: .png)
        let imported = try #require(IncomingPicture.keep(from: pasteboard, in: store).first?.name)
        #expect(imported.hasPrefix("imported-"))
        let dropped = folder.appending(path: "Dropped.png")
        try png.write(to: dropped)
        #expect(IncomingPicture.keep([dropped], in: store).first?.name == imported)
        let unused = try store.add(makeBase(width: 48, height: 64), prefix: PictureStore.importedPrefix)
        #expect(store.image(named: unused, fitting: 48, limit: 256) != nil)
        let preset = try store.add(Data([2]), fileExtension: "png", prefix: PictureStore.importedPrefix)
        let wallpaper = try store.add(Data([3]), fileExtension: "jpg", prefix: "wallpaper-")
        let own = try store.add(png, fileExtension: "png")
        let scratch = ScratchDefaults()
        let session = AnnotationSession(image: base, scale: 1, defaults: scratch.make())
        let original = session.document
        var placed = original
        placed.items = [Annotation(shape: .image(PlacedImage(rect: original.canvas, name: imported)), style: Style())]
        session.undoManager.groupsByEvent = false
        session.undoManager.beginUndoGrouping()
        session.commit(placed, actionName: "Paste")
        session.undoManager.endUndoGrouping()
        session.undo()
        #expect(session.document == original)
        #expect(session.retainedPictureNames.contains(imported))
        let held = session.retainedPictureNames.union([preset])
        #expect(store.removeUnusedImported(keeping: held) == 0)
        #expect(store.removeUnusedImported(keeping: held, now: .now.addingTimeInterval(601)) == 1)
        #expect(!store.contains(unused))
        #expect(store.image(named: unused, fitting: 48, limit: 256) == nil)
        #expect([imported, preset, wallpaper, own].allSatisfy(store.contains))
        session.redo()
        #expect(AnnotationProject.pictureNames(of: session.document) == [imported])
        session.undo()
        session.undoManager.removeAllActions()
        #expect(!session.retainedPictureNames.contains(imported))
    }
}
