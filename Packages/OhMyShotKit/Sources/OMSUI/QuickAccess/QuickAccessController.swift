import AppKit
import Foundation
import OMSCore
import OMSDesign

/// Quick Access: after each capture a card appears in the corner of the screen, ready to be copied,
/// saved, dragged into another app, or dismissed. Nothing is saved anywhere until the user asks.
public final class QuickAccessController {
    private struct StackQuickLookReturn {
        let token: UUID
        let originID: UUID
    }

    public struct Actions {
        public var copy: (QuickAccessItem) async -> Bool
        /// Saves a copy to the export location and says how it went: where it went, cancelled, or why it failed, which
        /// the card then shows. Converting a large capture takes a while, so a card marks itself saved when this returns.
        /// `asks`: whether it may ask for the name first, as Settings say; false for a save nobody waits at (Save All, a
        /// card closing by itself).
        public var save: (QuickAccessItem, _ asks: Bool) async -> SaveOutcome
        /// Asks where to save a copy, and says how it went.
        public var saveAs: (QuickAccessItem) async -> SaveOutcome
        public var open: (QuickAccessItem) -> Void
        /// Opens the capture in the annotation editor.
        public var annotate: (QuickAccessItem) -> Void
        /// Opens a screenshot in a compact, editable preview. Movies keep the system's Quick Look.
        public var preview: ((QuickAccessItem) -> Void)?
        public var reveal: (QuickAccessItem) -> Void
        /// Opens the capture in the OCR panel.
        public var recognizeText: (QuickAccessItem) -> Void
        /// Reads the text in a screenshot and copies it (`TextCopier`).
        public var copyText: (QuickAccessItem) async -> TextCopy = { _ in .noText }
        /// Opens the capture in the OCR panel with translation enabled.
        public var translate: ((QuickAccessItem) -> Void)?
        /// Keeps the capture on screen as a pin.
        public var pin: (QuickAccessItem) async -> Bool
        /// Prints the capture's picture through the print panel.
        public var print: (QuickAccessItem) async -> Bool = { _ in false }
        public var moveToTrash: (QuickAccessItem) throws -> Void
        /// Neither the visible stack nor Recently Closed holds this capture any longer.
        public var closed: (QuickAccessItem) -> Void
        /// The file to hand to another app for a capture, when it is dragged out of its card or shared: the capture
        /// itself, or a copy in the format Settings choose; or why that copy could not be made, which the card then
        /// shows, and nothing goes.
        public var fileToHandOver: (QuickAccessItem) -> Result<URL, ExportFailure> = { .success($0.fileURL) }
        /// The QR codes and barcodes in a screenshot, looked for once its card shows, which its menu then offers to
        /// open or copy; none when Settings say not to look.
        public var codes: (QuickAccessItem) async -> [FoundCode] = { _ in [] }

        /// Where the cards stand, how large they are, and when they close by themselves (Settings); read each
        /// time a card appears.
        public var preferences: () -> QuickAccessPreferences = { QuickAccessPreferences() }

        /// The cards were resized by dragging a card's inner edge: the size to keep (Settings › Quick Access › Size).
        public var resizeCards: (QuickAccessSize) -> Void = { _ in }
        /// The cards were put down elsewhere with Option held: the corner they keep to and how far in from it they
        /// stand (Settings › Quick Access › Position).
        public var placeCards: (QuickAccessCorner, CGSize) -> Void = { _, _ in }

        /// Whether the annotation editor has the capture open: a card is not closed by itself under it.
        public var isBeingEdited: (QuickAccessItem) -> Bool = { _ in false }

        /// Turns, flips, or scales the capture's picture, and shows the new one on its card (`update`).
        public var changePicture: (QuickAccessItem, PictureChange) -> Void = { _, _ in }
        /// What can be done to the capture's picture now; read when a menu opens or a key arrives.
        public var pictureChangeOffer: (QuickAccessItem) -> PictureChangeOffer = { _ in .unsupported }
        /// Lays two or more screenshot cards out together in the Collage window.
        public var combineIntoCollage: (([QuickAccessItem]) -> Void)?
        /// Exports two or more screenshot cards together as a single PDF.
        public var exportAsPDF: (([QuickAccessItem]) -> Void)?

        /// Uploading, for a person who set up a destination. Left as it is, the card offers none of it.
        public var sharing = Sharing()

        /// What a card needs to offer Upload, Cancel Upload, Retry and Copy Link.
        public struct Sharing {
            /// What the menu offers; read each time a menu opens, so a destination added or removed shows at once.
            public var menu: () -> UploadMenu = { .hidden }
            /// Uploads to a destination, or to the default for nil.
            public var upload: (QuickAccessItem, UUID?) -> Void = { _, _ in }
            public var cancel: (QuickAccessItem) -> Void = { _ in }
            public var retry: (QuickAccessItem) -> Void = { _ in }
            public var copyLink: (QuickAccessItem) -> Void = { _ in }
            /// Whether the capture has a link from an upload to copy.
            public var hasLink: (QuickAccessItem) -> Bool = { _ in false }
            /// Whether the capture's upload can be removed from its storage, and the card offers to.
            public var canDeleteFromStorage: (QuickAccessItem) -> Bool = { _ in false }
            /// Asks, then removes the capture's upload from its storage.
            public var deleteFromStorage: (QuickAccessItem) -> Void = { _ in }
            /// What a capture's upload is now, for a card shown after the upload began.
            public var current: (QuickAccessItem) -> CardUpload? = { _ in nil }

            public init() {}
        }

        public init(
            copy: @escaping (QuickAccessItem) async -> Bool,
            save: @escaping (QuickAccessItem, _ asks: Bool) async -> SaveOutcome,
            saveAs: @escaping (QuickAccessItem) async -> SaveOutcome,
            open: @escaping (QuickAccessItem) -> Void,
            annotate: @escaping (QuickAccessItem) -> Void,
            reveal: @escaping (QuickAccessItem) -> Void,
            recognizeText: @escaping (QuickAccessItem) -> Void,
            pin: @escaping (QuickAccessItem) async -> Bool,
            moveToTrash: @escaping (QuickAccessItem) throws -> Void,
            closed: @escaping (QuickAccessItem) -> Void
        ) {
            self.copy = copy
            self.save = save
            self.saveAs = saveAs
            self.open = open
            self.annotate = annotate
            self.reveal = reveal
            self.recognizeText = recognizeText
            self.pin = pin
            self.moveToTrash = moveToTrash
            self.closed = closed
        }
    }

    /// Cards shown at once; fewer when the screen is short.
    public var maximumCards = 5
    /// Optional direct Translate entry for screenshot cards (overrides `Actions.translate`).
    public var onTranslate: ((QuickAccessItem) -> Void)?

    private var resolvedTranslate: ((QuickAccessItem) -> Void)? {
        onTranslate ?? actions.translate
    }

    let actions: Actions
    let history: HistoryStore?
    lazy var showTrashFailure: (String) -> Void = {
        let notice = CopiedHUD()
        return { notice.show($0, near: NSEvent.mouseLocation) }
    }()
    lazy var showExportFailure: (String) -> Void = { [unowned self] in showTrashFailure($0) }
    private var panel: QuickAccessPanel?
    private var firstCaptureHint: FirstCaptureHintController?
    /// The size the cards take while an edge is dragged, ahead of Settings, which hear of it once the edge is let go.
    private(set) var liveSize: QuickAccessSize?
    private var resizeStart: (width: CGFloat, pointerX: CGFloat)?
    private var moveStart: (panel: CGPoint, pointer: CGPoint)?

    /// Only the practice capture gets this hint. It holds that card's countdown without changing preferences.
    public func showFirstCaptureHint(for id: UUID, isCopied: Bool) {
        dismissFirstCaptureHint()
        untuckFromEdge(animated: false)
        guard let item = item(id), let frame = screenFrame(ofCard: id), !isTrashing(id) else { return }
        let hint = FirstCaptureHintController(captureID: id, isCopied: isCopied, isSaved: item.savedURL != nil) { [weak self] in
            self?.dismissFirstCaptureHint()
        }
        firstCaptureHint = hint
        hold(.onboarding, for: id, if: true)
        hint.show(near: frame)
    }

    public func dismissFirstCaptureHint() {
        guard let hint = firstCaptureHint else { return }
        firstCaptureHint = nil
        hint.dismiss()
        hold(.onboarding, for: hint.captureID, if: false)
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
    }

    private func updateFirstCaptureHint() {
        guard let hint = firstCaptureHint else { return }
        guard item(hint.captureID) != nil, !isTrashing(hint.captureID), let frame = screenFrame(ofCard: hint.captureID) else {
            return dismissFirstCaptureHint()
        }
        hint.place(near: frame)
    }

    #if DEBUG
    /// The cards' panel while it shows, for scripted captures of it.
    public var debugPanel: NSWindow? { panel }
    public var debugFirstCaptureHintWindow: NSWindow? { firstCaptureHint?.debugWindow }
    /// The hint's card on screen, without the room its panel leaves around it for the shadow.
    public var debugFirstCaptureHintCardFrame: CGRect? { firstCaptureHint?.debugCardFrame }

    /// Opens the list of folded captures as hovering the count above the column does, for scripted checks.
    public func debugOpenOverflowPicker() { stack?.debugOpenOverflowPicker() }
    public func debugCloseOverflowPicker() { stack?.closeOverflowPicker() }
    /// Brings back the folded capture at `index` (0 is the newest) as choosing it in the list does.
    public func debugChooseOverflow(at index: Int) -> Bool { stack?.debugChooseOverflow(at: index) ?? false }
    public var debugOverflowPickerTracking: [String] { stack?.debugOverflowPickerTracking ?? [] }

    /// Drags a card's inner edge `travel` points away from the screen's edge (toward it when negative), in two steps,
    /// as the pointer would, then lets go: for scripted checks.
    public func debugResize(by travel: CGFloat) {
        let outward: CGFloat = actions.preferences().corner.slidesFromLeft ? 1 : -1
        let start = NSEvent.mouseLocation
        resizeCards(.began(start))
        resizeCards(.changed(CGPoint(x: start.x + outward * travel / 2, y: start.y)))
        let end = CGPoint(x: start.x + outward * travel, y: start.y)
        resizeCards(.changed(end))
        resizeCards(.ended(end))
    }

    /// Drags the stack by `delta` with Option held, in two steps, then puts it down: for scripted checks.
    public func debugMove(by delta: CGSize) {
        let start = NSEvent.mouseLocation
        moveStack(.began(start))
        moveStack(.changed(CGPoint(x: start.x + delta.width / 2, y: start.y + delta.height / 2)))
        let end = CGPoint(x: start.x + delta.width, y: start.y + delta.height)
        moveStack(.changed(end))
        moveStack(.ended(end))
    }

    /// Moves the newest card to the Trash as its Trash button does, for scripted checks.
    public func debugTrashLatest() {
        guard let latest = liveItems.last else { return }
        trash(latest)
    }

    /// Opens the system share sheet for the newest card, as its Share… does.
    public func debugShareLatest() {
        guard let latest = items.last else { return }
        stack?.debugShare(of: latest.id)
    }

    /// Opens the newest card's menu as More does and keeps it open for a moment, long enough for `whileOpen` to
    /// look at it (it gets the menu's titles, submenus indented) and for a snapshot; then closes it. A menu
    /// blocks until it closes, so the closing is scheduled before it opens and cannot be missed.
    public func debugShowMenuOnLatest(whileOpen: @escaping @MainActor ([String]) async -> Void) {
        guard let latest = items.last else { return }
        stack?.debugShowMenu(of: latest.id, whileOpen: whileOpen)
    }
    #endif
    private(set) var stack: CardStackView?
    /// The saves under way, by capture: a second request for one joins it instead of saving again, so a double ⌘S, or a
    /// card closing by itself under a Save being asked for, saves once and takes one number.
    private let saves = SingleFlight<UUID, SaveOutcome>()
    /// Why a copy of a card's capture could not be saved, by capture, while its card says so and is held from closing.
    private var failures: [UUID: ExportFailure] = [:]
    var items: [QuickAccessItem] = []
    private var displayOrder: [UUID] = []
    private var fittingCardCount = Int.max
    var availableStackHeight: (CGRect) -> CGFloat = QuickAccessPlacement.tallestStack(visible:)
    var stackPointerLocation: () -> CGPoint = { NSEvent.mouseLocation }
    var recentlyClosed: [(item: QuickAccessItem, evicted: Bool)] = []
    struct SavedCopies {
        var saved: QuickAccessItem.SavedFile?
        var owned: QuickAccessItem.SavedFile?
    }
    var savedCopiesByID: [UUID: SavedCopies] = [:]
    var savedCopiesPrunedAt: TimeInterval?
    static let savedCopiesPruneInterval: TimeInterval = 60
    static let hiddenThumbnail: CGImage = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.clear(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()!
    }()
    var thumbnailUpdates: [UUID: Task<Void, Never>] = [:]
    /// Cards moved to the Trash and waiting to go, oldest first, each with the task that sends it on. A card stays
    /// `trashDelay` under Undo, still in `items`, and only then is its capture moved to the Trash, which takes its
    /// record, marks, and text with it: Undo, ⌘Z, and Restore Recently Closed bring it back until then.
    private(set) var trashing: [(id: UUID, sender: Task<Void, Never>)] = []
    /// How long a card moved to the Trash waits under Undo.
    static let trashDelay: Duration = .seconds(5)
    /// The display the stack sits on.
    private var displayID: CGDirectDisplayID?
    private var windowLease: ActiveResources.Lease?

    /// Tracks each card's visual countdown ring progress so hover/menu/drag/focus holds freeze the ring
    /// in place and resuming continues smoothly without jumping backwards.
    private struct CountdownVisual {
        enum Mode: Equatable {
            case running(startedAt: TimeInterval, duration: TimeInterval, startFraction: CGFloat)
            case paused(fraction: CGFloat)
        }

        var interval: TimeInterval
        var mode: Mode

        func currentFraction(at now: TimeInterval) -> CGFloat {
            switch mode {
            case .paused(let fraction):
                return fraction
            case .running(let startedAt, let duration, let startFraction):
                guard duration > 0 else { return 0 }
                let elapsed = max(0, now - startedAt)
                let progress = min(max(1 - elapsed / duration, 0), 1)
                return startFraction * CGFloat(progress)
            }
        }
    }

    /// What keeps each card from closing by itself right now, and when each card closes while Settings says
    /// cards do.
    private var schedule = CardCloseSchedule()
    private var countdownVisuals: [UUID: CountdownVisual] = [:]
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var lastCloseInterval: TimeInterval?
    private var closer: Task<Void, Never>?
    /// The card that has the keyboard, once the panel was clicked or asked for; it is held from closing by the
    /// keyboard, and let go when the keys go to another card.
    private(set) var selectedID: UUID?
    /// The card the pointer is actively hovering over (`mouseEntered`).
    private(set) var hoveredID: UUID?
    private let hoverPreviewShortcut = HoverPreviewShortcut()
    private var quickLookFocusReturn: StackQuickLookReturn?
    /// Whether Quick Access is currently auto-hidden against the screen edge.
    public private(set) var isTuckedAtEdge = false
    private var isPointerInStack = false
    private var restingPanelFrame: CGRect?
    private var restingScreenFrame: CGRect?
    private var edgeHideTask: Task<Void, Never>?
    private var edgeAnimationTask: Task<Void, Never>?
    private var edgeAnimationGeneration = 0
    /// Delay before newly arrived cards tuck to the screen edge when Auto-hide is enabled.
    var edgeHideInitialDelay: Duration = .milliseconds(2500)
    /// Delay after the pointer leaves the stack before tucking back to the screen edge.
    var edgeHideLeaveDelay: Duration = .milliseconds(450)
    var edgeSlideDuration: TimeInterval = Theme.Motion.slide

    public init(actions: Actions, history: HistoryStore? = nil) {
        self.actions = actions
        self.history = history
        hoverPreviewShortcut.onPreview = { [weak self] in self?.previewHoveredCard() }
    }

    public var isEmpty: Bool { items.isEmpty }

    /// The captures Quick Access is holding, including cards tucked into the overflow stack.
    public var itemIDs: Set<UUID> { Set(items.map(\.id)) }

    private var visibleItemIDs: Set<UUID> {
        let ordered = displayItems
        let count = min(ordered.count, max(1, min(maximumCards, fittingCardCount)))
        return Set(ordered.suffix(count).map(\.id))
    }

    var visibleItems: [QuickAccessItem] {
        let visibleIDs = visibleItemIDs
        return items.filter { visibleIDs.contains($0.id) }
    }

    var overflowItems: [QuickAccessItem] {
        let visibleIDs = visibleItemIDs
        return items.filter { !visibleIDs.contains($0.id) && !isTrashing($0.id) }
    }

    private var displayItems: [QuickAccessItem] {
        let ids = Set(items.map(\.id))
        displayOrder.removeAll { !ids.contains($0) }
        var orderedIDs = Set(displayOrder)
        for item in items where orderedIDs.insert(item.id).inserted { displayOrder.append(item.id) }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        return displayOrder.compactMap { byID[$0] }
    }

    private func moveToEndOfDisplayOrder(_ id: UUID) {
        displayOrder.removeAll { $0 == id }
        displayOrder.append(id)
    }

    /// The capture held by a card, including a card in overflow.
    public func item(_ id: UUID) -> QuickAccessItem? {
        items.first { $0.id == id }
    }

    /// Whether a live card can show feedback or offer Retry, excluding overflow and pending Trash.
    public func hasVisibleCard(for id: UUID) -> Bool {
        panel?.isVisible == true && !isTrashing(id) && screenFrame(ofCard: id) != nil
    }

    private func isTrashing(_ id: UUID) -> Bool {
        trashing.contains { $0.id == id }
    }

    /// The cards not waiting to go to the Trash: what the keyboard, closing by itself, and the stack's commands act on.
    private var liveItems: [QuickAccessItem] {
        items.filter { !isTrashing($0.id) }
    }

    private var liveScreenshotItems: [QuickAccessItem] {
        liveItems.filter { $0.kind == .screenshot }
    }

    /// Shows a card for `item`, or brings an existing card for it back to the bottom of the stack.
    public func add(_ item: QuickAccessItem) {
        if firstCaptureHint?.captureID != item.id { dismissFirstCaptureHint() }
        completing[item.id] = nil
        hold(.action, for: item.id, if: false)
        // Restored while its card waits to go to the Trash: it stays.
        if let index = trashing.firstIndex(where: { $0.id == item.id }) {
            trashing.remove(at: index).sender.cancel()
            stack?.setTrashing(false, for: item.id)
        }
        insertIntoStack(item)
        if isTuckedAtEdge { untuckFromEdge(animated: false) }
        let preferences = actions.preferences()
        let target = QuickAccessPlacement.display(forCaptureOn: item.displayID, pointerOn: Self.pointerDisplayID(), followsPointer: preferences.onPointerDisplay)
        present(entering: item.id, on: target)
        panel?.orderFrontRegardless()
        stack?.updatePointerHover()
        if windowLease == nil {
            windowLease = ActiveResources.shared.acquire(.window)
        }
        // A card brought back anew starts its time again; one already up keeps its own.
        schedule.restart(item.id)
        countdownVisuals[item.id] = nil
        if let upload = actions.sharing.current(item) { hold(.upload, for: item.id, if: upload.holdsCard) }
        if actions.isBeingEdited(item) { hold(.editor, for: item.id, if: true) }
        updateCountdowns()
        scheduleEdgeTuckIfEligible(delay: edgeHideInitialDelay)
    }

    func insertIntoStack(_ item: QuickAccessItem) {
        let item = restoreSavedCopies(for: item)
        _ = displayItems
        items.removeAll { $0.id == item.id }
        recentlyClosed.removeAll { $0.item.id == item.id }
        items.append(item)
        moveToEndOfDisplayOrder(item.id)
    }

    @discardableResult
    public func selectOverflowItem(_ id: UUID) -> Bool {
        guard !isTrashing(id), items.contains(where: { $0.id == id }),
              !visibleItems.contains(where: { $0.id == id }) else { return false }
        moveToEndOfDisplayOrder(id)
        refresh()
        return true
    }

    func replaceVisibleCard(_ item: QuickAccessItem, at index: Int) {
        let isVisible = visibleItems.contains { $0.id == item.id }
        let size = actions.preferences().size
        let reshaped = isVisible && CaptureCardView.preferredHeight(for: item, size: size) != CaptureCardView.preferredHeight(for: items[index], size: size)
        items[index] = item
        if isVisible {
            stack?.replace(item)
        } else {
            stack?.updateOverflow(overflowItems)
        }
        if reshaped, let displayID {
            present(entering: nil, on: displayID)
        }
        // The preview, if it shows this card, shows the new picture.
        if selectedID == item.id { stack?.quickLook.replace(with: item.fileURL) }
    }

    /// Shows on capture `id`'s card why a copy of it could not be saved, or made to be dragged out, shared, or uploaded,
    /// says it to VoiceOver, and holds the card from closing by itself until a copy is saved (or, for one to hand over,
    /// made) or the card is closed, as a failed upload holds it. False when the capture has no card on screen to say it,
    /// so the caller can say it elsewhere; so too for a copy to hand over while the card says a copy could not be saved,
    /// which stays said and held, since making one to hand over saves nothing.
    @discardableResult
    public func showFailure(_ failure: ExportFailure, for id: UUID) -> Bool {
        guard item(id) != nil, !isTrashing(id) else { return false }
        guard failure.step == .saving || failures[id]?.step != .saving else { return false }
        failures[id] = failure
        stack?.setFailure(failure, for: id)
        hold(.failure, for: id, if: true)
        return hasVisibleCard(for: id)
    }

    private func reportFailure(_ failure: ExportFailure, for id: UUID) {
        if !showFailure(failure, for: id) { showExportFailure(failure.summary) }
    }

    /// Why capture `id`'s card says a copy of it could not be saved, while it does.
    func failure(for id: UUID) -> ExportFailure? {
        failures[id]
    }

    /// Capture `id`'s card no longer has a failure to show: a copy was saved, or made to hand over, after all.
    func clearFailure(for id: UUID) {
        guard failures.removeValue(forKey: id) != nil else { return }
        stack?.setFailure(nil, for: id)
        hold(.failure, for: id, if: false)
    }

    /// A copy of capture `id` to hand over (dragged out, shared, or uploaded) was made after all: its card no longer says
    /// one couldn't be. A copy that could not be saved is still said and held.
    public func clearHandOverFailure(for id: UUID) {
        if failures[id]?.step == .converting { clearFailure(for: id) }
    }

    /// Shows how a capture's upload stands on its card, if it has one; a card made later asks the actions. A card
    /// is not closed by itself while its upload goes, nor after it failed and waits for Retry.
    public func setUpload(_ upload: CardUpload?, for id: UUID) {
        stack?.setUpload(upload, for: id)
        hold(.upload, for: id, if: upload?.holdsCard ?? false)
    }

    /// The annotation editor opened (or closed) on a capture. A card is not closed by itself while it is open, and has
    /// at least `CardCountdown.grace` more seconds once it is closed.
    public func setEditing(_ editing: Bool, for id: UUID) {
        if editing, firstCaptureHint?.captureID == id { dismissFirstCaptureHint() }
        hold(.editor, for: id, if: editing)
    }

    /// Where a capture's card is on screen, if it has one: for a confirmation shown beside it.
    public func screenFrame(ofCard id: UUID) -> CGRect? {
        stack?.screenFrame(ofCard: id)
    }

    /// The stack of cards as it stands on screen, shadow room left out, while it shows: what the text card keeps clear of.
    public var cardsFrame: CGRect? {
        guard let panel, panel.isVisible else { return nil }
        if isTuckedAtEdge, let layout = currentEdgeTuckLayout() {
            return layout.visiblePeekFrame
        }
        return (restingPanelFrame ?? panel.frame).insetBy(dx: CardStackView.margin, dy: CardStackView.margin)
    }

    /// Copies the newest card's capture: the keyboard path to Quick Access.
    public func copyLatest() {
        guard let latest = liveItems.last else { return }
        perform(.copy, on: latest, keyed: false)
    }

    /// Gives the newest card the keyboard, without the pointer: the cards then answer the keys of
    /// `CardKeys`. The app in front stays in front; Escape gives the keyboard back.
    public func focusLatest() {
        focus(on: liveItems.last?.id)
    }

    /// Opens the newest card's capture in the editor, as a double-click would, for scripted checks.
    public func annotateLatest() {
        guard let latest = liveItems.last else { return }
        actions.annotate(latest)
    }

    /// Shows the newest card's hover state without a pointer, for scripted checks.
    public func previewHoverOnLatest() {
        guard let latest = liveItems.last else { return }
        stack?.previewHover(latest.id)
    }

    public func dismiss(_ id: UUID) {
        guard !isTrashing(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
        close(items.remove(at: index))
        refresh()
        syncPreviewAfterChange()
    }

    /// Closes the newest card, the one nearest the corner.
    public func dismissLatest() {
        guard let latest = liveItems.last else { return }
        dismiss(latest.id)
    }

    /// Closes every card; one waiting to go to the Trash goes there now.
    public func dismissAll() {
        quickLookFocusReturn = nil
        // The cards are out of the stack when each is told it closed, so none of them still counts as holding its capture.
        let closing = items
        items.removeAll()
        closing.forEach { letGo($0, evicted: false) }
        refresh()
    }

    /// The app is quitting: drop the restore history and send cards waiting under Undo on to the Trash.
    public func finishTrashingNow() {
        for id in trashing.map(\.id) { finishTrashing(id) }
        let released = recentlyClosed.filter(\.evicted)
        recentlyClosed.removeAll()
        for entry in released { actions.closed(entry.item) }
    }

    /// Brings back a card waiting to go to the Trash: the one moved last, without `id`. False when none waits.
    @discardableResult
    public func undoTrash(_ id: UUID? = nil) -> Bool {
        let index = if let id { trashing.firstIndex { $0.id == id } } else { trashing.indices.last }
        guard let index else { return false }
        let pending = trashing.remove(at: index)
        pending.sender.cancel()
        stack?.setTrashing(false, for: pending.id)
        // Brought back, it starts its time again, as a card restored from Recently Closed does; one whose copy could not
        // be saved is held again, as it was before it went.
        schedule.restart(pending.id)
        countdownVisuals[pending.id] = nil
        if failures[pending.id] != nil { hold(.failure, for: pending.id, if: true) }
        // The Trash let its holds go; active upload, editor, or Copy Text holds it again.
        if let restored = item(pending.id) {
            if let upload = actions.sharing.current(restored) { hold(.upload, for: pending.id, if: upload.holdsCard) }
            if actions.isBeingEdited(restored) { hold(.editor, for: pending.id, if: true) }
        }
        if readingText[pending.id] != nil { hold(.reading, for: pending.id, if: true) }
        if panel?.isKeyWindow == true, selectedID == nil { select(pending.id) }
        stack?.updateOverflow(overflowItems)
        updateCountdowns()
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        return true
    }

    /// Saves a copy of every card's capture that has not been saved, as Save does on each, but under the file name
    /// pattern without asking: it is one command for many files, which Escape on one would not stop.
    public func saveAll() {
        let saving = liveItems
        Task {
            for item in saving {
                await finish(item) { [self] in
                    guard let current = self.item(item.id), !isTrashing(item.id) else { return true }
                    if current.validatedSavedURL != nil { return true }
                    return await save(current, .quiet).url != nil
                }
            }
        }
    }

    /// Removes a capture that was deleted elsewhere: its card goes without the closed callback, and it
    /// can no longer be restored.
    public func remove(_ id: UUID) {
        clearHover(for: id)
        savedCopiesByID[id] = nil
        thumbnailUpdates.removeValue(forKey: id)?.cancel()
        if firstCaptureHint?.captureID == id { dismissFirstCaptureHint() }
        completing[id] = nil
        failures[id] = nil
        recentlyClosed.removeAll { $0.item.id == id }
        if let index = trashing.firstIndex(where: { $0.id == id }) { trashing.remove(at: index).sender.cancel() }
        guard items.contains(where: { $0.id == id }) else { return }
        items.removeAll { $0.id == id }
        schedule.forget(id)
        countdownVisuals[id] = nil
        refresh()
        syncPreviewAfterChange()
    }

    /// Puts the stack back in its corner after a display is attached, removed, or changes mode: on the
    /// display it was on if that is still connected, otherwise on the main one.
    public func displaysChanged() {
        guard let displayID, !items.isEmpty else { return }
        present(entering: nil, on: displayID)
    }

    /// Applies live changes to Quick Access settings (corner, size, pointer display, auto-close timing) to visible cards.
    public func preferencesChanged() {
        let preferences = actions.preferences()
        let newInterval = preferences.closeInterval
        guard !items.isEmpty else {
            lastCloseInterval = newInterval
            return
        }
        if newInterval != lastCloseInterval {
            lastCloseInterval = newInterval
            for item in liveItems {
                schedule.restart(item.id)
                countdownVisuals[item.id] = nil
            }
        }
        updateCountdowns()
        let target: CGDirectDisplayID
        if preferences.onPointerDisplay, let pointer = Self.pointerDisplayID() {
            target = pointer
        } else {
            target = displayID ?? items[items.count - 1].displayID
        }
        present(entering: nil, on: target)
        if !preferences.autoHidesAtEdge {
            untuckFromEdge(animated: true)
        } else if !isTuckedAtEdge {
            scheduleEdgeTuckIfEligible(delay: edgeHideInitialDelay)
        }
    }

    private func combineAllIntoCollage() {
        let screenshots = liveScreenshotItems
        guard screenshots.count >= 2 else { return }
        actions.combineIntoCollage?(screenshots)
    }

    private func exportAllAsPDF() {
        let screenshots = liveScreenshotItems
        guard screenshots.count >= 2 else { return }
        actions.exportAsPDF?(screenshots)
    }

    /// A card that left the stack goes on as it was: to the Trash if it waited to go there, else closed.
    private func letGo(_ item: QuickAccessItem, evicted: Bool) {
        if isTrashing(item.id) { sendToTrash(item) } else { close(item, evicted: evicted) }
    }

    private func rememberEvicted(_ item: QuickAccessItem) {
        close(item, evicted: true)
    }

    private func close(_ item: QuickAccessItem, evicted: Bool = false) {
        clearHover(for: item.id)
        if firstCaptureHint?.captureID == item.id { dismissFirstCaptureHint() }
        completing[item.id] = nil
        failures[item.id] = nil
        recentlyClosed.append((item, evicted))
        if recentlyClosed.count > 20 {
            let oldest = recentlyClosed.removeFirst()
            if oldest.evicted { actions.closed(oldest.item) }
        }
        schedule.forget(item.id)
        countdownVisuals[item.id] = nil
        if !evicted { actions.closed(item) }
        pruneSavedCopiesIfNeeded()
    }

    /// Re-lays the stack after cards left it; the last card slides out before the panel goes.
    private func refresh() {
        updateCountdowns()
        if stack != nil, let latest = items.last {
            present(entering: nil, on: displayID ?? latest.displayID)
            return
        }
        reselectIfNeeded()
        stack?.show([], entering: nil) { [weak self] in self?.tearDown() }
    }

    /// Keeps the visible cards in their corner of the display, clearing the oldest ones into the hover stack when
    /// the display is short. The panel grows before the cards move up, and shrinks only after they have moved down.
    private func present(entering: UUID?, on displayID: CGDirectDisplayID) {
        // The panel is in the hand: it is laid out again where it is put down.
        guard moveStart == nil else { return }
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.displayID == displayID }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let preferences = actions.preferences()
        let margin = CardStackView.margin
        let size = liveSize ?? preferences.size
        // A stack moved up from its bottom corner, or down from its top one, has that much less room to grow.
        fitStack(to: availableStackHeight(visible) - min(max(preferences.offset.height, 0), visible.height), size: size)
        let stack = self.stack ?? makeStack()
        stack.size = size
        stack.corner = preferences.corner
        stack.deletesImmediately = preferences.deletesImmediately
        guard let panel else { return }
        let cornerFrame = QuickAccessPlacement.panelFrame(
            corner: preferences.corner, visible: visible, panelWidth: CardStackView.width(for: size),
            panelHeight: CardStackView.height(for: visibleItems, size: size), margin: margin, offset: preferences.offset
        )
        let frame = QuickAccessPlacement.keepingPanelOnDisplay(
            cornerFrame, display: screen.frame, neighboringDisplays: screens.filter { $0.frame != screen.frame }.map(\.frame)
        )
        restingPanelFrame = frame
        restingScreenFrame = screen.frame
        if isTuckedAtEdge && (entering != nil || !preferences.autoHidesAtEdge) {
            edgeAnimationGeneration += 1
            edgeAnimationTask?.cancel()
            edgeAnimationTask = nil
            isTuckedAtEdge = false
            stack.isTuckedAtEdge = false
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
        }
        if isTuckedAtEdge, let tuck = currentEdgeTuckLayout() {
            panel.setFrame(tuck.tuckedPanelFrame, display: true)
            stack.setEdgeTuckOffset(tuck.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
            stack.show(visibleItems, overflow: overflowItems, entering: nil)
            stack.select(selectedID)
            self.displayID = screen.displayID ?? displayID
            return
        }
        let oldFrame = panel.frame
        let sameEdge = abs(oldFrame.minX - frame.minX) < 0.5
            && abs(oldFrame.width - frame.width) < 0.5
            && (preferences.corner.isTop
                ? abs(oldFrame.maxY - frame.maxY) < 0.5
                : abs(oldFrame.minY - frame.minY) < 0.5)
        if !panel.isVisible || !sameEdge || frame.height >= oldFrame.height {
            let deltaY = (panel.isVisible && sameEdge && preferences.corner.isTop)
                ? oldFrame.origin.y - frame.origin.y
                : 0
            panel.setFrame(frame, display: true)
            if deltaY != 0 { stack.shiftCards(byY: deltaY) }
            stack.show(visibleItems, overflow: overflowItems, entering: entering)
        } else {
            let isTop = preferences.corner.isTop
            stack.show(visibleItems, overflow: overflowItems, entering: entering) { [weak self, weak panel, weak stack] in
                guard let self, let panel, let stack, !self.isTuckedAtEdge else { return }
                let deltaY = isTop ? panel.frame.origin.y - frame.origin.y : 0
                panel.setFrame(frame, display: true)
                if deltaY != 0 { stack.shiftCards(byY: deltaY) }
            }
        }
        stack.select(selectedID)
        stack.updatePointerHover()
        // The display actually used, so a stack moved off a removed display stays where it now is.
        self.displayID = screen.displayID ?? displayID
        updateFirstCaptureHint()
    }

    /// Every card takes the width a card's inner edge is dragged to, from the screen's edge side, as the pointer goes;
    /// Settings keep it once the edge is let go.
    func resizeCards(_ phase: CaptureCardView.GesturePhase) {
        let preferences = actions.preferences()
        switch phase {
        case .began(let pointer):
            cancelEdgeTuck()
            untuckFromEdge(animated: false)
            resizeStart = ((liveSize ?? preferences.size).cardWidth, pointer.x)
            stack?.animatesLayout = false
        case .changed(let pointer):
            guard let start = resizeStart, let displayID else { return }
            let travel = pointer.x - start.pointerX
            let size = QuickAccessSize.dragged(to: start.width + (preferences.corner.slidesFromLeft ? travel : -travel))
            guard size != (liveSize ?? preferences.size) else { return }
            liveSize = size
            present(entering: nil, on: displayID)
        case .ended:
            guard resizeStart != nil else { return }
            resizeStart = nil
            stack?.animatesLayout = true
            guard let size = liveSize else {
                scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
                return
            }
            actions.resizeCards(size)
            liveSize = nil
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    /// The panel follows the pointer while a card is dragged with Option held; put down, the cards keep to the corner
    /// of the display nearest them, as far in from it as they were left.
    func moveStack(_ phase: CaptureCardView.GesturePhase) {
        guard let panel else { return }
        switch phase {
        case .began(let pointer):
            cancelEdgeTuck()
            untuckFromEdge(animated: false)
            moveStart = (panel.frame.origin, pointer)
        case .changed(let pointer):
            guard let start = moveStart else { return }
            panel.setFrameOrigin(CGPoint(x: start.panel.x + pointer.x - start.pointer.x, y: start.panel.y + pointer.y - start.pointer.y))
        case .ended:
            guard moveStart != nil else { return }
            moveStart = nil
            let cards = panel.frame.insetBy(dx: CardStackView.margin, dy: CardStackView.margin)
            let middle = CGPoint(x: cards.midX, y: cards.midY)
            let screen = NSScreen.screens.first { $0.frame.contains(middle) }
                ?? NSScreen.screens.min { Self.distance(from: middle, to: $0.frame) < Self.distance(from: middle, to: $1.frame) }
            guard let screen, let id = screen.displayID else { return }
            let placement = QuickAccessPlacement.placement(ofCards: cards, in: screen.visibleFrame)
            displayID = id
            actions.placeCards(placement.corner, placement.offset)
            present(entering: nil, on: id)
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    private static func distance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    func fitStack(to height: CGFloat, size: QuickAccessSize) {
        let ordered = displayItems
        var count = min(ordered.count, max(1, maximumCards))
        while count > 1, CardStackView.height(for: Array(ordered.suffix(count)), size: size) - CardStackView.margin * 2 > height {
            count -= 1
        }
        fittingCardCount = count
        reselectIfNeeded()
    }

    private func tearDown() {
        guard items.isEmpty else { return }
        quickLookFocusReturn = nil
        dismissFirstCaptureHint()
        cancelEdgeTuck()
        edgeAnimationTask?.cancel()
        edgeAnimationTask = nil
        isTuckedAtEdge = false
        isPointerInStack = false
        restingPanelFrame = nil
        restingScreenFrame = nil
        closer?.cancel()
        closer = nil
        schedule.removeAll()
        countdownVisuals.removeAll()
        selectedID = nil
        hoveredID = nil
        hoverPreviewShortcut.stop()
        stack?.quickLook.close()
        stack?.quickLook.detach()
        stack?.closeOverflowPicker()
        panel?.orderOut(nil)
        panel = nil
        stack = nil
        displayID = nil
        windowLease = nil
        MemoryRelief.returnFreedPages()
    }

    /// The display the pointer is on.
    private static func pointerDisplayID() -> CGDirectDisplayID? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }?.displayID
    }

    private func makeStack() -> CardStackView {
        let stack = CardStackView()
        stack.pointerLocation = stackPointerLocation
        stack.onCommand = { [weak self] command, item in self?.perform(command, on: item, keyed: false) }
        stack.onSelectOverflow = { [weak self] id in self?.selectOverflowItem(id) }
        stack.onCardCreated = { [weak self] card, item in
            guard let self else { return }
            self.restoreCardPresentation(card, for: item)
        }
        stack.hasTranslate = { [weak self] in self?.resolvedTranslate != nil }
        stack.onTranslate = { [weak self] item in
            guard let self, item.kind == .screenshot else { return }
            if self.firstCaptureHint?.captureID == item.id { self.dismissFirstCaptureHint() }
            self.resolvedTranslate?(item)
        }
        stack.fileToHandOver = { [weak self] item in self?.handover(item, forDrag: false) }
        stack.fileForDrag = { [weak self] item in self?.handover(item, forDrag: true) }
        stack.findCodes = actions.codes
        let sharing = actions.sharing
        stack.uploadMenu = sharing.menu
        stack.hasLink = sharing.hasLink
        stack.canDeleteFromStorage = sharing.canDeleteFromStorage
        stack.currentUpload = sharing.current
        stack.currentFailure = { [weak self] item in self?.failure(for: item.id) }
        stack.pictureOffer = actions.pictureChangeOffer
        stack.cardCount = { [weak self] in self?.liveItems.count ?? 0 }
        stack.onHold = { [weak self] id, hold, on in
            if hold == .drag, on, self?.firstCaptureHint?.captureID == id { self?.dismissFirstCaptureHint() }
            self?.hold(hold, for: id, if: on)
        }
        stack.onFocus = { [weak self] id in self?.focus(on: id) }
        stack.onPointerHover = { [weak self] id, hovering in self?.pointerHovered(id, hovering: hovering) }
        stack.onKey = { [weak self] command in self?.performKeyed(command) ?? false }
        stack.onResizeCards = { [weak self] phase in self?.resizeCards(phase) }
        stack.onMoveStack = { [weak self] phase in self?.moveStack(phase) }
        stack.onEdgeHoverChange = { [weak self] hovering in self?.handleEdgeHoverChange(hovering) }
        stack.onEdgeRevealClick = { [weak self] in self?.handleEdgeRevealClick() }
        stack.quickLook.onMove = { [weak self] offset in self?.move(by: offset)?.fileURL }
        stack.quickLook.onClose = { [weak self] in self?.previewClosed() }
        stack.quickLook.onOwnershipLost = { [weak self] in self?.endKeyboard() }
        let panel = QuickAccessPanel()
        panel.contentView = stack
        panel.onResignKey = { [weak self] in self?.keyboardLost() }
        panel.closesAfterAction = { [weak self] in self?.actions.preferences().closesAfterAction ?? true }
        panel.screenshotCardCount = { [weak self] in self?.liveScreenshotItems.count ?? 0 }
        panel.onCombineAllIntoCollage = actions.combineIntoCollage == nil ? nil : { [weak self] in self?.combineAllIntoCollage() }
        panel.onExportAllAsPDF = actions.exportAsPDF == nil ? nil : { [weak self] in self?.exportAllAsPDF() }
        self.panel = panel
        self.stack = stack
        return stack
    }

    func restoreCardPresentation(_ card: CaptureCardView, for item: QuickAccessItem) {
        card.isTrashing = isTrashing(item.id)
        if let display = countdownDisplay(for: item.id) { card.setCountdownDisplay(display) }
    }

    func handover(_ item: QuickAccessItem, forDrag: Bool, in folder: URL = ExportedFiles.standardFolder) -> URL? {
        do {
            let file = try actions.fileToHandOver(item).get()
            let needsCopy = forDrag && file.standardizedFileURL == item.fileURL.standardizedFileURL
            let result = needsCopy ? try ExportedFiles.stagedCopy(of: file, in: folder) : file
            clearHandOverFailure(for: item.id)
            return result
        } catch {
            let failure = (error as? ExportFailure) ?? .converting(error)
            reportFailure(failure, for: item.id)
            return nil
        }
    }

    /// How a capture is saved.
    private enum SaveKind {
        /// The card's Save: named from the file name pattern, asking for the name when Settings say so.
        case save
        /// Save As…, in the system's panel.
        case saveAs
        /// A save nobody waits at (Save All, a card closing by itself): named from the pattern, never asked.
        case quiet
    }

    /// Saves a capture, and marks its card saved once it is, or has it say why it was not. A second request for a
    /// capture still being saved waits for the first and has its answer, whatever kind it is, so a capture is saved
    /// once however many ways ask.
    @discardableResult
    private func save(_ item: QuickAccessItem, _ kind: SaveKind) async -> SaveOutcome {
        await saves.run(item.id) { [self] in
            let outcome = switch kind {
            case .save: await actions.save(item, true)
            case .saveAs: await actions.saveAs(item)
            case .quiet: await actions.save(item, false)
            }
            switch outcome {
            case .saved(let url): markSaved(item.id, at: url, byCard: true)
            case .failed(let failure): reportFailure(failure, for: item.id)
            case .cancelled: break
            }
            return outcome
        }
    }

    /// Moves a capture to the Trash: its card waits `trashDelay` under Undo, then goes, and its capture with it. When
    /// that card had the keyboard, the keyboard moves on to the card beside it; a card trashed with the pointer leaves
    /// the keyboard where it is.
    private func trash(_ item: QuickAccessItem) {
        guard items.contains(where: { $0.id == item.id }), !isTrashing(item.id) else { return }
        guard !actions.isBeingEdited(item) else {
            showTrashFailure(String(localized: "Close the capture’s editor first.", bundle: .module))
            return
        }
        cancelEdgeTuck()
        if isTuckedAtEdge { untuckFromEdge(animated: true) }
        actions.sharing.cancel(item)
        completing[item.id] = nil
        let next = visibleNeighbor(of: item.id)
        let hadKeyboard = selectedID == item.id
        clearHover(for: item.id)
        schedule.forget(item.id)
        countdownVisuals[item.id] = nil
        let sender = Task { [weak self] in
            try? await Task.sleep(for: Self.trashDelay)
            guard !Task.isCancelled else { return }
            self?.finishTrashing(item.id)
        }
        trashing.append((item.id, sender))
        stack?.setTrashing(true, for: item.id)
        stack?.updateOverflow(overflowItems)
        updateCountdowns()
        if hadKeyboard {
            if let next { focus(on: next) }
            else { select(nil) }
        }
        syncPreviewAfterChange()
        if let panel {
            VoiceOver.announce(CaptureDeletionWording(immediately: actions.preferences().deletesImmediately).done, from: panel)
        }
    }

    /// A card's wait under Undo is over: it goes, and its capture to the Trash.
    private func finishTrashing(_ id: UUID) {
        guard isTrashing(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
        sendToTrash(items[index])
        refresh()
        if !items.isEmpty, !isTuckedAtEdge {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    /// Moves a capture to the Trash after Undo expires. A failure keeps its card available for retry.
    private func sendToTrash(_ item: QuickAccessItem) {
        if let index = trashing.firstIndex(where: { $0.id == item.id }) { trashing.remove(at: index).sender.cancel() }
        let message: String
        if actions.isBeingEdited(item) {
            message = String(localized: "Close the capture’s editor first.", bundle: .module)
        } else {
            do {
                try actions.moveToTrash(item)
                savedCopiesByID[item.id] = nil
                items.removeAll { $0.id == item.id }
                failures[item.id] = nil
                countdownVisuals[item.id] = nil
                return
            } catch {
                message = CaptureDeletionWording(immediately: actions.preferences().deletesImmediately).failed
            }
        }
        if items.contains(where: { $0.id == item.id }) {
            stack?.setTrashing(false, for: item.id)
            schedule.keepOpen(item.id)
            updateCountdowns()
        } else {
            rememberEvicted(item)
        }
        showTrashFailure(message)
    }

    // MARK: Closing by itself

    /// The time now, to count the cards' time against; stops while the Mac sleeps.
    private var now: TimeInterval { clock() }

    /// A card is kept from closing by itself (the pointer over it, its menu open, a drag out of it, an upload),
    /// or let go.
    private func hold(_ hold: CardCountdown.Hold, for id: UUID, if on: Bool) {
        guard items.contains(where: { $0.id == id }), !isTrashing(id) else { return }
        schedule.hold(hold, for: id, if: on, at: now)
        if hold == .pointer {
            if on { hoveredID = id } else if hoveredID == id { hoveredID = nil }
        }
        if hold == .pointer || hold == .editor || hold == .menu || hold == .drag { updateHoverPreviewShortcut() }
        if schedule.isCounting(id) { scheduleCloser() }
        if Self.blocksEdgeTuck(hold) {
            if on {
                cancelEdgeTuck()
                if isTuckedAtEdge { untuckFromEdge(animated: true) }
            } else {
                scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
            }
        }
    }

    // MARK: Screen-Edge Auto-Hide

    private static func blocksEdgeTuck(_ hold: CardCountdown.Hold) -> Bool {
        switch hold {
        case .pointer, .menu, .overflowPicker, .drag, .action, .sharing, .reading, .preview, .keyboard, .onboarding, .failure:
            true
        case .editor, .upload:
            false
        }
    }

    private var canTuckAtEdge: Bool {
        guard actions.preferences().autoHidesAtEdge,
              !items.isEmpty,
              panel?.isVisible == true,
              !isPointerInStack,
              selectedID == nil,
              moveStart == nil,
              resizeStart == nil,
              firstCaptureHint == nil,
              trashing.isEmpty,
              stack?.isOverflowPickerPresented != true,
              stack?.quickLook.isShowing != true else {
            return false
        }
        return !liveItems.contains { item in
            schedule.holds(on: item.id).contains(where: Self.blocksEdgeTuck)
        }
    }

    private func currentEdgeTuckLayout() -> QuickAccessPlacement.EdgeTuckLayout? {
        guard let resting = restingPanelFrame, let screen = restingScreenFrame else { return nil }
        return QuickAccessPlacement.edgeTuckLayout(
            resting: resting,
            corner: actions.preferences().corner,
            screen: screen,
            margin: CardStackView.margin
        )
    }

    private func cancelEdgeTuck() {
        edgeHideTask?.cancel()
        edgeHideTask = nil
    }

    private func scheduleEdgeTuckIfEligible(delay: Duration) {
        cancelEdgeTuck()
        guard canTuckAtEdge else { return }
        edgeHideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.canTuckAtEdge else { return }
            self.tuckToEdge(animated: true)
        }
    }

    func handleEdgeHoverChange(_ hovering: Bool) {
        isPointerInStack = hovering
        if hovering {
            cancelEdgeTuck()
            if isTuckedAtEdge { untuckFromEdge(animated: true) }
        } else {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
        }
    }

    private func handleEdgeRevealClick() {
        isPointerInStack = true
        cancelEdgeTuck()
        untuckFromEdge(animated: true)
    }

    func tuckToEdge(animated: Bool) {
        cancelEdgeTuck()
        guard !isTuckedAtEdge, canTuckAtEdge,
              let panel, let stack, let layout = currentEdgeTuckLayout() else { return }
        isTuckedAtEdge = true
        stack.isTuckedAtEdge = true
        edgeAnimationGeneration += 1
        let generation = edgeAnimationGeneration
        edgeAnimationTask?.cancel()
        edgeAnimationTask = nil
        let duration = (animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? edgeSlideDuration : 0
        if duration > 0 {
            panel.setFrame(layout.animatedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.restingStackOffsetX, clipped: true, animated: false)
            stack.setEdgeTuckOffset(layout.tuckedStackOffsetX, clipped: true, animated: true, duration: duration)
            edgeAnimationTask = Task { [weak self, weak panel, weak stack] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, let panel, let stack,
                      self.edgeAnimationGeneration == generation, self.isTuckedAtEdge else { return }
                panel.setFrame(layout.tuckedPanelFrame, display: true)
                stack.setEdgeTuckOffset(layout.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
            }
        } else {
            panel.setFrame(layout.tuckedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.tuckedStackOriginXInTuckedPanel, clipped: true, animated: false)
        }
    }

    func untuckFromEdge(animated: Bool) {
        cancelEdgeTuck()
        guard isTuckedAtEdge else { return }
        isTuckedAtEdge = false
        edgeAnimationGeneration += 1
        let generation = edgeAnimationGeneration
        edgeAnimationTask?.cancel()
        edgeAnimationTask = nil
        guard let panel, let stack else { return }
        stack.isTuckedAtEdge = false
        guard let resting = restingPanelFrame, let layout = currentEdgeTuckLayout() else {
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
            return
        }
        let duration = (animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) ? edgeSlideDuration : 0
        if duration > 0 {
            panel.setFrame(layout.animatedPanelFrame, display: true)
            stack.setEdgeTuckOffset(layout.tuckedStackOffsetX, clipped: true, animated: false)
            stack.setEdgeTuckOffset(layout.restingStackOffsetX, clipped: true, animated: true, duration: duration)
            edgeAnimationTask = Task { [weak self, weak panel, weak stack] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, let panel, let stack,
                      self.edgeAnimationGeneration == generation, !self.isTuckedAtEdge else { return }
                panel.setFrame(resting, display: true)
                stack.setEdgeTuckOffset(0, clipped: false, animated: false)
                stack.updatePointerHover()
            }
        } else {
            panel.setFrame(resting, display: true)
            stack.setEdgeTuckOffset(0, clipped: false, animated: false)
            stack.updatePointerHover()
        }
    }

    private func updateHoverPreviewShortcut() {
        let hovered = hoveredID.flatMap { item($0) }
        let eligible = hovered.map {
            schedule.holds(on: $0.id).isDisjoint(with: [.menu, .drag, .editor, .preview])
                && !actions.isBeingEdited($0) && stack?.quickLook.isShowing != true && NSApp.modalWindow == nil
        } ?? false
        hoverPreviewShortcut.setEnabled(eligible)
    }

    private func clearHover(for id: UUID) {
        guard hoveredID == id else { return }
        hoveredID = nil
        hoverPreviewShortcut.stop()
    }

    private func previewHoveredCard() {
        guard let id = hoveredID, let item = item(id) else {
            hoveredID = nil
            hoverPreviewShortcut.stop()
            return
        }
        // A stale exit event must never open a card after the pointer has left the actual card.
        guard stack?.screenFrame(ofCard: id)?.contains(NSEvent.mouseLocation) == true else {
            hold(.pointer, for: id, if: false)
            return
        }
        hoverPreviewShortcut.stop()
        toggleQuickLook(of: item)
    }

    /// Starts the time of every card that has none while Settings has cards close by themselves, and stops all of
    /// it while they do not. Cards already counting keep their own time, whatever the interval was.
    private func updateCountdowns() {
        let interval = actions.preferences().closeInterval
        lastCloseInterval = interval
        schedule.sync(cards: liveItems.map(\.id), interval: interval, at: now)
        scheduleCloser()
    }

    /// Sleeps until the first card is due; nothing runs while every card is held or none counts down.
    private func scheduleCloser() {
        closer?.cancel()
        closer = nil
        let current = now
        syncCountdownVisuals(at: current)
        guard let soonest = schedule.timeUntilNextClose(at: current) else { return }
        closer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(soonest + 0.02))
            guard !Task.isCancelled, let self else { return }
            self.closeDueCards(at: self.now)
        }
    }

    private func syncCountdownVisuals(at now: TimeInterval) {
        let liveIDs = Set(liveItems.map(\.id))
        for staleID in countdownVisuals.keys where !liveIDs.contains(staleID) || !schedule.isCounting(staleID) {
            countdownVisuals[staleID] = nil
            stack?.setCountdownDisplay(nil, for: staleID)
        }
        for item in liveItems {
            guard schedule.isCounting(item.id) else {
                countdownVisuals[item.id] = nil
                stack?.setCountdownDisplay(nil, for: item.id)
                continue
            }
            if let state = schedule.countdownState(for: item.id, at: now) {
                let safeInterval = max(state.interval, 0.1)
                let naturalFraction = CGFloat(min(max(state.remaining / safeInterval, 0), 1))
                if let existing = countdownVisuals[item.id] {
                    switch existing.mode {
                    case .running(let startedAt, let duration, _):
                        // Already gliding toward the same deadline: leave Core Animation undisturbed.
                        if abs(existing.interval - state.interval) < 0.01,
                           abs((startedAt + duration) - (now + state.remaining)) < 0.05 {
                            continue
                        }
                        countdownVisuals[item.id] = CountdownVisual(
                            interval: state.interval,
                            mode: .running(startedAt: now, duration: state.remaining, startFraction: naturalFraction)
                        )
                        stack?.setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: naturalFraction), for: item.id)
                    case .paused(let pausedFraction):
                        // Resume from the frozen progress (never jumping backwards even when grace extends time).
                        let resumeFraction = min(pausedFraction, naturalFraction)
                        countdownVisuals[item.id] = CountdownVisual(
                            interval: state.interval,
                            mode: .running(startedAt: now, duration: state.remaining, startFraction: resumeFraction)
                        )
                        stack?.setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: resumeFraction), for: item.id)
                    }
                } else {
                    countdownVisuals[item.id] = CountdownVisual(
                        interval: state.interval,
                        mode: .running(startedAt: now, duration: state.remaining, startFraction: naturalFraction)
                    )
                    stack?.setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: naturalFraction), for: item.id)
                }
            } else if !schedule.holds(on: item.id).isEmpty {
                // Card is counting down but currently held (pointer hover, menu, drag, keyboard, etc.): freeze in place.
                let interval = countdownVisuals[item.id]?.interval ?? lastCloseInterval ?? 10
                if let existing = countdownVisuals[item.id] {
                    if case .paused = existing.mode { continue }
                    let frozen = existing.currentFraction(at: now)
                    countdownVisuals[item.id] = CountdownVisual(interval: interval, mode: .paused(fraction: frozen))
                    stack?.setCountdownDisplay(.paused(fraction: frozen, interval: interval), for: item.id)
                } else {
                    countdownVisuals[item.id] = CountdownVisual(interval: interval, mode: .paused(fraction: 1))
                    stack?.setCountdownDisplay(.paused(fraction: 1, interval: interval), for: item.id)
                }
            } else {
                countdownVisuals[item.id] = nil
                stack?.setCountdownDisplay(nil, for: item.id)
            }
        }
    }

    private func countdownDisplay(for id: UUID) -> CaptureCardView.CountdownDisplay? {
        guard let visual = countdownVisuals[id] else { return nil }
        switch visual.mode {
        case .running(let startedAt, let duration, _):
            let remaining = max(0, duration - (now - startedAt))
            return .running(remaining: remaining, interval: visual.interval, startFraction: visual.currentFraction(at: now))
        case .paused(let fraction):
            return .paused(fraction: fraction, interval: visual.interval)
        }
    }

    func closeDueCards(at now: TimeInterval) {
        for id in schedule.takeDue(at: now) {
            countdownVisuals[id] = nil
            guard let item = item(id) else { continue }
            if actions.preferences().closeAction == .saveAndClose, item.validatedSavedURL == nil {
                // The card goes once its copy is saved, which never asks for a name: nobody is waiting for it. A copy that
                // could not be saved leaves the card, which may be the capture's only holder; it is not tried again. A
                // copy being saved already (by hand) is the one waited for.
                hold(.action, for: id, if: true)
                Task { [weak self] in
                    guard let self else { return }
                    let saved = await save(item, .quiet)
                    guard self.item(id) != nil, !isTrashing(id) else { return }
                    hold(.action, for: id, if: false)
                    guard saved.url != nil else {
                        schedule.keepOpen(id)
                        scheduleCloser()
                        return
                    }
                    // If the user hovered, focused, or started interacting while saving, keep the card open.
                    guard schedule.holds(on: id).isEmpty else {
                        schedule.restart(id)
                        updateCountdowns()
                        return
                    }
                    dismiss(id)
                }
                continue
            }
            dismiss(id)
        }
        scheduleCloser()
    }

    // MARK: Keyboard

    /// Gives the keyboard to a card: ringed, and its keys answered. The panel takes the keys without the
    /// app coming forward, so the app in front stays in front and is typed in again once the keys go back.
    private func focus(on id: UUID?) {
        guard let id, items.contains(where: { $0.id == id }) else { return }
        if isTuckedAtEdge { untuckFromEdge(animated: true) }
        if !visibleItems.contains(where: { $0.id == id }) { _ = selectOverflowItem(id) }
        guard let panel, let stack else { return }
        panel.allowsKey = true
        panel.makeKey()
        panel.makeFirstResponder(stack)
        select(id)
    }

    /// The pointer actively entered a card (or left it, which changes nothing): when the panel already holds the
    /// keyboard, the selection ring moves to the card under it, without ordering or re-keying the panel.
    private func pointerHovered(_ id: UUID, hovering: Bool) {
        guard hovering, items.contains(where: { $0.id == id }), !isTrashing(id) else { return }
        if panel?.isKeyWindow == true, selectedID != id {
            select(id)
        }
    }

    /// Rings a card, holds it from closing, and lets the one before go; nil takes the ring away.
    func select(_ id: UUID?) {
        if let id, items.contains(where: { $0.id == id }), !visibleItems.contains(where: { $0.id == id }) {
            _ = selectOverflowItem(id)
        }
        if let previous = selectedID { hold(.keyboard, for: previous, if: false) }
        selectedID = id
        if let id { hold(.keyboard, for: id, if: true) }
        stack?.select(id)
    }

    /// The panel lost the keys (a click elsewhere, a window of this app in front). The ring goes unless the
    /// preview is up, which has the keys itself and returns them.
    private func keyboardLost() {
        guard stack?.quickLook.isShowing == true || quickLookFocusReturn != nil else {
            endKeyboard()
            return
        }
    }

    /// Gives the keyboard back to the app in front: the ring goes, and the panel is ordered out and in again,
    /// which hands the keys on without hiding the cards.
    private func endKeyboard() {
        quickLookFocusReturn = nil
        select(nil)
        // With no card selected, the preview closing does not take the keys back.
        stack?.quickLook.close()
        guard let panel else { return }
        let hadKeys = panel.isKeyWindow
        panel.allowsKey = false
        if hadKeys {
            stack?.closeOverflowPicker()
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
    }

    /// The keyboard moves to the newest card when the card that had it is gone.
    private func reselectIfNeeded() {
        guard let selectedID else { return }
        let isVisible = visibleItems.contains { $0.id == selectedID }
        guard !isVisible || !liveItems.contains(where: { $0.id == selectedID }) else { return }
        let newestVisible = visibleItems.last(where: { !isTrashing($0.id) })?.id
        select(newestVisible ?? liveItems.last?.id)
        syncPreviewAfterChange()
    }

    private func previewClosed() {
        guard let token = quickLookFocusReturn?.token else {
            scheduleEdgeTuckIfEligible(delay: edgeHideLeaveDelay)
            return
        }
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let session = self.quickLookFocusReturn, session.token == token else { return }
                guard self.stack?.quickLook.hasExternalOwner != true else {
                    self.endKeyboard()
                    return
                }
                let target = self.quickLookFocusReturnTarget(for: session)
                self.quickLookFocusReturn = nil
                if let target {
                    self.focus(on: target)
                } else {
                    self.scheduleEdgeTuckIfEligible(delay: self.edgeHideLeaveDelay)
                }
            }
        }
        updateHoverPreviewShortcut()
    }

    private func quickLookFocusReturnTarget(for session: StackQuickLookReturn) -> UUID? {
        if let selectedID, liveItems.contains(where: { $0.id == selectedID }) { return selectedID }
        guard liveItems.contains(where: { $0.id == session.originID }) else { return nil }
        return session.originID
    }

    /// Keeps Quick Look synchronized when the previewed card is dismissed, trashed, or removed.
    private func syncPreviewAfterChange() {
        guard let stack, stack.quickLook.isShowing else { return }
        if let selectedID, let current = item(selectedID), !isTrashing(selectedID) {
            stack.quickLook.replace(with: current.fileURL)
        } else {
            quickLookFocusReturn = nil
            select(nil)
            stack.quickLook.close()
        }
    }

    /// The next live card beside `id` in the visible stack, or the previous one if it is last.
    private func visibleNeighbor(of id: UUID) -> UUID? {
        let visible = visibleItems.filter { !isTrashing($0.id) }
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return nil }
        return visible[(index + 1)...].first?.id ?? visible[..<index].last?.id
    }

    /// Moves the keyboard `offset` cards on (-1 is the card above, an older one); the card it lands on, if any.
    @discardableResult
    func move(by offset: Int) -> QuickAccessItem? {
        let items = liveItems
        guard let selectedID, let index = items.firstIndex(where: { $0.id == selectedID }) else { return nil }
        let target = index + offset
        guard items.indices.contains(target) else { return nil }
        select(items[target].id)
        return items[target]
    }

    /// A key of the table arrived: done on the card that has the keyboard. False when no card has it.
    private func performKeyed(_ command: CardCommand) -> Bool {
        // ⌘Z brings back the card moved to the Trash last, whichever card has the ring.
        if command == .undoTrash { return undoTrash() }
        if let selectedID, let item = item(selectedID) {
            perform(command, on: item, keyed: true)
            return true
        }
        // Escape always gives the keyboard back while the panel holds it, even if no live card is ringed.
        if command == .releaseKeyboard, panel?.isKeyWindow == true {
            endKeyboard()
            return true
        }
        return false
    }

    /// Keep the source alive while an action consumes it. Failure or cancellation leaves the card available.
    private var completing: [UUID: UUID] = [:]

    /// `keepsCard`: the card stays once the action succeeds, as it does after a copy made with Option.
    private func complete(
        _ item: QuickAccessItem, showsCopyConfirmation: Bool = false, keepsCard: Bool = false, action: @escaping () async -> Bool
    ) {
        Task { await finish(item, showsCopyConfirmation: showsCopyConfirmation, keepsCard: keepsCard, action: action) }
    }

    private func finish(_ item: QuickAccessItem, showsCopyConfirmation: Bool = false, keepsCard: Bool = false, action: () async -> Bool) async {
        guard self.item(item.id) != nil, !isTrashing(item.id), completing[item.id] == nil else { return }
        let completion = UUID()
        completing[item.id] = completion
        hold(.action, for: item.id, if: true)
        let succeeded = await action()
        guard completing[item.id] == completion else { return }
        let shouldClose = actions.preferences().closesAfterAction && !keepsCard
        if succeeded, showsCopyConfirmation {
            stack?.showCopied(item.id)
            if shouldClose {
                try? await Task.sleep(for: .milliseconds(900))
                guard completing[item.id] == completion else { return }
            }
        }
        completing[item.id] = nil
        hold(.action, for: item.id, if: false)
        if succeeded, shouldClose { dismiss(item.id) }
    }

    // MARK: Commands

    /// What a card is told to do by its buttons, its menu, VoiceOver, or the keyboard: every way in comes here, so
    /// each command is done one way. `keyed`: it came from a key, and one that takes the person to a window or a
    /// panel, or closes the card, gives the keyboard back to the app in front first, as the click that would have
    /// done it with the pointer never came. Close All gives it back however it was asked for: no card is left to hold it.
    func perform(_ command: CardCommand, on item: QuickAccessItem, keyed: Bool) {
        if firstCaptureHint?.captureID == item.id { dismissFirstCaptureHint() }
        // A card waiting to go to the Trash only comes back, or lets go of the keyboard.
        guard !isTrashing(item.id) else {
            if command == .undoTrash { undoTrash(item.id) }
            else if command == .releaseKeyboard { endKeyboard() }
            return
        }
        switch command {
        case .copy:
            if keyed { endKeyboard() }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            complete(item, showsCopyConfirmation: true, keepsCard: keepOpen) { [self] in await actions.copy(item) }
        case .copyAndKeep:
            complete(item, showsCopyConfirmation: true, keepsCard: true) { [self] in await actions.copy(item) }
        case .save:
            if keyed { endKeyboard() }
            let current = self.item(item.id) ?? item
            if current.validatedSavedURL != nil {
                // Already saved: reveal the saved copy in Finder without dismissing the card.
                actions.reveal(current)
                return
            }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            complete(current, keepsCard: keepOpen) { [self] in
                await save(current, .save).url != nil
            }
        case .saveAs:
            if keyed { endKeyboard() }
            let keepOpen = !keyed && NSEvent.modifierFlags.contains(.option)
            complete(item, keepsCard: keepOpen) { [self] in await save(item, .saveAs).url != nil }
        case .annotate:
            if keyed { endKeyboard() }
            actions.annotate(item)
        case .open:
            if keyed { endKeyboard() }
            actions.open(item)
        case .reveal:
            actions.reveal(item)
        case .recognizeText:
            if keyed { endKeyboard() }
            actions.recognizeText(item)
        case .copyText:
            copyText(item)
        case .print:
            if keyed { endKeyboard() }
            complete(item) { [self] in await actions.print(item) }
        case .pin:
            if keyed { endKeyboard() }
            complete(item) { [self] in await actions.pin(item) }
        case .upload:
            // Asked again: a key arrives without a menu having been read.
            if !actions.sharing.menu().isHidden { actions.sharing.upload(item, nil) }
        case .uploadTo(let destination):
            actions.sharing.upload(item, destination)
        case .cancelUpload:
            actions.sharing.cancel(item)
        case .retryUpload:
            actions.sharing.retry(item)
        case .copyLink:
            guard actions.sharing.hasLink(item) else { return }
            actions.sharing.copyLink(item)
            if actions.preferences().closesAfterAction { dismiss(item.id) }
            if keyed { endKeyboard() }
        case .deleteFromStorage:
            actions.sharing.deleteFromStorage(item)
        case .quickLook:
            toggleQuickLook(of: item)
        case .picture(let change):
            // Asked again: a key arrives without a menu having been read.
            guard actions.pictureChangeOffer(item).availability == .available else { return NSSound.beep() }
            actions.changePicture(item, change)
        case .moveToTrash:
            trash(item)
        case .undoTrash:
            // Only a card waiting to go comes back (above); ⌘Z, which brings back the last one, never reaches here.
            break
        case .releaseKeyboard:
            endKeyboard()
        case .close:
            dismiss(item.id)
            if keyed { endKeyboard() }
        case .saveAll:
            if keyed { endKeyboard() }
            saveAll()
        case .closeAll:
            dismissAll()
            endKeyboard()
        case .selectOlder:
            move(by: -1)
            refreshPreview()
        case .selectNewer:
            move(by: 1)
            refreshPreview()
        }
    }

    /// The Copy Text reading going on each card: asked again, the newer one is the one the card waits for.
    private var readingText: [UUID: UUID] = [:]

    /// Copy Text: the screenshot's text goes to the clipboard and the card says how much, or that it held none, and
    /// stays, held from closing by itself while it is read. A reading overtaken by a newer copy says nothing.
    private func copyText(_ item: QuickAccessItem) {
        guard item.kind == .screenshot else { return }
        let reading = UUID()
        readingText[item.id] = reading
        hold(.reading, for: item.id, if: true)
        Task {
            let copy = await actions.copyText(item)
            guard readingText[item.id] == reading else { return }
            readingText[item.id] = nil
            hold(.reading, for: item.id, if: false)
            guard self.item(item.id) != nil, !isTrashing(item.id) else { return }
            stack?.showTextCopy(copy, on: item.id)
        }
    }

    private func toggleQuickLook(of item: QuickAccessItem) {
        guard let stack else { return }
        hoverPreviewShortcut.stop()
        if item.kind == .screenshot, let preview = actions.preview {
            endKeyboard()
            preview(item)
            return
        }
        if stack.quickLook.isShowing {
            stack.quickLook.close()
            return
        }
        _ = beginStackQuickLookFocusReturn(for: item.id)
        focus(on: item.id)
        stack.quickLook.show(item.fileURL)
    }

    @discardableResult
    func beginStackQuickLookFocusReturn(for id: UUID) -> Bool {
        guard liveItems.contains(where: { $0.id == id }) else { return false }
        quickLookFocusReturn = StackQuickLookReturn(token: UUID(), originID: id)
        return true
    }

    private func refreshPreview() {
        guard let selectedID, let item = item(selectedID), stack?.quickLook.isShowing == true else { return }
        stack?.quickLook.replace(with: item.fileURL)
    }
}

extension CardUpload {
    /// Whether a card shows this upload and is kept from closing: one going, or one that failed and offers Retry.
    fileprivate var holdsCard: Bool {
        switch self {
        case .uploading, .failed: true
        case .finished: false
        }
    }
}

/// A transparent floating panel that never takes focus from the app being worked in. The cards draw
/// their own shadows. It takes the keys only when asked to (a click on a card, or the shortcut), and then
/// without bringing the app forward.
final class QuickAccessPanel: NSPanel {
    /// Whether the panel may become key: set when a card is clicked or the keyboard is asked for, and taken
    /// away when the keys go back.
    var allowsKey = false
    /// The panel gave up the keys.
    var onResignKey: (() -> Void)?
    /// Whether completing an action (drag-out, share) closes the card automatically.
    var closesAfterAction: () -> Bool = { true }
    /// Live screenshot cards currently in the stack, for multi-card Collage/PDF actions.
    var screenshotCardCount: () -> Int = { 0 }
    var onCombineAllIntoCollage: (() -> Void)?
    var onExportAllAsPDF: (() -> Void)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        // A step above pins, which share the floating level: a card that comes and goes stays on top.
        level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // The buttons' names show while the app in front is another's, as it nearly always is.
        allowsToolTipsWhenApplicationIsInactive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}
