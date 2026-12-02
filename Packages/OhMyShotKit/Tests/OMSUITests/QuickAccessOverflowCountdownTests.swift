import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    @MainActor
    @Suite(.serialized)
    struct QuickAccessOverflowCountdownTests {
        private func controller() -> QuickAccessController {
            var actions = QuickAccessController.Actions(
                copy: { _ in false }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
                open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
                pin: { _ in false }, moveToTrash: { _ in }, closed: { _ in }
            )
            actions.preferences = { QuickAccessPreferences(closeAfter: 10) }
            let cards = QuickAccessController(actions: actions)
            cards.maximumCards = 1
            QuickAccessWindowTests.fixLayout(of: cards)
            return cards
        }

        private func item() throws -> QuickAccessItem {
            let context = try #require(CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            return QuickAccessItem(
                id: UUID(), fileURL: URL.temporaryDirectory.appending(path: "\(UUID()).png"),
                thumbnail: try #require(context.makeImage()), pixelWidth: 1, pixelHeight: 1, displayID: 0
            )
        }

        @Test func departingHoveredCardResumesCountdownAndIgnoresLateHover() throws {
            let cards = controller()
            defer { cards.dismissAll() }
            var now: TimeInterval = 0
            cards.clock = { now }
            let older = try item(), newer = try item()
            cards.add(older)
            let view = try #require(cards.stack?.subviews.compactMap { $0 as? CaptureCardView }.first)
            view.setHovering(true)
            now = 20
            cards.closeDueCards(at: now)
            #expect(cards.item(older.id) != nil)

            cards.add(newer)
            #expect(cards.overflowItems.map(\.id) == [older.id])
            view.setHovering(true)
            now = 40
            cards.closeDueCards(at: now)
            #expect(cards.item(older.id) == nil)
        }

        @Test(arguments: [false, true])
        func undoRestoresPickerHoldUntilClose(undoWhileHidden: Bool) throws {
            let cards = controller()
            defer { cards.dismissAll() }
            var now: TimeInterval = 0
            cards.clock = { now }
            let older = try item(), target = try item()
            cards.add(older)
            cards.add(target)
            let stack = try #require(cards.stack)
            var targetHolds: [Bool] = []
            let forward = stack.onHold
            stack.onHold = { id, reason, held in
                if id == target.id, reason == .overflowPicker { targetHolds.append(held) }
                forward?(id, reason, held)
            }
            stack.popoverWillShow(Notification(name: NSPopover.willShowNotification))
            cards.perform(.moveToTrash, on: target, keyed: false)
            #expect(targetHolds == [true, false])
            let newer = try item()
            cards.add(newer)
            if !undoWhileHidden { cards.dismiss(newer.id) }
            #expect(cards.visibleItems.contains { $0.id == target.id } == !undoWhileHidden)
            #expect(!cards.overflowItems.contains { $0.id == target.id })
            #expect(targetHolds == [true, false])

            #expect(cards.undoTrash(target.id))
            #expect(targetHolds == [true, false, true])
            cards.select(nil)
            now = 20
            cards.closeDueCards(at: now)
            #expect(cards.item(target.id) != nil)
            stack.closeOverflowPicker()
            now = 40
            cards.closeDueCards(at: now)
            #expect(cards.item(target.id) == nil)
        }

        @Test func closedPopoverReleasesPickerContent() {
            let stack = CardStackView()
            let popover = NSPopover()
            popover.contentViewController = NSViewController()
            stack.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: popover))
            #expect(popover.contentViewController == nil)
        }
    }
}
