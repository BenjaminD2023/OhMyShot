import AppKit
import OMSDesign

/// A quiet status in the capsule where a chip will come: a small spinner and a few words, as the text
/// panel shows its reading; without the spinner once there is nothing to wait for.
final class CapsuleStatus: NSStackView {
    init(_ text: String, busy: Bool = true, compact: Bool = false) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 6
        // Busy, it ends the capsule, whose own end room is all there is past its words; done, Try Again follows it.
        edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: busy ? 0 : 4)
        if busy {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.startAnimation(nil)
            addArrangedSubview(spinner)
        }
        if compact {
            toolTip = text
        } else {
            let label = NSTextField(labelWithString: text)
            label.font = NSFont.systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            addArrangedSubview(label)
        }
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

/// A chip in the style capsule: a borderless button with the capsule's own selected and hover fills; a symbol or
/// swatch names itself in a hover tag.
final class CapsuleChip: HoverTagButton {
    var isSelected = false {
        didSet { applyAppearance() }
    }
    override var isEnabled: Bool {
        didSet { applyAppearance() }
    }
    /// Replaces the action given at creation, for chips that hand themselves to it.
    var handlerOverride: (() -> Void)?
    /// Tracks a context menu for `event`; overridable in tests so menu tracking does not block the run loop.
    var popUpMenu: (NSMenu, NSEvent, NSView) -> Void = { menu, event, view in
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
    private let handler: () -> Void
    private var isHovered = false
    private let prominent: Bool
    /// A color swatch draws its own ring, and never a fill.
    private let isSwatch: Bool

    /// Every chip with a fill is this size, so its selected and hover fills match its neighbors'.
    static let side: CGFloat = 30
    /// A color swatch's chip, narrower: it has no fill to match.
    static let swatchWidth: CGFloat = 24

    /// No padding around the frame, as a button otherwise keeps for its bezel: the layer's fill covers the frame,
    /// and it must be the size the constraints give, or a symbol's chip fills the capsule's height as an oval.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    init(image: NSImage, action: @escaping () -> Void) {
        handler = action
        prominent = false
        isSwatch = false
        super.init(frame: .zero)
        self.image = image
        imagePosition = .imageOnly
        configure(width: Self.side)
    }

    init(swatch: NSImage, action: @escaping () -> Void) {
        handler = action
        prominent = false
        isSwatch = true
        super.init(frame: .zero)
        image = swatch
        imagePosition = .imageOnly
        configure(width: Self.swatchWidth)
    }

    init(title: String, prominent: Bool, action: @escaping () -> Void) {
        handler = action
        self.prominent = prominent
        isSwatch = false
        super.init(frame: .zero)
        self.title = title
        imagePosition = .noImage
        font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = (title as NSString).size(withAttributes: [.font: font!]).width + 28
        configure(width: width)
    }

    /// A titled chip with a glyph before its title, which tells its value apart from a neighbor's (the corner radius
    /// beside the sizes, both in points).
    init(image: NSImage, title: String, action: @escaping () -> Void) {
        handler = action
        prominent = false
        isSwatch = false
        super.init(frame: .zero)
        self.image = image
        self.title = title
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = (title as NSString).size(withAttributes: [.font: font!]).width + image.size.width + 4 + 28
        configure(width: width)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func configure(width: CGFloat) {
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(clicked)
        // A swatch is as tall as it is wide; every other chip is the capsule's 30 tall.
        let height = min(width, Self.side)
        wantsLayer = true
        layer?.cornerRadius = height / 2
        contentTintColor = .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: width).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
        applyAppearance()
    }

    @objc private func clicked() {
        if let handlerOverride { handlerOverride() } else { handler() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        isHovered = true
        applyAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        isHovered = false
        applyAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control), let menu = menu(for: event) {
            popUpContextMenu(menu, with: event)
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let menu = menu(for: event) else {
            super.rightMouseDown(with: event)
            return
        }
        popUpContextMenu(menu, with: event)
    }

    private func popUpContextMenu(_ menu: NSMenu, with event: NSEvent) {
        HoverTag.shared.withdraw(from: self)
        guard let window, window.level >= .popUpMenu else {
            popUpMenu(menu, event, self)
            return
        }
        // The overlay's panel floats above the pop-up menu level; it steps just below while the menu is open,
        // or the menu would open under it.
        let level = window.level
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        popUpMenu(menu, event, self)
        window.level = level
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.isDark
            // A prominent chip (Done) carries the selected fill: the accent is never a fill behind text.
            let selected = (isSelected || prominent) && !isSwatch
            let ink: NSColor = !isEnabled ? .tertiaryLabelColor : (selected && !prominent ? .controlAccentColor : .labelColor)
            if imagePosition != .imageOnly {
                attributedTitle = NSAttributedString(string: title, attributes: [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: ink])
            }
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let fill: CGColor = isSwatch ? .clear
                : selected ? Theme.ChipFill.selectedColor(dark: dark, contrast: contrast)
                : isEnabled && isHovered ? Theme.ChipFill.hoverColor(dark: dark, contrast: contrast)
                : .clear
            layer?.backgroundColor = fill
            contentTintColor = ink
        }
        setAccessibilityValue(isSelected ? String(localized: "Selected", bundle: .module) : nil)
    }
}
