import AppKit
import OMSCore
import OMSDesign

/// The All-In-One bar: a small glass capsule at the bottom of the overlay for switching between capturing
/// an area, a window, or the whole screen. Its buttons are capsules concentric with the bar.
///
/// Glass is used here because the bar is small; the full-screen overlay itself never carries glass. With
/// Reduce Transparency on, the capsule is a solid window-colored panel instead.
final class AllInOneBar: NSView {
    enum Choice: CaseIterable {
        case auto
        case area
        case window
        case fullscreen
        /// All-In-One's other modes: what the next area is for.
        case markUp
        case text
        case translate
        case scroll
        case record
        case selfTimer
        /// Pick Color: turns the overlay into the color picker at once on the frozen screen.
        case color
        /// Measure: the overlay turns into Measure at once, on the screen as it is held; it takes no area.
        case measure
        case cancel

        /// The letter that chooses it in All-In-One (Escape cancels). Mark Up, text, translate, scrolling, recording,
        /// and timer keep their letters once the area is framed too (`AllInOneSetupView.choice(for:)`).
        var key: String? {
            switch self {
            case .area: "a"
            case .window: "w"
            case .fullscreen: "f"
            case .markUp: "e"
            case .text: "o"
            case .translate: "t"
            case .scroll: "s"
            case .record: "r"
            case .selfTimer: "d"
            case .color: "i"
            case .measure: "m"
            case .auto, .cancel: nil
            }
        }

        /// The choice with `key` as its letter.
        init?(key: String) {
            guard let choice = Self.allCases.first(where: { $0.key == key }) else { return nil }
            self = choice
        }

        /// What the next area is for, when this mode says.
        var purpose: AllInOneChoice? {
            switch self {
            case .markUp: .markUp
            case .text: .text
            case .translate: .translate
            case .scroll: .scroll
            case .record: .record
            case .selfTimer: .selfTimer(nil)
            case .auto, .area, .window, .fullscreen, .color, .measure, .cancel: nil
            }
        }

        /// The mode that marks `purpose` on the bar; none for a plain capture.
        init?(purpose: AllInOneChoice) {
            switch purpose {
            case .markUp: self = .markUp
            case .text: self = .text
            case .translate: self = .translate
            case .scroll: self = .scroll
            case .record: self = .record
            case .selfTimer: self = .selfTimer
            case .screenshot, .color: return nil
            }
        }

        /// Tool chips shown in All-In-One's second section (compact icon chips with hover tags).
        static let modeChoices: [Choice] = [.markUp, .text, .translate, .scroll, .record, .selfTimer, .color, .measure]

        var isIconOnly: Bool {
            self == .cancel || Self.modeChoices.contains(self)
        }
    }

    var onSelect: ((Choice) -> Void)?
    var onMove: ((CGVector, CGPoint) -> Void)?
    var onHide: (() -> Void)?
    var isDragging: Bool { handle.isDragging }
    var dragHandleFrame: CGRect { handle.convert(handle.bounds, to: self) }

    private let container: NSView
    private let handle = CaptureBarHandle()
    private var hideButton: BarButton!
    private var hideHovered = false
    private let stack = NSStackView()
    /// Inside the glass, an opaque window-colored backing: the bar sits over arbitrary screen content,
    /// and even a slightly translucent fill let text behind it show through near the rounded ends, where
    /// the glass bends what is behind it. The glass still gives the capsule its rim.
    private let backing = NSView()
    private var buttons: [Choice: BarButton] = [:]
    private let modesDivider = NSBox()
    private var selected: Set<Choice> = [.area]
    /// All-In-One's purpose for the next area, shown as a second on-state beside the area or window.
    private var purpose: Choice?
    private var hovered: Choice?
    private static let inset: CGFloat = 6
    private static let buttonHeight: CGFloat = 30

    init() {
        container = GlassSurface.makeContainer()
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.borderWidth = 0.5
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        addSubview(container)

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)
        stack.addArrangedSubview(handle)
        handle.onMove = { [weak self] delta, point in self?.onMove?(delta, point) }
        stack.makeRoom()
        for choice in [Choice.auto, .area, .window, .fullscreen] {
            stack.addArrangedSubview(makeButton(choice))
        }
        modesDivider.boxType = .separator
        modesDivider.translatesAutoresizingMaskIntoConstraints = false
        modesDivider.heightAnchor.constraint(equalToConstant: 20).isActive = true
        stack.addArrangedSubview(modesDivider)
        stack.setCustomSpacing(8, after: buttons[.fullscreen]!)
        stack.setCustomSpacing(8, after: modesDivider)
        for choice in Choice.modeChoices {
            stack.addArrangedSubview(makeButton(choice))
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 20).isActive = true
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(8, after: buttons[.measure]!)
        stack.setCustomSpacing(8, after: divider)
        stack.addArrangedSubview(makeButton(.cancel))
        hideButton = BarButton(
            title: "", image: NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) ?? NSImage(),
            target: self, action: #selector(hideClicked)
        )
        hideButton.isBordered = false
        hideButton.imagePosition = .imageOnly
        hideButton.contentTintColor = .labelColor
        hideButton.wantsLayer = true
        hideButton.layer?.cornerRadius = Self.buttonHeight / 2
        hideButton.translatesAutoresizingMaskIntoConstraints = false
        hideButton.heightAnchor.constraint(equalToConstant: Self.buttonHeight).isActive = true
        hideButton.widthAnchor.constraint(equalToConstant: Self.buttonHeight).isActive = true
        hideButton.toolTip = String(localized: "Hide toolbar (H to show)", bundle: .module)
        hideButton.setAccessibilityLabel(String(localized: "Hide toolbar", bundle: .module))
        hideButton.setAccessibilityHelp(hideButton.toolTip)
        hideButton.onHover = { [weak self] inside in
            self?.hideHovered = inside
            self?.applyAppearance()
        }
        stack.addArrangedSubview(hideButton)
        // Built with room, so no chip's size breaks before the bar is first placed (`rearrange`).
        stack.makeRoom()
        showModes(false)

        GlassSurface.install(content: stack, backing: backing, in: container)
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Capture modes", bundle: .module))
        restyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var fittingSize: NSSize {
        stack.fittingSize
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    /// Swallow clicks on padding and dividers inside the capsule so they never start a drag or clear a selection underneath.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func layout() {
        super.layout()
        // A full capsule; the buttons inside are capsules too, so the corners stay concentric.
        let radius = bounds.height / 2
        container.frame = bounds
        GlassSurface.layout(container: container, backing: backing, cornerRadius: radius)
        stack.place(in: GlassSurface.contentBounds(of: container, backing: backing))
        layer?.cornerRadius = radius
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    /// What the session does with what is chosen, which Area's, Window's, and Screen's help say: Capture Area takes
    /// a picture, Record Screen records, and Annotate Area opens it to draw on.
    enum Taking {
        case capture
        case record
        case annotate
    }

    /// Set before `showModes` and `usesWindowPreview`, whose help it words.
    var taking: Taking = .capture

    /// Shows All-In-One's modes (text, scrolling, recording, and measuring) beside area, window, and screen; Capture
    /// Area's bar has only those three. A and F choose Area and Screen only in All-In-One, so only there do their
    /// tooltips name them.
    func showModes(_ shows: Bool) {
        stack.rearrange(in: stack.frame) {
            for choice in [Choice.auto] + Choice.modeChoices { buttons[choice]?.isHidden = !shows }
            modesDivider.isHidden = !shows
        }
        let (area, screen) = switch taking {
        case .capture:
            (String(localized: "Drag to capture an area", bundle: .module), String(localized: "Capture this whole screen", bundle: .module))
        case .record:
            (String(localized: "Drag to record an area", bundle: .module), String(localized: "Record this whole screen", bundle: .module))
        case .annotate:
            (String(localized: "Drag to annotate an area", bundle: .module), String(localized: "Annotate this whole screen", bundle: .module))
        }
        setHelp(shows ? String(localized: "Select only an area (A)", bundle: .module) : area, for: .area)
        setHelp(shows ? String(localized: "Capture this whole screen (F)", bundle: .module) : screen, for: .fullscreen)
        needsLayout = true
    }

    /// Window opens the picker for independent captures and points directly for visible-region tools.
    func usesWindowPreview(_ usesPreview: Bool, allInOne: Bool) {
        let help = if purpose == .text || purpose == .translate || purpose == .scroll || purpose == .markUp {
            String(localized: "Select a window on screen (W)", bundle: .module)
        } else if allInOne {
            String(localized: "Open the window chooser (W)", bundle: .module)
        } else if usesPreview {
            String(localized: "All Windows (W) · Space selects on screen", bundle: .module)
        } else if taking == .annotate {
            String(localized: "Click a window to annotate it (Space)", bundle: .module)
        } else {
            String(localized: "Click a window to capture it (Space)", bundle: .module)
        }
        setHelp(help, for: .window)
    }

    private func setHelp(_ help: String, for choice: Choice) {
        buttons[choice]?.toolTip = help
        buttons[choice]?.setAccessibilityHelp(help)
    }

    /// A chip's tooltip, for tests.
    func help(for choice: Choice) -> String? {
        buttons[choice]?.toolTip
    }

    /// Automatic selection can highlight both its mode and the window under the pointer.
    func select(_ choice: Choice, highlightingWindow: Bool = false) {
        guard choice == .auto || choice == .area || choice == .window else { return }
        let next: Set<Choice> = choice == .auto && highlightingWindow ? [.auto, .window] : [choice]
        guard next != selected else { return }
        selected = next
        restyle()
    }

    #if DEBUG
    func debugClick(_ choice: Choice) {
        buttons[choice]?.performClick(nil)
    }
    #endif

    private(set) var areaOnly = false

    func markAreaOnly(_ locked: Bool) {
        guard locked != areaOnly, let button = buttons[.area] else { return }
        areaOnly = locked
        let symbol = locked ? "lock" : "rectangle.dashed"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
    }

    /// Marks what All-In-One's next area is for (text, scrolling, recording), apart from how it is chosen; nil for
    /// a plain capture.
    func markPurpose(_ choice: Choice?) {
        purpose = choice
        restyle()
    }

    /// The chips shown as on, for tests.
    var onChoices: Set<Choice> {
        Set(buttons.filter { $0.value.state == .on }.map(\.key))
    }

    /// The chips showing, in their order on the bar, for tests.
    var shownChoices: [Choice] {
        stack.arrangedSubviews.filter { !$0.isHidden }.compactMap { view in buttons.first { $0.value === view }?.key }
    }

    private func restyle() {
        for (candidate, button) in buttons where candidate != .cancel {
            let isSelected = selected.contains(candidate) || candidate == purpose
            button.state = isSelected ? .on : .off
            // The symbol carries the accent; the label stays in the label color so it reads on any tint.
            button.contentTintColor = isSelected ? .controlAccentColor : .labelColor
            if !candidate.isIconOnly {
                button.attributedTitle = NSAttributedString(string: button.title, attributes: [
                    .font: Theme.Typeface.label(size: 12, weight: isSelected ? .semibold : .medium),
                    .foregroundColor: NSColor.labelColor,
                ])
            }
        }
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    /// Layer colors are fixed values, so they are resolved for this view's appearance and again whenever
    /// it changes.
    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            GlassSurface.setBackgroundColor(NSColor.windowBackgroundColor.cgColor, container: container, backing: backing)
            // The hairline keeps the capsule's edge on white pages, where the glass alone fades out; Increase Contrast
            // firms it up and doubles the chip fills, as the other capsule bars do.
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let dark = effectiveAppearance.isDark
            layer?.borderWidth = contrast ? 1 : 0.5
            layer?.borderColor = contrast
                ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35))
                : NSColor.separatorColor.cgColor
            let (highlight, hover) = CapsuleBar.chipFills(dark: dark, increasedContrast: contrast)
            for (candidate, button) in buttons {
                button.layer?.backgroundColor = (selected.contains(candidate) || candidate == purpose) && candidate != .cancel ? highlight
                    : candidate == hovered ? hover
                    : .clear
            }
            hideButton?.layer?.backgroundColor = hideHovered ? hover : .clear
        }
    }

    private func makeButton(_ choice: Choice) -> NSButton {
        let (symbol, title, help) = buttonLabels(for: choice)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        let button = BarButton(title: title, image: image ?? NSImage(), target: self, action: #selector(clicked(_:)))
        button.onHover = { [weak self] inside in
            guard let self else { return }
            if inside {
                hovered = choice
            } else if hovered == choice {
                hovered = nil
            }
            applyAppearance()
        }
        button.isBordered = false
        button.imagePosition = choice.isIconOnly ? .imageOnly : .imageLeading
        button.imageHugsTitle = true
        button.font = Theme.Typeface.label(size: 12)
        button.contentTintColor = .labelColor
        button.wantsLayer = true
        button.layer?.cornerRadius = Self.buttonHeight / 2
        button.setButtonType(choice == .cancel ? .momentaryPushIn : .onOff)
        button.toolTip = help
        button.setAccessibilityLabel(title)
        button.setAccessibilityHelp(help)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.heightAnchor.constraint(equalToConstant: Self.buttonHeight).isActive = true
        switch choice {
        case .cancel:
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        case .markUp, .text, .translate, .scroll, .record, .selfTimer, .color, .measure:
            button.widthAnchor.constraint(equalToConstant: Self.buttonHeight).isActive = true
        case .auto, .area, .window, .fullscreen:
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 84).isActive = true
        }
        buttons[choice] = button
        return button
    }

    private func buttonLabels(for choice: Choice) -> (symbol: String, title: String, help: String) {
        switch choice {
        case .auto:
            ("cursorarrow", String(localized: "Auto", bundle: .module), String(localized: "Select windows or areas automatically (Space)", bundle: .module))
        case .area:
            ("rectangle.dashed", String(localized: "Area", bundle: .module), String(localized: "Drag to capture an area", bundle: .module))
        case .window:
            ("macwindow", String(localized: "Window", bundle: .module), String(localized: "All Windows (W) · Space selects on screen", bundle: .module))
        case .fullscreen:
            ("display", String(localized: "Screen", bundle: .module), String(localized: "Capture this whole screen", bundle: .module))
        case .markUp:
            ("pencil.and.scribble", String(localized: "Mark Up", bundle: .module), String(localized: "Drag over an area to mark it up in place (E)", bundle: .module))
        case .text:
            ("text.viewfinder", String(localized: "Text", bundle: .module), String(localized: "Drag over text to copy it (O)", bundle: .module))
        case .translate:
            ("translate", String(localized: "Translate", bundle: .module), String(localized: "Drag over text to translate it (T)", bundle: .module))
        case .scroll:
            ("arrow.up.and.down.text.horizontal", String(localized: "Scrolling", bundle: .module), String(localized: "Drag over the part that scrolls to capture all of it (S)", bundle: .module))
        case .record:
            ("record.circle", String(localized: "Record", bundle: .module), String(localized: "Drag over an area to record it (R)", bundle: .module))
        case .selfTimer:
            ("timer", String(localized: "Self-Timer", bundle: .module), String(localized: "Capture after a countdown delay (D)", bundle: .module))
        case .color:
            ("eyedropper", String(localized: "Pick Color", bundle: .module), String(localized: "Pick a color from the screen (I)", bundle: .module))
        case .measure:
            ("ruler", String(localized: "Measure", bundle: .module), String(localized: "Point at something to measure it (M)", bundle: .module))
        case .cancel:
            ("xmark", String(localized: "Cancel", bundle: .module), String(localized: "Cancel (Esc)", bundle: .module))
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let choice = buttons.first(where: { $0.value === sender })?.key else { return }
        onSelect?(choice)
        restyle()
    }

    @objc private func hideClicked() { onHide?() }
}

/// A borderless bar button that reports the pointer entering and leaving it, for its hover highlight. Its help
/// comes in a hover tag whether it is a symbol alone or titled: the bars stand over the capture overlay, where the
/// system's tooltip never shows, so a titled chip's shortcut would never be seen.
final class BarButton: HoverTagButton {
    var onHover: ((Bool) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tagsTitle = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Its frame is the chip: no bezel margins, which made a symbol-only chip as tall as its symbol's own
    /// alignment rect wanted rather than the chip's height.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    /// A symbol alone sits on the chip's middle, as its round highlight shows it.
    override class var cellClass: AnyClass? {
        get { CenteredImageCell.self }
        set {}
    }

    /// Room on each side of a titled chip's content, inside its highlight, kept as the title changes.
    var horizontalPadding: CGFloat = 0 {
        didSet { invalidateIntrinsicContentSize() }
    }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += horizontalPadding * 2
        return size
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(false)
    }
}
