import AppKit
import Foundation
import OMSCore
import OMSDesign
import QuartzCore
import QuickLookUI
import SwiftUI

/// The column of capture cards, newest at the bottom. Transparent; each card draws its own soft shadow,
/// so the view keeps a margin around the cards for it.
///
/// Not flipped: cards are placed from the bottom up, so they stay put on screen while the panel grows or
/// shrinks at the top.
final class CardStackView: NSView, NSPopoverDelegate {
    /// What a card's buttons, menu, or VoiceOver asked of its capture. The keys arrive apart (`onKey`): the card that
    /// has the keyboard is the owner's to know, and a command from a key gives the keyboard back where a click does not.
    var onCommand: ((CardCommand, QuickAccessItem) -> Void)?
    /// Direct Translate action for screenshot cards.
    var onTranslate: ((QuickAccessItem) -> Void)?
    var hasTranslate: (() -> Bool)?
    /// The file to hand to another app for a capture, dragged out or shared; nil when the copy Settings ask for could not
    /// be made, and then nothing goes.
    var fileToHandOver: ((QuickAccessItem) -> URL?)?
    var fileForDrag: ((QuickAccessItem) -> URL?)?
    /// The codes in a screenshot, looked for as its card is made, for its menu.
    var findCodes: ((QuickAccessItem) async -> [FoundCode])?
    /// What the menu offers for uploading, read each time a menu opens (see `UploadMenu`).
    var uploadMenu: () -> UploadMenu = { .hidden }
    var hasLink: ((QuickAccessItem) -> Bool)?
    var canDeleteFromStorage: ((QuickAccessItem) -> Bool)?
    /// The upload a capture has now, for a card made after it began (restored from Recently Closed).
    var currentUpload: ((QuickAccessItem) -> CardUpload?)?
    /// Why a copy of a capture could not be saved, for a card made after it failed.
    var currentFailure: ((QuickAccessItem) -> ExportFailure?)?
    var onCardCreated: ((CaptureCardView, QuickAccessItem) -> Void)?
    /// What can be done to a capture's picture now, read when a menu opens.
    var pictureOffer: (QuickAccessItem) -> PictureChangeOffer = { _ in .unsupported }
    /// How many cards the stack has.
    var cardCount: () -> Int = { 1 }
    var onSelectOverflow: ((UUID) -> Void)?
    /// A card is kept from closing (the pointer over it, its menu open, a drag out of it) or let go.
    var onHold: ((UUID, CardCountdown.Hold, Bool) -> Void)?
    /// A card was clicked: the keyboard goes to it.
    var onFocus: ((UUID) -> Void)?
    /// The pointer actively entered or left a card: gives the non-activating panel keyboard focus while hovered.
    var onPointerHover: ((UUID, Bool) -> Void)?
    /// A key of the table arrived while the panel has the keyboard; whether the stack's owner took it.
    var onKey: ((CardCommand) -> Bool)?

    /// How large the cards are, and which corner they stack in: the stack's owner sets them before each layout.
    var size = QuickAccessSize.medium
    var corner = QuickAccessCorner.bottomLeft
    var pointerLocation: () -> CGPoint = { NSEvent.mouseLocation }

    /// Quick Look for the card that has the keyboard.
    let quickLook = CardQuickLook()

    /// Room for each card's shadow to fade out completely: twice its blur plus its drop.
    static let margin: CGFloat = Theme.Shadow.radius * 2 + Theme.Shadow.drop
    static let gap: CGFloat = 12

    /// The panel's width for cards of `size`.
    static func width(for size: QuickAccessSize) -> CGFloat {
        size.cardWidth + margin * 2
    }

    private var cards: [UUID: CaptureCardView] = [:]
    private var generation = 0
    private let overflowHandle = OverflowStackHandle(frame: .zero)
    private var overflowItems: [QuickAccessItem] = []
    private var overflowPopover: NSPopover?
    private var oldestVisibleItemID: UUID?
    private var overflowPickerIsPresented = false
    private var overflowPickerHeldIDs: Set<UUID> = []

    /// The height a stack of `items` needs, margins included.
    static func height(for items: [QuickAccessItem], size: QuickAccessSize) -> CGFloat {
        let heights = items.map { CaptureCardView.preferredHeight(for: $0, size: size) }
        return heights.reduce(0, +) + CGFloat(max(heights.count - 1, 0)) * gap + margin * 2
    }

    /// Shows `items`, oldest at the top. Cards that stay glide to their new places, `entering` slides in
    /// from the screen edge, and cards no longer listed slide out. `completion` runs once the motion has
    /// ended, unless a newer call has started its own, so a shrinking panel can wait for the cards.
    func show(
        _ items: [QuickAccessItem], overflow: [QuickAccessItem] = [], entering: UUID?, completion: (() -> Void)? = nil
    ) {
        generation += 1
        let generation = generation
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.slide
        oldestVisibleItemID = items.first?.id
        let leaving = takeDepartingCards(keeping: Set(items.map(\.id)))

        // From the bottom up: the newest card is the last item. For top corners while shrinking,
        // offset the stack up to the panel's top edge so staying cards glide straight to their final
        // screen position before the panel shrinks from the bottom.
        let neededHeight = Self.height(for: items, size: size)
        let baseOffset = corner.isTop ? max(0, bounds.height - neededHeight) : 0
        var frames: [UUID: CGRect] = [:]
        var y = Self.margin + baseOffset
        for item in items.reversed() {
            let height = CaptureCardView.preferredHeight(for: item, size: size)
            frames[item.id] = CGRect(x: Self.margin, y: y, width: size.cardWidth, height: height)
            y += height + Self.gap
        }

        var staying: [(CaptureCardView, CGRect)] = []
        for item in items {
            guard let frame = frames[item.id] else { continue }
            if let card = cards[item.id] {
                card.size = size
                card.slidesFromLeft = corner.slidesFromLeft
                card.item = item
                if card.frame != frame { staying.append((card, frame)) }
            } else {
                let card = makeCard(for: item)
                card.slidesFromLeft = corner.slidesFromLeft
                card.frame = frame
                if item.id == entering { card.slideIn(fromLeft: corner.slidesFromLeft) }
            }
        }

        updateOverflow(overflow)

        // Cards leave toward the edge they came from.
        let departure: CGFloat = corner.slidesFromLeft ? -40 : 40
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (card, frame) in staying {
                card.animator().frame = frame
            }
            for card in leaving {
                card.animator().alphaValue = 0
                card.animator().setFrameOrigin(CGPoint(x: card.frame.minX + departure, y: card.frame.minY))
            }
        }
        Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            leaving.forEach { $0.removeFromSuperview() }
            guard let self, generation == self.generation else { return }
            completion?()
            self.updatePointerHover()
        }
    }

    private func takeDepartingCards(keeping ids: Set<UUID>) -> [CaptureCardView] {
        let leaving = cards.values.filter { !ids.contains($0.item.id) }
        for card in leaving {
            card.beginDeparture()
            cards[card.item.id] = nil
        }
        return leaving
    }

    /// Shifts every card view vertically without animation to compensate when a top-anchored panel
    /// changes height and moves its bottom-left origin on screen.
    func shiftCards(byY deltaY: CGFloat) {
        if deltaY != 0 {
            for card in cards.values {
                var frame = card.frame
                frame.origin.y += deltaY
                card.frame = frame
            }
        }
        layoutOverflowHandle()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutOverflowHandle()
    }

    func showCopied(_ id: UUID) {
        cards[id]?.showCopied()
    }

    func showTextCopy(_ copy: TextCopy, on id: UUID) {
        cards[id]?.showTextCopy(copy)
    }

    func previewHover(_ id: UUID) {
        cards[id]?.setHovering(true)
    }

    /// Hovers the card under the pointer, and no other, after the cards have moved: AppKit sends nothing to a card
    /// that comes in under a pointer at rest, or one that glides out from under it, until the pointer moves.
    func updatePointerHover() {
        let pointer = pointerLocation()
        for (id, card) in cards {
            let hovering = window?.isVisible == true && screenFrame(ofCard: id)?.contains(pointer) == true
            card.setHovering(hovering)
            if hovering, id == oldestVisibleItemID, !overflowItems.isEmpty, !card.isTrashing {
                card.onPhotoHover?()
            }
        }
    }

    func markSaved(_ id: UUID, at url: URL) {
        cards[id]?.item.savedURL = url
        cards[id]?.showSaved()
    }

    func markUnsaved(_ id: UUID) {
        cards[id]?.item.savedURL = nil
        cards[id]?.showUnsaved()
    }

    #if DEBUG
    func debugShare(of id: UUID) { cards[id]?.debugShare() }

    func debugShowMenu(of id: UUID, whileOpen: @escaping @MainActor ([String]) async -> Void) {
        cards[id]?.debugShowMenu(whileOpen: whileOpen)
    }
    #endif

    func setUpload(_ upload: CardUpload?, for id: UUID) {
        cards[id]?.upload = upload
    }

    /// Has a card say why a copy of its capture could not be saved, or stop saying it.
    func setFailure(_ failure: ExportFailure?, for id: UUID) {
        cards[id]?.failure = failure
    }

    func setCountdown(_ state: (remaining: TimeInterval, interval: TimeInterval)?, for id: UUID) {
        cards[id]?.setCountdown(state)
    }

    func setCountdownDisplay(_ display: CaptureCardView.CountdownDisplay?, for id: UUID) {
        cards[id]?.setCountdownDisplay(display)
    }

    /// Shades a card moved to the Trash under "Moved to Trash" and Undo while it waits to go, or brings it back.
    func setTrashing(_ trashing: Bool, for id: UUID) {
        cards[id]?.isTrashing = trashing
        if !trashing { updatePointerHover() }
    }

    /// Rings the card that has the keyboard, and no other.
    func select(_ id: UUID?) {
        for (cardID, card) in cards { card.isSelected = cardID == id }
    }

    // MARK: Keys

    /// The stack takes the keys the panel is given: the first responder of a panel that was clicked or asked
    /// for, so the keys of the table (`CardKeys`) reach it.
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if !handle(event) { super.keyDown(with: event) }
    }

    /// An accessory app's menu bar is not there to route ⌘ keys, so the cards answer their own.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let key = Self.key(of: event),
              let command = CardKeys.command(for: key, modifiers: Self.modifiers(of: event)) else { return false }
        return onKey?(command) ?? false
    }

    private static func key(of event: NSEvent) -> CardKeys.Key? {
        switch event.keyCode {
        case 53: .escape
        case 51, 117: .delete
        case 49: .space
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: event.charactersIgnoringModifiers?.lowercased().first.map(CardKeys.Key.character)
        }
    }

    private static func modifiers(of event: NSEvent) -> CardKeys.Modifiers {
        var modifiers: CardKeys.Modifiers = []
        let flags = event.modifierFlags
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return modifiers
    }

    // MARK: Quick Look

    /// The preview panel asks the key window's responders for a controller; the stack is the one.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { quickLook.wantsPanelControl }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook.beginControl(of: panel) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { quickLook.endControl(of: panel) }
    }

    /// Where a card is on screen, for what is shown beside it.
    func screenFrame(ofCard id: UUID) -> CGRect? {
        guard let card = cards[id], let window else { return nil }
        return window.convertToScreen(card.convert(card.bounds, to: nil))
    }

    /// Shows a capture's new picture on its card.
    func replace(_ item: QuickAccessItem) {
        cards[item.id]?.item = item
    }

    func updateOverflow(_ items: [QuickAccessItem]) {
        overflowItems = items
        if overflowHandle.superview == nil { addSubview(overflowHandle) }
        overflowHandle.count = items.count
        overflowHandle.isHidden = items.isEmpty
        overflowHandle.onHover = { [weak self] in
            guard let self else { return }
            showOverflowPicker(from: overflowHandle)
        }
        layoutOverflowHandle()
        if items.isEmpty {
            closeOverflowPicker()
        } else if overflowPickerIsPresented {
            updateOverflowPicker()
            updateOverflowPickerHolds()
        }
    }

    func closeOverflowPicker() {
        overflowPopover?.performClose(nil)
        setOverflowPickerPresented(false)
    }

    func popoverWillShow(_ notification: Notification) {
        setOverflowPickerPresented(true)
    }

    func popoverWillClose(_ notification: Notification) {
        setOverflowPickerPresented(false)
    }

    func popoverDidClose(_ notification: Notification) {
        setOverflowPickerPresented(false)
        (notification.object as? NSPopover)?.contentViewController = nil
    }

    private func makeCard(for item: QuickAccessItem) -> CaptureCardView {
        let card = CaptureCardView(item: item, size: size)
        card.onCommand = { [weak self, weak card] command in card.map { self?.onCommand?(command, $0.item) } }
        card.hasTranslate = { [weak self] in self?.hasTranslate?() ?? false }
        card.onTranslate = { [weak self, weak card] in card.map { self?.onTranslate?($0.item) } }
        card.pictureOffer = { [weak self, weak card] in card.flatMap { self?.pictureOffer($0.item) } ?? .unsupported }
        card.cardCount = { [weak self] in self?.cardCount() ?? 1 }
        card.onHold = { [weak self, weak card] hold, on in card.map { self?.onHold?($0.item.id, hold, on) } }
        card.onFocus = { [weak self, weak card] in card.map { self?.onFocus?($0.item.id) } }
        card.onPointerHover = { [weak self, weak card] hovering in card.map { self?.onPointerHover?($0.item.id, hovering) } }
        card.onPhotoHover = { [weak self, weak card] in
            guard let self, let card, !overflowItems.isEmpty, card.item.id == oldestVisibleItemID else { return }
            showOverflowPicker(from: card)
        }
        card.fileToHandOver = { [weak self, weak card] in
            guard let card else { return nil }
            guard let fileToHandOver = self?.fileToHandOver else { return card.item.fileURL }
            return fileToHandOver(card.item)
        }
        card.fileForDrag = { [weak self, weak card] in
            guard let card else { return nil }
            return self?.fileForDrag?(card.item)
        }
        card.uploadMenu = { [weak self] in self?.uploadMenu() ?? .hidden }
        card.hasLink = { [weak self, weak card] in card.flatMap { self?.hasLink?($0.item) } ?? false }
        card.canDeleteFromStorage = { [weak self, weak card] in card.flatMap { self?.canDeleteFromStorage?($0.item) } ?? false }
        card.upload = currentUpload?(item)
        card.failure = currentFailure?(item)
        onCardCreated?(card, item)
        if item.kind == .screenshot, let findCodes { card.lookForCodes { await findCodes(item) } }
        addSubview(card)
        cards[item.id] = card
        return card
    }

    private func layoutOverflowHandle() {
        overflowHandle.frame = CGRect(x: Self.margin, y: max(0, bounds.height - 20), width: 44, height: 20)
    }

    private func showOverflowPicker(from anchor: NSView) {
        guard !overflowItems.isEmpty, anchor.window?.isVisible == true else { return }
        let picker = makeOverflowPicker()
        let popover = overflowPopover ?? NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        if let hosting = popover.contentViewController as? NSHostingController<OverflowCapturePicker> {
            hosting.rootView = picker
            hosting.preferredContentSize = Self.overflowPickerSize(for: overflowItems.count)
        } else {
            let hosting = NSHostingController(rootView: picker)
            hosting.preferredContentSize = Self.overflowPickerSize(for: overflowItems.count)
            popover.contentViewController = hosting
        }
        overflowPopover = popover
        if !popover.isShown { popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX) }
    }

    private func updateOverflowPicker() {
        guard let hosting = overflowPopover?.contentViewController as? NSHostingController<OverflowCapturePicker> else { return }
        hosting.rootView = makeOverflowPicker()
        hosting.preferredContentSize = Self.overflowPickerSize(for: overflowItems.count)
    }

    private func makeOverflowPicker() -> OverflowCapturePicker {
        OverflowCapturePicker(items: Array(overflowItems.reversed())) { [weak self] id in
            guard let self else { return }
            closeOverflowPicker()
            onSelectOverflow?(id)
        }
    }

    private func setOverflowPickerPresented(_ presented: Bool) {
        overflowPickerIsPresented = presented
        updateOverflowPickerHolds()
    }

    private func updateOverflowPickerHolds() {
        let heldIDs = overflowPickerIsPresented
            ? Set(overflowItems.map(\.id)).union(cards.values.lazy.filter { !$0.isTrashing }.map { $0.item.id })
            : []
        for id in overflowPickerHeldIDs.subtracting(heldIDs) { onHold?(id, .overflowPicker, false) }
        for id in heldIDs.subtracting(overflowPickerHeldIDs) { onHold?(id, .overflowPicker, true) }
        overflowPickerHeldIDs = heldIDs
    }

    private static func overflowPickerSize(for count: Int) -> NSSize {
        NSSize(width: 260, height: min(CGFloat(count) * 64 + 16, 360))
    }
}

private struct OverflowCapturePicker: View {
    let items: [QuickAccessItem]
    let select: (UUID) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                ForEach(items) { item in
                    Button { select(item.id) } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSImage(cgImage: item.thumbnail, size: NSSize(width: 64, height: 48)))
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 56, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card / 2))
                            Text(verbatim: item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 13))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: item.createdAt.formatted(date: .long, time: .shortened)))
                }
            }
            .padding(8)
        }
        .frame(width: 260, height: min(CGFloat(items.count) * 64 + 16, 360))
    }
}

final class OverflowStackHandle: NSView {
    var count = 0 { didSet { needsDisplay = true; setAccessibilityValue("\(count)") } }
    var onHover: (() -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isHovering = false { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Quick Access", bundle: .module))
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let trackingArea = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
        )
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        onHover?()
    }

    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func mouseDown(with event: NSEvent) { onHover?() }

    override func accessibilityPerformPress() -> Bool {
        onHover?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let foreground = BadgeMaterial.apply(to: layer, in: self)
        layer?.cornerRadius = bounds.height / 2
        if isHovering {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = 1
        }
        let symbol = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold).applying(.init(paletteColors: [foreground])))
        symbol?.draw(in: CGRect(x: 4, y: 2, width: 16, height: 16))
        let text = (count > 99 ? "99+" : "\(count)") as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: foreground,
        ]
        let textSize = text.size(withAttributes: attributes)
        text.draw(at: CGPoint(x: bounds.maxX - textSize.width - 5, y: (bounds.height - textSize.height) / 2), withAttributes: attributes)
    }
}
