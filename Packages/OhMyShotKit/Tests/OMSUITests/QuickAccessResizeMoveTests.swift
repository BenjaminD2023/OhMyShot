import AppKit
import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSUI

extension QuickAccessWindowTests {
    /// Cards made any width by dragging a card's inner edge, and put anywhere by dragging one with Option held (#90).
    @MainActor
    @Suite
    struct QuickAccessResizeMoveTests {}
}

extension QuickAccessWindowTests.QuickAccessResizeMoveTests {
    private func item() throws -> QuickAccessItem {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        return QuickAccessItem(
            id: UUID(), fileURL: URL(filePath: "/tmp/resize-move.png"), thumbnail: try #require(context.makeImage()),
            pixelWidth: 800, pixelHeight: 600, displayID: 0
        )
    }

    private func actions() -> QuickAccessController.Actions {
        QuickAccessController.Actions(
            copy: { _ in true }, save: { _, _ in .cancelled }, saveAs: { _ in .cancelled },
            open: { _ in }, annotate: { _ in }, reveal: { _ in }, recognizeText: { _ in },
            pin: { _ in true }, moveToTrash: { _ in }, closed: { _ in }
        )
    }

    private func cards(of controller: QuickAccessController) -> [CaptureCardView] {
        controller.debugPanel?.contentView?.subviews.compactMap { $0 as? CaptureCardView } ?? []
    }

    @Test func onlyTheInnerEdgeResizesAndOnlyWhenTheStackOffersIt() throws {
        let card = CaptureCardView(item: try item(), size: .medium)
        card.frame = CGRect(x: 0, y: 0, width: 220, height: 165)
        card.slidesFromLeft = true
        #expect(!card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
        card.onResize = { _ in }
        #expect(card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 2, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 110, y: 80)))
        card.slidesFromLeft = false
        #expect(card.isOnResizeGrip(CGPoint(x: 2, y: 80)))
        #expect(!card.isOnResizeGrip(CGPoint(x: 218, y: 80)))
    }

    @Test(arguments: [QuickAccessCorner.bottomLeft, .bottomRight])
    func draggingAnEdgeResizesEveryCardAndSettingsKeepTheWidth(corner: QuickAccessCorner) throws {
        var prefs = QuickAccessPreferences(corner: corner, size: .medium)
        var kept: [QuickAccessSize] = []
        var actions = actions()
        actions.preferences = { prefs }
        actions.resizeCards = { size in
            kept.append(size)
            prefs.size = size
        }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        controller.add(try item())
        controller.add(try item())
        #expect(cards(of: controller).allSatisfy { $0.onResize != nil })
        let panel = try #require(controller.debugPanel)

        // Away from the screen's edge: rightward from a left corner, leftward from a right one.
        let outward: CGFloat = corner.slidesFromLeft ? 80 : -80
        controller.resizeCards(.began(CGPoint(x: 500, y: 300)))
        controller.resizeCards(.changed(CGPoint(x: 500 + outward, y: 300)))
        #expect(controller.liveSize?.cardWidth == 300)
        #expect(panel.frame.width == 300 + CardStackView.margin * 2)
        #expect(cards(of: controller).allSatisfy { $0.size.cardWidth == 300 && $0.frame.width == 300 })
        #expect(kept.isEmpty)
        controller.resizeCards(.ended(CGPoint(x: 500 + outward, y: 300)))
        #expect(kept.map(\.cardWidth) == [300])
        #expect(controller.liveSize == nil)
        #expect(panel.frame.width == 300 + CardStackView.margin * 2)
    }

    @Test func anEdgeLetGoWhereItStartedKeepsNothing() throws {
        var kept: [QuickAccessSize] = []
        var actions = actions()
        actions.resizeCards = { kept.append($0) }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        controller.add(try item())
        controller.resizeCards(.began(CGPoint(x: 500, y: 300)))
        controller.resizeCards(.changed(CGPoint(x: 502, y: 300)))
        controller.resizeCards(.ended(CGPoint(x: 502, y: 300)))
        #expect(kept.isEmpty)
    }

    @Test func optionDraggingMovesTheStackAndSettingsKeepWhereItWasPut() throws {
        var prefs = QuickAccessPreferences(corner: .bottomLeft, size: .medium)
        var placed: [(QuickAccessCorner, CGSize)] = []
        var actions = actions()
        actions.preferences = { prefs }
        actions.placeCards = { corner, offset in
            placed.append((corner, offset))
            prefs.corner = corner
            prefs.offset = offset
        }
        let controller = QuickAccessController(actions: actions)
        defer { controller.dismissAll() }
        controller.add(try item())
        let panel = try #require(controller.debugPanel)
        let start = panel.frame

        controller.moveStack(.began(CGPoint(x: 400, y: 300)))
        controller.moveStack(.changed(CGPoint(x: 600, y: 420)))
        #expect(panel.frame.origin == CGPoint(x: start.minX + 200, y: start.minY + 120))
        // A capture arriving meanwhile waits for the stack to be put down.
        controller.add(try item())
        #expect(panel.frame.origin == CGPoint(x: start.minX + 200, y: start.minY + 120))
        controller.moveStack(.ended(CGPoint(x: 600, y: 420)))
        #expect(placed.count == 1)
        #expect(placed.first?.0 == .bottomLeft)
        #expect(placed.first?.1 == CGSize(width: 200, height: 120))
        // Laid out again in the place it was put, the stack's bottom left stays where it was let go.
        #expect(panel.frame.minX == start.minX + 200 && panel.frame.minY == start.minY + 120)
        #expect(cards(of: controller).count == 2)
    }
}
