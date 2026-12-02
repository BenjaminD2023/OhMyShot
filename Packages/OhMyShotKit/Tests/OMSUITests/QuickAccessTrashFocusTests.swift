import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite
    struct QuickAccessTrashFocusTests {
        let fixture = QuickAccessHistoryFixture()
    }
}

extension QuickAccessWindowTests.QuickAccessTrashFocusTests {
    @Test(arguments: [1, 2])
    func addingACaptureReselectsOnlyWhenTheCurrentCardNoLongerFits(capacity: Int) async throws {
        try await fixture { cards, make in
            defer { cards.dismissAll() }
            let oldest = try make(), newest = try make()
            cards.maximumCards = capacity
            cards.add(oldest)
            cards.select(oldest.id)
            cards.add(newest)
            #expect(cards.visibleItems.count == capacity)
            #expect(cards.selectedID == (capacity == 1 ? newest.id : oldest.id))
        }
    }

    @Test func trashingPromotedOldestKeepsKeyboardOnAdjacentVisibleCard() async throws {
        try await fixture(configure: { actions in
            actions.preferences = { QuickAccessPreferences(size: .small) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 5
            let captures = try (0..<7).map { _ in try make(pixelWidth: 1_000, pixelHeight: 100) }
            captures.forEach(cards.add)
            let oldest = captures[0]
            #expect(cards.visibleItems.map(\.id) == captures.suffix(5).map(\.id))
            #expect(cards.overflowItems.map(\.id) == captures.prefix(2).map(\.id))

            #expect(cards.selectOverflowItem(oldest.id))
            let visibleBeforeTrash = [oldest.id] + captures.suffix(4).map(\.id)
            let adjacent = captures[3]
            #expect(cards.visibleItems.map(\.id) == visibleBeforeTrash)
            #expect(cards.overflowItems.map(\.id) == captures[1...2].map(\.id))
            cards.stack?.onFocus?(oldest.id)
            #expect(cards.selectedID == oldest.id)

            #expect(cards.stack?.onKey?(.moveToTrash) == true)
            #expect(cards.selectedID == adjacent.id)
            #expect(cards.visibleItems.map(\.id) == visibleBeforeTrash)
            #expect(cards.overflowItems.map(\.id) == captures[1...2].map(\.id))
            #expect(cards.trashing.map { $0.id } == [oldest.id])
            #expect(FileManager.default.fileExists(atPath: oldest.fileURL.path))

            #expect(cards.undoTrash(oldest.id))
            #expect(cards.selectedID == adjacent.id)
            #expect(cards.item(oldest.id) != nil)
            #expect(FileManager.default.fileExists(atPath: oldest.fileURL.path))
        }
    }

    @Test func trashingFocusedCardKeepsVisibleNeighborInsteadOfPromotingHiddenCapture() async throws {
        var copiedID: UUID?
        var copiedPixels: Data?
        try await fixture(configure: { actions in
            actions.copy = { item in
                copiedID = item.id
                copiedPixels = try? Data(contentsOf: item.fileURL)
                return true
            }
            actions.preferences = { QuickAccessPreferences(size: .small, closesAfterAction: false) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 5
            let captures = try (1...7).map {
                try make(pixelValue: UInt8($0), pixelWidth: 1_000, pixelHeight: 100)
            }
            captures.forEach(cards.add)
            let visibleIDs = [captures[0].id, captures[1].id, captures[3].id, captures[5].id, captures[6].id]
            let overflowIDs = [captures[2].id, captures[4].id]
            #expect(cards.selectOverflowItem(captures[0].id))
            #expect(cards.selectOverflowItem(captures[1].id))
            #expect(cards.selectOverflowItem(captures[3].id))
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)

            let focused = captures[3]
            let neighbor = captures[5]
            let originalPixels = try Data(contentsOf: focused.fileURL)
            cards.stack?.onFocus?(focused.id)
            #expect(cards.selectedID == focused.id)

            #expect(cards.stack?.onKey?(.moveToTrash) == true)
            #expect(cards.selectedID == neighbor.id)
            #expect(cards.visibleItems.map(\.id) == visibleIDs)
            #expect(cards.overflowItems.map(\.id) == overflowIDs)
            #expect(cards.trashing.map { $0.id } == [focused.id])
            #expect(try Data(contentsOf: focused.fileURL) == originalPixels)

            #expect(cards.item(neighbor.id) != nil)
            #expect(cards.stack?.onKey?(.copy) == true)
            for _ in 0..<50 where copiedID == nil { await Task.yield() }
            #expect(copiedID == neighbor.id)
            #expect(copiedPixels == Data([6]))
            #expect(cards.overflowItems.map(\.id) == overflowIDs)

            #expect(cards.undoTrash(focused.id))
            #expect(cards.item(focused.id) != nil)
            #expect(try Data(contentsOf: focused.fileURL) == originalPixels)
        }
    }

    @Test func trashingOnlyVisibleCardDoesNotPromoteHiddenCapture() async throws {
        try await fixture(configure: { actions in
            actions.preferences = { QuickAccessPreferences(size: .small) }
        }) { cards, make in
            defer { cards.dismissAll() }
            cards.maximumCards = 1
            let oldest = try make(pixelWidth: 1_000, pixelHeight: 100)
            let hidden = try make(pixelWidth: 1_000, pixelHeight: 100)
            cards.add(oldest)
            cards.add(hidden)
            #expect(cards.selectOverflowItem(oldest.id))
            #expect(cards.visibleItems.map(\.id) == [oldest.id])
            #expect(cards.overflowItems.map(\.id) == [hidden.id])
            cards.stack?.onFocus?(oldest.id)
            #expect(cards.selectedID == oldest.id)

            #expect(cards.stack?.onKey?(.moveToTrash) == true)
            #expect(cards.selectedID == nil)
            #expect(cards.visibleItems.map(\.id) == [oldest.id])
            #expect(cards.overflowItems.map(\.id) == [hidden.id])
            #expect(cards.trashing.map { $0.id } == [oldest.id])
            #expect(FileManager.default.fileExists(atPath: oldest.fileURL.path))

            #expect(cards.undoTrash(oldest.id))
            #expect(cards.item(oldest.id) != nil)
            #expect(cards.overflowItems.map(\.id) == [hidden.id])
            #expect(FileManager.default.fileExists(atPath: oldest.fileURL.path))
        }
    }
}
