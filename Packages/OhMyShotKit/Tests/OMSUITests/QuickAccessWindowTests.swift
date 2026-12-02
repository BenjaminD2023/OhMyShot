import CoreGraphics
import Testing
@testable import OMSUI

@Suite(.serialized)
enum QuickAccessWindowTests {
    @MainActor static func fixLayout(of cards: QuickAccessController) {
        cards.availableStackHeight = { _ in 1_000 }
        cards.stackPointerLocation = { CGPoint(x: CGFloat.infinity, y: CGFloat.infinity) }
    }
}
