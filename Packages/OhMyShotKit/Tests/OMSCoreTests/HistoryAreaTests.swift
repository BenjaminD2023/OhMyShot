import CoreGraphics
import Foundation
import Testing
@testable import OMSCore

/// The area a capture of an area took, kept in its record so restoring it from Capture History brings the area back
/// for Capture Previous Area.
struct HistoryAreaTests {
    private func makeStore() -> HistoryStore {
        HistoryStore(directory: FileManager.default.temporaryDirectory.appending(path: "HistoryAreaTests-\(UUID().uuidString)"))
    }

    private let area = RememberedArea(area: CGRect(x: 100, y: 200, width: 640, height: 360), on: DisplayLayoutTests.builtIn)

    @Test func theAreaIsKeptInTheRecordAndThroughItsChanges() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let item = try store.add(
            data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil, area: area
        )
        #expect(item.area == area)
        #expect(store.item(id: item.id)?.area == area)
        // Starred, given an output profile, or edited, the record keeps it.
        let starred = try store.setFavorite(true, of: item)
        #expect(starred.area == area && store.item(id: item.id)?.area == area)
        #expect(item.withOutputProfile(nil, clipboardFormat: nil).area == area)
        let resized = try store.updated(item, pixelWidth: 8, pixelHeight: 8, duration: nil)
        #expect(resized.area == area && store.item(id: item.id)?.area == area)
    }

    @Test func aCaptureOfNoAreaAndARecordFromBeforeHaveNone() throws {
        let store = makeStore()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let window = try store.add(data: Data([1]), fileExtension: "png", kind: .screenshot, pixelWidth: 4, pixelHeight: 4, appName: nil)
        #expect(window.area == nil)
        let json = #"{"id":"6F1A2C9E-7D7B-4C1E-9A65-2B1C0E4F8A11","kind":"screenshot","createdAt":0,"pixelWidth":4,"pixelHeight":4,"fileName":"a.png"}"#
        #expect(try JSONDecoder().decode(HistoryItem.self, from: Data(json.utf8)).area == nil)
    }

    @Test func theAreaComesBackOnlyWhileItsDisplayIsWhereItWas() {
        let layout = DisplayLayoutTests.layout(externalAt: CGPoint(x: 1728, y: 0))
        #expect(area.area(in: layout) == CGRect(x: 100, y: 200, width: 640, height: 360))
        let moved = DisplayInfo(
            id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            pixelSize: CGSize(width: 3024, height: 1964), backingScale: 2, maximumPotentialEDR: 16
        )
        #expect(area.area(in: DisplayLayout(displays: [moved])) == nil)
    }
}
