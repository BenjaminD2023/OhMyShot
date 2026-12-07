import AppKit
import OMSCore
import OMSDesign

/// What All-In-One does with an area: capture it (with a follow-up such as copying or pinning, or as Settings say),
/// mark it up in place, start a Self-Timer countdown, read or translate its text, pick a color, capture it scrolling,
/// or record it.
public enum AllInOneChoice: Equatable, Sendable {
    case screenshot(CaptureAction?)
    case markUp
    case selfTimer(Int?)
    case text
    case translate
    case color
    case scroll
    case record

    var usesWindowSnapshots: Bool {
        switch self {
        case .screenshot, .text, .translate: true
        case .markUp, .selfTimer, .color, .scroll, .record: false
        }
    }
}

/// What All-In-One shows once an area is chosen: the area framed on the dimmed screen with its corners and edges to
/// adjust it, as a recording's is, and a bar under it with every way to take it. A drag outside the frame chooses a
/// new area.
///
/// Keys: Return (or a double click inside) captures; ⌘C and ⌘S capture and copy or save; E annotates, P pins, U
/// uploads (when a destination is set up); O reads the text, S captures scrolling, R records; F captures the whole
/// display. The arrows move the area a point, ten with Shift; with Option they grow or shrink it from its right and
/// bottom edges. On a frozen screen B fits the area to what it holds, and B again or ⌘Z puts it back. Escape ends an
/// adjustment, then the whole capture.
///
/// Capture Area and Annotate Area open the same frame with Tab, for a size typed or a shape kept: its bar then holds
/// Capture, the size fields, the ratio chip, and Cancel, and its keys are Return, the arrows, B and ⌘Z, Tab (to the
/// width, to type it), and Escape. The keys stay with the frame until Tab or a click gives them to a field, so Return
/// captures.
///
/// Flipped: points from the display's top-left corner, as the frame's drawing expects.
final class AllInOneSetupView: AreaSetupView<AllInOneActionBar> {
    /// What the frame is for: every way to take the area, or Capture Area's size and shape alone.
    enum Kind {
        case allInOne
        case sizing
    }

    /// Where leaving All-In-One's framed area returns to without ending the session.
    enum ExitTarget: Equatable, Sendable {
        /// Clear the framed area and return to free area selection (Delete / Backspace).
        case area
        /// Switch directly into window hover selection (Space).
        case window
        /// Open the window preview picker (W).
        case windowPicker
    }

    /// A way to take the area was chosen: the choice and the area in global points.
    var onChoose: ((AllInOneChoice, CGRect, Bool) -> Void)?
    /// The user cleared the framed area or switched to window selection from All-In-One's area setup.
    var onReturnToSelection: ((ExitTarget) -> Void)?
    /// A shape was chosen on the ratio chip of Capture Area's size control: the shape Shift keeps from now on.
    var onShapeKept: ((AspectRatio) -> Void)?
    /// Called when the initial window selection becomes an edited area.
    var onAreaAdjusted: ((CGRect) -> Void)?

    private let offersUpload: Bool
    private let kind: Kind
    private let annotates: Bool
    private var windowFrames: [CGRect]
    private var windowPixelSize: CGSize?
    private var windowSnapshotStatus: String?
    private var windowOutputPixelSize: CGSize?

    func setWindowSnapshotStatus(_ status: String?) {
        windowSnapshotStatus = status
        placeBar()
        setAccessibilityValue(status ?? pixelReading)
    }

    @discardableResult
    func updateConfirmedWindowGeometry(_ frames: [CGRect], outputPixelSize: CGSize? = nil) -> Bool {
        guard !windowFrames.isEmpty else { return false }
        let visibleFrames = frames.compactMap { frame -> CGRect? in
            let clipped = frame.intersection(display.frame)
            return clipped.isNull || clipped.isEmpty ? nil : clipped
        }
        guard let first = visibleFrames.first else { return false }
        windowFrames = frames
        windowPixelSize = outputPixelSize
        area = visibleFrames.dropFirst().reduce(first) { $0.union($1) }
        update()
        return true
    }

    /// The area in global points.
    private(set) var area: CGRect
    private var manualBarOrigin: CGPoint?
    private var barHiddenByUser = false
    /// The shape kept while the area is resized or a size typed; nil for any shape.
    private(set) var ratio: AspectRatio?

    /// `ratio` is the shape already kept when the frame opens; the area is not reshaped to it here.
    /// `showsCopy`: whether the bar has a Copy chip, which only while Settings don't copy every capture says more than
    /// Capture does; Command-C copies either way.
    init(
        display: DisplayInfo, area: CGRect, offersUpload: Bool, showsCopy: Bool = true, kind: Kind = .allInOne,
        ratio: AspectRatio? = nil, windowFrames: [CGRect] = [], toolbarHidden: Bool = false, annotates: Bool = false,
        defaultSelfTimerDelay: Int = 5
    ) {
        self.offersUpload = offersUpload
        self.kind = kind
        self.annotates = annotates
        self.windowFrames = windowFrames
        self.area = area
        self.ratio = ratio
        super.init(display: display, bar: AllInOneActionBar(
            offersUpload: offersUpload, showsCopy: showsCopy, sizingOnly: kind == .sizing, annotates: annotates,
            defaultSelfTimerDelay: defaultSelfTimerDelay
        ))
        barHiddenByUser = toolbarHidden
        bar.onChoose = { [weak self] choice in self?.choose(choice) }
        bar.onCancel = { [weak self] in self?.onCancel?() }
        bar.onHide = { [weak self] in self?.setBarHidden(true) }
        bar.onMove = { [weak self] delta, point in
            guard let self else { return }
            moveBar(by: delta)
            updateCursor(at: convert(point, from: nil))
        }
        bar.onSize = { [weak self] width, height in self?.type(width: width, height: height) }
        bar.onRatio = { [weak self] ratio in self?.keep(ratio) }
        bar.onDoneTyping = { [weak self] in
            guard let self else { return }
            window?.makeFirstResponder(self)
        }
        setAccessibilityLabel(String(localized: "Capture area", bundle: .module))
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Every key, Upload's only while it is offered, and B's only where it can fit the area.
    private var instructions: String {
        canFitToContent ? Sentences.joined(keys, Self.fitHelp) : keys
    }

    private var keys: String {
        if kind == .sizing {
            if annotates {
                return String(localized: "Press Return to annotate the area. The arrow keys move the area; with Option they resize it. Tab goes to its width and height in pixels, to type them, and the aspect ratio button keeps a shape. Press Escape to cancel.", bundle: .module)
            }
            return String(localized: "Press Return to capture the area. The arrow keys move the area; with Option they resize it. Tab goes to its width and height in pixels, to type them, and the aspect ratio button keeps a shape. Press Escape to cancel.", bundle: .module)
        }
        return offersUpload
            ? String(localized: "Press Return to capture the area, Command-C to copy it, Command-S to save it, or Command-E to open in the editor. E marks up in place, P pins, U uploads, D starts a self-timer, O copies its text, T translates it, C picks a color, S starts a scrolling capture, R records it, and F captures the whole screen. Press Delete to clear the area, or W or Space to choose a window. The arrow keys move the area; with Option they resize it. Tab goes to its width and height in pixels, to type them. Press Escape to cancel.", bundle: .module)
            : String(localized: "Press Return to capture the area, Command-C to copy it, Command-S to save it, or Command-E to open in the editor. E marks up in place, P pins, D starts a self-timer, O copies its text, T translates it, C picks a color, S starts a scrolling capture, R records it, and F captures the whole screen. Press Delete to clear the area, or W or Space to choose a window. The arrow keys move the area; with Option they resize it. Tab goes to its width and height in pixels, to type them. Press Escape to cancel.", bundle: .module)
    }

    private var toolbarInstructions: String {
        String(localized: "Press H to hide or show the toolbar.", bundle: .module)
    }

    /// Every key as things stand: B's from the moment the frozen frame under the area arrives.
    override func accessibilityHelp() -> String? { instructions + " " + toolbarInstructions }

    /// Says what to do next: on the overlay by now, so B is named where the screen is frozen.
    override func begin() {
        VoiceOver.announce(instructions + " " + toolbarInstructions, from: self)
    }

    override var adjustableArea: CGRect? { area }

    override var keptRatio: CGFloat? { ratio?.value }

    override func areaAdjusted(_ area: CGRect) {
        self.area = area
        if !windowFrames.isEmpty {
            windowFrames = []
            windowPixelSize = nil
            onAreaAdjusted?(area)
        }
        update()
    }

    override func primaryAction() {
        choose(.screenshot(nil))
    }

    /// The size fields take an I-beam: they can be typed in.
    override func cursor(overBarAt point: CGPoint) -> NSCursor {
        bar.sizeFieldFrames.contains { convert($0, from: bar).insetBy(dx: -6, dy: -4).contains(point) } ? .iBeam : .arrow
    }

    /// The area's size in pixels, as it will be captured.
    private var pixelReading: String {
        AreaFrame.pixelReading(pixelSize, pixelsPerPoint: 1)
    }

    /// What the bar shows of the size and the shape, for tests.
    var barSummary: String { bar.shownSummary }

    /// How many ways to take the area the bar offers, for tests.
    var barChoiceCount: Int { bar.choiceCount }

    /// The primary action chip's title ("Capture" or "Annotate"), for tests.
    var primaryActionTitle: String { bar.primaryActionTitle }

    /// The area's size in pixels.
    private var pixelSize: CGSize {
        if let windowPixelSize { return windowPixelSize }
        let bounds = windowFrames.reduce(CGRect.null) { $0.union($1) }
        let size = bounds.isNull ? area.size : bounds.size
        let scale = display.pixelsPerPoint
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    private func update() {
        chrome.selection = frameRect
        let localWindowFrames = windowFrames.compactMap { frame -> CGRect? in
            let clipped = frame.intersection(display.frame)
            guard !clipped.isNull, !clipped.isEmpty else { return nil }
            return AreaFrame.local(clipped, on: display)
        }
        chrome.selectionPath = localWindowFrames.isEmpty ? nil : OverlayView.roundedWindowPath(localWindowFrames)
        chrome.selectionMaskPath = localWindowFrames.isEmpty
            ? nil
            : SelectionChromeView.unionPath(OverlayView.roundedWindowPaths(localWindowFrames))
        chrome.showsHandles = localWindowFrames.isEmpty
        bar.show(pixelSize: pixelSize, ratio: ratio)
        placeBar()
        setAccessibilityValue(pixelReading)
    }

    /// The size shows in the bar's fields; while the area is adjusted the bar steps aside and the size reading takes
    /// its place above the area's corner.
    override func placeBar() {
        let size = bar.fittingSize
        if let origin = manualBarOrigin {
            let room = bounds.insetBy(dx: 8, dy: 8)
            let kept = CGPoint(
                x: min(max(origin.x, room.minX), max(room.minX, room.maxX - size.width)),
                y: min(max(origin.y, room.minY), max(room.minY, room.maxY - size.height))
            )
            bar.frame = CGRect(origin: kept, size: size)
            manualBarOrigin = kept
        } else {
            bar.frame = AreaFrame.barFrame(size: size, for: frameRect, in: bounds)
        }
        bar.isHidden = barHiddenByUser || adjustment != nil
        chrome.avoiding = bar.isHidden ? .null : bar.frame
        chrome.toolbarFrame = bar.isHidden ? .null : bar.frame
        chrome.reading = windowSnapshotStatus ?? (bar.isHidden ? pixelReading : "")
    }

    override func layout() {
        super.layout()
        placeBar()
    }

    private func moveBar(by delta: CGVector) {
        guard !bar.isHidden else { return }
        // The setup view is flipped; the grip's deltas are in the window's upward-positive space.
        manualBarOrigin = CGPoint(x: bar.frame.minX + delta.dx, y: bar.frame.minY - delta.dy)
        placeBar()
        window?.invalidateCursorRects(for: self)
    }

    private func setBarHidden(_ hidden: Bool) {
        if hidden { endTyping() }
        barHiddenByUser = hidden
        placeBar()
        window?.invalidateCursorRects(for: self)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: hidden
                ? String(localized: "Toolbar hidden. Press H to show it.", bundle: .module)
                : String(localized: "Toolbar shown.", bundle: .module),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        if let window { updateCursor(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    /// Keeps `ratio` (nil: any shape), reshaping the area to it at once around its middle.
    private func keep(_ ratio: AspectRatio?) {
        // A size being typed is set first, under the shape it was typed for.
        endTyping()
        let changed = self.ratio != ratio
        self.ratio = ratio
        if let ratio {
            if changed { clearFit() }
            let before = area
            let local = AreaFrame.local(area, on: display)
            setArea(AreaFrame.shaped(local, to: ratio.value, in: bounds))
            // `setArea` deliberately skips `areaAdjusted` when snapping leaves the geometry unchanged. The ratio chip
            // still needs to reflect the newly kept shape, without clearing a selected window outline on a no-op resize.
            if area == before { update() }
            if kind == .sizing { onShapeKept?(ratio) }
        } else {
            update()
        }
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// A width or a height typed in pixels: the other follows the shape kept, if any; the area keeps its top-left
    /// corner and stays on the display.
    private func type(width: Int?, height: Int?) {
        let scale = display.pixelsPerPoint
        var size = area.size
        if let width { size.width = CGFloat(width) / scale }
        if let height { size.height = CGFloat(height) / scale }
        if let ratio {
            if width != nil { size.height = size.width / ratio.value } else if height != nil { size.width = size.height * ratio.value }
        }
        size.width = max(size.width, minimumSide)
        size.height = max(size.height, minimumSide)
        var sized = AreaFrame.sized(AreaFrame.local(area, on: display), to: size, in: bounds)
        // Cut to the display, a shape kept stays kept.
        if let ratio, abs(sized.width / sized.height - ratio.value) > 0.001 { sized = AreaFrame.shaped(sized, to: ratio.value, in: bounds) }
        setArea(sized)
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    private func choose(_ choice: AllInOneChoice, area: CGRect? = nil, wholeDisplay: Bool = false) {
        if case .screenshot(.upload) = choice, !offersUpload {
            NSSound.beep()
            onNotice?(String(localized: "No upload destination is set up. Add one in Settings › Sharing.", bundle: .module))
            return
        }
        // A size being typed is set first: what is taken is what the fields say.
        endTyping()
        onChoose?(choice, area ?? self.area, wholeDisplay)
    }

    /// Sets a size being typed in the bar's fields, and takes the keys back from them.
    private func endTyping() {
        if window?.firstResponder is NSText { window?.makeFirstResponder(self) }
    }

    /// Sets the area to `rect` (this view's points), on the display's pixels and at least the smallest size; false
    /// when it does not fit on the display.
    @discardableResult
    override func setArea(_ rect: CGRect) -> Bool {
        // With a shape kept, cutting the area to the display would change its shape: it stops at the edge instead.
        if ratio != nil, !bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect) { return false }
        return super.setArea(rect)
    }

    // MARK: Input

    override func mouseMoved(with event: NSEvent) {
        updateCursor(event)
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor(event)
    }

    private func updateCursor(_ event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    private func updateCursor(at point: CGPoint) {
        guard adjustment == nil else { return }
        if !bar.isHidden, bar.frame.contains(point) || bar.isDragging {
            if bar.isDragging || bar.dragHandleFrame.contains(convert(point, to: bar)) {
                return (bar.isDragging ? NSCursor.closedHand : NSCursor.openHand).set()
            }
            // The size fields take an I-beam: they can be typed in.
            let overField = bar.sizeFieldFrames.contains { convert($0, from: bar).insetBy(dx: -6, dy: -4).contains(point) }
            return (overField ? NSCursor.iBeam : NSCursor.arrow).set()
        }
        if let handle = AreaFrame.handle(at: point, of: frameRect, in: bounds) { return AreaFrame.cursor(for: handle).set() }
        (frameRect.contains(point) ? NSCursor.openHand : NSCursor.crosshair).set()
    }


    /// Escape, Return, Enter, and arrow keys as every setup has them; Tab and the letters All-In-One's own.

    override func keyDown(with event: NSEvent) {
        if answersKeyList(event) { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.charactersIgnoringModifiers?.lowercased() == "h",
           flags.intersection([.command, .control, .option, .shift]).isEmpty,
           !(window?.firstResponder is NSText) {
            setBarHidden(!barHiddenByUser)
            return
        }
        switch event.keyCode {
        case 53, 36, 76, 123, 124, 125, 126: // Escape, Return, Enter, Arrows
            super.keyDown(with: event)
        case 48: // Tab: to the width, to type it.
            bar.focusWidth()
        case 51, 117: // Delete / Backspace: clear the framed area and return to free selection.
            guard kind == .allInOne, !(window?.firstResponder is NSText), !flags.contains(.command), !flags.contains(.control), !event.isARepeat else {
                return super.keyDown(with: event)
            }
            codeChips.dismissCard()
            onReturnToSelection?(.area)
        case 49: // Space: leave area setup for direct window pointing.
            guard kind == .allInOne, !(window?.firstResponder is NSText), flags.intersection([.command, .control, .option]).isEmpty, !event.isARepeat else {
                return super.keyDown(with: event)
            }
            codeChips.dismissCard()
            onReturnToSelection?(.window)
        default:
            let character = event.charactersIgnoringModifiers?.lowercased()
            // Capture Area's size control has only its own keys: the letters take an area every other way.
            guard kind == .allInOne, !(window?.firstResponder is NSText), !flags.contains(.command), !flags.contains(.control) else { return super.keyDown(with: event) }
            if character == "f" {
                // The whole display, at once.
                choose(.screenshot(nil), area: display.frame, wholeDisplay: true)
            } else if character == "w", flags.intersection([.shift, .option]).isEmpty, !event.isARepeat {
                codeChips.dismissCard()
                onReturnToSelection?(.windowPicker)
            } else if let choice = Self.choice(for: character) {
                choose(choice)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    /// ⌘C, ⌘S, and ⌘E take the area here, before the main menu's Copy and Save would.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // While a size is typed, ⌘C and the others are the field's own.
        guard kind == .allInOne, flags == .command, !(window?.firstResponder is NSText) else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": choose(.screenshot(.copy))
        case "s": choose(.screenshot(.save))
        case "e": choose(.screenshot(.annotate))
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    /// The letter keys' choices for the area (F, the whole display, aside): E marks up in place, P pins, U uploads,
    /// D starts a self-timer, O reads text, T translates, C picks a color, S scrolls, and R records.
    static func choice(for character: String?) -> AllInOneChoice? {
        switch character {
        case "e": .markUp
        case "p": .screenshot(.pin)
        case "u": .screenshot(.upload)
        case "d": .selfTimer(nil)
        case "c": .color
        default: character.flatMap(AllInOneBar.Choice.init(key:))?.purpose
        }
    }

    #if DEBUG
    var debugBarState: (frame: CGRect, isHidden: Bool, dragHandleFrame: CGRect) {
        (bar.frame, bar.isHidden, bar.convert(bar.dragHandleFrame, to: self))
    }

    func debugMoveBar(by windowDelta: CGVector) { moveBar(by: windowDelta) }
    func debugHideBar() { setBarHidden(true) }

    /// Presses a key in the frame as the keyboard would (`return`, `escape`, a letter, `cmd-c`, `left`…), or
    /// with nil only reads; for scripted checks. Returns the area and its reading.
    func debugAct(_ action: String?) -> String {
        let summary = "area=\(NSStringFromRect(area)) reading=\(pixelReading) upload=\(offersUpload)"
        guard let action else { return summary + " ratio=\(ratio?.label ?? "free")" }
        if action.hasPrefix("size=") {
            let parts = action.dropFirst(5).split(separator: "x").map { Int($0) }
            type(width: parts.first ?? nil, height: parts.count > 1 ? parts[1] : nil)
            return summary
        }
        if action.hasPrefix("width=") { type(width: Int(action.dropFirst(6)), height: nil); return summary }
        // Every chip and size field in its hover fill, for renders.
        if action == "fills" { bar.debugFillsAll = true; return summary }
        if action.hasPrefix("height=") { type(width: nil, height: Int(action.dropFirst(7))); return summary }
        if action.hasPrefix("ratio=") {
            let parts = action.dropFirst(6).split(separator: ":").compactMap { Double($0) }
            keep(parts.count == 2 ? AspectRatio(width: parts[0], height: parts[1]) : nil)
            return summary
        }
        let keys: [String: (UInt16, String, NSEvent.ModifierFlags)] = [
            "return": (36, "\r", []), "escape": (53, "\u{1b}", []), "left": (123, "", []), "right": (124, "", []),
            "down": (125, "", []), "up": (126, "", []), "opt-right": (124, "", .option), "shift-down": (125, "", .shift),
            "cmd-c": (8, "c", .command), "cmd-s": (1, "s", .command), "cmd-e": (14, "e", .command), "tab": (48, "\t", []),
            "cmd-a": (0, "a", .command), "cmd-z": (6, "z", .command), "backspace": (51, "\u{7F}", []),
            "delete": (117, "\u{F728}", []), "space": (49, " ", []),
        ]
        let (code, characters, flags) = keys[action] ?? (0, action, [])
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return summary }
        if flags.contains(.command) {
            // As AppKit does: the main menu's key equivalents first (Select All, Undo for a field being typed in),
            // then down the window's views, which reaches this view whatever has the keyboard.
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
                let editor = window?.firstResponder as? NSTextView
                return summary + " (menu) text=\(editor?.string ?? "-") allowsUndo=\(editor?.allowsUndo ?? false) canUndo=\(editor?.undoManager?.canUndo ?? false)"
            }
            if let window { _ = window.contentView?.performKeyEquivalent(with: event) } else { _ = performKeyEquivalent(with: event) }
        } else if let window, window.firstResponder is NSText {
            // A size being typed: the key goes where a pressed one would, the field's editor.
            window.firstResponder?.keyDown(with: event)
            return summary + " typing=\((window.firstResponder as? NSText)?.string ?? "")"
        } else {
            keyDown(with: event)
        }
        return summary
    }
    #endif
}

/// The bar under All-In-One's area: Capture (Return), then capture-and-copy, -save, -annotate, -pin, and -upload
/// (with a destination set up), then the area's text, a scrolling capture, and a recording; and Cancel.
final class AllInOneActionBar: CapsuleBar {
    var onChoose: ((AllInOneChoice) -> Void)?
    var onCancel: (() -> Void)?
    var onHide: (() -> Void)?
    var onMove: ((CGVector, CGPoint) -> Void)?
    var isDragging: Bool { handle.isDragging }
    var dragHandleFrame: CGRect { handle.convert(handle.bounds, to: self) }
    private let handle = CaptureBarHandle()
    /// A width or a height typed, in pixels; nil for the side not typed.
    var onSize: ((Int?, Int?) -> Void)?
    /// A shape chosen to keep, or nil for any.
    var onRatio: ((AspectRatio?) -> Void)?
    /// Typing ended (Return, Escape, or Tab past the height): the frame takes the keys again.
    var onDoneTyping: (() -> Void)?
    private var choices: [ObjectIdentifier: AllInOneChoice] = [:]
    private let sizeFields = AreaSizeFields()
    private var timerChip: BarButton?
    private let defaultSelfTimerDelay: Int
    private var ratioChip: BarButton!
    /// The ratio chip's width while it shows its symbol alone.
    private var squareRatioChip: NSLayoutConstraint?
    private var ratio: AspectRatio?
    private(set) var primaryActionTitle: String = ""

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    #if DEBUG
    override var debugFillsAll: Bool {
        didSet { sizeFields.debugFillsAll = debugFillsAll }
    }
    #endif

    /// Shows the area's size and the shape kept; a field being typed in keeps what is typed.
    func show(pixelSize: CGSize, ratio: AspectRatio?) {
        sizeFields.show(pixelSize)
        guard ratio != self.ratio else { return }
        self.ratio = ratio
        // Kept, the chip names the shape beside its symbol; else it is the symbol alone, square.
        if let ratio {
            squareRatioChip?.isActive = false
            ratioChip.imagePosition = .imageLeading
            setTitle(ratio.label, of: ratioChip)
        } else {
            ratioChip.attributedTitle = NSAttributedString(string: "")
            ratioChip.imagePosition = .imageOnly
            squareRatioChip?.isActive = true
        }
        ratioChip.setAccessibilityLabel(String(localized: "Aspect Ratio", bundle: .module))
        ratioChip.setAccessibilityValue(ratio?.label ?? String(localized: "Any shape", bundle: .module))
        setOn(ratio != nil, ratioChip)
    }

    /// Puts the cursor in the width, to type it.
    func focusWidth() {
        sizeFields.focusWidth()
    }

    /// The size fields' frames in the bar's space, for the frame's cursor.
    var sizeFieldFrames: [CGRect] { sizeFields.fieldFrames.map { sizeFields.convert($0, to: self) } }

    /// How many ways to take the area the bar offers, for tests.
    var choiceCount: Int { choices.count + (timerChip != nil ? 1 : 0) }

    /// What the size fields and the ratio chip show, for tests: "640 × 360 16:9".
    var shownSummary: String {
        "\(sizeFields.shownText) \(ratioChip.attributedTitle.string.isEmpty ? "any" : ratioChip.attributedTitle.string)"
    }

    @objc private func ratioClicked() {
        let menu = NSMenu()
        let any = NSMenuItem(title: String(localized: "Any Shape", bundle: .module), action: #selector(ratioChosen(_:)), keyEquivalent: "")
        any.target = self
        any.state = ratio == nil ? .on : .off
        menu.addItem(any)
        menu.addItem(.separator())
        for (index, preset) in AspectRatio.presets.enumerated() {
            if index == 1 || index == 6 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: preset.label, action: #selector(ratioChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = [preset.width, preset.height]
            item.state = ratio == preset ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(under: ratioChip)
    }

    @objc private func ratioChosen(_ sender: NSMenuItem) {
        guard let sides = sender.representedObject as? [CGFloat], sides.count == 2 else {
            onRatio?(nil)
            return
        }
        onRatio?(AspectRatio(width: sides[0], height: sides[1]))
    }

    @objc private func timerClicked() {
        guard let timerChip else { return }
        let menu = NSMenu()
        var delays = SelfTimerDelayBar.defaultDelays
        if !delays.contains(defaultSelfTimerDelay) {
            delays.append(defaultSelfTimerDelay)
            delays.sort()
        }
        let immediate = NSMenuItem(
            title: String(localized: "Start Timer (\(defaultSelfTimerDelay)s)", bundle: .module),
            action: #selector(timerChosen(_:)),
            keyEquivalent: ""
        )
        immediate.target = self
        immediate.tag = defaultSelfTimerDelay
        menu.addItem(immediate)
        menu.addItem(.separator())
        for seconds in delays {
            let item = NSMenuItem(
                title: String(localized: "\(seconds) seconds", bundle: .module),
                action: #selector(timerChosen(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = seconds
            item.state = seconds == defaultSelfTimerDelay ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(under: timerChip)
    }

    @objc private func timerChosen(_ sender: NSMenuItem) {
        onChoose?(.selfTimer(sender.tag > 0 ? sender.tag : nil))
    }

    /// `sizingOnly` is Capture Area's (or Annotate Area's) size control: Capture/Annotate, the size, the shape,
    /// and Cancel, without the other ways to take the area.
    init(offersUpload: Bool, showsCopy: Bool = true, sizingOnly: Bool = false, annotates: Bool = false, defaultSelfTimerDelay: Int = 5) {
        self.defaultSelfTimerDelay = max(defaultSelfTimerDelay, 1)
        super.init()
        addView(handle)
        handle.onMove = { [weak self] delta, point in self?.onMove?(delta, point) }
        let isAnnotateSizing = sizingOnly && annotates
        let primaryTitle = isAnnotateSizing
            ? String(localized: "Annotate", bundle: .module)
            : String(localized: "Capture", bundle: .module)
        let primarySymbol = isAnnotateSizing ? "pencil.and.scribble" : "camera.viewfinder"

        // With every capture copied, Capture copies too, and says so; Copy would do the same.
        let captureHelp = isAnnotateSizing
            ? String(localized: "Annotate the area (Return)", bundle: .module)
            : showsCopy || sizingOnly
            ? String(localized: "Capture the area (Return)", bundle: .module)
            : String(localized: "Capture and copy the area (Return or ⌘C)", bundle: .module)
        primaryActionTitle = primaryTitle
        let capture = add(.screenshot(nil), symbol: primarySymbol, title: primaryTitle, help: captureHelp)
        setTitle(primaryTitle, of: capture, emphasized: true)
        if !sizingOnly {
            addDivider()
            if showsCopy {
                add(.screenshot(.copy), symbol: "doc.on.doc", label: String(localized: "Copy", bundle: .module), help: String(localized: "Capture and copy (⌘C)", bundle: .module))
            }
            add(.screenshot(.save), symbol: "square.and.arrow.down", label: String(localized: "Save", bundle: .module), help: String(localized: "Capture and save to the export folder (⌘S)", bundle: .module))
            add(.markUp, symbol: "pencil.and.scribble", label: String(localized: "Mark Up", bundle: .module), help: String(localized: "Mark up the area in place (E) · ⌘E opens in editor", bundle: .module))
            add(.screenshot(.pin), symbol: "pin", label: String(localized: "Pin", bundle: .module), help: String(localized: "Capture and pin to the screen (P)", bundle: .module))
            if offersUpload {
                add(.screenshot(.upload), symbol: "icloud.and.arrow.up", label: String(localized: "Upload", bundle: .module), help: String(localized: "Capture and upload (U)", bundle: .module))
            }
            addDivider()
            let timer = addChip(
                symbol: "timer", title: nil,
                help: String(localized: "Capture after a delay (D)", bundle: .module),
                target: self, action: #selector(timerClicked)
            )
            timer.setAccessibilityLabel(String(localized: "Self-Timer", bundle: .module))
            timerChip = timer
            add(.text, symbol: "text.viewfinder", label: String(localized: "Capture Text", bundle: .module), help: String(localized: "Copy the text in the area (O)", bundle: .module))
            add(.translate, symbol: "translate", label: String(localized: "Translate", bundle: .module), help: String(localized: "Translate the text in the area (T)", bundle: .module))
            add(.color, symbol: "eyedropper", label: String(localized: "Pick Color", bundle: .module), help: String(localized: "Pick a color from the screen (C)", bundle: .module))
            add(.scroll, symbol: "arrow.up.and.down.text.horizontal", label: String(localized: "Scrolling Capture", bundle: .module), help: String(localized: "Capture the area as it scrolls (S)", bundle: .module))
            add(.record, symbol: "record.circle", label: String(localized: "Record", bundle: .module), help: String(localized: "Record the area (R)", bundle: .module))
        }
        addDivider()
        addView(sizeFields)
        ratioChip = addChip(symbol: "aspectratio", title: nil, help: String(localized: "Keep a shape while resizing", bundle: .module), target: self, action: #selector(ratioClicked))
        // The fields' pair set apart from the ratio chip, as from the divider before it.
        setSpacing(6, after: sizeFields)
        ratioChip.setAccessibilityLabel(String(localized: "Aspect Ratio", bundle: .module))
        ratioChip.setAccessibilityValue(String(localized: "Any shape", bundle: .module))
        squareRatioChip = ratioChip.constraints.first { $0.firstAttribute == .width && $0.secondItem == nil }
        sizeFields.onSize = { [weak self] width, height in self?.onSize?(width, height) }
        sizeFields.onDone = { [weak self] in self?.onDoneTyping?() }
        addDivider()
        let cancel = addChip(symbol: "xmark", title: nil, help: String(localized: "Cancel (Esc)", bundle: .module), target: self, action: #selector(cancelClicked))
        cancel.setAccessibilityLabel(String(localized: "Cancel", bundle: .module))
        let hide = addChip(symbol: "eye.slash", title: nil, help: String(localized: "Hide toolbar (H to show)", bundle: .module), target: self, action: #selector(hideClicked))
        hide.setAccessibilityLabel(String(localized: "Hide toolbar", bundle: .module))
        setAccessibilityLabel(sizingOnly ? String(localized: "Area size", bundle: .module) : String(localized: "All-In-One", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// A chip for `choice`: titled when `title` is given, else a symbol named `label` for VoiceOver.
    @discardableResult
    private func add(_ choice: AllInOneChoice, symbol: String, title: String? = nil, label: String? = nil, help: String) -> BarButton {
        let chip = addChip(symbol: symbol, title: title, help: help, target: self, action: #selector(chipClicked(_:)))
        if let label { chip.setAccessibilityLabel(label) }
        choices[ObjectIdentifier(chip)] = choice
        return chip
    }

    @objc private func chipClicked(_ sender: BarButton) {
        guard let choice = choices[ObjectIdentifier(sender)] else { return }
        onChoose?(choice)
    }

    @objc private func cancelClicked() {
        onCancel?()
    }

    @objc private func hideClicked() { onHide?() }
}

/// The area's width and height in pixels as two fields in All-In-One's bar: read like a reading until clicked (or
/// reached with Tab), then typed. Return or leaving a field sets the area; Escape puts the size back. Only digits go
/// in (full-width ones too), at most five. Behind each field a capsule as tall as the chips takes the chips' hover fill
/// under the pointer and their selected fill while typed in, doubled under Increase Contrast.
final class AreaSizeFields: NSView, NSTextFieldDelegate {
    var onSize: ((Int?, Int?) -> Void)?
    var onDone: (() -> Void)?
    private let width = AreaSizeField()
    private let height = AreaSizeField()
    private let times = NSTextField(labelWithString: "×")
    private let widthFill = CALayer()
    private let heightFill = CALayer()
    private var shown = CGSize.zero
    private var fieldValues = CGSize.zero

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for fill in [widthFill, heightFill] { layer?.addSublayer(fill) }
        for field in [width, height] {
            field.delegate = self
            field.onStateChange = { [weak self] in self?.applyAppearance() }
            addSubview(field)
        }
        // Each number in the middle of its capsule: hugging the "×" left it at one end of the capsule behind it.
        width.alignment = .center
        height.alignment = .center
        width.setAccessibilityLabel(String(localized: "Width in pixels", bundle: .module))
        height.setAccessibilityLabel(String(localized: "Height in pixels", bundle: .module))
        width.nextKeyView = height
        // Larger than the digits: at their size the "×" read as a dot between the capsules.
        times.font = Theme.Typeface.reading(size: 16, weight: .medium)
        times.textColor = .secondaryLabelColor
        times.setAccessibilityElement(false)
        addSubview(times)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: CapsuleBar.chip).isActive = true
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Room on each side of a number inside its capsule, as a titled chip has around its title.
    private static let padding: CGFloat = 12
    /// Room for the "×" between the fields' capsules, which stop short of it.
    private static let gap: CGFloat = 18
    /// As tall as the chips, as their highlights are.
    private static let fillHeight: CGFloat = CapsuleBar.chip

    /// Each capsule as wide as the number it shows and the same room on both sides, so "640" and "1920" sit in their
    /// capsules alike; never narrower than a chip is tall. Typing keeps the capsule the shown number gave it (the field
    /// scrolls), so the bar does not shift under the keys.
    private var capsuleWidths: (width: CGFloat, height: CGFloat) = (CapsuleBar.chip, CapsuleBar.chip)

    private func capsuleWidth(for field: AreaSizeField) -> CGFloat {
        let text = field.stringValue.isEmpty ? "0" : field.stringValue
        let advance = NSAttributedString(string: text, attributes: [.font: field.font ?? NSFont.systemFont(ofSize: 13)]).size().width
        return max(Self.fillHeight, ceil(advance) + Self.padding * 2)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: capsuleWidths.width + Self.gap + capsuleWidths.height, height: Self.fillHeight)
    }

    /// The fields' frames, for the frame's I-beam.
    var fieldFrames: [CGRect] { [width.frame, height.frame] }

    override func layout() {
        super.layout()
        let fillY = (bounds.height - Self.fillHeight) / 2
        let widthCapsule = CGRect(x: 0, y: fillY, width: capsuleWidths.width, height: Self.fillHeight)
        let heightCapsule = CGRect(x: widthCapsule.maxX + Self.gap, y: fillY, width: capsuleWidths.height, height: Self.fillHeight)
        // Each number's ink on its capsule's middle, not its advance: a tabular "1" is mostly room on its left, which
        // left "1040" two points right of the middle.
        width.frame = Self.frame(for: width, inkCenteredOn: CGPoint(x: widthCapsule.midX, y: widthCapsule.midY), width: widthCapsule.width)
        height.frame = Self.frame(for: height, inkCenteredOn: CGPoint(x: heightCapsule.midX, y: heightCapsule.midY), width: heightCapsule.width)
        // The "×" on the gap's middle and on the digits' middle height, not on its own line's: it sits low in it.
        times.sizeToFit()
        times.frame = Self.frame(for: times, inkCenteredOn: CGPoint(x: widthCapsule.maxX + Self.gap / 2, y: widthCapsule.midY), width: times.frame.width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        widthFill.frame = widthCapsule
        heightFill.frame = heightCapsule
        for fill in [widthFill, heightFill] { fill.cornerRadius = Self.fillHeight / 2 }
        CATransaction.commit()
    }

    /// A frame `width` wide for centered `field` that puts the ink of its text (or of "0" while it is empty) on `point`,
    /// on the backing's pixels.
    private static func frame(for field: NSTextField, inkCenteredOn point: CGPoint, width: CGFloat) -> CGRect {
        let font = field.font ?? NSFont.systemFont(ofSize: 13)
        let text = field.stringValue.isEmpty ? "0" : field.stringValue
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
        // The ink's middle from the advance's middle, and above the middle of the line the field sets the text in.
        let inkX = ink.midX - advance / 2
        let lineHeight = ceil(field.intrinsicContentSize.height)
        let lineMiddle = (font.ascender + font.descender) / 2
        let inkY = ink.midY - lineMiddle
        let frame = CGRect(
            x: point.x - width / 2 - inkX,
            y: point.y - lineHeight / 2 - inkY,
            width: width,
            height: lineHeight
        )
        return field.backingAlignedRect(frame, options: .alignAllEdgesNearest)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// The capsules' fills for each field's state, resolved for this view's appearance.
    private func applyAppearance() {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDark
            let (selected, hover) = CapsuleBar.chipFills(dark: dark, increasedContrast: contrast)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            var fillsAll = false
            #if DEBUG
            fillsAll = debugFillsAll
            #endif
            for (field, fill) in [(width, widthFill), (height, heightFill)] {
                fill.backgroundColor = field.isEditing ? selected : field.isHovered || fillsAll ? hover : .clear
            }
            CATransaction.commit()
        }
    }

    #if DEBUG
    /// Both fields in the hover fill, for renders.
    var debugFillsAll = false {
        didSet { applyAppearance() }
    }
    #endif

    /// The area's size in pixels; a field being typed in keeps what is typed unless `typedOver`.
    func show(_ size: CGSize, typedOver: Bool = false) {
        shown = size
        // Keep the comparison value in sync with each editor, even if a snapshot changes the displayed size.
        if typedOver || !width.isEditing {
            fieldValues.width = size.width
            width.stringValue = String(Int(size.width))
        }
        if typedOver || !height.isEditing {
            fieldValues.height = size.height
            height.stringValue = String(Int(size.height))
        }
        let widths = (
            width: width.isEditing && !typedOver ? capsuleWidths.width : capsuleWidth(for: width),
            height: height.isEditing && !typedOver ? capsuleWidths.height : capsuleWidth(for: height)
        )
        if widths != capsuleWidths {
            capsuleWidths = widths
            invalidateIntrinsicContentSize()
        }
        needsLayout = true
    }

    func focusWidth() {
        window?.makeFirstResponder(width)
    }

    /// What the fields show: "640 × 360".
    var shownText: String { "\(width.stringValue) × \(height.stringValue)" }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? AreaSizeField else { return }
        // An input method still composing is left to finish; its digits are taken once they are in.
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        let digits = String(Self.digits(in: field.stringValue).prefix(5))
        if digits != field.stringValue { field.stringValue = digits }
        // The typed number's ink back on its capsule's middle.
        needsLayout = true
    }

    /// The ASCII digits in `text`, full-width ones (as Chinese and Japanese input gives them) turned into them.
    static func digits(in text: String) -> String {
        String(text.unicodeScalars.compactMap { scalar -> Character? in
            if ("0"..."9").contains(scalar) { return Character(scalar) }
            if (0xFF10...0xFF19).contains(scalar.value), let ascii = Unicode.Scalar(scalar.value - 0xFF10 + 0x30) { return Character(ascii) }
            return nil
        })
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        // Marked text (an input method composing) is the input method's to finish.
        guard !textView.hasMarkedText() else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit(control)
            onDone?()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            show(shown, typedOver: true)
            onDone?()
            return true
        case #selector(NSResponder.insertTab(_:)) where control === height,
             #selector(NSResponder.insertBacktab(_:)) where control === width:
            commit(control)
            onDone?()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSControl else { return }
        commit(field)
        applyAppearance()
    }

    /// Sets the side typed in `field`, when it changed; then both fields show the size the area took, which a display
    /// too small, the smallest area, or a shape kept may have changed.
    private func commit(_ field: NSControl) {
        if let value = Int(Self.digits(in: field.stringValue)), value > 0 {
            if field === width, CGFloat(value) != fieldValues.width { onSize?(value, nil) }
            if field === height, CGFloat(value) != fieldValues.height { onSize?(nil, value) }
        }
        show(shown, typedOver: true)
    }
}

/// One side of the area's size, in the reading's face; its capsule behind it is the fields' to draw.
final class AreaSizeField: NSTextField {
    var isEditing: Bool { currentEditor() != nil }
    private(set) var isHovered = false
    /// Hovered, or typed in, or not any more.
    var onStateChange: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        focusRingType = .none
        // A point over the bar's titles: the numbers are what the fields are for, and at 12 pt they looked small in
        // capsules as tall as the chips.
        font = Theme.Typeface.reading(size: 13, weight: .medium)
        textColor = .labelColor
        usesSingleLineMode = true
        cell?.isScrollable = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        // A little wider than the digits, as the capsule behind them is.
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: -6, dy: -4), options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        onStateChange?()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        onStateChange?()
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.iBeam.set()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onStateChange?() }
        return became
    }
}

#if DEBUG
/// All-In-One's surfaces on their own, for scripted renders: nothing shows, the window sits behind the desktop picture.
public enum AllInOneRenders {
    /// `setup`: the framed area with its bar over a plain two-tone page, as after a drag. Else the bar of modes shown
    /// before an area is chosen, Area marked.
    /// `marksText` shows the bar of modes with Window and Text both on; `actions` are pressed in the framed area first
    /// (as `allinone-act` takes them: "ratio=16:9", "size=1200x700").
    public static func hiddenWindow(setup: Bool, dark: Bool, offersUpload: Bool = true, showsCopy: Bool = true, marksText: Bool = false, actions: [String] = []) -> NSWindow {
        let size = setup ? CGSize(width: 1000, height: 620) : CGSize(width: 760, height: 90)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.backgroundColor = dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.94, alpha: 1)
        if let screen = NSScreen.screens.first { window.setFrameOrigin(CGPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)) }
        let content = NSView(frame: CGRect(origin: .zero, size: size))
        content.wantsLayer = true
        if setup {
            // A page-like backdrop: a darker band on top, lighter blocks below, so the dimming and the frame read.
            let band = CALayer()
            band.frame = CGRect(x: 0, y: size.height - 120, width: size.width, height: 120)
            band.backgroundColor = (dark ? NSColor(white: 0.24, alpha: 1) : NSColor(calibratedRed: 0.36, green: 0.55, blue: 0.93, alpha: 1)).cgColor
            content.layer?.addSublayer(band)
            for index in 0..<6 {
                let block = CALayer()
                block.frame = CGRect(x: 60 + CGFloat(index % 3) * 300, y: 60 + CGFloat(index / 3) * 200, width: 260, height: 160)
                block.backgroundColor = (dark ? NSColor(white: 0.3, alpha: 1) : NSColor.white).cgColor
                block.cornerRadius = 12
                content.layer?.addSublayer(block)
            }
            let display = DisplayInfo(
                id: 0, name: "Render", frame: CGRect(origin: .zero, size: size), pixelSize: CGSize(width: size.width * 2, height: size.height * 2),
                backingScale: 2, maximumPotentialEDR: 1
            )
            let setupView = AllInOneSetupView(display: display, area: CGRect(x: 240, y: 260, width: 520, height: 250), offersUpload: offersUpload, showsCopy: showsCopy)
            setupView.frame = content.bounds
            content.addSubview(setupView)
            window.contentView = content
            content.layoutSubtreeIfNeeded()
            for action in actions { _ = setupView.debugAct(action) }
        } else {
            let bar = AllInOneBar()
            bar.showModes(true)
            bar.select(marksText ? .window : .area)
            if marksText { bar.markPurpose(.text) }
            let fitting = bar.fittingSize
            bar.frame = CGRect(x: (size.width - fitting.width) / 2, y: (size.height - fitting.height) / 2, width: fitting.width, height: fitting.height)
            content.addSubview(bar)
        }
        window.contentView = content
        window.orderFront(nil)
        return window
    }
}
#endif
