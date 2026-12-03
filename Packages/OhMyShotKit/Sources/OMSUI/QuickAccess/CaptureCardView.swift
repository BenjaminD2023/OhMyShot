import AppKit
import Foundation
import OMSCore
import OMSDesign
import QuartzCore

/// One capture: the picture with rounded corners and a soft shadow; on hover, buttons to copy or save
/// it, close it, or reach the rest of its actions.
final class CaptureCardView: NSView, NSDraggingSource, NSMenuDelegate, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    /// Visual state of the zero-wakeup circular countdown progress ring around the top-left Close button.
    enum CountdownDisplay: Equatable {
        case running(remaining: TimeInterval, interval: TimeInterval, startFraction: CGFloat?)
        case paused(fraction: CGFloat, interval: TimeInterval)
    }

    private var sharingPicker: NSSharingServicePicker?
    private var sharingService: NSSharingService?
    /// What its buttons, its menu, VoiceOver, a double-click, or a swipe asked of the capture: Undo on a card
    /// waiting to go to the Trash too. Share, Send by Email, and Copy Error are the card's own, as they need the card
    /// (a sheet beside it) or only its upload.
    var onCommand: ((CardCommand) -> Void)?
    /// Optional direct Translate entry for screenshot cards.
    var onTranslate: (() -> Void)?
    var hasTranslate: (() -> Bool)?
    /// The file a drag, Share, or Send by Email hands over: the capture's own, or a copy in the format Settings choose;
    /// nil when that copy could not be made, which the card then shows, and nothing goes. Left out, the capture's own.
    var fileToHandOver: (() -> URL?)?
    var fileForDrag: (() -> URL?)?
    var uploadMenu: () -> UploadMenu = { .hidden }
    var hasLink: () -> Bool = { false }
    var canDeleteFromStorage: () -> Bool = { false }
    var pictureOffer: () -> PictureChangeOffer = { .unsupported }
    var cardCount: () -> Int = { 1 }
    /// Optional overrides (primarily for tests); by default these read from the hosting `QuickAccessPanel`.
    var closesAfterAction: (() -> Bool)?
    var screenshotCardCount: (() -> Int)?
    var onCombineAllIntoCollage: (() -> Void)?
    var onExportAllAsPDF: (() -> Void)?
    /// The card is kept from closing, or let go (see `CardCountdown.Hold`).
    var onHold: ((CardCountdown.Hold, Bool) -> Void)?
    /// The card was clicked: the keyboard goes to it.
    var onFocus: (() -> Void)?
    /// The pointer actively crossed into or out of the card (`mouseEntered`/`mouseExited`).
    var onPointerHover: ((Bool) -> Void)?
    var onPhotoHover: (() -> Void)?

    /// What a press on the card that is not a click or a drag of its file does, as it goes: resizing every card from
    /// the card's inner edge, or (with Option) moving the whole stack. Each phase carries the pointer on screen.
    enum GesturePhase: Equatable {
        case began(CGPoint)
        case changed(CGPoint)
        case ended(CGPoint)
    }

    private enum Gesture {
        case resize
        case move
    }

    /// Dragging the card's inner edge resizes the cards; nil leaves the edge to clicks and drags like the rest.
    var onResize: ((GesturePhase) -> Void)?
    /// Dragging the card with Option held moves the stack; nil leaves Option-drags to drag the file.
    var onMoveStack: ((GesturePhase) -> Void)?
    private var gesture: Gesture?
    private var showsResizeCursor = false

    /// How wide the strip along the card's inner edge (the side away from the screen's edge) is where a press resizes
    /// the cards. It stays clear of the side buttons, which stand `CardControlLayout.inset` in.
    static let resizeGrip: CGFloat = 6

    /// Copy and Save side by side fit a card narrower than Medium only as the smaller capsules.
    static func pillWidth(for size: QuickAccessSize) -> CGFloat {
        size.cardWidth < QuickAccessSize.medium.cardWidth - 10 ? 96 : 112
    }

    /// How large the card is; its Copy and Save capsules narrow with it.
    var size: QuickAccessSize {
        didSet {
            guard size != oldValue else { return }
            for button in [copyButton, saveButton, undoButton] { button.pillWidth = Self.pillWidth(for: size) }
            needsLayout = true
        }
    }

    /// Whether Delete erases the capture at once rather than moving it to the Trash (Settings › General › Deleting):
    /// the side button, its menu item, and the notice while Undo waits say which.
    var deletesImmediately = false {
        didSet {
            guard deletesImmediately != oldValue else { return }
            trashButton.title = deletion.action
            trashButton.symbolName = deletion.symbol
            if isTrashing { noticeBadge.show(deletion.done, symbol: deletion.symbol) }
            updateAccessibility()
        }
    }

    private var deletion: CaptureDeletionWording { CaptureDeletionWording(immediately: deletesImmediately) }

    /// Whether the card has the keyboard: ringed, and its keys answered.
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            selectionRing.isHidden = !isSelected
            setAccessibilitySelected(isSelected)
            // Driven from the keyboard, the card may never be hovered: its codes are looked for as it takes the keys.
            if isSelected { startLookingForCodes() }
        }
    }

    /// The capture's upload, shown in the capsule at the top. A finished one goes again after a moment; the
    /// menu keeps Copy Link.
    var upload: CardUpload? {
        didSet {
            guard upload != oldValue else { return }
            uploadBadge.show(upload)
            updateAccessibility()
            if isHovering { updateExtras() }
            finishedReset?.cancel()
            guard case .finished? = upload else { return }
            finishedReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, case .finished? = upload else { return }
                uploadBadge.show(nil)
            }
        }
    }

    /// Moved to the Trash and waiting to go, which `QuickAccessController` holds off for a few seconds: the picture is
    /// shaded under "Moved to Trash" and an Undo capsule, and the card does nothing else.
    var isTrashing = false {
        didSet {
            guard isTrashing != oldValue else { return }
            if isTrashing {
                setHovering(false)
                noticeReset?.cancel()
                noticeBadge.show(deletion.done, symbol: deletion.symbol)
            } else {
                showRestingNotice()
            }
            undoButton.isHidden = !isTrashing
            for badge in [savedBadge, durationBadge, uploadBadge] as [NSView] { badge.alphaValue = isTrashing ? 0 : 1 }
            CATransaction.begin()
            CATransaction.setDisableActions(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            hoverShade.opacity = isTrashing ? 1 : 0
            CATransaction.commit()
            updateAccessibility()
            needsLayout = true
        }
    }

    /// Why a copy of the capture could not be saved, while that stands: said in the notice badge (unless the pointer is
    /// over the card or it waits to go to the Trash), with the system's account of it as the Save button's tooltip, in
    /// the card's VoiceOver value, and out loud when it comes.
    var failure: ExportFailure? {
        didSet {
            guard failure != oldValue else { return }
            noticeReset?.cancel()
            showRestingNotice()
            if item.savedURL == nil { saveButton.toolTip = failure?.detail }
            updateAccessibility()
            if let failure, window != nil { VoiceOver.announce(failure.summary, from: self) }
        }
    }

    var item: QuickAccessItem {
        didSet {
            if item.thumbnail !== oldValue.thumbnail {
                picture.contents = Self.shownPart(of: item.thumbnail)
            }
            updateDuration()
            updateAccessibility()
            if isHovering { updateExtras() }
        }
    }

    private let picture = CALayer()
    private let hoverShade = CALayer()
    /// The ring of a card that has the keyboard, like a pin's.
    private let selectionRing = CALayer()
    /// A subtle progress ring around the top-left Close button while the card counts down to close by itself, over a
    /// soft dark line so it reads on a light picture as the selection's white edge does.
    private let countdownRing = CAShapeLayer()
    private let countdownOutline = CAShapeLayer()
    let actions = NSStackView()
    let copyButton = CardButton(style: .pill, title: String(localized: "Copy", bundle: .module), symbolName: "doc.on.doc")
    let saveButton = CardButton(style: .pill, title: String(localized: "Save", bundle: .module), symbolName: "square.and.arrow.down")
    private let closeButton = CardButton(style: .round, title: String(localized: "Close", bundle: .module), symbolName: "xmark")
    private let moreButton = CardButton(style: .round, title: String(localized: "More", bundle: .module), symbolName: "ellipsis")
    // The small buttons down the card's sides, which `CardControlLayout` places.
    private let annotateButton = CardButton(style: .round, title: String(localized: "Annotate", bundle: .module), symbolName: "pencil.and.scribble")
    private let pinButton = CardButton(style: .round, title: String(localized: "Pin to Screen", bundle: .module), symbolName: "pin")
    private let uploadButton = CardButton(style: .round, title: String(localized: "Upload", bundle: .module), symbolName: "icloud.and.arrow.up")
    private let recognizeButton = CardButton(style: .round, title: String(localized: "Recognize Text", bundle: .module), symbolName: "text.viewfinder")
    private let trashButton = CardButton(style: .round, title: String(localized: "Move to Trash", bundle: .module), symbolName: "trash")
    /// "Copied" over a card copied while the pointer is elsewhere, "Moved to Trash" over one waiting to go, or why a
    /// copy of it could not be saved.
    private let noticeBadge = CardNoticeBadge()
    /// Brings back a card moved to the Trash, while it waits to go.
    private let undoButton = CardButton(style: .pill, title: String(localized: "Undo", bundle: .module), symbolName: "arrow.uturn.backward")
    private var noticeReset: Task<Void, Never>?
    /// The side buttons this capture has now, each with what it is.
    private var wantedExtras: [(CardButton, CardControlLayout.Extra)] = []
    /// Side buttons that are away for now but keep their places, so the columns spread the same.
    private var heldExtras: [CardControlLayout.Extra] = []
    private var isHovering = false
    private var isDeparting = false
    private let savedBadge = NSImageView()
    /// A recording's length and a play mark, in a small capsule in the corner.
    private let durationBadge = DurationBadge()
    private let uploadBadge = CardUploadBadge()
    private var displayOptions: (any NSObjectProtocol)?
    private var finishedReset: Task<Void, Never>?
    private var mouseDownPoint: CGPoint?
    private var swipeDistance: CGFloat = 0
    var slidesFromLeft = true
    private(set) var swipeTranslation: CGFloat = 0
    private(set) var countdownState: (remaining: TimeInterval, interval: TimeInterval)?
    private(set) var countdownDisplay: CountdownDisplay?
    var isCountdownRingVisible: Bool { !countdownRing.isHidden }
    var isCountdownRingPaused: Bool {
        if case .paused = countdownDisplay { return true }
        return false
    }
    var countdownRingFraction: CGFloat { countdownRing.strokeEnd }
    private var copiedReset: Task<Void, Never>?
    private var hoverGeneration = 0
    /// The QR codes and barcodes in the picture, which the menu offers to open or copy: a code's chips over the
    /// selection went with the overlay, and this is where the capture went. Looked for once, the first time the pointer
    /// rests on the card (a menu comes after that), so a card nobody touches never decodes its picture.
    private(set) var foundCodes: [FoundCode] = []
    private var findCodes: (() async -> [FoundCode])?
    private var codeLookup: Task<Void, Never>?

    /// Keeps `find` to look for the codes in the picture with, the first time the pointer rests on the card.
    func lookForCodes(_ find: @escaping () async -> [FoundCode]) {
        findCodes = find
    }

    /// Looks for the codes now, once.
    func startLookingForCodes() {
        guard codeLookup == nil, let findCodes else { return }
        codeLookup = Task { [weak self] in
            let codes = await findCodes()
            guard !Task.isCancelled else { return }
            self?.foundCodes = codes
        }
    }

    init(item: QuickAccessItem, size: QuickAccessSize) {
        self.item = item
        self.size = size
        super.init(frame: .zero)
        if item.kind == .screenshot {
            let hint = String(localized: "Hover and press Space to preview. Double-click to edit.", bundle: .module)
            toolTip = hint
            setAccessibilityHelp(hint)
        }
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = false
        layer.shadowColor = .black
        layer.shadowOpacity = Theme.Shadow.opacity
        layer.shadowRadius = Theme.Shadow.radius
        // The view is flipped, so a positive offset falls downward.
        layer.shadowOffset = CGSize(width: 0, height: Theme.Shadow.drop)

        picture.contents = Self.shownPart(of: item.thumbnail)
        picture.contentsGravity = .resizeAspect
        picture.cornerRadius = Theme.Radius.card
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        hoverShade.backgroundColor = CGColor(gray: 0, alpha: 0.22)
        hoverShade.cornerRadius = Theme.Radius.card
        hoverShade.cornerCurve = .continuous
        hoverShade.opacity = 0
        selectionRing.borderWidth = 1.5
        selectionRing.cornerRadius = Theme.Radius.card
        selectionRing.cornerCurve = .continuous
        selectionRing.isHidden = true
        layer.addSublayer(picture)
        layer.addSublayer(hoverShade)
        layer.addSublayer(selectionRing)
        countdownOutline.fillColor = nil
        countdownOutline.strokeColor = CGColor(gray: 0, alpha: Theme.Overlay.outlineOpacity)
        countdownOutline.lineWidth = 2.5
        countdownOutline.lineCap = .round
        countdownRing.fillColor = nil
        countdownRing.strokeColor = CGColor(gray: 1, alpha: 0.85)
        countdownRing.lineWidth = 1.5
        countdownRing.lineCap = .round
        for line in [countdownOutline, countdownRing] {
            line.isHidden = true
            line.zPosition = 2
            layer.addSublayer(line)
        }
        for button in [copyButton, saveButton, undoButton] { button.pillWidth = Self.pillWidth(for: size) }

        copyButton.target = self
        copyButton.action = #selector(copyClicked)
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        actions.orientation = .vertical
        actions.spacing = 8
        actions.addArrangedSubview(copyButton)
        actions.addArrangedSubview(saveButton)
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        moreButton.target = self
        moreButton.action = #selector(moreClicked(_:))
        for (button, action) in [
            (annotateButton, #selector(annotateClicked)), (pinButton, #selector(pinClicked)), (uploadButton, #selector(uploadClicked)),
            (recognizeButton, #selector(recognizeTextClicked)), (trashButton, #selector(trashClicked)),
        ] {
            button.target = self
            button.action = action
        }
        // The buttons stand in columns down the card's sides: each names itself beside it, into the card, never over
        // the button below.
        for button in [closeButton, annotateButton, pinButton, uploadButton] { button.hoverTagEdge = .maxX }
        for button in [moreButton, recognizeButton, trashButton] { button.hoverTagEdge = .minX }
        for view in allHoverControls {
            view.isHidden = true
            view.alphaValue = 0
            addSubview(view)
        }
        savedBadge.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: String(localized: "Saved", bundle: .module))?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold).applying(.init(paletteColors: [.white, .systemGreen])))
        savedBadge.isHidden = item.savedURL == nil
        addSubview(savedBadge)
        addSubview(durationBadge)
        addSubview(uploadBadge)
        addSubview(noticeBadge)
        undoButton.target = self
        undoButton.action = #selector(undoClicked)
        undoButton.isHidden = true
        addSubview(undoButton)
        uploadBadge.onAction = { [weak self] in
            guard let self else { return }
            if case .failed? = upload { onCommand?(.retryUpload) } else { onCommand?(.cancelUpload) }
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateDuration()
        updateAccessibility()
        applyAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    /// The picture keeps its proportions within sensible bounds; extreme shapes are letterboxed.
    static func preferredHeight(for item: QuickAccessItem, size: QuickAccessSize = .medium) -> CGFloat {
        size.cardHeight(pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight)
    }

    /// The part of a capture the card shows (`CardPicture`). Thumbnails made for cards are that part already.
    static func shownPart(of image: CGImage?) -> CGImage? {
        guard let image else { return nil }
        return CardPicture.shownPart(of: image)
    }

    /// Every control that shows while the pointer is over the card.
    private var allHoverControls: [NSView] {
        [actions, closeButton, moreButton, annotateButton, pinButton, uploadButton, recognizeButton, trashButton]
    }

    /// The controls that show now: the capsules and corner buttons, and the side buttons that have room.
    private var hoverControls: [NSView] {
        [actions, closeButton, moreButton] + extraPlacements().map(\.button)
    }

    /// Which side buttons this capture has, in the order they take places: the editor, Pin, Upload when there
    /// is a destination and no upload is going or waiting on Retry (the badge has those), Recognize Text, and
    /// Move to Trash. A recording has the editor (or Play), Upload, and Trash.
    private func updateExtras() {
        annotateButton.title = item.openTitle
        annotateButton.symbolName = item.openSymbolName
        let uploads: Bool
        switch upload {
        case .uploading?, .failed?: uploads = false
        default: uploads = !uploadMenu().isHidden
        }
        var wanted: [(CardButton, CardControlLayout.Extra)] = [(annotateButton, .annotate)]
        if item.kind == .screenshot { wanted.append((pinButton, .pin)) }
        if uploads { wanted.append((uploadButton, .upload)) }
        if item.kind == .screenshot { wanted.append((recognizeButton, .recognizeText)) }
        wanted.append((trashButton, .trash))
        wantedExtras = wanted
        // Upload keeps its place while an upload goes on or waits on Retry, so the column doesn't close up under the pointer.
        heldExtras = !uploads && !uploadMenu().isHidden ? [.upload] : []
        needsLayout = true
    }

    /// The side buttons that have a place at the card's height, with their places, which are fixed
    /// (`CardControlLayout.place(of:onRecording:)`), so a button that comes or goes moves no other.
    private func extraPlacements() -> [(button: CardButton, slot: CardControlLayout.Slot)] {
        let recording = item.kind == .recording
        let slots = CardControlLayout.slots(for: wantedExtras.map(\.1), onRecording: recording, height: bounds.height, leadingReserve: recording ? 24 : 0)
        return zip(wantedExtras, slots).compactMap { wanted, slot in slot.map { (wanted.0, $0) } }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        hoverShade.frame = bounds
        selectionRing.frame = bounds
        layer?.shadowPath = .continuousRoundedRect(bounds, radius: Theme.Radius.card)
        CATransaction.commit()
        let compactActions = bounds.height > 0 && bounds.height < 124
        let desiredPillHeight: CGFloat = compactActions ? 26 : 30
        let desiredSpacing: CGFloat = compactActions ? 4 : 8
        if copyButton.pillHeight != desiredPillHeight {
            copyButton.pillHeight = desiredPillHeight
            saveButton.pillHeight = desiredPillHeight
        }
        if actions.spacing != desiredSpacing {
            actions.spacing = desiredSpacing
        }
        let actionsSize = actions.fittingSize
        actions.frame = CGRect(x: (bounds.width - actionsSize.width) / 2, y: (bounds.height - actionsSize.height) / 2, width: actionsSize.width, height: actionsSize.height)
        closeButton.frame = CGRect(x: 8, y: 8, width: 24, height: 24)
        // The ring starts at twelve o'clock and runs clockwise, as the upload's and the Self-Timer's do (the view is
        // flipped, so a growing angle turns clockwise); as the time runs out it shrinks back to twelve.
        let ringBounds = CGRect(x: 7, y: 7, width: 26, height: 26)
        let ringPath = CGMutablePath()
        ringPath.addArc(center: CGPoint(x: 13, y: 13), radius: 12, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
        for line in [countdownOutline, countdownRing] {
            line.frame = ringBounds
            line.path = ringPath
        }
        moreButton.frame = CGRect(x: bounds.width - 32, y: 8, width: 24, height: 24)
        let placed = extraPlacements()
        let recording = item.kind == .recording
        let extras = wantedExtras.map(\.1) + heldExtras
        let spacing = { (side: CardControlLayout.Side) in
            CardControlLayout.spacing(on: side, for: extras, onRecording: recording, height: self.bounds.height, reserve: side == .leading && recording ? 24 : 0)
        }
        let spacings = [CardControlLayout.Side.leading: spacing(.leading), .trailing: spacing(.trailing)]
        for button in [annotateButton, pinButton, uploadButton, recognizeButton, trashButton] where !placed.contains(where: { $0.button === button }) {
            button.isHidden = true
        }
        for (button, slot) in placed {
            button.frame = CGRect(
                x: CardControlLayout.left(of: slot, width: bounds.width), y: CardControlLayout.top(of: slot, spacing: spacings[slot.side] ?? CardControlLayout.gap),
                width: CardControlLayout.buttonSize, height: CardControlLayout.buttonSize
            )
            // One that has come while the pointer is over the card (an upload ended) shows at once.
            if isHovering, button.isHidden {
                button.alphaValue = 1
                button.isHidden = false
            }
        }
        savedBadge.frame = CGRect(x: bounds.width - 26, y: bounds.height - 26, width: 18, height: 18)
        let badge = durationBadge.fittingSize
        durationBadge.frame = CGRect(x: 8, y: bounds.height - 8 - badge.height, width: badge.width, height: badge.height)
        // Between the corner buttons, level with them.
        uploadBadge.widest = max(bounds.width - 68, 0)
        let upload = uploadBadge.fittingSize
        uploadBadge.frame = CGRect(x: ((bounds.width - upload.width) / 2).rounded(), y: 8, width: upload.width, height: upload.height)
        // Centered, and over a card waiting to go, above its Undo capsule.
        noticeBadge.widest = max(bounds.width - 16, 0)
        let notice = noticeBadge.fittingSize
        let undo = undoButton.intrinsicContentSize
        let group = isTrashing ? notice.height + 8 + undo.height : notice.height
        let top = ((bounds.height - group) / 2).rounded()
        noticeBadge.frame = CGRect(x: ((bounds.width - notice.width) / 2).rounded(), y: top, width: notice.width, height: notice.height)
        undoButton.frame = CGRect(x: ((bounds.width - undo.width) / 2).rounded(), y: top + notice.height + 8, width: undo.width, height: undo.height)
    }

    /// A recording shows its length in the bottom-left corner, after a play mark, "Studio" for a Studio recording, or "GIF" for a GIF.
    private func updateDuration() {
        guard item.kind == .recording, let duration = item.duration else {
            durationBadge.isHidden = true
            return
        }
        let isGIF = item.media == .gif
        durationBadge.isGIF = isGIF
        durationBadge.isStudio = !isGIF && item.hasStudioProject
        durationBadge.text = Self.durationTitle(for: item) ?? Self.format(duration)
        durationBadge.isHidden = false
        needsLayout = true
    }

    /// What a recording's badge reads: its length, after "Studio" for a Studio recording or "GIF" for a GIF.
    static func durationTitle(for item: QuickAccessItem) -> String? {
        guard item.kind == .recording, let duration = item.duration else { return nil }
        if item.media == .gif { return "GIF \(format(duration))" }
        if item.hasStudioProject { return "\(CaptureMedia.studioBadgeTitle) \(format(duration))" }
        return format(duration)
    }

    /// A recording's length as cards show it: 0:42, 12:05, 1:02:09.
    static func format(_ duration: TimeInterval) -> String {
        let total = max(0, Int(duration.rounded()))
        let hours = total / 3600, minutes = total / 60 % 60, seconds = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds) : String(format: "%d:%02d", minutes, seconds)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// Increase Contrast switched while the card is up: its picture's edge and its badges take it at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        guard window != nil else { return }
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyAppearance()
                for badge in [self.noticeBadge, self.durationBadge, self.uploadBadge] as [NSView] {
                    badge.viewDidChangeEffectiveAppearance()
                }
            }
        }
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        codeLookup?.cancel()
    }

    private func applyAppearance() {
        let dark = effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        picture.borderColor = Theme.PictureBorder.color(dark: dark, contrast: contrast)
        picture.borderWidth = Theme.PictureBorder.width(contrast: contrast)
        picture.backgroundColor = Theme.cgColor(.controlBackgroundColor, for: effectiveAppearance)
        selectionRing.borderColor = Theme.cgColor(.keyboardFocusIndicatorColor, for: effectiveAppearance)
    }

    /// What VoiceOver calls a capture, on its card or in the list of folded captures.
    static func spokenLabel(for item: QuickAccessItem) -> String {
        switch item.media {
        case .screenshot: String(localized: "Screenshot, \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        case .movie:
            item.hasStudioProject
                ? String(localized: "Studio recording, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
                : String(localized: "Recording, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        case .gif: String(localized: "GIF, \(item.duration.map(format) ?? ""), \(item.pixelWidth) by \(item.pixelHeight) pixels", bundle: .module)
        }
    }

    private func updateAccessibility() {
        setAccessibilityLabel(Self.spokenLabel(for: item))
        if isTrashing {
            setAccessibilityValue(deletion.done)
            return
        }
        let state: String? = switch upload {
        case .uploading(let fraction)?: String(localized: "Uploading, \(min(Int((fraction * 100).rounded()), 99)) percent", bundle: .module)
        case .finished(let copied)?: copied ? String(localized: "Link copied", bundle: .module) : String(localized: "Uploaded", bundle: .module)
        case .failed(let message)?: String(localized: "Upload failed. \(message)", bundle: .module)
        case nil: nil
        }
        let value = [item.savedURL == nil ? nil : String(localized: "Saved", bundle: .module), failure?.summary, state].compactMap(\.self)
        setAccessibilityValue(value.isEmpty ? nil : value.joined(separator: ", "))
    }

    /// The card's actions for VoiceOver, made when asked: what uploading offers depends on the destinations
    /// at that moment, and with none it offers nothing.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        if isTrashing {
            return [NSAccessibilityCustomAction(name: String(localized: "Undo", bundle: .module)) { [weak self] in
                self?.onCommand?(.undoTrash)
                return true
            }]
        }
        func actions(in menu: NSMenu) -> [NSAccessibilityCustomAction] {
            menu.items.flatMap { entry -> [NSAccessibilityCustomAction] in
                guard entry.isEnabled, !entry.isHidden else { return [] }
                if let submenu = entry.submenu { return actions(in: submenu) }
                guard let selector = entry.action, !entry.isSeparatorItem else { return [] }
                let title = (entry.representedObject as? SharingEntry)?.actionTitle ?? entry.accessibilityLabel() ?? entry.title
                return [NSAccessibilityCustomAction(name: title) { [weak self] in
                    guard let self, !self.isTrashing else { return false }
                    return NSApplication.shared.sendAction(selector, to: self, from: entry)
                }]
            }
        }
        return actions(in: makeMenu())
    }

    private var canTranslate: Bool {
        item.kind == .screenshot && (hasTranslate?() ?? (onTranslate != nil))
    }

    private var resolvedClosesAfterAction: Bool {
        closesAfterAction?() ?? (window as? QuickAccessPanel)?.closesAfterAction() ?? true
    }

    private var resolvedScreenshotCount: Int {
        screenshotCardCount?() ?? (window as? QuickAccessPanel)?.screenshotCardCount() ?? 0
    }

    private var resolvedCombineAll: (() -> Void)? {
        onCombineAllIntoCollage ?? (window as? QuickAccessPanel)?.onCombineAllIntoCollage
    }

    private var resolvedExportAllPDF: (() -> Void)? {
        onExportAllAsPDF ?? (window as? QuickAccessPanel)?.onExportAllAsPDF
    }

    /// The changes to the picture the menu and VoiceOver offer, with their names; Scale to 1× only above one pixel
    /// per point.
    private func pictureChanges(for offer: PictureChangeOffer) -> [(String, PictureChange)] {
        var changes: [(String, PictureChange)] = [
            (String(localized: "Rotate Left", bundle: .module), .rotateLeft),
            (String(localized: "Rotate Right", bundle: .module), .rotateRight),
            (String(localized: "Flip Horizontal", bundle: .module), .flipHorizontal),
            (String(localized: "Flip Vertical", bundle: .module), .flipVertical),
        ]
        if offer.pixelsPerPoint > 1 {
            changes.append((String(localized: "Scale to 1×", bundle: .module), .scaleToOneX(pixelsPerPoint: offer.pixelsPerPoint)))
        }
        return changes
    }

    /// The card slides in from the screen edge with a short ease-out, or simply appears with Reduce
    /// Motion on.
    func slideIn(fromLeft: Bool = true) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = fromLeft ? -36 : 36
        slide.toValue = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = Theme.Motion.slide
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "slideIn")
    }

    func showCopied() {
        copyButton.title = String(localized: "Copied", bundle: .module)
        copyButton.symbolName = "checkmark"
        // Copied from the keyboard, or the Copy Latest Capture shortcut, the capsule that says so is not showing.
        if !isHovering, !isTrashing {
            noticeBadge.show(String(localized: "Copied", bundle: .module), symbol: "checkmark.circle.fill", colors: [.white, .systemGreen])
            noticeReset?.cancel()
            noticeReset = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, let self, !isTrashing else { return }
                showRestingNotice()
            }
        }
        VoiceOver.announce(String(localized: "Copied", bundle: .module), from: self)
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self else { return }
            copyButton.title = String(localized: "Copy", bundle: .module)
            copyButton.symbolName = "doc.on.doc"
        }
    }

    /// What the notice badge says when nothing passing is shown in it: why a copy of the capture could not be saved,
    /// while that stands, in the upload badge's orange warning; else nothing. A card under the pointer shows its
    /// controls instead, and one waiting to go to the Trash says so.
    private func showRestingNotice() {
        guard !isHovering, !isTrashing, let failure else { return noticeBadge.hide() }
        noticeBadge.show(failure.summary, symbol: "exclamationmark.triangle.fill", colors: [.systemOrange])
    }

    /// Copy Text came to `copy`: "Copied 42 characters", or "No text found", in the notice over the card, which stays, and
    /// said aloud. Under the pointer the notice stands where the Copy and Save capsules are, which make way for it.
    func showTextCopy(_ copy: TextCopy) {
        guard let message = copy.message, !isTrashing else { return }
        if case .copied = copy {
            noticeBadge.show(message, symbol: "checkmark.circle.fill", colors: [.white, .systemGreen])
        } else {
            noticeBadge.show(message, symbol: "text.magnifyingglass")
        }
        VoiceOver.announce(message, from: self)
        if isHovering { actions.isHidden = true }
        noticeReset?.cancel()
        noticeReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled, let self, !isTrashing else { return }
            showRestingNotice()
            bringBackCapsules()
        }
    }

    /// The Copy and Save capsules come back where the notice was, while the pointer is still over the card.
    private func bringBackCapsules() {
        guard isHovering, actions.isHidden else { return }
        actions.alphaValue = 0
        actions.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
            actions.animator().alphaValue = 1
        }
    }

    /// What the notice over the card says while it shows.
    var notice: String? { noticeBadge.isHidden ? nil : noticeBadge.text }

    func showSaved() {
        saveButton.title = String(localized: "Saved", bundle: .module)
        saveButton.symbolName = "checkmark"
        saveButton.toolTip = String(localized: "Show in Finder", bundle: .module)
        savedBadge.isHidden = isHovering
        updateAccessibility()
    }

    /// The saved copy is of an earlier picture: the card offers Save again.
    func showUnsaved() {
        saveButton.title = String(localized: "Save", bundle: .module)
        saveButton.symbolName = "square.and.arrow.down"
        saveButton.toolTip = failure?.detail
        savedBadge.isHidden = true
        updateAccessibility()
    }

    // MARK: Hover

    func beginDeparture() {
        // A card leaving under the pointer gives the pointer back, and a resize or move it carried ends here.
        if let gesture {
            self.gesture = nil
            report(.ended(NSEvent.mouseLocation), for: gesture)
            onHold?(.drag, false)
            showsResizeCursor = true
        }
        isDeparting = true
        updateResizeCursor(at: nil)
        setHovering(false)
    }

    private var acceptsHover: Bool { !isDeparting && !isTrashing }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isDeparting ? nil : super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    /// Whether `point` (in the card) is on the strip along its inner edge that resizes the cards.
    func isOnResizeGrip(_ point: CGPoint) -> Bool {
        guard onResize != nil, acceptsHover, bounds.contains(point) else { return false }
        guard slidesFromLeft ? point.x >= bounds.maxX - Self.resizeGrip : point.x <= bounds.minX + Self.resizeGrip else { return false }
        // A button reaching the edge, such as Close or More in a corner, keeps its clicks.
        if let superview, hitTest(convert(point, to: superview)) is NSControl { return false }
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        updateResizeCursor(at: convert(event.locationInWindow, from: nil))
    }

    /// The left-and-right arrows over the inner edge, the arrow elsewhere. OhMyShot is seldom the app in front while
    /// a card is pointed at, so the pointer is changed from behind it (`BackgroundCursor`) only while it is over the edge.
    private func updateResizeCursor(at point: CGPoint?) {
        guard gesture == nil else { return }
        if let point, isOnResizeGrip(point) {
            BackgroundCursor.allow(true, for: .quickAccess)
            NSCursor.resizeLeftRight.set()
            showsResizeCursor = true
        } else if showsResizeCursor {
            NSCursor.arrow.set()
            BackgroundCursor.allow(false, for: .quickAccess)
            showsResizeCursor = false
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard acceptsHover else { return }
        setHovering(true)
        onPointerHover?(true)
        if picture.frame.contains(convert(event.locationInWindow, from: nil)) { onPhotoHover?() }
    }

    override func mouseExited(with event: NSEvent) {
        updateResizeCursor(at: nil)
        setHovering(false)
        onPointerHover?(false)
    }

    /// The shade and the buttons fade in over a moment, or simply appear with Reduce Motion on.
    func setHovering(_ hovering: Bool) {
        // A card waiting to go to the Trash offers only Undo.
        let hovering = hovering && acceptsHover
        guard hovering != isHovering else { return }
        if hovering { startLookingForCodes() }
        hoverGeneration += 1
        let generation = hoverGeneration
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
        isHovering = hovering
        onHold?(.pointer, hovering)
        if hovering {
            // Which side buttons the capture has is asked each time: an upload may have ended, or a destination
            // been added, since the pointer was last here.
            updateExtras()
            let shown = hoverControls
            for control in allHoverControls { control.isHidden = !shown.contains { $0 === control } }
            savedBadge.isHidden = true
            noticeReset?.cancel()
            noticeBadge.hide()
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setDisableActions(duration == 0)
        hoverShade.opacity = hovering || isTrashing ? 1 : 0
        CATransaction.commit()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            allHoverControls.forEach { $0.animator().alphaValue = hovering ? 1 : 0 }
        }
        guard !hovering else { return }
        showRestingNotice()
        // Hidden once faded, so invisible buttons never take clicks.
        Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            guard let self, generation == hoverGeneration else { return }
            allHoverControls.forEach { $0.isHidden = true }
            savedBadge.isHidden = item.savedURL == nil
        }
    }

    // MARK: Click, drag, swipe, menu

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        // Clicking a card must not pull this app in front of the one being worked in.
        NSApp.preventWindowOrdering()
        guard !isTrashing else { return }
        let point = convert(event.locationInWindow, from: nil)
        // A Control-click is the menu's, wherever it lands.
        let plainPress = event.clickCount == 1 && !event.modifierFlags.contains(.control)
        if plainPress, isOnResizeGrip(point) {
            begin(.resize)
            return
        }
        if plainPress, onMoveStack != nil, event.modifierFlags.contains(.option) {
            begin(.move)
            return
        }
        mouseDownPoint = point
        // A picture opens in the editor; a recording in the recording window.
        if event.clickCount == 2 { onCommand?(.annotate) }
    }

    private func begin(_ gesture: Gesture) {
        self.gesture = gesture
        mouseDownPoint = nil
        onHold?(.drag, true)
        BackgroundCursor.allow(true, for: .quickAccess)
        (gesture == .resize ? NSCursor.resizeLeftRight : NSCursor.closedHand).set()
        report(.began(NSEvent.mouseLocation), for: gesture)
    }

    private func report(_ phase: GesturePhase, for gesture: Gesture) {
        switch gesture {
        case .resize: onResize?(phase)
        case .move: onMoveStack?(phase)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let gesture {
            (gesture == .resize ? NSCursor.resizeLeftRight : NSCursor.closedHand).set()
            report(.changed(NSEvent.mouseLocation), for: gesture)
            return
        }
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - start.x, point.y - start.y) > 3 else { return }
        mouseDownPoint = nil
        // The file in the format Settings choose, made now when it is not the capture itself.
        guard let file = fileForDrag?() else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: file as NSURL)
        draggingItem.setDraggingFrame(bounds, contents: NSImage(cgImage: item.thumbnail, size: bounds.size))
        onHold?(.drag, true)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    /// A click on the picture, not a drag, gives the card the keyboard.
    override func mouseUp(with event: NSEvent) {
        if let gesture {
            self.gesture = nil
            report(.ended(NSEvent.mouseLocation), for: gesture)
            onHold?(.drag, false)
            showsResizeCursor = true
            updateResizeCursor(at: convert(event.locationInWindow, from: nil))
            return
        }
        let clicked = mouseDownPoint != nil && event.clickCount == 1
        mouseDownPoint = nil
        if clicked { onFocus?() }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onHold?(.drag, false)
        reconcilePointerHover()
        if !operation.isEmpty, resolvedClosesAfterAction { onCommand?(.close) }
    }

    private func reconcilePointerHover() {
        let inside: Bool = if let window, window.isVisible {
            window.convertToScreen(convert(bounds, to: nil)).contains(NSEvent.mouseLocation)
        } else {
            false
        }
        setHovering(inside)
    }

    override func scrollWheel(with event: NSEvent) {
        applySwipePhase(event.phase, deltaX: Self.fingerTravel(event.scrollingDeltaX, invertedFromDevice: event.isDirectionInvertedFromDevice))
    }

    /// How far the fingers moved right: a scroll's sign follows them only with Natural Scrolling on (AppKit reverses it
    /// with the setting off), but a swipe follows the fingers either way.
    static func fingerTravel(_ deltaX: CGFloat, invertedFromDevice: Bool) -> CGFloat {
        invertedFromDevice ? deltaX : -deltaX
    }

    func applySwipePhase(_ phase: NSEvent.Phase, deltaX: CGFloat) {
        guard !isTrashing else { return }
        switch phase {
        case .began:
            swipeDistance = 0
            setSwipeOffset(0, animated: false)
        case .changed:
            swipeDistance += deltaX
            // Strictly allow dismissing toward the nearest screen edge; ignore inward swipes toward screen center.
            let towardEdge = slidesFromLeft ? swipeDistance <= 0 : swipeDistance >= 0
            let offset = towardEdge ? swipeDistance : 0
            setSwipeOffset(offset, animated: false)
        case .ended:
            // Only a swipe toward the card's own edge closes it; one the other way springs back.
            let shouldClose = slidesFromLeft ? swipeDistance < -50 : swipeDistance > 50
            swipeDistance = 0
            if shouldClose {
                onCommand?(.close)
            } else {
                setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        case .cancelled:
            swipeDistance = 0
            setSwipeOffset(0, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        default:
            break
        }
    }

    private func setSwipeOffset(_ offset: CGFloat, animated: Bool) {
        swipeTranslation = offset
        let targetAlpha = max(0.4, 1 - abs(offset) / 140)
        let duration = animated ? Theme.Motion.slide : 0
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        CATransaction.setDisableActions(duration == 0)
        layer?.sublayerTransform = offset == 0 ? CATransform3DIdentity : CATransform3DMakeTranslation(offset, 0, 0)
        CATransaction.commit()
        if duration > 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = targetAlpha
            }
        } else {
            alphaValue = targetAlpha
        }
    }

    /// Shows or hides the zero-wakeup Core Animation countdown ring around the top-left corner.
    /// Under Reduce Motion the ring steps down once a second, as the Self-Timer's does, rather than gliding.
    func setCountdown(_ state: (remaining: TimeInterval, interval: TimeInterval)?) {
        if let state {
            setCountdownDisplay(.running(remaining: state.remaining, interval: state.interval, startFraction: nil))
        } else {
            setCountdownDisplay(nil)
        }
    }

    /// Updates the countdown ring for running or hover-frozen paused states without jumping or polling timers.
    func setCountdownDisplay(_ display: CountdownDisplay?) {
        countdownDisplay = display
        let lines = [countdownOutline, countdownRing]
        lines.forEach { $0.removeAllAnimations() }
        guard let display, !isTrashing else {
            countdownState = nil
            lines.forEach { $0.isHidden = true }
            return
        }
        switch display {
        case .paused(let fraction, let interval):
            let clamped = CGFloat(min(max(fraction, 0), 1))
            countdownState = (TimeInterval(clamped) * max(interval, 0.1), interval)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for line in lines {
                line.isHidden = false
                line.strokeStart = 0
                line.strokeEnd = clamped
            }
            CATransaction.commit()
        case .running(let remaining, let interval, let startFraction):
            guard remaining > 0 else {
                countdownState = nil
                lines.forEach { $0.isHidden = true }
                return
            }
            countdownState = (remaining, interval)
            let safeInterval = max(interval, 0.1)
            let computed = CGFloat(min(max(remaining / safeInterval, 0), 1))
            let fraction = startFraction.map { CGFloat(min(max($0, 0), 1)) } ?? computed
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for line in lines {
                line.isHidden = false
                line.strokeStart = 0
                line.strokeEnd = 0
            }
            CATransaction.commit()
            let animation: CAAnimation
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                // Each whole second's length held until the next: discrete steps, still without waking the app.
                let seconds = max(1, Int(remaining.rounded(.up)))
                let stepping = CAKeyframeAnimation(keyPath: "strokeEnd")
                let times = (0...seconds).map { min(Double($0), remaining) }
                stepping.values = times.map { fraction * CGFloat(max(0, (remaining - $0) / remaining)) }
                stepping.keyTimes = times.map { NSNumber(value: $0 / remaining) }
                stepping.calculationMode = .discrete
                animation = stepping
            } else {
                let gliding = CABasicAnimation(keyPath: "strokeEnd")
                gliding.fromValue = fraction
                gliding.toValue = 0
                gliding.timingFunction = CAMediaTimingFunction(name: .linear)
                animation = gliding
            }
            animation.duration = remaining
            lines.forEach { $0.add(animation, forKey: "countdown") }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        isTrashing ? nil : makeMenu()
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        // Items are enabled by what the card allows, not by whether a target answers.
        menu.autoenablesItems = false
        @discardableResult
        func add(_ title: String, _ symbol: String, _ action: Selector, _ command: CardCommand? = nil) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
            menuItem.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menuItem.target = self
            if let command { Self.showKey(of: command, on: menuItem) }
            menu.addItem(menuItem)
            return menuItem
        }
        add(String(localized: "Copy", bundle: .module), "doc.on.doc", #selector(copyClicked), .copy)
        add(String(localized: "Save", bundle: .module), "square.and.arrow.down", #selector(saveClicked), .save)
        add(String(localized: "Save As…", bundle: .module), "square.and.arrow.down.on.square", #selector(saveAsClicked), .saveAs)
        menu.addItem(.separator())
        // A picture is marked up, a movie trimmed and made smaller (or filmed again in Studio); a GIF only plays (`CaptureMedia.openMenuTitle`).
        add(item.openMenuTitle, item.openSymbolName, #selector(annotateClicked), .annotate)
        add(String(localized: "Open", bundle: .module), "arrow.up.forward.app", #selector(openClicked), .open)
        add(item.kind == .screenshot ? String(localized: "Preview", bundle: .module) : String(localized: "Quick Look", bundle: .module), "eye", #selector(quickLookClicked), .quickLook)
        if item.kind == .screenshot {
            add(String(localized: "Recognize Text…", bundle: .module), "text.viewfinder", #selector(recognizeTextClicked), .recognizeText)
            add(String(localized: "Copy Text", bundle: .module), "doc.plaintext", #selector(copyTextClicked), .copyText)
            if canTranslate {
                add(String(localized: "Translate…", bundle: .module), "translate", #selector(translateClicked))
            }
            addCodeItems(to: menu)
            add(String(localized: "Pin to Screen", bundle: .module), "pin", #selector(pinClicked), .pin)
            add(String(localized: "Print…", bundle: .module), "printer", #selector(printClicked), .print)
            addPictureItems(to: menu)
        }
        let revealTitle = item.savedURL != nil
            ? String(localized: "Show in Finder", bundle: .module)
            : String(localized: "Show Original in Finder", bundle: .module)
        add(revealTitle, "folder", #selector(revealClicked))
        menu.addItem(.separator())
        addSharingItems(to: menu, add: add)
        add(deletion.action, deletion.symbol, #selector(trashClicked), .moveToTrash)
        add(String(localized: "Close", bundle: .module), "xmark", #selector(closeClicked), .close)
        // What the whole stack can do, once there is more than one card.
        if cardCount() > 1 {
            menu.addItem(.separator())
            if resolvedScreenshotCount >= 2 {
                if resolvedCombineAll != nil {
                    add(String(localized: "Combine All into Collage…", bundle: .module), "rectangle.grid.2x2", #selector(combineAllClicked))
                }
                if resolvedExportAllPDF != nil {
                    add(String(localized: "Export All as PDF…", bundle: .module), "doc.richtext", #selector(exportAllPDFClicked))
                }
            }
            add(String(localized: "Save All", bundle: .module), "tray.and.arrow.down", #selector(saveAllClicked), .saveAll)
            add(String(localized: "Close All", bundle: .module), "xmark.square", #selector(closeAllClicked), .closeAll)
        }
        return menu
    }

    /// Shows the key a command has on the keyboard beside its menu item. (The item is not answered by that key:
    /// the cards answer their own keys, see `CardStackView`.)
    private static func showKey(of command: CardCommand, on menuItem: NSMenuItem) {
        guard let binding = CardKeys.binding(for: command) else { return }
        menuItem.keyEquivalent = CardKeys.menuEquivalent(for: binding.key)
        var mask: NSEvent.ModifierFlags = []
        if binding.modifiers.contains(.command) { mask.insert(.command) }
        if binding.modifiers.contains(.shift) { mask.insert(.shift) }
        if binding.modifiers.contains(.option) { mask.insert(.option) }
        if binding.modifiers.contains(.control) { mask.insert(.control) }
        menuItem.keyEquivalentModifierMask = mask
    }

    /// One item for each different code the picture shows, at most five: structured payloads get tailored
    /// summaries and quick actions (open link/mail/phone, copy Wi-Fi password, copy contact); plain codes copy.
    private func addCodeItems(to menu: NSMenu) {
        var seen = Set<String>()
        let codes = foundCodes.filter { seen.insert($0.payload).inserted }.prefix(5)
        for code in codes {
            let title: String
            let symbol: String
            var toolTip: String? = code.payload.count > 48 ? code.payload : nil
            switch code.structured {
            case .web(let url):
                let shown = Self.shortened(url.absoluteString, to: 48)
                title = String(localized: "Open Link “\(shown)”", bundle: .module)
                symbol = code.isMatrix ? "qrcode" : "barcode"
            case .wifi(let ssid, let password, _, _):
                let shown = Self.shortened(ssid, to: 36)
                if let password, !password.isEmpty {
                    title = String(localized: "Copy Password for “\(shown)”", bundle: .module)
                } else {
                    title = String(localized: "Copy Wi-Fi “\(shown)”", bundle: .module)
                }
                symbol = "wifi"
                toolTip = code.displaySummary
            case .mailto(let address, _, _):
                let shown = Self.shortened(address, to: 40)
                title = String(localized: "Open Mail “\(shown)”", bundle: .module)
                symbol = "envelope"
                toolTip = code.displaySummary
            case .phone(let number, _):
                let shown = Self.shortened(number, to: 40)
                title = String(localized: "Call “\(shown)”", bundle: .module)
                symbol = "phone"
                toolTip = code.displaySummary
            case .contact(let name, let organization, _, _, _):
                if let label = name ?? organization {
                    let shown = Self.shortened(label, to: 36)
                    title = String(localized: "Copy Contact “\(shown)”", bundle: .module)
                } else {
                    title = String(localized: "Copy Contact", bundle: .module)
                }
                symbol = "person.crop.rectangle"
                toolTip = code.displaySummary
            case nil:
                let shown = Self.shortened(code.payload, to: 48)
                title = String(localized: "Copy Code “\(shown)”", bundle: .module)
                symbol = code.isMatrix ? "qrcode" : "barcode"
            }
            let entry = NSMenuItem(title: title, action: #selector(codeClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = code.payload
            entry.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            entry.toolTip = toolTip
            menu.addItem(entry)
        }
    }

    private static func shortened(_ text: String, to length: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard flat.count > length else { return flat }
        let head = flat.prefix(length * 2 / 3), tail = flat.suffix(length - head.count - 1)
        return "\(head)…\(tail)"
    }

    @objc private func codeClicked(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? String, let code = foundCodes.first(where: { $0.payload == payload }) else { return }
        if let url = code.openableURL {
            NSWorkspace.shared.open(url)
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(code.primaryCopyValue, forType: .string)
            VoiceOver.announce(String(localized: "Copied", bundle: .module), from: self)
        }
    }

    /// Transform: turn, flip, or scale the picture. Offered to a screenshot whose picture the card can change;
    /// dimmed, with the reason as a tooltip, while it cannot (edited, on a background, or open in the editor).
    private func addPictureItems(to menu: NSMenu) {
        let offer = pictureOffer()
        guard offer.availability != .unsupported else { return }
        let reason: String? = switch offer.availability {
        case .marked: String(localized: "This capture has marks or a background. They would stay as they were.", bundle: .module)
        case .beingEdited: String(localized: "Close the capture’s editor first.", bundle: .module)
        default: nil
        }
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for (title, change) in pictureChanges(for: offer) {
            let entry = NSMenuItem(title: title, action: #selector(pictureChangeClicked(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = change
            entry.isEnabled = offer.availability == .available
            entry.toolTip = reason
            Self.showKey(of: .picture(change), on: entry)
            submenu.addItem(entry)
        }
        if offer.pixelsPerPoint <= 1 {
            // Already at one pixel per point: the entry stays, dimmed, so the menu does not change shape.
            let entry = NSMenuItem(title: String(localized: "Scale to 1×", bundle: .module), action: nil, keyEquivalent: "")
            entry.isEnabled = false
            entry.toolTip = String(localized: "Already one pixel per point.", bundle: .module)
            submenu.addItem(entry)
        }
        let parent = NSMenuItem(title: String(localized: "Transform", bundle: .module), action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "rotate.right", accessibilityDescription: nil)
        parent.submenu = submenu
        menu.addItem(parent)
    }

    func menuWillOpen(_ menu: NSMenu) {
        onHold?(.menu, true)
    }

    func menuDidClose(_ menu: NSMenu) {
        onHold?(.menu, false)
        reconcilePointerHover()
    }

    /// Share, always, and Send by Email while a message can be started; then the upload entries, which exist
    /// only for a person who set up a destination.
    private func addSharingItems(to menu: NSMenu, add: (String, String, Selector, CardCommand?) -> NSMenuItem) {
        // Not the system's own Share item, which draws an icon the rest of this menu does not have.
        _ = add(String(localized: "Share…", bundle: .module), "square.and.arrow.up", #selector(shareClicked), nil)
        if EmailSharing.canSend(item.fileURL) {
            _ = add(String(localized: "Send by Email", bundle: .module), "envelope", #selector(emailClicked), nil)
        }
        for entry in sharingEntries() {
            guard case .uploadTo(let targets) = entry else {
                // The plain Upload shows the key it has.
                let key: CardCommand? = if case .upload = entry { .upload } else { nil }
                add(entry.menuTitle, entry.symbolName, #selector(sharingEntryClicked(_:)), key).representedObject = entry
                continue
            }
            let choice = NSMenuItem(title: entry.menuTitle, action: nil, keyEquivalent: "")
            choice.image = NSImage(systemSymbolName: entry.symbolName, accessibilityDescription: nil)
            let submenu = NSMenu()
            for target in targets {
                let entry = NSMenuItem(title: target.name, action: #selector(uploadToClicked(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = target.id
                entry.setAccessibilityLabel(SharingEntry.uploadTitle(to: target))
                entry.state = target.isDefault ? .on : .off
                submenu.addItem(entry)
            }
            choice.submenu = submenu
            menu.addItem(choice)
        }
        menu.addItem(.separator())
    }

    /// The upload entries the card offers now, for its menu and VoiceOver alike.
    private func sharingEntries() -> [SharingEntry] {
        let state: UploadState = switch upload {
        case .uploading?: .uploading
        case .failed?: .failed
        case .finished?, nil: .idle
        }
        return uploadMenu().entries(state: state, hasLink: hasLink(), canDelete: canDeleteFromStorage())
    }

    /// Does what an upload entry of the menu or VoiceOver says; Upload To is a destination's own entry.
    private func run(_ entry: SharingEntry) {
        switch entry {
        case .cancelUpload: onCommand?(.cancelUpload)
        case .retryUpload: onCommand?(.retryUpload)
        case .copyError: copyError()
        case .upload: onCommand?(.upload)
        case .uploadTo: break
        case .copyLink: onCommand?(.copyLink)
        case .deleteFromStorage: onCommand?(.deleteFromStorage)
        }
    }

    @objc private func uploadClicked() { onCommand?(.upload) }
    @objc private func uploadToClicked(_ sender: NSMenuItem) {
        guard let destination = sender.representedObject as? UUID else { return }
        onCommand?(.uploadTo(destination))
    }
    @objc private func sharingEntryClicked(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? SharingEntry else { return }
        run(entry)
    }
    /// Puts the failure's sentence on the clipboard, for a bug report or a server's owner.
    private func copyError() {
        guard case .failed(let message)? = upload else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message, forType: .string)
    }
    #if DEBUG
    func debugShare() { shareClicked() }
    #endif

    @objc private func shareClicked() {
        guard let file = handedOverFile() else { return }
        let picker = NSSharingServicePicker(items: [file])
        sharingPicker = picker
        picker.delegate = self
        onHold?(.sharing, true)
        picker.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, delegateFor sharingService: NSSharingService) -> (any NSSharingServiceDelegate)? {
        self
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        sharingService = service
        sharingPicker = nil
        if service == nil {
            onHold?(.sharing, false)
            reconcilePointerHover()
        }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        self.sharingService = nil
        onHold?(.sharing, false)
        reconcilePointerHover()
        if resolvedClosesAfterAction { onCommand?(.close) }
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        self.sharingService = nil
        onHold?(.sharing, false)
        reconcilePointerHover()
    }

    /// As Share, the file in the format Settings choose; close only after the service succeeds.
    @objc private func emailClicked() {
        guard let file = handedOverFile() else { return }
        guard let service = NSSharingService(named: .composeEmail), service.canPerform(withItems: [file]) else {
            return NSSound.beep()
        }
        sharingService = service
        service.delegate = self
        service.subject = EmailSharing.subject(for: file)
        onHold?(.sharing, true)
        service.perform(withItems: [file])
    }

    private func handedOverFile() -> URL? {
        guard let fileToHandOver else { return item.fileURL }
        return fileToHandOver()
    }

    @objc private func copyClicked() { onCommand?(Self.copyCommand(with: NSEvent.modifierFlags)) }

    /// What Copy does when clicked with `modifiers` held: with Option, the card stays once copied, as ⌥⌘C keeps it.
    static func copyCommand(with modifiers: NSEvent.ModifierFlags) -> CardCommand {
        modifiers.contains(.option) ? .copyAndKeep : .copy
    }
    @objc private func saveClicked() { onCommand?(.save) }
    @objc private func saveAsClicked() { onCommand?(.saveAs) }
    @objc private func openClicked() { onCommand?(.open) }
    @objc private func annotateClicked() { onCommand?(.annotate) }
    @objc private func revealClicked() { onCommand?(.reveal) }
    @objc private func recognizeTextClicked() { onCommand?(.recognizeText) }
    @objc private func copyTextClicked() { onCommand?(.copyText) }
    @objc private func translateClicked() { onTranslate?() }
    @objc private func pinClicked() { onCommand?(.pin) }
    @objc private func printClicked() { onCommand?(.print) }
    @objc private func trashClicked() { onCommand?(.moveToTrash) }
    @objc private func undoClicked() { onCommand?(.undoTrash) }
    @objc private func closeClicked() { onCommand?(.close) }
    @objc private func quickLookClicked() { onCommand?(.quickLook) }
    @objc private func saveAllClicked() { onCommand?(.saveAll) }
    @objc private func closeAllClicked() { onCommand?(.closeAll) }
    @objc private func combineAllClicked() { resolvedCombineAll?() }
    @objc private func exportAllPDFClicked() { resolvedExportAllPDF?() }
    @objc private func pictureChangeClicked(_ sender: NSMenuItem) {
        guard let change = sender.representedObject as? PictureChange else { return }
        onCommand?(.picture(change))
    }

    #if DEBUG
    func debugShowMenu(whileOpen: @escaping @MainActor ([String]) async -> Void) {
        let menu = makeMenu()
        func titles(_ menu: NSMenu, _ indent: String = "") -> [String] {
            menu.items.flatMap { item -> [String] in
                item.isSeparatorItem ? [indent + "-"] : [indent + item.title] + (item.submenu.map { titles($0, indent + "  ") } ?? [])
            }
        }
        let shown = titles(menu)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            let look = Task { await whileOpen(shown) }
            try? await Task.sleep(for: .milliseconds(2200))
            look.cancel()
            menu.cancelTracking()
        }
        menu.popUp(beside: moreButton, outside: self)
    }
    #endif

    @objc private func moreClicked(_ sender: NSView) {
        makeMenu().popUp(beside: sender, outside: self)
    }
}

/// A recording's length on its card: a play mark (or the word GIF, set in the text) and the time in the
/// reading face, small, in a capsule of the reading capsule's materials.
private final class DurationBadge: NSView {
    private let mark = NSImageView()
    private let label = NSTextField(labelWithString: "")

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            invalidateIntrinsicContentSize()
        }
    }

    /// A GIF plays on its own: no play mark.
    var isGIF = false {
        didSet {
            mark.isHidden = isGIF
            needsLayout = true
        }
    }

    /// A Studio recording uses the Studio sparkles glyph in place of the plain play triangle.
    var isStudio = false {
        didSet {
            guard isStudio != oldValue else { return }
            updateMark()
        }
    }

    /// Where the label begins: after the mark, or at the capsule's padding.
    private var labelX: CGFloat {
        isGIF ? 7 : 7 + (isStudio ? 9 : 7) + 4
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 4
        layer?.shadowOffset = CGSize(width: 0, height: 1)
        updateMark()
        label.font = Theme.Typeface.reading(size: 10.5, weight: .semibold)
        addSubview(mark)
        addSubview(label)
        setAccessibilityElement(false)
        applyAppearance()
    }

    private func updateMark() {
        let name = isStudio ? "wand.and.sparkles" : "play.fill"
        let pointSize: CGFloat = isStudio ? 8.5 : 7
        mark.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: pointSize, weight: .bold))
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        NSSize(width: ceil(label.intrinsicContentSize.width) + labelX + 7, height: 18)
    }

    override func layout() {
        super.layout()
        let height = bounds.height
        let markWidth: CGFloat = isStudio ? 9 : 7
        let markHeight: CGFloat = isStudio ? 10 : 8
        mark.frame = CGRect(x: 7, y: (height - markHeight) / 2, width: markWidth, height: markHeight)
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: labelX, y: ((height - size.height) / 2).rounded(), width: ceil(size.width), height: size.height)
        layer?.cornerRadius = height / 2
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// The reading capsule's materials: white (a dark gray in Dark), the hairline, dark ink.
    private func applyAppearance() {
        let ink = BadgeMaterial.apply(to: layer, in: self)
        label.textColor = ink
        mark.contentTintColor = ink
    }
}
