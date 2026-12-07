import AppKit
import OMSCore
import OMSDesign
import QuartzCore
import SwiftUI

enum GuidesLayoutPopoverPlacement {
    /// Clearance for the popover arrow and the display edge when clamping to a tight screen.
    private static let verticalMargin: CGFloat = 28

    static func preferredEdge(anchorFrame: CGRect, visibleFrame: CGRect) -> NSRectEdge {
        let spaceBelow = max(0, anchorFrame.minY - visibleFrame.minY)
        let spaceAbove = max(0, visibleFrame.maxY - anchorFrame.maxY)
        return spaceBelow >= spaceAbove ? .minY : .maxY
    }

    static func availableHeight(anchorFrame: CGRect, visibleFrame: CGRect) -> CGFloat {
        let spaceBelow = max(0, anchorFrame.minY - visibleFrame.minY)
        let spaceAbove = max(0, visibleFrame.maxY - anchorFrame.maxY)
        return max(0, max(spaceBelow, spaceAbove) - verticalMargin)
    }

    @MainActor
    private static func placement(for anchor: NSView) -> (edge: NSRectEdge, maxHeight: CGFloat?) {
        guard let window = anchor.window, let screen = window.screen else {
            return (.minY, nil)
        }
        let anchorFrame = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visibleFrame = screen.visibleFrame
        return (
            preferredEdge(anchorFrame: anchorFrame, visibleFrame: visibleFrame),
            availableHeight(anchorFrame: anchorFrame, visibleFrame: visibleFrame)
        )
    }

    @MainActor
    private static func fitContentSize(
        of contentView: NSView,
        model: LayoutPopoverModel?,
        availableHeight: CGFloat?
    ) -> CGSize? {
        if model?.maxHeight != nil {
            model?.maxHeight = nil
            contentView.invalidateIntrinsicContentSize()
        }
        contentView.layoutSubtreeIfNeeded()
        var contentSize = contentView.fittingSize
        if let availableHeight, availableHeight >= 240,
           contentSize.height.isFinite, contentSize.height > availableHeight {
            let clamped = floor(availableHeight)
            if let model {
                model.maxHeight = clamped
                contentView.invalidateIntrinsicContentSize()
                contentView.layoutSubtreeIfNeeded()
                contentSize = contentView.fittingSize
            }
            contentSize.height = min(contentSize.height, clamped)
        }
        guard contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0 else { return nil }
        return contentSize
    }

    @MainActor
    static func show(_ popover: NSPopover, relativeTo anchor: NSView, model: LayoutPopoverModel? = nil) {
        let (edge, maxHeight) = placement(for: anchor)
        if let contentView = popover.contentViewController?.view,
           let contentSize = fitContentSize(of: contentView, model: model, availableHeight: maxHeight) {
            popover.contentSize = contentSize
        }
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }

    @MainActor
    static func resize(_ popover: NSPopover, relativeTo anchor: NSView, model: LayoutPopoverModel? = nil) {
        guard popover.isShown, let contentView = popover.contentViewController?.view else { return }
        let (edge, maxHeight) = placement(for: anchor)
        contentView.invalidateIntrinsicContentSize()
        guard let contentSize = fitContentSize(of: contentView, model: model, availableHeight: maxHeight) else { return }
        guard abs(contentSize.width - popover.contentSize.width) >= 0.5
            || abs(contentSize.height - popover.contentSize.height) >= 0.5 else { return }
        popover.contentSize = contentSize
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: edge)
    }
}

/// The floating toolbar panel for Guides & Layout: borderless, clear, over the canvases, on every Space and
/// over full-screen apps, never key so the canvas keeps the keyboard, and draggable by its background.
@MainActor
final class GuidesToolbar: NSPanel, ScreenCanvasToolbarFrameSource {
    private let bar: GuidesToolbarView
    private var popover: NSPopover?
    private var popoverModel: LayoutPopoverModel?
    private weak var popoverAnchor: NSView?
    /// Under the capsule while Click Through is on: where clicks and keys go, and how to edit again.
    let note = ScreenCanvasToolbarNote()

    init(
        controller: ScreenGuidesController,
        makePopoverContent: @escaping (LayoutPopoverModel) -> NSViewController = {
            NSHostingController(rootView: ScreenGuidesLayoutPopoverView(model: $0))
        }
    ) {
        bar = GuidesToolbarView(controller: controller)
        let size = bar.fittingSize
        let room = GuidesToolbarView.shadowRoom
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: size.width + room * 2, height: size.height + room * 2),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .none
        bar.frame = CGRect(origin: .zero, size: frame.size)
        bar.onOpenLayoutPopover = { [weak self, weak controller] anchor in
            guard let self, let controller else { return }
            self.toggleLayoutPopover(relativeTo: anchor, controller: controller, makeContent: makePopoverContent)
        }
        contentView = bar
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var isPopoverShown: Bool { popover?.isShown == true }

    var capsuleFrame: CGRect {
        frame.insetBy(dx: GuidesToolbarView.shadowRoom, dy: GuidesToolbarView.shadowRoom)
    }

    func avoidOverlap(with otherCapsuleFrame: ScreenCanvasToolbarFrame) {
        let currentCapsuleFrame = ScreenCanvasToolbarFrame(from: self)
        let target = ScreenCanvasToolbarPlacement.avoidingOverlap(
            frame: currentCapsuleFrame, occupied: otherCapsuleFrame
        )
        guard target.rect.origin != currentCapsuleFrame.rect.origin else { return }
        setFrameOrigin(CGPoint(
            x: frame.minX + target.rect.minX - currentCapsuleFrame.rect.minX,
            y: frame.minY + target.rect.minY - currentCapsuleFrame.rect.minY
        ))
    }

    /// Centered 12 pt below the menu bar on `screen`.
    func place(on screen: NSScreen) {
        let area = screen.visibleFrame
        let room = GuidesToolbarView.shadowRoom
        setFrameOrigin(CGPoint(
            x: (area.midX - frame.width / 2).rounded(),
            y: (area.maxY - 12 + room - frame.height).rounded()
        ))
    }

    func show(on screen: NSScreen) {
        place(on: screen)
        let fades = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        alphaValue = fades ? 0 : 1
        orderFrontRegardless()
        guard fades else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.Motion.fade
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }
    }

    func refresh() {
        bar.refresh()
        syncNote()
        if let popoverModel, let controller = bar.controller {
            if popoverModel.unit != controller.unit { popoverModel.unit = controller.unit }
            if popoverModel.config != controller.layout {
                let kindChanged = popoverModel.config.kind != controller.layout.kind
                popoverModel.config = controller.layout
                if kindChanged { scheduleLayoutPopoverResize() }
            }
        }
    }

    func refreshAndResize() {
        refresh()
        let room = GuidesToolbarView.shadowRoom
        let target = CGSize(width: bar.fittingSize.width + room * 2, height: bar.fittingSize.height + room * 2)
        guard frame.size != target else { return }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        setFrame(CGRect(
            x: (center.x - target.width / 2).rounded(),
            y: (center.y - target.height / 2).rounded(),
            width: target.width,
            height: target.height
        ), display: true)
        bar.frame = CGRect(origin: .zero, size: frame.size)
        bar.needsLayout = true
    }

    func dismissPopover() {
        popover?.performClose(nil)
        popover = nil
        popoverModel = nil
        popoverAnchor = nil
        bar.isLayoutPopoverShown = false
        bar.refresh()
        syncNote()
    }

    /// With Click Through on, the note says where clicks and keys go and how to edit again, unless the Layout popover
    /// stands where it would; the chips' hover tags stand clear of it.
    private func syncNote() {
        if bar.controller?.clicksThrough == true, !isPopoverShown {
            note.show(ScreenGuidesController.clickThroughNote, beside: self) { [weak self] in self?.capsuleFrame ?? .zero }
        } else {
            note.hide()
        }
        bar.hoverTagGap = note.hoverTagGap
    }

    override func orderOut(_ sender: Any?) {
        note.hide()
        super.orderOut(sender)
    }

    private func scheduleLayoutPopoverResize() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let popover = self.popover, let anchor = self.popoverAnchor else { return }
            GuidesLayoutPopoverPlacement.resize(popover, relativeTo: anchor, model: self.popoverModel)
        }
    }

    private func toggleLayoutPopover(
        relativeTo anchor: NSView, controller: ScreenGuidesController,
        makeContent: (LayoutPopoverModel) -> NSViewController
    ) {
        if let popover, popover.isShown {
            dismissPopover()
            return
        }
        let model = LayoutPopoverModel(config: controller.layout)
        model.unit = controller.unit
        model.backingScale = anchor.window?.backingScaleFactor ?? 2
        model.onChange = { [weak self, weak controller] config, recordUndo in
            let previousKind = controller?.layout.kind
            controller?.updateLayout(config, recordUndo: recordUndo)
            if previousKind != config.kind {
                self?.scheduleLayoutPopoverResize()
            }
        }
        model.onApplyPreset = { [weak self, weak controller] preset in
            controller?.applyLayoutPreset(preset)
            self?.scheduleLayoutPopoverResize()
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = makeContent(model)
        popover.delegate = self
        GuidesLayoutPopoverPlacement.show(popover, relativeTo: anchor, model: model)
        self.popoverModel = model
        self.popover = popover
        self.popoverAnchor = anchor
        bar.isLayoutPopoverShown = true
        bar.refresh()
        syncNote()
    }
}

extension GuidesToolbar: NSPopoverDelegate {
    /// Closed by Escape, a click elsewhere, or its chip: the canvas takes back the keys the popover's fields took, so
    /// G, L, the arrows, and Escape answer without a click that would place a guide, and the note its place.
    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === popover {
            popover = nil
            popoverModel = nil
            popoverAnchor = nil
            bar.isLayoutPopoverShown = false
            bar.refresh()
        }
        bar.controller?.restoreCanvasKeyboardIfNeeded()
        syncNote()
    }
}

/// The glass capsule toolbar for Guides & Layout: placement tools, guide colors, dash & line width,
/// layout grid toggle & configurator, labels, snap, guide sets, undo/redo/clear, click-through, capture, and Done.
@MainActor
final class GuidesToolbarView: NSView {
    enum Action {
        case dashed, lineWidth, layoutToggle, layoutOptions, labels, snap, sets, undo, redo, clear, clickThrough, capture, done
    }

    static let shadowRoom: CGFloat = 24
    private static let height: CGFloat = 42
    private static let inset: CGFloat = 6
    private static let chip: CGFloat = 30
    private static let inkChip: CGFloat = 24

    weak var controller: ScreenGuidesController?
    var onOpenLayoutPopover: ((NSView) -> Void)?
    var isLayoutPopoverShown = false

    private var container = NSView()
    private let backing = NSView()
    private let rim = CAShapeLayer()
    private let stack = NSStackView()
    private var displayOptions: (any NSObjectProtocol)?
    private var toolChips: [ScreenGuidesController.Tool: RailChip] = [:]
    private var inkChips: [RailChip] = []
    private var actionChips: [Action: RailChip] = [:]

    /// How far off their chips the hover tags stand: past the toolbar's note while it is up.
    var hoverTagGap: CGFloat = 12 {
        didSet {
            guard hoverTagGap != oldValue else { return }
            for chip in Array(toolChips.values) + inkChips + Array(actionChips.values) { chip.hoverTagGap = hoverTagGap }
        }
    }

    init(controller: ScreenGuidesController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -3)

        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: Self.inset, left: Self.inset, bottom: Self.inset, right: Self.inset)

        for (index, tool) in ScreenGuidesController.Tool.allCases.enumerated() {
            let chip = makeToolChip(tool, key: "\(index + 1)")
            chip.setButtonType(.onOff)
            toolChips[tool] = chip
            stack.addArrangedSubview(chip)
        }
        addDivider()
        for color in ScreenGuidesController.colors {
            let chip = makeInkChip(color)
            inkChips.append(chip)
            stack.addArrangedSubview(chip)
        }
        addDivider()
        let dashedChip = makeCustomChip(
            image: Self.dashIcon(dashed: controller.dashed),
            name: String(localized: "Line Style", bundle: .module),
            help: String(localized: "Solid or Dashed (D)", bundle: .module)
        )
        dashedChip.setButtonType(.onOff)
        actionChips[.dashed] = dashedChip
        stack.addArrangedSubview(dashedChip)

        let widthChip = makeLineWidthChip(controller.lineWidth)
        actionChips[.lineWidth] = widthChip
        stack.addArrangedSubview(widthChip)
        addDivider()

        let layoutName = String(localized: "Layout Overlay", bundle: .module)
        add(.layoutToggle, symbol: "grid", name: layoutName, help: "\(layoutName) (G)", toggle: true)
        add(.layoutOptions, symbol: "slider.horizontal.3", name: String(localized: "Configure Layout", bundle: .module), help: String(localized: "Configure Layout & Grid…", bundle: .module))
        let labelsName = String(localized: "Labels & Spacing", bundle: .module)
        add(.labels, symbol: "ruler", name: labelsName, help: "\(labelsName) (L)", toggle: true)
        let snapName = String(localized: "Snap to Grid", bundle: .module)
        add(.snap, symbol: "scope", name: snapName, help: "\(snapName) (S)", toggle: true)
        add(.sets, symbol: "bookmark", name: String(localized: "Guide Sets", bundle: .module), help: String(localized: "Guide Sets, Presets & Units", bundle: .module))
        addDivider()

        add(.undo, symbol: "arrow.uturn.backward", name: String(localized: "Undo", bundle: .module), help: String(localized: "Undo (⌘Z)", bundle: .module))
        add(.redo, symbol: "arrow.uturn.forward", name: String(localized: "Redo", bundle: .module), help: String(localized: "Redo (⇧⌘Z)", bundle: .module))
        let clear = String(localized: "Clear Guides", bundle: .module)
        add(.clear, symbol: "trash", name: clear, help: "\(clear) (⌘⌫)")
        addDivider()

        add(.clickThrough, symbol: "cursorarrow.click.2", name: String(localized: "Click Through", bundle: .module), help: ScreenCanvasToolbarNote.clickThroughHelp, toggle: true)
        add(.capture, symbol: "camera", name: String(localized: "Capture", bundle: .module), help: String(localized: "Capture screen with guides", bundle: .module))
        actionChips[.capture]?.isHidden = controller.onCapture == nil
        let done = String(localized: "Done", bundle: .module)
        add(.done, symbol: "xmark", name: done, help: "\(done) (Esc)")

        stack.frame.size = CGSize(width: stack.fittingSize.width, height: Self.height)
        backing.wantsLayer = true
        backing.addSubview(stack)
        rim.fillColor = nil
        backing.layer?.addSublayer(rim)
        installContainer()
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel(String(localized: "Guides & Layout", bundle: .module))
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
    }

    override var fittingSize: NSSize {
        NSSize(width: stack.fittingSize.width, height: Self.height)
    }

    private var capsuleRect: CGRect {
        let size = fittingSize
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        let capsule = capsuleRect
        let radius = capsule.height / 2
        container.frame = capsule
        if let glass = container as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            container.layer?.cornerRadius = radius
        }
        backing.frame = container.bounds
        backing.layer?.cornerRadius = radius
        stack.frame = backing.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = backing.bounds
        let inset = rim.lineWidth / 2
        rim.path = CGPath(roundedRect: backing.bounds.insetBy(dx: inset, dy: inset), cornerWidth: radius - inset, cornerHeight: radius - inset, transform: nil)
        CATransaction.commit()
        layer?.shadowPath = CGPath(roundedRect: capsule, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rim.contentsScale = window?.backingScaleFactor ?? 2
    }

    private func installContainer() {
        let wantsSolid = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let isSolid = !(container is NSGlassEffectView) && container.superview != nil
        guard container.superview == nil || wantsSolid != isSolid else { return }
        container.removeFromSuperview()
        backing.removeFromSuperview()
        if wantsSolid {
            let solid = NSView()
            solid.wantsLayer = true
            solid.addSubview(backing)
            container = solid
        } else {
            let glass = NSGlassEffectView()
            glass.contentView = backing
            container = glass
        }
        addSubview(container, positioned: .below, relativeTo: nil)
        needsLayout = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        guard window != nil else { return }
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.installContainer()
                self?.refresh()
            }
        }
    }

    func refresh() {
        guard let controller else { return }
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let dark = effectiveAppearance.isDark
        var accent = NSColor.controlAccentColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backing.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            rim.lineWidth = contrast ? 1 : 0.5
            rim.strokeColor = contrast
                ? (dark ? CGColor(gray: 1, alpha: 0.5) : CGColor(gray: 0, alpha: 0.35))
                : NSColor.separatorColor.cgColor
            accent = NSColor.controlAccentColor.cgColor
        }
        let fills = (on: Theme.ChipFill.selectedColor(dark: dark, contrast: contrast), hover: Theme.ChipFill.hoverColor(dark: dark, contrast: contrast))

        for (tool, chip) in toolChips {
            paint(chip, fills: fills, on: tool == controller.tool && !controller.clicksThrough)
        }
        for (index, chip) in inkChips.enumerated() {
            let ink = ScreenGuidesController.colors[index]
            let chosen = ink == controller.color
            chip.image = StyleCapsule.dot(ink, selected: chosen)
            chip.setAccessibilityValue(chosen ? String(localized: "Selected", bundle: .module) : nil)
        }
        if let dashedChip = actionChips[.dashed] {
            dashedChip.image = Self.dashIcon(dashed: controller.dashed)
            let stateName = controller.dashed ? String(localized: "Dashed", bundle: .module) : String(localized: "Solid", bundle: .module)
            dashedChip.toolTip = "\(stateName) (D)"
            dashedChip.setAccessibilityValue(stateName)
            paint(dashedChip, fills: fills, on: controller.dashed)
        }
        if let widthChip = actionChips[.lineWidth] {
            widthChip.image = Self.lineWidthDot(diameter: controller.lineWidth.dotDiameter)
            widthChip.toolTip = "\(controller.lineWidth.name) ([ / ])"
            widthChip.setAccessibilityValue(controller.lineWidth.name)
            widthChip.menu = makeLineWidthMenu(selected: controller.lineWidth)
            paint(widthChip, fills: fills)
        }
        paint(actionChips[.layoutToggle], fills: fills, on: controller.layout.isEnabled)
        actionChips[.layoutToggle]?.setAccessibilityValue(controller.layout.isEnabled ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.layoutOptions], fills: fills, on: isLayoutPopoverShown)
        paint(actionChips[.labels], fills: fills, on: controller.showsLabels)
        actionChips[.labels]?.setAccessibilityValue(controller.showsLabels ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.snap], fills: fills, on: controller.snapsToGrid)
        actionChips[.snap]?.setAccessibilityValue(controller.snapsToGrid ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        paint(actionChips[.sets], fills: fills)
        paint(actionChips[.undo], fills: fills, enabled: controller.canUndo)
        paint(actionChips[.redo], fills: fills, enabled: controller.canRedo)
        paint(actionChips[.clear], fills: fills, enabled: controller.hasGuides)

        if let throughChip = actionChips[.clickThrough] {
            paint(throughChip, fills: fills, on: controller.clicksThrough)
            throughChip.layer?.borderWidth = controller.clicksThrough ? (contrast ? 2 : 1.5) : 0
            throughChip.layer?.borderColor = controller.clicksThrough ? accent : nil
            throughChip.toolTip = controller.clicksThrough
                ? String(localized: "Click here to resume editing guides", bundle: .module)
                : ScreenCanvasToolbarNote.clickThroughHelp
            throughChip.setAccessibilityValue(controller.clicksThrough ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module))
        }
        if let captureChip = actionChips[.capture] {
            captureChip.isHidden = controller.onCapture == nil
            paint(captureChip, fills: fills)
        }
        paint(actionChips[.done], fills: fills)
    }

    private func paint(_ chip: RailChip?, fills: (on: CGColor, hover: CGColor), on: Bool = false, enabled: Bool = true) {
        guard let chip else { return }
        chip.isEnabled = enabled
        chip.state = on ? .on : .off
        chip.contentTintColor = !enabled ? .tertiaryLabelColor : on ? .controlAccentColor : .labelColor
        chip.layer?.backgroundColor = on ? fills.on : enabled && chip.isHovered ? fills.hover : .clear
    }

    private func addDivider() {
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(6, after: last) }
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(6, after: divider)
    }

    private func add(_ action: Action, symbol: String, name: String, help: String, toggle: Bool = false) {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let chip = RailChip(image: image ?? NSImage(), target: self, action: #selector(clicked(_:)))
        chip.setButtonType(toggle ? .onOff : .momentaryChange)
        configure(chip, side: Self.chip, name: name, help: help)
        actionChips[action] = chip
        stack.addArrangedSubview(chip)
    }

    private func makeToolChip(_ tool: ScreenGuidesController.Tool, key: String) -> RailChip {
        let image: NSImage = switch tool {
        case .select:
            NSImage(systemSymbolName: "cursorarrow", accessibilityDescription: tool.name)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) ?? NSImage()
        case .horizontal:
            Self.horizontalGuideIcon()
        case .vertical:
            Self.verticalGuideIcon()
        case .crosshair:
            Self.crosshairGuideIcon()
        }
        let chip = RailChip(image: image, target: self, action: #selector(clicked(_:)))
        configure(chip, side: Self.chip, name: tool.name, help: "\(tool.name) (\(key))")
        return chip
    }

    private func makeCustomChip(image: NSImage, name: String, help: String) -> RailChip {
        let chip = RailChip(image: image, target: self, action: #selector(clicked(_:)))
        configure(chip, side: Self.chip, name: name, help: help)
        return chip
    }

    private func makeInkChip(_ color: RGBA) -> RailChip {
        let chip = RailChip(image: StyleCapsule.dot(color, selected: false), target: self, action: #selector(clicked(_:)))
        let name = StyleCapsule.colorName(color)
        configure(chip, side: Self.inkChip, name: name, help: name)
        return chip
    }

    private func makeLineWidthChip(_ lineWidth: GuideLineWidth) -> RailChip {
        let chip = RailChip(image: Self.lineWidthDot(diameter: lineWidth.dotDiameter), target: self, action: #selector(clicked(_:)))
        chip.setButtonType(.momentaryChange)
        configure(chip, side: Self.chip, name: String(localized: "Line Width", bundle: .module), help: "\(lineWidth.name) ([ / ])")
        chip.menu = makeLineWidthMenu(selected: lineWidth)
        return chip
    }

    private func makeLineWidthMenu(selected: GuideLineWidth) -> NSMenu {
        let menu = NSMenu()
        for width in GuideLineWidth.allCases {
            let item = NSMenuItem(title: width.name, action: #selector(lineWidthChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = width.rawValue
            item.state = width == selected ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func showSetsMenu(under anchor: NSView) {
        guard let controller else { return }
        let menu = NSMenu()

        let saveItem = NSMenuItem(title: String(localized: "Save Current Set…", bundle: .module), action: #selector(saveSetClicked), keyEquivalent: "")
        saveItem.target = self
        saveItem.isEnabled = controller.hasGuides || controller.layout.isEnabled
        menu.addItem(saveItem)

        if !controller.sets.isEmpty {
            menu.addItem(.separator())
            let header = NSMenuItem.sectionHeader(title: String(localized: "Saved Sets", bundle: .module))
            menu.addItem(header)
            for set in controller.sets {
                let item = NSMenuItem(title: set.name, action: #selector(loadSetClicked(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = set.id
                let sub = NSMenu()
                let apply = NSMenuItem(title: String(localized: "Apply Set", bundle: .module), action: #selector(loadSetClicked(_:)), keyEquivalent: "")
                apply.target = self
                apply.representedObject = set.id
                let update = NSMenuItem(title: String(localized: "Overwrite with Current", bundle: .module), action: #selector(updateSetClicked(_:)), keyEquivalent: "")
                update.target = self
                update.representedObject = set.id
                let rename = NSMenuItem(title: String(localized: "Rename…", bundle: .module), action: #selector(renameSetClicked(_:)), keyEquivalent: "")
                rename.target = self
                rename.representedObject = set.id
                let delete = NSMenuItem(title: String(localized: "Delete Set", bundle: .module), action: #selector(deleteSetClicked(_:)), keyEquivalent: "")
                delete.target = self
                delete.representedObject = set.id
                sub.addItem(apply)
                sub.addItem(update)
                sub.addItem(rename)
                sub.addItem(.separator())
                sub.addItem(delete)
                item.submenu = sub
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        let quickHeader = NSMenuItem.sectionHeader(title: String(localized: "Quick Guides", bundle: .module))
        menu.addItem(quickHeader)
        let centerItem = NSMenuItem(title: String(localized: "Add Center Guides", bundle: .module), action: #selector(addCenterGuidesClicked), keyEquivalent: "")
        centerItem.target = self
        menu.addItem(centerItem)
        let thirdsItem = NSMenuItem(title: String(localized: "Add Rule of Thirds", bundle: .module), action: #selector(addRuleOfThirdsClicked), keyEquivalent: "")
        thirdsItem.target = self
        menu.addItem(thirdsItem)

        menu.addItem(.separator())
        let unitsHeader = NSMenuItem.sectionHeader(title: String(localized: "Units", bundle: .module))
        menu.addItem(unitsHeader)
        let pointsItem = NSMenuItem(title: String(localized: "Points (pt)", bundle: .module), action: #selector(setPointsUnit), keyEquivalent: "")
        pointsItem.target = self
        pointsItem.state = controller.unit == .points ? .on : .off
        menu.addItem(pointsItem)
        let pixelsItem = NSMenuItem(title: String(localized: "Pixels (px)", bundle: .module), action: #selector(setPixelsUnit), keyEquivalent: "")
        pixelsItem.target = self
        pixelsItem.state = controller.unit == .pixels ? .on : .off
        menu.addItem(pixelsItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY - 6), in: anchor)
    }

    @objc private func lineWidthChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let width = GuideLineWidth(rawValue: raw) else { return }
        controller?.choose(width)
    }

    @objc private func saveSetClicked() {
        controller?.promptSaveCurrentSet()
    }

    @objc private func loadSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.applySet(id: id)
    }

    @objc private func updateSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.overwriteSet(id: id)
    }

    @objc private func renameSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.promptRenameSet(id: id)
    }

    @objc private func deleteSetClicked(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.deleteSet(id: id)
    }

    @objc private func addCenterGuidesClicked() {
        controller?.addCenterGuidesOnActiveDisplay()
    }

    @objc private func addRuleOfThirdsClicked() {
        controller?.addRuleOfThirdsOnActiveDisplay()
    }

    @objc private func setPointsUnit() {
        controller?.setUnit(.points)
    }

    @objc private func setPixelsUnit() {
        controller?.setUnit(.pixels)
    }

    private func configure(_ chip: RailChip, side: CGFloat, name: String, help: String) {
        chip.answersInInactiveWindow = true
        chip.onHover = { [weak self] _ in self?.refresh() }
        chip.isBordered = false
        chip.imagePosition = .imageOnly
        chip.contentTintColor = .labelColor
        chip.wantsLayer = true
        chip.layer?.cornerRadius = side / 2
        chip.toolTip = help
        chip.setAccessibilityLabel(name)
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.widthAnchor.constraint(equalToConstant: side).isActive = true
        chip.heightAnchor.constraint(equalToConstant: side).isActive = true
    }

    @objc private func clicked(_ sender: NSButton) {
        guard let controller else { return }
        if let tool = toolChips.first(where: { $0.value === sender })?.key {
            controller.choose(tool)
        } else if let index = inkChips.firstIndex(where: { $0 === sender }) {
            controller.choose(ScreenGuidesController.colors[index])
        } else if let action = actionChips.first(where: { $0.value === sender })?.key {
            switch action {
            case .dashed: controller.toggleDashed()
            case .lineWidth: controller.cycleLineWidth()
            case .layoutToggle: controller.toggleLayout()
            case .layoutOptions: onOpenLayoutPopover?(sender)
            case .labels: controller.toggleLabels()
            case .snap: controller.toggleSnapToGrid()
            case .sets: showSetsMenu(under: sender)
            case .undo: controller.undo()
            case .redo: controller.redo()
            case .clear: controller.clearGuides()
            case .clickThrough: controller.setClicksThrough(!controller.clicksThrough)
            case .capture: controller.capture()
            case .done: controller.stop()
            }
        }
        refresh()
    }

    // MARK: Custom Crisp Template Icons

    private static func horizontalGuideIcon() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.6
            line.lineCapStyle = .round
            line.move(to: CGPoint(x: 2, y: 9))
            line.line(to: CGPoint(x: 16, y: 9))
            // Small vertical end ticks so it reads immediately as an alignment guide.
            line.move(to: CGPoint(x: 2.5, y: 6.5))
            line.line(to: CGPoint(x: 2.5, y: 11.5))
            line.move(to: CGPoint(x: 15.5, y: 6.5))
            line.line(to: CGPoint(x: 15.5, y: 11.5))
            line.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func verticalGuideIcon() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.6
            line.lineCapStyle = .round
            line.move(to: CGPoint(x: 9, y: 2))
            line.line(to: CGPoint(x: 9, y: 16))
            line.move(to: CGPoint(x: 6.5, y: 2.5))
            line.line(to: CGPoint(x: 11.5, y: 2.5))
            line.move(to: CGPoint(x: 6.5, y: 15.5))
            line.line(to: CGPoint(x: 11.5, y: 15.5))
            line.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func crosshairGuideIcon() -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineWidth = 1.5
            line.lineCapStyle = .round
            line.move(to: CGPoint(x: 2.5, y: 9))
            line.line(to: CGPoint(x: 15.5, y: 9))
            line.move(to: CGPoint(x: 9, y: 2.5))
            line.line(to: CGPoint(x: 9, y: 15.5))
            line.stroke()
            let dot = NSBezierPath(ovalIn: CGRect(x: 7.25, y: 7.25, width: 3.5, height: 3.5))
            NSColor.black.setFill()
            dot.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func dashIcon(dashed: Bool) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1.8
            path.lineCapStyle = .round
            if dashed {
                path.setLineDash([3, 3], count: 2, phase: 0)
            }
            path.move(to: CGPoint(x: 2.5, y: 9))
            path.line(to: CGPoint(x: 15.5, y: 9))
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func lineWidthDot(diameter: CGFloat) -> NSImage {
        let image = NSImage(size: CGSize(width: 18, height: 18), flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: CGRect(x: rect.midX - diameter / 2, y: rect.midY - diameter / 2, width: diameter, height: diameter)).fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    #if DEBUG
    var debugLook: (
        toolsOn: [ScreenGuidesController.Tool],
        layoutOn: Bool,
        labelsOn: Bool,
        snapOn: Bool,
        dashedOn: Bool,
        undo: Bool,
        redo: Bool,
        clear: Bool,
        clicksThrough: Bool
    ) {
        (
            ScreenGuidesController.Tool.allCases.filter { toolChips[$0]?.state == .on },
            actionChips[.layoutToggle]?.state == .on,
            actionChips[.labels]?.state == .on,
            actionChips[.snap]?.state == .on,
            actionChips[.dashed]?.state == .on,
            actionChips[.undo]?.isEnabled == true,
            actionChips[.redo]?.isEnabled == true,
            actionChips[.clear]?.isEnabled == true,
            actionChips[.clickThrough]?.state == .on
        )
    }

    var debugHasCaptureChip: Bool {
        !(actionChips[.capture]?.isHidden ?? true)
    }

    var debugClickThroughTooltip: String? {
        actionChips[.clickThrough]?.toolTip
    }
    #endif
}

extension GuideLineWidth {
    var name: String {
        switch self {
        case .hairline: String(localized: "Hairline (1 px)", bundle: .module)
        case .thin: String(localized: "Thin (1 pt)", bundle: .module)
        case .medium: String(localized: "Medium (2 pt)", bundle: .module)
        }
    }
}
