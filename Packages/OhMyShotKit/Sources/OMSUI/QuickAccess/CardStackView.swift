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

    /// A card's inner edge is being dragged: the stack's owner resizes every card.
    var onResizeCards: ((CaptureCardView.GesturePhase) -> Void)?
    /// A card is being dragged with Option held: the stack's owner moves the panel.
    var onMoveStack: ((CaptureCardView.GesturePhase) -> Void)?
    /// The pointer entered or left the stack's panel bounds (including the peeking tab while tucked at the edge).
    var onEdgeHoverChange: ((Bool) -> Void)?
    /// The peeking tab was clicked while tucked at the screen edge.
    var onEdgeRevealClick: (() -> Void)?
    /// Off while the cards follow a resize: they take each size at once instead of gliding to it.
    var animatesLayout = true
    /// True while the stack is auto-hidden against the screen edge, leaving a narrow peeking tab.
    var isTuckedAtEdge = false {
        didSet {
            guard isTuckedAtEdge != oldValue else { return }
            if isTuckedAtEdge {
                closeOverflowPicker()
                for card in cards.values { card.setHovering(false) }
            }
        }
    }
    var isOverflowPickerPresented: Bool { overflowPickerIsPresented }

    /// How large the cards are, and which corner they stack in: the stack's owner sets them before each layout.
    var size = QuickAccessSize.medium
    var corner = QuickAccessCorner.bottomLeft
    /// Whether a card's Delete erases its capture at once (Settings › General › Deleting): every card says which.
    var deletesImmediately = false {
        didSet {
            guard deletesImmediately != oldValue else { return }
            for card in cards.values { card.deletesImmediately = deletesImmediately }
        }
    }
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
    private var edgeTuckOffsetX: CGFloat = 0
    private var stackTrackingArea: NSTrackingArea?
    private let overflowHandle = OverflowStackHandle(frame: .zero)
    private var overflowItems: [QuickAccessItem] = []
    private var overflowPopover: NSPopover?
    private var oldestVisibleItemID: UUID?
    private var overflowPickerIsPresented = false
    private var overflowPickerHeldIDs: Set<UUID> = []
    /// The list waiting to open while the pointer rests on the oldest card.
    private var pendingOverflowPicker: Task<Void, Never>?
    /// Closes the list once the pointer has left it, the count, and the oldest card.
    private var overflowPickerWatch: Task<Void, Never>?
    private var clicksElsewhere: Any?

    /// How long the pointer rests on the oldest card before the list opens, so passing over it opens nothing.
    static let overflowHoverDelay: Duration = .milliseconds(350)
    /// How long the pointer may be away from the list, the count, and the oldest card before the list closes.
    static let overflowLeaveDelay: Duration = .milliseconds(350)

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
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !animatesLayout ? 0 : Theme.Motion.slide
        oldestVisibleItemID = items.first?.id
        let wasFolded = Set(overflowItems.map(\.id))
        let folding = Set(overflow.map(\.id))
        let leaving = takeDepartingCards(keeping: Set(items.map(\.id)))
        let tucking = leaving.filter { folding.contains($0.item.id) }

        // From the bottom up: the newest card is the last item. For top corners while shrinking,
        // offset the stack up to the panel's top edge so staying cards glide straight to their final
        // screen position before the panel shrinks from the bottom.
        let neededHeight = Self.height(for: items, size: size)
        let baseOffset = corner.isTop ? max(0, bounds.height - neededHeight) : 0
        var frames: [UUID: CGRect] = [:]
        var y = Self.margin + baseOffset
        for item in items.reversed() {
            let height = CaptureCardView.preferredHeight(for: item, size: size)
            frames[item.id] = CGRect(x: Self.margin + edgeTuckOffsetX, y: y, width: size.cardWidth, height: height)
            y += height + Self.gap
        }

        var staying: [(CaptureCardView, CGRect)] = []
        var unfolding: [CaptureCardView] = []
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
                if item.id == entering {
                    card.slideIn(fromLeft: corner.slidesFromLeft)
                } else if wasFolded.contains(item.id) {
                    unfolding.append(card)
                }
            }
        }

        updateOverflow(overflow)
        // A card going into the folded stack rises into it as it fades; one coming out of it comes down from it.
        if duration > 0 {
            for card in tucking { Self.fold(card, in: true, duration: duration) }
            for card in unfolding {
                card.alphaValue = 0
                Self.fold(card, in: false, duration: duration)
            }
        }

        // Cards that close leave toward the edge they came from.
        let departure: CGFloat = corner.slidesFromLeft ? -40 : 40
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (card, frame) in staying {
                card.animator().frame = frame
            }
            for card in unfolding {
                card.animator().alphaValue = 1
            }
            for card in leaving {
                card.animator().alphaValue = 0
                if !tucking.contains(card) {
                    card.animator().setFrameOrigin(CGPoint(x: card.frame.minX + departure, y: card.frame.minY))
                }
            }
            if let oldest = items.first.flatMap({ frames[$0.id] }) {
                let header = Self.overflowHandleFrame(above: oldest)
                if overflowHandle.alphaValue == 0 || overflowHandle.isHidden {
                    overflowHandle.frame = header
                } else {
                    overflowHandle.animator().frame = header
                }
            }
        }
        if overflowPickerIsPresented { overflowPopover?.positioningRect = overflowPickerAnchor }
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
        guard deltaY != 0 else { return }
        for view in cards.values.map({ $0 as NSView }) + [overflowHandle] {
            var frame = view.frame
            frame.origin.y += deltaY
            view.frame = frame
        }
    }

    /// Horizontally offsets every card view and the overflow handle for screen-edge auto-hide, clipping cleanly to
    /// the stack's bounds so nothing spills onto neighboring displays.
    func setEdgeTuckOffset(_ targetX: CGFloat, clipped: Bool, animated: Bool, duration: TimeInterval = Theme.Motion.slide) {
        wantsLayer = true
        clipsToBounds = clipped
        let deltaX = targetX - edgeTuckOffsetX
        edgeTuckOffsetX = targetX
        guard abs(deltaX) > 0.01 else { return }
        let effectiveDuration = (animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? duration : 0
        let views = cards.values.map { $0 as NSView } + [overflowHandle]
        if effectiveDuration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = effectiveDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                for view in views {
                    var frame = view.frame
                    frame.origin.x += deltaX
                    view.animator().frame = frame
                }
            }
        } else {
            for view in views {
                var frame = view.frame
                frame.origin.x += deltaX
                view.frame = frame
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let stackTrackingArea { removeTrackingArea(stackTrackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        stackTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onEdgeHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onEdgeHoverChange?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if isTuckedAtEdge {
            onEdgeRevealClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if isTuckedAtEdge {
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }
        return super.hitTest(point)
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
        if isTuckedAtEdge {
            for card in cards.values { card.setHovering(false) }
            return
        }
        let pointer = pointerLocation()
        for (id, card) in cards {
            let hovering = window?.isVisible == true && screenFrame(ofCard: id)?.contains(pointer) == true
            card.setHovering(hovering)
            if hovering, id == oldestVisibleItemID, !overflowItems.isEmpty, !card.isTrashing {
                openOverflowPickerAfterRest(on: id)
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

    func debugOpenOverflowPicker() { showOverflowPicker() }

    /// The tracking options of the views in the open list that follow the pointer, for checking that they answer while
    /// another app is in front.
    var debugOverflowPickerTracking: [String] {
        func walk(_ view: NSView) -> [String] {
            view.trackingAreas.map { "\(type(of: view)) \($0.options.rawValue) activeAlways=\($0.options.contains(.activeAlways))" }
                + view.subviews.flatMap(walk)
        }
        return overflowPopover?.contentViewController.map { walk($0.view) } ?? []
    }

    /// Chooses the folded capture at `index` (0 is the newest) as its row in the list does.
    func debugChooseOverflow(at index: Int) -> Bool {
        let folded = Array(overflowItems.reversed())
        guard folded.indices.contains(index) else { return false }
        closeOverflowPicker()
        onSelectOverflow?(folded[index].id)
        return true
    }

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
        if overflowPickerIsPresented, event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            closeOverflowPicker()
            return true
        }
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
        if overflowHandle.superview == nil {
            // Behind every card: its sheets peek out from behind the oldest one.
            addSubview(overflowHandle, positioned: .below, relativeTo: nil)
            overflowHandle.onHover = { [weak self] in self?.showOverflowPicker() }
        }
        if overflowHandle.isHidden, let oldest = oldestVisibleItemID.flatMap({ cards[$0] }) {
            overflowHandle.frame = Self.overflowHandleFrame(above: oldest.frame)
        }
        overflowHandle.show(count: items.count)
        if items.isEmpty {
            closeOverflowPicker()
        } else if overflowPickerIsPresented {
            updateOverflowPicker()
            updateOverflowPickerHolds()
        }
    }

    func closeOverflowPicker() {
        pendingOverflowPicker?.cancel()
        pendingOverflowPicker = nil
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
        card.deletesImmediately = deletesImmediately
        card.onCommand = { [weak self, weak card] command in card.map { self?.onCommand?(command, $0.item) } }
        card.hasTranslate = { [weak self] in self?.hasTranslate?() ?? false }
        card.onTranslate = { [weak self, weak card] in card.map { self?.onTranslate?($0.item) } }
        card.pictureOffer = { [weak self, weak card] in card.flatMap { self?.pictureOffer($0.item) } ?? .unsupported }
        card.cardCount = { [weak self] in self?.cardCount() ?? 1 }
        card.onHold = { [weak self, weak card] hold, on in card.map { self?.onHold?($0.item.id, hold, on) } }
        card.onFocus = { [weak self, weak card] in card.map { self?.onFocus?($0.item.id) } }
        card.onResize = { [weak self] phase in self?.onResizeCards?(phase) }
        card.onMoveStack = { [weak self] phase in self?.onMoveStack?(phase) }
        card.onPointerHover = { [weak self, weak card] hovering in card.map { self?.onPointerHover?($0.item.id, hovering) } }
        card.onPhotoHover = { [weak self, weak card] in
            guard let self, let card else { return }
            openOverflowPickerAfterRest(on: card.item.id)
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

    /// Where the count and its sheets stand: from behind the top of the oldest card up to the top of the stack.
    private static func overflowHandleFrame(above card: CGRect) -> CGRect {
        CGRect(x: card.minX, y: card.maxY - OverflowStackHandle.overlap, width: card.width, height: OverflowStackHandle.overlap + margin)
    }

    /// The oldest card with the count above it: the list opens beside them, toward the middle of the screen, and stays
    /// clear of the cards.
    private var overflowPickerAnchor: CGRect {
        let handle = overflowHandle.frame
        let card = oldestVisibleItemID.flatMap { cards[$0]?.frame } ?? handle
        return card.union(CGRect(x: handle.minX, y: handle.minY + OverflowStackHandle.overlap, width: handle.width, height: handle.height - OverflowStackHandle.overlap))
    }

    /// Opens the list once the pointer has rested on the oldest card for a moment and is still there.
    private func openOverflowPickerAfterRest(on id: UUID) {
        guard id == oldestVisibleItemID, !overflowItems.isEmpty, !overflowPickerIsPresented, pendingOverflowPicker == nil else { return }
        pendingOverflowPicker = Task { [weak self] in
            try? await Task.sleep(for: Self.overflowHoverDelay)
            guard let self, !Task.isCancelled else { return }
            pendingOverflowPicker = nil
            guard id == oldestVisibleItemID, cards[id]?.isTrashing == false,
                  screenFrame(ofCard: id)?.contains(pointerLocation()) == true else { return }
            showOverflowPicker()
        }
    }

    private func showOverflowPicker() {
        pendingOverflowPicker?.cancel()
        pendingOverflowPicker = nil
        guard !overflowItems.isEmpty, window?.isVisible == true else { return }
        let picker = makeOverflowPicker()
        let popover = overflowPopover ?? NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        if let hosting = popover.contentViewController as? NSHostingController<OverflowCapturePicker> {
            hosting.rootView = picker
            hosting.preferredContentSize = OverflowCapturePicker.size(for: overflowItems.count)
        } else {
            let hosting = NSHostingController(rootView: picker)
            hosting.preferredContentSize = OverflowCapturePicker.size(for: overflowItems.count)
            popover.contentViewController = hosting
        }
        overflowPopover = popover
        guard !popover.isShown else { return }
        popover.show(relativeTo: overflowPickerAnchor, of: self, preferredEdge: corner.slidesFromLeft ? .maxX : .minX)
    }

    private func updateOverflowPicker() {
        guard let hosting = overflowPopover?.contentViewController as? NSHostingController<OverflowCapturePicker> else { return }
        hosting.rootView = makeOverflowPicker()
        hosting.preferredContentSize = OverflowCapturePicker.size(for: overflowItems.count)
    }

    private func makeOverflowPicker() -> OverflowCapturePicker {
        OverflowCapturePicker(
            items: Array(overflowItems.reversed()),
            select: { [weak self] id in
                guard let self else { return }
                closeOverflowPicker()
                onSelectOverflow?(id)
            },
            close: { [weak self] item in self?.onCommand?(.close, item) }
        )
    }

    private func setOverflowPickerPresented(_ presented: Bool) {
        overflowPickerIsPresented = presented
        updateOverflowPickerHolds()
        overflowPickerWatch?.cancel()
        overflowPickerWatch = nil
        if let clicksElsewhere { NSEvent.removeMonitor(clicksElsewhere) }
        clicksElsewhere = nil
        guard presented else { return }
        // Another app's window is clicked without this app being in front, which a transient popover does not notice.
        clicksElsewhere = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeOverflowPicker() }
        }
        overflowPickerWatch = Task { [weak self] in await self?.closeOverflowPickerWhenLeft() }
    }

    /// Opened by the pointer, the list closes a moment after the pointer leaves it, the count, and the oldest card.
    /// Opened with VoiceOver, the pointer was never there, and it stays until something else closes it.
    private func closeOverflowPickerWhenLeft() async {
        var wasThere = false
        var leftAt: ContinuousClock.Instant?
        while overflowPickerIsPresented, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            guard overflowPickerIsPresented, !Task.isCancelled else { return }
            if pointerIsNearOverflowPicker {
                wasThere = true
                leftAt = nil
            } else if wasThere {
                let since = leftAt ?? .now
                leftAt = since
                if ContinuousClock.now - since >= Self.overflowLeaveDelay { return closeOverflowPicker() }
            }
        }
    }

    private var pointerIsNearOverflowPicker: Bool {
        guard let window else { return false }
        let pointer = pointerLocation()
        let near = window.convertToScreen(convert(overflowPickerAnchor, to: nil)).insetBy(dx: -4, dy: -4)
        let list = overflowPopover?.contentViewController?.view.window?.frame.insetBy(dx: -8, dy: -8)
        return near.contains(pointer) || list?.contains(pointer) == true
    }

    private func updateOverflowPickerHolds() {
        let heldIDs = overflowPickerIsPresented
            ? Set(overflowItems.map(\.id)).union(cards.values.lazy.filter { !$0.isTrashing }.map { $0.item.id })
            : []
        for id in overflowPickerHeldIDs.subtracting(heldIDs) { onHold?(id, .overflowPicker, false) }
        for id in heldIDs.subtracting(overflowPickerHeldIDs) { onHold?(id, .overflowPicker, true) }
        overflowPickerHeldIDs = heldIDs
    }

    /// A card going into the folded stack (`in`) shrinks toward the middle of its top edge and rises into the sheets;
    /// one coming out of it does the reverse. Its fading is the caller's, along with the other cards' motion.
    private static func fold(_ card: CaptureCardView, in folding: Bool, duration: TimeInterval) {
        guard let layer = card.layer else { return }
        let scale: CGFloat = 0.88, rise: CGFloat = 8
        // A transform turns about the layer's anchor point; this one keeps the middle of the top edge on its way up.
        let size = layer.bounds.size, anchor = layer.anchorPoint
        let top = CGPoint(x: size.width * (0.5 - anchor.x), y: size.height * (1 - anchor.y))
        var folded = CATransform3DMakeTranslation(top.x * (1 - scale), top.y * (1 - scale) + rise, 0)
        folded = CATransform3DScale(folded, scale, scale, 1)
        let motion = CABasicAnimation(keyPath: "transform")
        motion.fromValue = folding ? CATransform3DIdentity : folded
        motion.toValue = folding ? folded : CATransform3DIdentity
        motion.duration = duration
        motion.timingFunction = CAMediaTimingFunction(name: .easeOut)
        if folding {
            motion.fillMode = .forwards
            motion.isRemovedOnCompletion = false
        }
        layer.add(motion, forKey: "fold")
    }
}

/// The folded captures, newest first, in a popover beside the column. Choosing one brings it back into the column;
/// the mark on a row's end closes it as its card's Close does.
private struct OverflowCapturePicker: View {
    let items: [QuickAccessItem]
    let select: (UUID) -> Void
    let close: (QuickAccessItem) -> Void

    private static let width: CGFloat = 280
    private static let header: CGFloat = 36
    private static let row: CGFloat = 52
    private static let spacing: CGFloat = 2
    private static let inset: CGFloat = 6
    private static let tallest: CGFloat = 392

    static func size(for count: Int) -> NSSize {
        let rows = CGFloat(count) * row + CGFloat(max(count - 1, 0)) * spacing
        return NSSize(width: width, height: min(header + rows + inset, tallest))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("More Captures", bundle: .module)
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Text(verbatim: "\(items.count)")
                    .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            }
            .padding(.horizontal, 12)
            .frame(height: Self.header)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(spacing: Self.spacing) {
                    ForEach(items) { item in
                        OverflowCaptureRow(item: item, select: { select(item.id) }, close: { close(item) })
                    }
                }
                .padding([.horizontal, .bottom], Self.inset)
            }
        }
        .frame(width: Self.size(for: items.count).width, height: Self.size(for: items.count).height)
    }
}

/// A folded capture: its picture, when it was taken, and its size or length, as its card would show them.
private struct OverflowCaptureRow: View {
    let item: QuickAccessItem
    let select: () -> Void
    let close: () -> Void
    @State private var isHovering = false

    private var time: String {
        Calendar.current.isDateInToday(item.createdAt)
            ? item.createdAt.formatted(date: .omitted, time: .shortened)
            : item.createdAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 10) {
                Image(decorative: item.thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: time)
                        .font(.system(size: 13, weight: .medium))
                    // The rounded face with fixed-width figures readings use. The secondary ink is the plain label
                    // color: the popover glass draws `.secondary` darker than the time above it in light mode.
                    detail
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
                .lineLimit(1)
                Spacer(minLength: 28)
            }
            .padding(6)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .background(.primary.opacity(isHovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            Button(action: close) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(Text("Close", bundle: .module))
            .padding(.trailing, 6)
            .opacity(isHovering ? 1 : 0)
            .accessibilityHidden(true)
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: Theme.Motion.fade)) { isHovering = hovering }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: CaptureCardView.spokenLabel(for: item)))
        .accessibilityValue(Text(verbatim: time))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, select)
        .accessibilityAction(named: Text("Close", bundle: .module), close)
    }

    @ViewBuilder private var detail: some View {
        if item.kind == .recording, let title = CaptureCardView.durationTitle(for: item) {
            Label { Text(verbatim: title) } icon: { Image(systemName: "play.fill").imageScale(.small) }
                .labelStyle(.titleAndIcon)
        } else {
            Text(verbatim: "\(item.pixelWidth) × \(item.pixelHeight)")
        }
    }
}

/// The captures folded away above the column: one or two sheets peeking out from behind the oldest card, as if more
/// cards were stacked there, and a capsule with how many there are. Hovering or pressing it opens their list.
final class OverflowStackHandle: NSView {
    /// How far the view reaches down behind the oldest card, where the sheets are cut off.
    static let overlap: CGFloat = 20
    /// How far each sheet peeks out above the card, front one first.
    private static let peeks: [CGFloat] = [5, 10]
    private static let capsuleHeight: CGFloat = 20

    private(set) var count = 0
    var onHover: (() -> Void)?
    /// The sheets, cut off at the top of the oldest card: below it they would show while that card fades or moves.
    private let sheetStack = CALayer()
    private let sheets = [CALayer(), CALayer()]
    private let capsule = OverflowCountCapsule()
    private var trackingArea: NSTrackingArea?
    private var showing = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        sheetStack.masksToBounds = true
        sheetStack.addSublayer(sheets[1])
        sheetStack.addSublayer(sheets[0])
        layer?.insertSublayer(sheetStack, at: 0)
        addSubview(capsule)
        isHidden = true
        alphaValue = 0
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "More Captures", bundle: .module))
        applyAppearance()
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    /// Shows how many captures are folded, fading in with the first and out with the last; one more gives the count a
    /// nudge as the card goes in.
    func show(count newCount: Int) {
        let oldCount = count
        count = newCount
        capsule.text = newCount > 99 ? "99+" : "+\(newCount)"
        setAccessibilityValue("\(newCount)")
        for (index, sheet) in sheets.enumerated() { sheet.isHidden = newCount <= index }
        needsLayout = true
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.slide
        showing += 1
        let generation = showing
        if newCount > 0, isHidden || alphaValue < 1, oldCount == 0 {
            isHidden = false
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                animator().alphaValue = 1
            }
        } else if newCount == 0, !isHidden {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                animator().alphaValue = 0
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, generation == self.showing else { return }
                    self.isHidden = true
                }
            }
        } else if newCount > oldCount, duration > 0 {
            capsule.nudge(after: duration * 0.6)
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sheetStack.frame = CGRect(x: 0, y: Self.overlap, width: bounds.width, height: max(0, bounds.height - Self.overlap))
        for (index, sheet) in sheets.enumerated() {
            let inset = CGFloat(index + 1) * 8
            sheet.frame = CGRect(x: inset, y: -Self.overlap, width: max(0, bounds.width - inset * 2), height: Self.overlap + Self.peeks[index])
            sheet.shadowPath = CGPath(roundedRect: sheet.bounds, cornerWidth: Theme.Radius.card, cornerHeight: Theme.Radius.card, transform: nil)
        }
        CATransaction.commit()
        let width = max(capsule.intrinsicContentSize.width, 34)
        capsule.frame = CGRect(
            x: ((bounds.width - width) / 2).rounded(), y: Self.overlap + Self.peeks[1] + 1, width: width, height: Self.capsuleHeight
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // Only above the oldest card: the part behind it is the card's.
        let above = CGRect(x: 0, y: Self.overlap, width: bounds.width, height: max(0, bounds.height - Self.overlap))
        let trackingArea = NSTrackingArea(rect: above, options: [.mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(trackingArea)
        self.trackingArea = trackingArea
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0 else { return nil }
        let local = convert(point, from: superview)
        return local.y >= Self.overlap && bounds.contains(local) ? self : nil
    }

    override func mouseEntered(with event: NSEvent) {
        capsule.isHighlighted = true
        onHover?()
    }

    override func mouseExited(with event: NSEvent) { capsule.isHighlighted = false }

    override func mouseDown(with event: NSEvent) { onHover?() }

    override func accessibilityPerformPress() -> Bool {
        onHover?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    private func applyAppearance() {
        let dark = effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, sheet) in sheets.enumerated() {
            sheet.backgroundColor = Theme.Material.cardFill(dark: dark)
            sheet.borderColor = Theme.Material.edge(dark: dark, contrast: contrast)
            sheet.borderWidth = Theme.Material.edgeWidth(contrast: contrast)
            sheet.cornerRadius = Theme.Radius.card
            sheet.cornerCurve = .continuous
            // The farther sheet a shade darker, as if in the shadow of the nearer one.
            sheet.opacity = index == 0 ? 1 : (dark ? 0.75 : 0.85)
            sheet.shadowColor = .black
            sheet.shadowOpacity = dark ? 0.3 : 0.12
            sheet.shadowRadius = 2
            sheet.shadowOffset = CGSize(width: 0, height: -1)
        }
        CATransaction.commit()
        capsule.needsDisplay = true
    }
}

/// The count of folded captures, in the capsule cards use for their readings.
private final class OverflowCountCapsule: NSView {
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    var isHighlighted = false { didSet { needsDisplay = true } }

    private static let font = Theme.Typeface.reading(size: 11, weight: .semibold)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 3
        layer?.shadowOffset = CGSize(width: 0, height: -1)
    }

    required init?(coder: NSCoder) { super.init(coder: coder) }

    override var intrinsicContentSize: NSSize {
        let size = (text as NSString).size(withAttributes: [.font: Self.font])
        return NSSize(width: ceil(size.width) + 16, height: 20)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// A quick swell and settle, timed to when a card has gone in.
    func nudge(after delay: TimeInterval) {
        guard let layer else { return }
        let swell = CAKeyframeAnimation(keyPath: "transform.scale")
        swell.values = [1, 1.18, 1]
        swell.keyTimes = [0, 0.4, 1]
        swell.duration = 0.28
        swell.beginTime = CACurrentMediaTime() + delay
        swell.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(swell, forKey: "nudge")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: bounds.height / 2, cornerHeight: bounds.height / 2, transform: nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        let ink = BadgeMaterial.apply(to: layer, in: self)
        layer?.cornerRadius = bounds.height / 2
        if isHighlighted {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = 1
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: ink]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }
}
