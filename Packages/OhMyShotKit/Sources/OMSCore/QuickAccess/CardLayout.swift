import CoreGraphics
import Foundation

/// Where the stack of Quick Access cards stands on a display.
public enum QuickAccessPlacement {
    /// How far the cards stand from the edges of the display's visible frame.
    public static let edge: CGFloat = 26

    /// The panel that holds the stack, `margin` wider than the cards on each side (room for their shadows), with
    /// the cards `edge` from the vertical and horizontal sides of `corner`, and `offset` further in from them. The
    /// offset gives way where the cards would cross the far side of the display, so a stack that grows stays on it.
    public static func panelFrame(
        corner: QuickAccessCorner, visible: CGRect, panelWidth: CGFloat, panelHeight: CGFloat, margin: CGFloat,
        offset: CGSize = .zero
    ) -> CGRect {
        let inward = keptOffset(offset, cards: CGSize(width: panelWidth - margin * 2, height: panelHeight - margin * 2), visible: visible)
        let x: CGFloat = corner.slidesFromLeft
            ? visible.minX + edge + inward.width - margin
            : visible.maxX - edge - inward.width + margin - panelWidth
        let y: CGFloat = corner.isTop
            ? visible.maxY - edge - inward.height + margin - panelHeight
            : visible.minY + edge + inward.height - margin
        return CGRect(x: x, y: y, width: panelWidth, height: panelHeight)
    }

    /// `offset`, no larger than leaves cards of `cards` points inside `visible` with `edge` to spare.
    public static func keptOffset(_ offset: CGSize, cards: CGSize, visible: CGRect) -> CGSize {
        CGSize(
            width: min(max(offset.width, 0), max(visible.width - edge * 2 - cards.width, 0)),
            height: min(max(offset.height, 0), max(visible.height - edge * 2 - cards.height, 0))
        )
    }

    /// AppKit can move the whole panel to the display below when its transparent margin crosses the seam.
    public static func keepingPanelOnDisplay(_ frame: CGRect, display: CGRect, neighboringDisplays: [CGRect]) -> CGRect {
        guard frame.minY < display.minY, neighboringDisplays.contains(where: { neighbor in
            neighbor.maxY <= display.minY && !frame.intersection(neighbor).isEmpty
        }) else { return frame }
        return frame.offsetBy(dx: 0, dy: display.minY - frame.minY)
    }

    /// The tallest the stack of cards can be on a display, margins left out.
    public static func tallestStack(visible: CGRect) -> CGFloat {
        visible.height - edge * 2
    }

    /// Where cards put down at `cards` (their outline on screen) stand from now on: the corner of `visible` nearest
    /// their middle, which is where they come in from and grow away from, and how far in from it they are. Cards put
    /// down at the usual distance from the edges, or closer, are in the corner itself.
    public static func placement(ofCards cards: CGRect, in visible: CGRect) -> (corner: QuickAccessCorner, offset: CGSize) {
        let left = cards.midX < visible.midX, top = cards.midY > visible.midY
        let corner: QuickAccessCorner = switch (left, top) {
        case (true, true): .topLeft
        case (false, true): .topRight
        case (true, false): .bottomLeft
        case (false, false): .bottomRight
        }
        let across = left ? cards.minX - visible.minX : visible.maxX - cards.maxX
        let upOrDown = top ? visible.maxY - cards.maxY : cards.minY - visible.minY
        // Within a few points of the corner's place counts as the corner, so a stack nudged back snaps home.
        func inward(_ distance: CGFloat) -> CGFloat {
            let beyond = (distance - edge).rounded()
            return beyond < snap ? 0 : beyond
        }
        let offset = CGSize(width: inward(across), height: inward(upOrDown))
        return (corner, keptOffset(offset, cards: cards.size, visible: visible))
    }

    /// How close to the corner's place cards put down count as in the corner.
    public static let snap: CGFloat = 12

    /// How many points of the cards stay peeking out from the screen edge while auto-hidden.
    public static let edgePeek: CGFloat = 18

    /// Frames and stack offsets for smoothly tucking Quick Access cards against the display edge without
    /// spilling onto neighboring monitors or blocking clicks outside the peeking tab.
    public struct EdgeTuckLayout: Equatable, Sendable {
        /// Resting panel frame when tucked, flush against the screen edge (`width == peek + margin`).
        public let tuckedPanelFrame: CGRect
        /// Expanded clipping panel frame used during the slide animation, strictly inside `screen.frame`.
        public let animatedPanelFrame: CGRect
        /// Stack origin X inside `animatedPanelFrame` when revealed (aligns pixel-for-pixel with `resting`).
        public let restingStackOffsetX: CGFloat
        /// Stack origin X inside `animatedPanelFrame` when tucked.
        public let tuckedStackOffsetX: CGFloat
        /// Stack origin X inside `tuckedPanelFrame` when tucked at rest.
        public let tuckedStackOriginXInTuckedPanel: CGFloat
        /// On-screen bounds of the peeking card sliver while tucked.
        public let visiblePeekFrame: CGRect
    }

    public static func edgeTuckLayout(
        resting: CGRect,
        corner: QuickAccessCorner,
        screen: CGRect,
        margin: CGFloat,
        peek: CGFloat = edgePeek
    ) -> EdgeTuckLayout {
        let clampedPeek = max(4, min(peek, resting.width - margin * 2))
        let tuckedWidth = min(clampedPeek + margin, screen.width)
        let cardHeight = max(0, resting.height - margin * 2)
        if corner.slidesFromLeft {
            let animMinX = screen.minX
            let animMaxX = max(resting.maxX, animMinX + tuckedWidth)
            let animatedPanel = CGRect(x: animMinX, y: resting.minY, width: animMaxX - animMinX, height: resting.height)
            let tuckedPanel = CGRect(x: animMinX, y: resting.minY, width: tuckedWidth, height: resting.height)
            let tuckedStackScreenX = screen.minX + clampedPeek - (resting.width - margin)
            let visiblePeek = CGRect(x: screen.minX, y: resting.minY + margin, width: clampedPeek, height: cardHeight)
            return EdgeTuckLayout(
                tuckedPanelFrame: tuckedPanel,
                animatedPanelFrame: animatedPanel,
                restingStackOffsetX: resting.minX - animMinX,
                tuckedStackOffsetX: tuckedStackScreenX - animMinX,
                tuckedStackOriginXInTuckedPanel: tuckedStackScreenX - tuckedPanel.minX,
                visiblePeekFrame: visiblePeek
            )
        } else {
            let animMaxX = screen.maxX
            let animMinX = min(resting.minX, animMaxX - tuckedWidth)
            let animatedPanel = CGRect(x: animMinX, y: resting.minY, width: animMaxX - animMinX, height: resting.height)
            let tuckedPanel = CGRect(x: animMaxX - tuckedWidth, y: resting.minY, width: tuckedWidth, height: resting.height)
            let tuckedStackScreenX = screen.maxX - clampedPeek - margin
            let visiblePeek = CGRect(x: screen.maxX - clampedPeek, y: resting.minY + margin, width: clampedPeek, height: cardHeight)
            return EdgeTuckLayout(
                tuckedPanelFrame: tuckedPanel,
                animatedPanelFrame: animatedPanel,
                restingStackOffsetX: resting.minX - animMinX,
                tuckedStackOffsetX: tuckedStackScreenX - animMinX,
                tuckedStackOriginXInTuckedPanel: tuckedStackScreenX - tuckedPanel.minX,
                visiblePeekFrame: visiblePeek
            )
        }
    }

    /// The display the stack goes to for a capture taken on `capture`: the one with the pointer when that is
    /// asked for and known.
    public static func display(forCaptureOn capture: CGDirectDisplayID, pointerOn pointer: CGDirectDisplayID?, followsPointer: Bool) -> CGDirectDisplayID {
        followsPointer ? pointer ?? capture : capture
    }
}

/// Where the small buttons of a card's hover state stand. Columns run down the card's two sides under the
/// Close and More buttons, and each button has a place of its own there, so none moves while the pointer is over
/// the card (an upload that starts or ends leaves its place empty rather than moving the others up). A card too
/// short for a button's place leaves it to its menu, which has every action anyway. On a taller card each column
/// spreads out, from the card's top to its bottom.
public enum CardControlLayout {
    public static let buttonSize: CGFloat = 24
    /// The least room between a column's buttons, on a card too short to spread them.
    public static let gap: CGFloat = 6
    /// From the card's edges to its corner buttons.
    public static let inset: CGFloat = 8

    public enum Side: Equatable, Sendable {
        case leading
        case trailing
    }

    public struct Slot: Equatable, Sendable {
        public let side: Side
        /// 0 is the first below the corner button.
        public let row: Int

        public init(side: Side, row: Int) {
            self.side = side
            self.row = row
        }
    }

    /// The side buttons a card can have.
    public enum Extra: Equatable, Sendable {
        /// Annotate, or Edit or Play on a recording.
        case annotate
        case pin
        case upload
        case recognizeText
        case trash
    }

    /// How many buttons fit in a column of a card `height` tall below its corner button, with `reserve` points
    /// kept free at the bottom.
    public static func rows(height: CGFloat, reserve: CGFloat = 0) -> Int {
        let room = height - inset * 2 - reserve - buttonSize
        guard room >= buttonSize else { return 0 }
        return Int((room + gap) / (buttonSize + gap))
    }

    /// A button's place, whether or not the card has room for it. A screenshot's editor, Pin, and Upload run down
    /// the leading side and Recognize Text and Trash down the trailing one; a recording's editor and Upload run down
    /// the leading side and Trash stands under More. Trash is never beside Close, and Upload is last on its side,
    /// the first to give way on a short card, since its badge and the menu have it too.
    public static func place(of extra: Extra, onRecording: Bool) -> Slot? {
        switch (extra, onRecording) {
        case (.annotate, _): Slot(side: .leading, row: 0)
        case (.pin, false): Slot(side: .leading, row: 1)
        case (.upload, false): Slot(side: .leading, row: 2)
        case (.recognizeText, false): Slot(side: .trailing, row: 0)
        case (.trash, false): Slot(side: .trailing, row: 1)
        case (.upload, true): Slot(side: .leading, row: 1)
        case (.trash, true): Slot(side: .trailing, row: 0)
        case (.pin, true), (.recognizeText, true): nil
        }
    }

    /// The room between the buttons of a column that holds its corner button and the places of `extras` on `side`: as
    /// much as runs them from the card's top inset to its bottom one (above `reserve`), so a column of three stands
    /// at the top, the middle, and the bottom; never less than `gap`.
    public static func spacing(on side: Side, for extras: [Extra], onRecording: Bool, height: CGFloat, reserve: CGFloat = 0) -> CGFloat {
        let rows = extras.compactMap { place(of: $0, onRecording: onRecording) }.filter { $0.side == side }.map(\.row)
        guard let last = rows.max() else { return gap }
        let places = CGFloat(last + 2)
        let room = height - inset * 2 - reserve - places * buttonSize
        return max(gap, (room / (places - 1)).rounded(.down))
    }

    /// The place of each of `extras` on a card `height` tall, or nil for one it has no room for. `leadingReserve` is
    /// the height the leading column keeps free at the bottom (a recording's length badge stands there).
    public static func slots(for extras: [Extra], onRecording: Bool, height: CGFloat, leadingReserve: CGFloat = 0) -> [Slot?] {
        let rows: [Side: Int] = [.leading: rows(height: height, reserve: leadingReserve), .trailing: rows(height: height)]
        return extras.map { extra in
            guard let slot = place(of: extra, onRecording: onRecording), slot.row < rows[slot.side] ?? 0 else { return nil }
            return slot
        }
    }

    /// The top of a slot's button, measured down from the card's top, with `spacing` between a column's buttons.
    public static func top(of slot: Slot, spacing: CGFloat = gap) -> CGFloat {
        inset + CGFloat(slot.row + 1) * (buttonSize + spacing)
    }

    /// The left of a slot's button in a card `width` wide.
    public static func left(of slot: Slot, width: CGFloat) -> CGFloat {
        slot.side == .leading ? inset : width - inset - buttonSize
    }
}
