import AppKit
import OMSCore
import OMSDesign
import QuartzCore

/// One display's live guide and layout board: a transparent floating panel over the display and its interactive view.
@MainActor
final class GuidesBoard {
    let display: CGDirectDisplayID
    let panel: GuidesPanel
    let view: GuidesCanvasView

    init(screen: NSScreen, controller: ScreenGuidesController) {
        display = screen.guideDisplayID
        panel = GuidesPanel(frame: screen.frame)
        view = GuidesCanvasView(
            frame: CGRect(origin: .zero, size: screen.frame.size),
            safeArea: Self.flippedSafeArea(for: screen),
            backingScale: screen.backingScaleFactor,
            display: display,
            controller: controller
        )
        panel.contentView = view
        panel.initialFirstResponder = view
        panel.orderFrontRegardless()
    }

    #if DEBUG
    init(headlessFrame frame: CGRect, safeArea: CGRect? = nil, backingScale: CGFloat = 2, display: CGDirectDisplayID, controller: ScreenGuidesController) {
        self.display = display
        panel = GuidesPanel(frame: frame)
        view = GuidesCanvasView(
            frame: CGRect(origin: .zero, size: frame.size),
            safeArea: safeArea ?? CGRect(origin: .zero, size: frame.size),
            backingScale: backingScale,
            display: display,
            controller: controller
        )
        panel.contentView = view
        panel.initialFirstResponder = view
    }
    #endif

    /// Converts `screen.visibleFrame` (AppKit bottom-left global coordinates) into the panel's flipped top-left coordinates.
    static func flippedSafeArea(for screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let visible = screen.visibleFrame
        let left = visible.minX - frame.minX
        let top = frame.maxY - visible.maxY
        return CGRect(x: left, y: top, width: visible.width, height: visible.height)
    }

    func fit(to screen: NSScreen) {
        view.updateDisplayMetrics(safeArea: Self.flippedSafeArea(for: screen), backingScale: screen.backingScaleFactor)
        guard panel.frame != screen.frame else {
            view.needsDisplay = true
            return
        }
        panel.setFrame(screen.frame, display: true)
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
        view.needsDisplay = true
    }

    func takeKeyboard() {
        panel.makeKey()
        panel.makeFirstResponder(view)
    }

    func close() {
        panel.orderOut(nil)
        panel.close()
    }
}

/// Clear, borderless, non-activating panel covering a display on every Space and over full-screen apps.
final class GuidesPanel: NSPanel {
    /// Over ordinary app windows, but below modal dialogs so they remain interactive.
    static let level = NSWindow.Level.floating

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = Self.level
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        setAccessibilityLabel(String(localized: "Guides & Layout Canvas", bundle: .module))
    }

    var allowsKey = true
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

nonisolated private final class GuideElement: NSAccessibilityElement {
    let id: UUID
    private weak var canvas: GuidesCanvasView?

    @MainActor init(id: UUID, canvas: GuidesCanvasView) {
        self.id = id
        self.canvas = canvas
        super.init()
        setAccessibilityRole(.layoutItem)
        setAccessibilityParent(canvas)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: String(localized: "Toggle Guide Lock", bundle: .module), target: self, selector: #selector(toggleLock)),
        ])
    }

    override func accessibilityLabel() -> String? {
        MainActor.assumeIsolated { [canvas, id] in
            canvas?.guides.first { $0.id == id }.map { $0.axis == .horizontal ? ScreenGuidesController.Tool.horizontal.name : ScreenGuidesController.Tool.vertical.name }
        }
    }

    override func accessibilityValue() -> Any? {
        MainActor.assumeIsolated { [canvas, id] () -> String? in canvas?.accessibilityValue(of: id) }
    }

    override func accessibilityFrame() -> CGRect {
        MainActor.assumeIsolated { [canvas, id] in canvas?.accessibilityFrame(of: id) ?? .zero }
    }

    override func isAccessibilitySelected() -> Bool {
        MainActor.assumeIsolated { [canvas, id] in canvas?.selectedGuideID == id }
    }

    override func setAccessibilitySelected(_ selected: Bool) {
        MainActor.assumeIsolated { [canvas, id] in _ = canvas?.selectAccessibleGuide(id, selected: selected) }
    }

    override func isAccessibilityFocused() -> Bool {
        (canvas?.accessibilityFocusedUIElement as? GuideElement) === self
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated { [canvas, id] in canvas?.selectAccessibleGuide(id, selected: true) ?? false }
    }

    @objc private func toggleLock() -> Bool {
        MainActor.assumeIsolated { [canvas, id] in canvas?.toggleAccessibleGuideLock(id) ?? false }
    }
}

/// Renders layout grids, column/row overlays, alignment guide lines, coordinate capsules, and inter-guide spacing,
/// and handles direct manipulation (placing, dragging, snapping, edge-deletion, context menus, and keyboard nudging).
@MainActor
final class GuidesCanvasView: NSView {
    let display: CGDirectDisplayID
    private(set) var safeArea: CGRect
    private(set) var backingScale: CGFloat

    var guides: [ScreenGuide] = [] {
        didSet {
            needsDisplay = true
            if !oldValue.elementsEqual(guides, by: { $0.id == $1.id }) {
                let ids = Set(guides.map(\.id))
                guideElements = guideElements.filter { ids.contains($0.key) }
                NSAccessibility.post(element: self, notification: .layoutChanged)
            }
        }
    }

    var selectedGuideID: UUID? {
        didSet {
            guard selectedGuideID != oldValue else { return }
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
            if let element = selectedElement {
                if window?.firstResponder === self {
                    NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
                } else {
                    announceGuide(element.id)
                }
            }
        }
    }

    private weak var controller: ScreenGuidesController?
    private var pointer: CGPoint? {
        didSet {
            if (pointer == nil) != (oldValue == nil) { controller?.previewChanged(on: display, visible: pointer != nil) }
        }
    }
    private var guideElements: [UUID: GuideElement] = [:]
    private var hoveredGuideID: UUID?
    private var draggingGuideID: UUID?
    private var draggingDidRecordUndo = false
    private var draggingWillDelete = false
    private var optionHeld = false
    private var shiftHeld = false
    private var displayOptionsObserver: (any NSObjectProtocol)?

    init(
        frame: CGRect,
        safeArea: CGRect,
        backingScale: CGFloat,
        display: CGDirectDisplayID,
        controller: ScreenGuidesController
    ) {
        self.display = display
        self.safeArea = safeArea
        self.backingScale = max(backingScale, 1)
        self.controller = controller
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel(String(localized: "Guides & Layout Canvas", bundle: .module))
        setAccessibilityHelp(String(localized: "Place or drag alignment guides. Press 1 to 4 for tools, Option to flip orientation, Arrow keys to nudge, G for layout overlay, L for labels, T to click through, or Escape to close.", bundle: .module))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    isolated deinit {
        if let displayOptionsObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayOptionsObserver) }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func guideElement(_ id: UUID) -> GuideElement {
        if let cached = guideElements[id] { return cached }
        let element = GuideElement(id: id, canvas: self)
        guideElements[id] = element
        return element
    }

    private var selectedElement: GuideElement? {
        guard let id = selectedGuideID, guides.contains(where: { $0.id == id }) else { return nil }
        return guideElement(id)
    }

    override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + guides.map { guideElement($0.id) }
    }

    override func accessibilitySelectedChildren() -> [Any]? {
        selectedElement.map { [$0] } ?? []
    }

    override func setAccessibilitySelectedChildren(_ children: [Any]?) {
        if let element = children?.compactMap({ $0 as? GuideElement }).first {
            _ = selectAccessibleGuide(element.id, selected: true)
        } else if let id = selectedGuideID {
            _ = selectAccessibleGuide(id, selected: false)
        }
    }

    nonisolated override var accessibilityFocusedUIElement: Any? {
        nonisolated(unsafe) var element: GuideElement?
        MainActor.assumeIsolated {
            if window?.firstResponder === self { element = selectedElement }
        }
        return element ?? super.accessibilityFocusedUIElement
    }

    fileprivate func selectAccessibleGuide(_ id: UUID, selected: Bool) -> Bool {
        guard let controller, !controller.clicksThrough, guides.contains(where: { $0.id == id }) else { return false }
        if selected {
            window?.makeFirstResponder(self)
            controller.selectGuide(id, on: display)
        } else if selectedGuideID == id {
            controller.clearSelection()
        }
        return true
    }

    fileprivate func accessibilityValue(of id: UUID) -> String? {
        guard let guide = guides.first(where: { $0.id == id }) else { return nil }
        let reading = ScreenGuidesGeometry.format(guide.position, unit: controller?.unit ?? .points, backingScale: backingScale)
        return guide.isLocked ? String(localized: "\(reading), locked", bundle: .module) : String(localized: "\(reading), unlocked", bundle: .module)
    }

    fileprivate func accessibilityFrame(of id: UUID) -> CGRect {
        guard let window, let guide = guides.first(where: { $0.id == id }) else { return .zero }
        let width = max(1, controller?.lineWidth.points(backingScale: backingScale) ?? 1)
        let frame = guide.axis == .horizontal
            ? CGRect(x: bounds.minX, y: guide.position - width / 2, width: bounds.width, height: width)
            : CGRect(x: guide.position - width / 2, y: bounds.minY, width: width, height: bounds.height)
        return window.convertToScreen(convert(frame.intersection(bounds), to: nil))
    }

    fileprivate func toggleAccessibleGuideLock(_ id: UUID) -> Bool {
        guard let controller, !controller.clicksThrough, guides.contains(where: { $0.id == id }) else { return false }
        controller.toggleLock(for: id, on: display)
        return true
    }

    func announceGuide(_ id: UUID) {
        let element = guideElement(id)
        guard let label = element.accessibilityLabel(), let value = element.accessibilityValue() as? String else { return }
        NSAccessibility.post(element: element, notification: .valueChanged)
        VoiceOver.announce(String(localized: "\(label), \(value)", bundle: .module), from: element)
    }

    func updateDisplayMetrics(safeArea: CGRect, backingScale: CGFloat) {
        self.safeArea = safeArea
        self.backingScale = max(backingScale, 1)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptionsObserver { NSWorkspace.shared.notificationCenter.removeObserver(displayOptionsObserver) }
        displayOptionsObserver = nil
        guard window != nil else { return }
        displayOptionsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsDisplay = true }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let scale = window?.backingScaleFactor, scale > 0 {
            backingScale = scale
            needsDisplay = true
        }
    }

    /// Active preview guide position (used by Space/Return placement and arrow-key preview nudging).
    var previewPoint: CGPoint? {
        guard let controller, !controller.clicksThrough, controller.tool != .select, draggingGuideID == nil else {
            return nil
        }
        return pointer
    }

    /// Moves the preview point via keyboard arrows when placing guides without moving the mouse.
    func nudgePreview(dx: CGFloat, dy: CGFloat) {
        let base = pointer ?? CGPoint(x: bounds.midX, y: bounds.midY)
        pointer = CGPoint(
            x: ScreenGuidesGeometry.clamp(base.x + dx, within: bounds.width),
            y: ScreenGuidesGeometry.clamp(base.y + dy, within: bounds.height)
        )
        needsDisplay = true
    }

    /// Places a guide (or crosshair pair) at the current preview point (Space / Return).
    @discardableResult
    func commitPreviewGuide() -> Bool {
        guard let controller, !controller.clicksThrough, controller.tool != .select, draggingGuideID == nil else { return false }
        let base = pointer ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let resolved = resolvedPreviewPosition(at: base, snap: shouldSnapNow)
        switch effectivePlacementMode(for: controller.tool) {
        case .horizontal:
            controller.addGuide(on: display, axis: .horizontal, position: resolved.y)
        case .vertical:
            controller.addGuide(on: display, axis: .vertical, position: resolved.x)
        case .crosshair:
            controller.addCrosshair(on: display, at: resolved)
        case .select:
            return false
        }
        return true
    }

    // MARK: Tracking & Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        refreshHoverAndCursor()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        clearPreview()
    }

    func clearPreview() {
        pointer = nil
        hoveredGuideID = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        optionHeld = event.modifierFlags.contains(.option)
        shiftHeld = event.modifierFlags.contains(.shift)
        refreshHoverAndCursor()
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        let newOption = event.modifierFlags.contains(.option)
        let newShift = event.modifierFlags.contains(.shift)
        if newOption != optionHeld || newShift != shiftHeld {
            optionHeld = newOption
            shiftHeld = newShift
            refreshHoverAndCursor()
            needsDisplay = true
        }
        super.flagsChanged(with: event)
    }

    override func cursorUpdate(with event: NSEvent) {
        currentCursor().set()
    }

    private func refreshHoverAndCursor() {
        guard let pointer else {
            hoveredGuideID = nil
            return
        }
        let hit = ScreenGuidesGeometry.hitTest(at: pointer, guides: guides)
        hoveredGuideID = hit?.id
        currentCursor().set()
    }

    private func currentCursor() -> NSCursor {
        guard let controller, !controller.clicksThrough else { return .arrow }
        if let draggingID = draggingGuideID, let guide = guides.first(where: { $0.id == draggingID }) {
            return guide.axis == .horizontal ? .resizeUpDown : .resizeLeftRight
        }
        if let hoveredID = hoveredGuideID, let guide = guides.first(where: { $0.id == hoveredID }) {
            if controller.tool == .select || !guide.isLocked {
                return guide.axis == .horizontal ? .resizeUpDown : .resizeLeftRight
            }
        }
        switch controller.tool {
        case .select: return .arrow
        case .horizontal, .vertical, .crosshair: return .crosshair
        }
    }

    // MARK: Mouse Interaction

    private var shouldSnapNow: Bool {
        guard let controller else { return false }
        if optionHeld && draggingGuideID != nil { return false }
        return controller.snapsToGrid || shiftHeld
    }

    private func effectivePlacementMode(for tool: ScreenGuidesController.Tool) -> ScreenGuidesController.Tool {
        guard optionHeld else { return tool }
        switch tool {
        case .horizontal: return .vertical
        case .vertical: return .horizontal
        case .select, .crosshair: return tool
        }
    }

    private func resolvedPreviewPosition(at raw: CGPoint, snap: Bool) -> CGPoint {
        let x: CGFloat
        let y: CGFloat
        if snap, let layout = controller?.layout {
            let origin = layout.isEnabled ? ScreenGuidesGeometry.containerRect(in: bounds, safeArea: safeArea, config: layout).origin : .zero
            let step = layout.isEnabled ? layout.clamped.gridSpacing : 8
            x = ScreenGuidesGeometry.snapped(raw.x, step: step, within: bounds.width, origin: origin.x)
            y = ScreenGuidesGeometry.snapped(raw.y, step: step, within: bounds.height, origin: origin.y)
        } else {
            x = ScreenGuidesGeometry.deviceAligned(ScreenGuidesGeometry.clamp(raw.x, within: bounds.width), backingScale: backingScale)
            y = ScreenGuidesGeometry.deviceAligned(ScreenGuidesGeometry.clamp(raw.y, within: bounds.height), backingScale: backingScale)
        }
        return CGPoint(x: x, y: y)
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller else { return }
        window?.makeKey()
        window?.makeFirstResponder(self)
        controller.dismissPopover()
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        optionHeld = event.modifierFlags.contains(.option)
        shiftHeld = event.modifierFlags.contains(.shift)

        let hit = ScreenGuidesGeometry.hitTest(at: point, guides: guides)

        // Double-click an unlocked guide to flip its orientation (Horizontal ↔ Vertical).
        if event.clickCount == 2, let hit, !hit.isLocked {
            controller.flipGuide(hit.id, on: display, around: point, bounds: bounds, backingScale: backingScale)
            return
        }

        // In Select mode, always interact with existing guides; in Horizontal/Vertical mode, grab an existing unlocked
        // guide when directly over it (just like Red Lines Tools), otherwise place a new guide.
        if let hit, controller.tool == .select || (!hit.isLocked && (controller.tool == .horizontal || controller.tool == .vertical)) {
            controller.selectGuide(hit.id, on: display)
            if !hit.isLocked {
                draggingGuideID = hit.id
                draggingDidRecordUndo = false
                draggingWillDelete = false
            }
            currentCursor().set()
            needsDisplay = true
            return
        }

        if controller.tool == .select {
            controller.clearSelection()
            needsDisplay = true
            return
        }

        let resolved = resolvedPreviewPosition(at: point, snap: shouldSnapNow)
        switch effectivePlacementMode(for: controller.tool) {
        case .horizontal:
            controller.addGuide(on: display, axis: .horizontal, position: resolved.y)
        case .vertical:
            controller.addGuide(on: display, axis: .vertical, position: resolved.x)
        case .crosshair:
            controller.addCrosshair(on: display, at: resolved)
        case .select:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let controller, let guideID = draggingGuideID,
              let index = guides.firstIndex(where: { $0.id == guideID }),
              !guides[index].isLocked else { return }

        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        optionHeld = event.modifierFlags.contains(.option)
        shiftHeld = event.modifierFlags.contains(.shift)

        if !draggingDidRecordUndo {
            controller.willChange()
            draggingDidRecordUndo = true
        }

        let axis = guides[index].axis
        let extent = axis == .horizontal ? bounds.height : bounds.width
        let rawCoord = axis == .horizontal ? point.y : point.x
        let clampedRaw = ScreenGuidesGeometry.clamp(rawCoord, within: extent)
        draggingWillDelete = ScreenGuidesGeometry.isNearEdge(clampedRaw, extent: extent)

        let nextPosition: CGFloat
        if draggingWillDelete {
            nextPosition = clampedRaw
        } else {
            let resolved = resolvedPreviewPosition(at: point, snap: shouldSnapNow)
            nextPosition = axis == .horizontal ? resolved.y : resolved.x
        }
        guides[index].position = nextPosition
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            draggingGuideID = nil
            draggingDidRecordUndo = false
            draggingWillDelete = false
            refreshHoverAndCursor()
            needsDisplay = true
        }
        guard let controller, let guideID = draggingGuideID else { return }
        if draggingWillDelete {
            // Undo snapshot was already recorded at drag start; remove the guide directly.
            controller.finishEdgeDelete(guideID, on: display)
        } else if draggingDidRecordUndo {
            controller.commitDirectEdit()
        }
    }

    override func keyDown(with event: NSEvent) {
        if controller?.handle(event, onDisplay: display) != true {
            super.keyDown(with: event)
        }
    }

    // MARK: Context Menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller, !controller.clicksThrough else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        let menu = NSMenu()
        // What a locked guide cannot do stays dimmed: the menu would otherwise light every item that has a target.
        menu.autoenablesItems = false
        if let hit = ScreenGuidesGeometry.hitTest(at: point, guides: guides) {
            controller.selectGuide(hit.id, on: display)
            menu.addItem(makeMenuItem(String(localized: "Flip Orientation", bundle: .module), action: #selector(contextFlipGuide(_:)), representedObject: hit.id, enabled: !hit.isLocked))
            let lockTitle = hit.isLocked ? String(localized: "Unlock Guide", bundle: .module) : String(localized: "Lock Guide", bundle: .module)
            menu.addItem(makeMenuItem(lockTitle, action: #selector(contextToggleLockGuide(_:)), representedObject: hit.id))
            menu.addItem(makeMenuItem(String(localized: "Set Exact Position…", bundle: .module), action: #selector(contextSetExactPosition(_:)), representedObject: hit.id, enabled: !hit.isLocked))
            menu.addItem(makeMenuItem(String(localized: "Duplicate", bundle: .module), action: #selector(contextDuplicateGuide(_:)), representedObject: hit.id, key: "d", modifiers: .command))
            menu.addItem(.separator())

            let styleMenu = NSMenu()
            for swatch in ScreenGuidesController.colors {
                let item = makeMenuItem(StyleCapsule.colorName(swatch), action: #selector(contextSetGuideColor(_:)), representedObject: (hit.id, swatch))
                item.state = hit.color == swatch ? .on : .off
                styleMenu.addItem(item)
            }
            styleMenu.addItem(.separator())
            let dashedItem = makeMenuItem(String(localized: "Dashed", bundle: .module), action: #selector(contextToggleGuideDashed(_:)), representedObject: hit.id)
            dashedItem.state = hit.dashed ? .on : .off
            styleMenu.addItem(dashedItem)
            let styleParent = NSMenuItem(title: String(localized: "Style", bundle: .module), action: nil, keyEquivalent: "")
            styleParent.submenu = styleMenu
            menu.addItem(styleParent)

            menu.addItem(.separator())
            // A locked guide stays, as the Delete key leaves it.
            menu.addItem(makeMenuItem(String(localized: "Delete Guide", bundle: .module), action: #selector(contextDeleteGuide(_:)), representedObject: hit.id, enabled: !hit.isLocked, key: "\u{8}"))
        } else {
            menu.addItem(makeMenuItem(String(localized: "Add Horizontal Guide Here", bundle: .module), action: #selector(contextAddHorizontal(_:)), representedObject: NSValue(point: point)))
            menu.addItem(makeMenuItem(String(localized: "Add Vertical Guide Here", bundle: .module), action: #selector(contextAddVertical(_:)), representedObject: NSValue(point: point)))
            menu.addItem(makeMenuItem(String(localized: "Add Crosshair Here", bundle: .module), action: #selector(contextAddCrosshair(_:)), representedObject: NSValue(point: point)))
            menu.addItem(.separator())
            menu.addItem(makeMenuItem(String(localized: "Add Center Guides", bundle: .module), action: #selector(contextAddCenterGuides(_:))))
            menu.addItem(makeMenuItem(String(localized: "Add Rule of Thirds", bundle: .module), action: #selector(contextAddRuleOfThirds(_:))))
            menu.addItem(.separator())
            let layoutItem = makeMenuItem(String(localized: "Show Layout Overlay", bundle: .module), action: #selector(contextToggleLayout(_:)), key: "g")
            layoutItem.state = controller.layout.isEnabled ? .on : .off
            menu.addItem(layoutItem)
            let labelsItem = makeMenuItem(String(localized: "Show Labels & Spacing", bundle: .module), action: #selector(contextToggleLabels(_:)), key: "l")
            labelsItem.state = controller.showsLabels ? .on : .off
            menu.addItem(labelsItem)
            menu.addItem(makeMenuItem(String(localized: "Click Through", bundle: .module), action: #selector(contextToggleClickThrough(_:)), key: "t"))
            if controller.hasGuides {
                menu.addItem(.separator())
                // Named as the toolbar names it, with its key.
                menu.addItem(makeMenuItem(String(localized: "Clear Guides", bundle: .module), action: #selector(contextClearAll(_:)), key: "\u{8}", modifiers: .command))
            }
        }
        return menu
    }

    /// `key` is the key the canvas answers for the same thing, shown beside the title as the toolbar's tags show it.
    private func makeMenuItem(
        _ title: String, action: Selector, representedObject: Any? = nil, enabled: Bool = true, key: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        item.representedObject = representedObject
        item.isEnabled = enabled
        return item
    }

    @objc private func contextFlipGuide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.flipGuide(id, on: display, around: pointer, bounds: bounds, backingScale: backingScale)
    }

    @objc private func contextToggleLockGuide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.toggleLock(for: id, on: display)
    }

    @objc private func contextSetExactPosition(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.promptExactPosition(for: id, on: display)
    }

    @objc private func contextDuplicateGuide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.duplicateGuide(id, on: display)
    }

    @objc private func contextSetGuideColor(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? (UUID, RGBA) else { return }
        controller?.setGuideColor(pair.1, for: pair.0, on: display)
    }

    @objc private func contextToggleGuideDashed(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.toggleGuideDashed(for: id, on: display)
    }

    @objc private func contextDeleteGuide(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        controller?.deleteGuide(id, on: display)
    }

    @objc private func contextAddHorizontal(_ sender: NSMenuItem) {
        guard let pt = (sender.representedObject as? NSValue)?.pointValue else { return }
        let resolved = resolvedPreviewPosition(at: pt, snap: shouldSnapNow)
        controller?.addGuide(on: display, axis: .horizontal, position: resolved.y)
    }

    @objc private func contextAddVertical(_ sender: NSMenuItem) {
        guard let pt = (sender.representedObject as? NSValue)?.pointValue else { return }
        let resolved = resolvedPreviewPosition(at: pt, snap: shouldSnapNow)
        controller?.addGuide(on: display, axis: .vertical, position: resolved.x)
    }

    @objc private func contextAddCrosshair(_ sender: NSMenuItem) {
        guard let pt = (sender.representedObject as? NSValue)?.pointValue else { return }
        let resolved = resolvedPreviewPosition(at: pt, snap: shouldSnapNow)
        controller?.addCrosshair(on: display, at: resolved)
    }

    @objc private func contextAddCenterGuides(_ sender: NSMenuItem) {
        controller?.addCenterGuides(on: display)
    }

    @objc private func contextAddRuleOfThirds(_ sender: NSMenuItem) {
        controller?.addRuleOfThirdsGuides(on: display)
    }

    @objc private func contextToggleLayout(_ sender: NSMenuItem) {
        controller?.toggleLayout()
    }

    @objc private func contextToggleLabels(_ sender: NSMenuItem) {
        controller?.toggleLabels()
    }

    @objc private func contextToggleClickThrough(_ sender: NSMenuItem) {
        controller?.setClicksThrough(true)
    }

    @objc private func contextClearAll(_ sender: NSMenuItem) {
        controller?.clearGuides()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let controller else { return }
        let dark = effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        // 1. Layout & Grid Overlay
        if controller.layout.isEnabled {
            drawLayoutOverlay(in: context, config: controller.layout.clamped, dark: dark, contrast: contrast, showsLabels: controller.showsLabels, unit: controller.unit)
        }

        // 2. Placed Alignment Guides
        let baseStroke = controller.lineWidth.points(backingScale: backingScale)
        let strokeBoost: CGFloat = contrast ? 1 : 0
        for guide in guides {
            let isSelected = guide.id == selectedGuideID && !controller.clicksThrough
            let isHovered = guide.id == hoveredGuideID && !controller.clicksThrough
            let isDeleting = guide.id == draggingGuideID && draggingWillDelete
            let width = baseStroke + strokeBoost + (isSelected || isHovered ? 0.75 : 0)
            let alpha: CGFloat = isDeleting ? 0.35 : 1.0
            drawGuideLine(
                axis: guide.axis,
                position: guide.position,
                color: guide.color,
                width: width,
                dashed: guide.dashed,
                alpha: alpha,
                contrast: contrast,
                in: context
            )
            if controller.showsLabels && !isDeleting {
                let text = ScreenGuidesGeometry.format(guide.position, unit: controller.unit, backingScale: backingScale)
                let label = guide.isLocked ? "🔒 \(text)" : text
                drawEdgeTag(
                    label,
                    axis: guide.axis,
                    position: guide.position,
                    highlighted: isSelected,
                    accent: guide.color,
                    dark: dark,
                    contrast: contrast,
                    in: context
                )
            }
        }

        // 3. Inter-Guide Spacing Callouts
        if controller.showsLabels {
            drawSpacingCallouts(in: context, controller: controller, dark: dark, contrast: contrast)
        }

        // 4. Live Preview Guide (Add Horizontal / Vertical / Crosshair)
        if let rawPointer = previewPoint {
            let resolved = resolvedPreviewPosition(at: rawPointer, snap: shouldSnapNow)
            let mode = effectivePlacementMode(for: controller.tool)
            let previewWidth = baseStroke + strokeBoost
            switch mode {
            case .horizontal:
                drawGuideLine(axis: .horizontal, position: resolved.y, color: controller.color, width: previewWidth, dashed: controller.dashed, alpha: 0.78, contrast: contrast, in: context)
                drawAdjacentGapBrackets(around: resolved.y, axis: .horizontal, excludingID: nil, crossCoord: resolved.x, controller: controller, dark: dark, contrast: contrast, in: context)
                let reading = "Y \(ScreenGuidesGeometry.format(resolved.y, unit: controller.unit, backingScale: backingScale))"
                drawFloatingCapsule(reading, near: CGPoint(x: resolved.x, y: resolved.y), dark: dark, contrast: contrast, destructive: false, in: context)
            case .vertical:
                drawGuideLine(axis: .vertical, position: resolved.x, color: controller.color, width: previewWidth, dashed: controller.dashed, alpha: 0.78, contrast: contrast, in: context)
                drawAdjacentGapBrackets(around: resolved.x, axis: .vertical, excludingID: nil, crossCoord: resolved.y, controller: controller, dark: dark, contrast: contrast, in: context)
                let reading = "X \(ScreenGuidesGeometry.format(resolved.x, unit: controller.unit, backingScale: backingScale))"
                drawFloatingCapsule(reading, near: CGPoint(x: resolved.x, y: resolved.y), dark: dark, contrast: contrast, destructive: false, in: context)
            case .crosshair:
                drawGuideLine(axis: .horizontal, position: resolved.y, color: controller.color, width: previewWidth, dashed: controller.dashed, alpha: 0.78, contrast: contrast, in: context)
                drawGuideLine(axis: .vertical, position: resolved.x, color: controller.color, width: previewWidth, dashed: controller.dashed, alpha: 0.78, contrast: contrast, in: context)
                let reading = "\(ScreenGuidesGeometry.format(resolved.x, unit: controller.unit, backingScale: backingScale)), \(ScreenGuidesGeometry.format(resolved.y, unit: controller.unit, backingScale: backingScale))"
                drawFloatingCapsule(reading, near: resolved, dark: dark, contrast: contrast, destructive: false, in: context)
            case .select:
                break
            }
        }

        // 5. Drag Feedback Capsule (active drag distance or "Release to delete")
        if let draggingID = draggingGuideID, let guide = guides.first(where: { $0.id == draggingID }), let pointer {
            if draggingWillDelete {
                drawFloatingCapsule(String(localized: "Release to delete", bundle: .module), near: pointer, dark: dark, contrast: contrast, destructive: true, in: context)
            } else {
                let cross = guide.axis == .horizontal ? pointer.x : pointer.y
                drawAdjacentGapBrackets(around: guide.position, axis: guide.axis, excludingID: guide.id, crossCoord: cross, controller: controller, dark: dark, contrast: contrast, in: context)
                let prefix = guide.axis == .horizontal ? "Y" : "X"
                let reading = "\(prefix) \(ScreenGuidesGeometry.format(guide.position, unit: controller.unit, backingScale: backingScale))"
                drawFloatingCapsule(reading, near: pointer, dark: dark, contrast: contrast, destructive: false, in: context)
            }
        }
    }

    private func drawLayoutOverlay(
        in context: CGContext,
        config: LayoutOverlayConfig,
        dark: Bool,
        contrast: Bool,
        showsLabels: Bool,
        unit: MeasureUnit
    ) {
        let container = ScreenGuidesGeometry.containerRect(in: bounds, safeArea: safeArea, config: config)
        let alphaBoost: CGFloat = contrast ? 1.5 : 1.0
        let fillAlpha = min(config.opacity * alphaBoost, 0.55)
        let edgeAlpha = min(config.opacity * 2.4 * alphaBoost, 0.85)
        let hairline = 1 / backingScale

        context.saveGState()

        // Column bands
        let columns = ScreenGuidesGeometry.columnRects(in: container, config: config)
        if !columns.isEmpty {
            context.setFillColor(config.color.withAlpha(Double(fillAlpha)).cgColor)
            for col in columns {
                context.fill(col)
            }
            context.setStrokeColor(config.color.withAlpha(Double(edgeAlpha)).cgColor)
            context.setLineWidth(contrast ? max(1, hairline * 2) : hairline)
            for col in columns {
                let left = alignedStroke(col.minX, width: hairline)
                let right = alignedStroke(col.maxX, width: hairline)
                context.move(to: CGPoint(x: left, y: col.minY))
                context.addLine(to: CGPoint(x: left, y: col.maxY))
                context.move(to: CGPoint(x: right, y: col.minY))
                context.addLine(to: CGPoint(x: right, y: col.maxY))
            }
            context.strokePath()
        }

        // Row bands
        let rows = ScreenGuidesGeometry.rowRects(in: container, config: config)
        if !rows.isEmpty {
            context.setFillColor(config.color.withAlpha(Double(fillAlpha * 0.8)).cgColor)
            for row in rows {
                context.fill(row)
            }
            context.setStrokeColor(config.color.withAlpha(Double(edgeAlpha)).cgColor)
            context.setLineWidth(contrast ? max(1, hairline * 2) : hairline)
            for row in rows {
                let top = alignedStroke(row.minY, width: hairline)
                let bottom = alignedStroke(row.maxY, width: hairline)
                context.move(to: CGPoint(x: row.minX, y: top))
                context.addLine(to: CGPoint(x: row.maxX, y: top))
                context.move(to: CGPoint(x: row.minX, y: bottom))
                context.addLine(to: CGPoint(x: row.maxX, y: bottom))
            }
            context.strokePath()
        }

        // Square grid or baseline lines
        let grid = ScreenGuidesGeometry.gridLines(in: container, config: config)
        if !grid.horizontal.isEmpty || !grid.vertical.isEmpty {
            let minorAlpha = min(config.opacity * 1.15 * alphaBoost, 0.55)
            let majorAlpha = min(config.opacity * 2.6 * alphaBoost, 0.88)

            context.setStrokeColor(config.color.withAlpha(Double(minorAlpha)).cgColor)
            context.setLineWidth(hairline)
            for line in grid.horizontal where !line.major {
                let y = alignedStroke(line.position, width: hairline)
                context.move(to: CGPoint(x: container.minX, y: y))
                context.addLine(to: CGPoint(x: container.maxX, y: y))
            }
            for line in grid.vertical where !line.major {
                let x = alignedStroke(line.position, width: hairline)
                context.move(to: CGPoint(x: x, y: container.minY))
                context.addLine(to: CGPoint(x: x, y: container.maxY))
            }
            context.strokePath()

            context.setStrokeColor(config.color.withAlpha(Double(majorAlpha)).cgColor)
            context.setLineWidth(contrast ? max(1.5, hairline * 2) : max(1, hairline))
            for line in grid.horizontal where line.major {
                let y = alignedStroke(line.position, width: 1)
                context.move(to: CGPoint(x: container.minX, y: y))
                context.addLine(to: CGPoint(x: container.maxX, y: y))
            }
            for line in grid.vertical where line.major {
                let x = alignedStroke(line.position, width: 1)
                context.move(to: CGPoint(x: x, y: container.minY))
                context.addLine(to: CGPoint(x: x, y: container.maxY))
            }
            context.strokePath()
        }

        // Centered container boundary indicator when maxContainerWidth is narrower than the display.
        if config.maxContainerWidth != nil, container.width < (config.respectsSafeArea ? safeArea.width : bounds.width) - 1 {
            context.setStrokeColor(config.color.withAlpha(Double(min(edgeAlpha + 0.15, 0.92))).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 4])
            let left = alignedStroke(container.minX, width: 1)
            let right = alignedStroke(container.maxX, width: 1)
            context.move(to: CGPoint(x: left, y: container.minY))
            context.addLine(to: CGPoint(x: left, y: container.maxY))
            context.move(to: CGPoint(x: right, y: container.minY))
            context.addLine(to: CGPoint(x: right, y: container.maxY))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])

            if showsLabels {
                let widthText = ScreenGuidesGeometry.format(container.width, unit: unit, backingScale: backingScale)
                let caption = if config.kind == .columns || config.kind == .columnsAndGrid {
                    String(localized: "\(widthText) · \(config.columnCount) col", bundle: .module)
                } else {
                    widthText
                }
                let origin = CGPoint(x: container.midX, y: container.maxY - 22)
                drawCapsuleCentered(caption, at: origin, dark: dark, contrast: contrast, accentBorder: nil, destructive: false, in: context)
            }
        }

        context.restoreGState()
    }

    private func drawGuideLine(
        axis: ScreenGuide.Axis,
        position: CGFloat,
        color: RGBA,
        width: CGFloat,
        dashed: Bool,
        alpha: CGFloat,
        contrast: Bool,
        in context: CGContext
    ) {
        let coord = alignedStroke(position, width: width)
        let start = axis == .horizontal ? CGPoint(x: 0, y: coord) : CGPoint(x: coord, y: 0)
        let end = axis == .horizontal ? CGPoint(x: bounds.width, y: coord) : CGPoint(x: coord, y: bounds.height)

        context.saveGState()
        if dashed {
            context.setLineDash(phase: 0, lengths: [6, 4])
        }

        // Subtle contrast halo so guide lines remain sharp over same-color or high-contrast content.
        let haloAlpha: CGFloat = (contrast ? 0.72 : 0.36) * alpha
        let haloColor = color.prefersDarkInk ? CGColor(gray: 0, alpha: haloAlpha) : CGColor(gray: 1, alpha: haloAlpha)
        context.setStrokeColor(haloColor)
        context.setLineWidth(width + (contrast ? 2.5 : 1.5))
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()

        // Primary colored line.
        context.setStrokeColor(color.withAlpha(Double(alpha)).cgColor)
        context.setLineWidth(width)
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
        context.restoreGState()
    }

    private func drawSpacingCallouts(
        in context: CGContext,
        controller: ScreenGuidesController,
        dark: Bool,
        contrast: Bool
    ) {
        // Skip passive spacing pills while actively dragging a guide (the active drag draws live adjacent gaps).
        guard draggingGuideID == nil else { return }

        // Horizontal guides -> vertical gaps displayed along the right side so they stay out of center content.
        for gap in ScreenGuidesGeometry.consecutiveGaps(axis: .horizontal, guides: guides) where gap.length >= 24 {
            let x = max(safeArea.maxX - 44, bounds.width - 56)
            drawDimensionBracket(
                from: CGPoint(x: x, y: gap.start),
                to: CGPoint(x: x, y: gap.end),
                text: ScreenGuidesGeometry.format(gap.length, unit: controller.unit, backingScale: backingScale),
                dark: dark,
                contrast: contrast,
                in: context
            )
        }

        // Vertical guides -> horizontal gaps displayed near the bottom of the safe area.
        for gap in ScreenGuidesGeometry.consecutiveGaps(axis: .vertical, guides: guides) where gap.length >= 36 {
            let y = max(safeArea.maxY - 28, bounds.height - 40)
            drawDimensionBracket(
                from: CGPoint(x: gap.start, y: y),
                to: CGPoint(x: gap.end, y: y),
                text: ScreenGuidesGeometry.format(gap.length, unit: controller.unit, backingScale: backingScale),
                dark: dark,
                contrast: contrast,
                in: context
            )
        }
    }

    private func drawAdjacentGapBrackets(
        around position: CGFloat,
        axis: ScreenGuide.Axis,
        excludingID: UUID?,
        crossCoord: CGFloat,
        controller: ScreenGuidesController,
        dark: Bool,
        contrast: Bool,
        in context: CGContext
    ) {
        let extent = axis == .horizontal ? bounds.height : bounds.width
        let gaps = ScreenGuidesGeometry.adjacentGaps(
            around: position, axis: axis, guides: guides, excludingID: excludingID, extent: extent
        )
        let offsetCross = min(max(crossCoord + 56, 72), (axis == .horizontal ? bounds.width : bounds.height) - 72)
        for gap in [gaps.before, gaps.after].compactMap(\.self) where gap.length >= 16 {
            // Only show edge gaps when no parallel guide exists or when moving/placing near an edge.
            guard gap.isBetweenGuides || guides.filter({ $0.axis == axis && $0.id != excludingID }).isEmpty else { continue }
            let start = axis == .horizontal ? CGPoint(x: offsetCross, y: gap.start) : CGPoint(x: gap.start, y: offsetCross)
            let end = axis == .horizontal ? CGPoint(x: offsetCross, y: gap.end) : CGPoint(x: gap.end, y: offsetCross)
            drawDimensionBracket(
                from: start,
                to: end,
                text: ScreenGuidesGeometry.format(gap.length, unit: controller.unit, backingScale: backingScale),
                dark: dark,
                contrast: contrast,
                in: context
            )
        }
    }

    private func drawDimensionBracket(
        from start: CGPoint,
        to end: CGPoint,
        text: String,
        dark: Bool,
        contrast: Bool,
        in context: CGContext
    ) {
        let horizontal = abs(end.y - start.y) < abs(end.x - start.x)
        let cap: CGFloat = 4
        let lineWidth: CGFloat = contrast ? 1.5 : 1

        context.saveGState()
        let haloColor = CGColor(gray: dark ? 0 : 1, alpha: contrast ? 0.9 : 0.72)
        let strokeColor = dark ? CGColor(gray: 1, alpha: 0.72) : CGColor(gray: 0, alpha: 0.56)

        func tracePath() {
            context.move(to: start)
            context.addLine(to: end)
            if horizontal {
                context.move(to: CGPoint(x: start.x, y: start.y - cap))
                context.addLine(to: CGPoint(x: start.x, y: start.y + cap))
                context.move(to: CGPoint(x: end.x, y: end.y - cap))
                context.addLine(to: CGPoint(x: end.x, y: end.y + cap))
            } else {
                context.move(to: CGPoint(x: start.x - cap, y: start.y))
                context.addLine(to: CGPoint(x: start.x + cap, y: start.y))
                context.move(to: CGPoint(x: end.x - cap, y: end.y))
                context.addLine(to: CGPoint(x: end.x + cap, y: end.y))
            }
        }

        context.setStrokeColor(haloColor)
        context.setLineWidth(lineWidth + 2)
        tracePath()
        context.strokePath()

        context.setStrokeColor(strokeColor)
        context.setLineWidth(lineWidth)
        tracePath()
        context.strokePath()
        context.restoreGState()

        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        drawCapsuleCentered(text, at: mid, dark: dark, contrast: contrast, accentBorder: nil, destructive: false, in: context)
    }

    private func drawEdgeTag(
        _ text: String,
        axis: ScreenGuide.Axis,
        position: CGFloat,
        highlighted: Bool,
        accent: RGBA,
        dark: Bool,
        contrast: Bool,
        in context: CGContext
    ) {
        let size = capsuleSize(for: text)
        let center: CGPoint
        if axis == .horizontal {
            let x = safeArea.minX + 10 + size.width / 2
            let y = min(max(position, safeArea.minY + size.height / 2 + 4), safeArea.maxY - size.height / 2 - 4)
            center = CGPoint(x: x, y: y)
        } else {
            let x = min(max(position, safeArea.minX + size.width / 2 + 6), safeArea.maxX - size.width / 2 - 6)
            let y = safeArea.minY + 10 + size.height / 2
            center = CGPoint(x: x, y: y)
        }
        drawCapsuleCentered(
            text,
            at: center,
            dark: dark,
            contrast: contrast,
            accentBorder: highlighted ? accent.cgColor : nil,
            destructive: false,
            in: context
        )
    }

    private func drawFloatingCapsule(
        _ text: String,
        near point: CGPoint,
        dark: Bool,
        contrast: Bool,
        destructive: Bool,
        in context: CGContext
    ) {
        let size = capsuleSize(for: text)
        var cx = point.x + 16 + size.width / 2
        var cy = point.y + 18 + size.height / 2
        if cx + size.width / 2 > bounds.width - 8 {
            cx = point.x - 16 - size.width / 2
        }
        if cy + size.height / 2 > bounds.height - 8 {
            cy = point.y - 18 - size.height / 2
        }
        cx = min(max(cx, size.width / 2 + 8), bounds.width - size.width / 2 - 8)
        cy = min(max(cy, size.height / 2 + 8), bounds.height - size.height / 2 - 8)
        drawCapsuleCentered(text, at: CGPoint(x: cx, y: cy), dark: dark, contrast: contrast, accentBorder: nil, destructive: destructive, in: context)
    }

    private func capsuleSize(for text: String) -> CGSize {
        let font = Theme.Typeface.reading(size: 11, weight: .semibold)
        let measured = (text as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(measured.width) + 14, height: ceil(measured.height) + 6)
    }

    private func drawCapsuleCentered(
        _ text: String,
        at center: CGPoint,
        dark: Bool,
        contrast: Bool,
        accentBorder: CGColor?,
        destructive: Bool,
        in context: CGContext
    ) {
        let font = Theme.Typeface.reading(size: 11, weight: .semibold)
        let measured = (text as NSString).size(withAttributes: [.font: font])
        let size = CGSize(width: ceil(measured.width) + 14, height: ceil(measured.height) + 6)
        let rect = CGRect(
            x: (center.x - size.width / 2).rounded(),
            y: (center.y - size.height / 2).rounded(),
            width: size.width,
            height: size.height
        )
        let radius = rect.height / 2
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 6, color: CGColor(gray: 0, alpha: 0.16))
        context.addPath(path)
        context.setFillColor(destructive ? NSColor.systemRed.cgColor : Theme.Material.capsuleFill(dark: dark))
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(path)
        if let accentBorder {
            context.setStrokeColor(accentBorder)
            context.setLineWidth(contrast ? 2 : 1.5)
        } else if destructive {
            context.setStrokeColor(CGColor(gray: 1, alpha: contrast ? 0.6 : 0.2))
            context.setLineWidth(Theme.Material.edgeWidth(contrast: contrast))
        } else {
            context.setStrokeColor(Theme.Material.edge(dark: dark, contrast: contrast))
            context.setLineWidth(Theme.Material.edgeWidth(contrast: contrast))
        }
        context.strokePath()

        let textColor: NSColor = if destructive {
            .white
        } else {
            dark ? NSColor(white: 1, alpha: 0.92) : NSColor(white: 0, alpha: 0.85)
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textRect = CGRect(
            x: rect.minX + (rect.width - measured.width) / 2,
            y: rect.minY + (rect.height - measured.height) / 2,
            width: ceil(measured.width),
            height: ceil(measured.height)
        )
        (text as NSString).draw(in: textRect, withAttributes: attrs)
        context.restoreGState()
    }

    /// Aligns a stroke center onto a device pixel midpoint so 1px and 1pt lines render razor sharp on Retina screens.
    private func alignedStroke(_ value: CGFloat, width: CGFloat) -> CGFloat {
        let scale = max(backingScale, 1)
        let devicePixels = (width * scale).rounded()
        let isOddPixels = Int(devicePixels) % 2 == 1
        let snapped = (value * scale).rounded()
        return (isOddPixels ? snapped + 0.5 : snapped) / scale
    }
}

extension NSScreen {
    var guideDisplayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
