import AppKit
import OMSCore
import OMSDesign

/// Guides & Layout: live alignment guide lines and customizable grid/column layout overlays floating above all apps,
/// inspired by Red Lines Tools for UI design and pixel-perfect alignment inspection.
///
/// Each display owns a transparent floating panel (`GuidesPanel`), and a single Liquid Glass capsule toolbar sits at
/// the top of the display under the pointer. Nothing runs while inactive (zero idle cost). Guides, layout settings,
/// and saved Guide Sets persist in `UserDefaults` so hiding and reopening restores your exact workspace.
@MainActor
public final class ScreenGuidesController {
    public enum Tool: String, CaseIterable, Sendable {
        case select
        case horizontal
        case vertical
        case crosshair

        var name: String {
            switch self {
            case .select: String(localized: "Move Guides", bundle: .module)
            case .horizontal: String(localized: "Horizontal Guide", bundle: .module)
            case .vertical: String(localized: "Vertical Guide", bundle: .module)
            case .crosshair: String(localized: "Crosshair Guides", bundle: .module)
            }
        }
    }

    public enum CanvasInputMode {
        case suspended
        case enabled
        case enabledTakingKeyboard

        var isEnabled: Bool {
            switch self {
            case .suspended: false
            case .enabled, .enabledTakingKeyboard: true
            }
        }

        var takesKeyboard: Bool {
            switch self {
            case .suspended, .enabled: false
            case .enabledTakingKeyboard: true
            }
        }
    }

    /// The guide colors, in the order the editor's palette has them.
    public static let colors: [RGBA] = [.red, .orange, .green, .blue, .purple, .black]

    /// Whether the guide canvases are currently on screen.
    public private(set) var isActive = false
    public var toolbarCapsuleFrame: ScreenCanvasToolbarFrame? {
        toolbar.map { ScreenCanvasToolbarFrame(from: $0) }
    }
    /// Called when the overlay shows or hides, so the menu bar title stays in sync.
    public var onChange: (() -> Void)?
    /// Called when the user selects or resumes this canvas, so the composition root can route input.
    public var onToolSelected: (() -> Void)?
    /// Called once canvases are shown (or a display is added) so ScreenCaptureKit refreshes window lists.
    public var onCanvasesShown: (() -> Void)?
    /// Optional callback invoked when the user clicks the Capture chip on the toolbar.
    public var onCapture: (() -> Void)? {
        didSet { toolbar?.refreshAndResize() }
    }
    /// Called when the user switches units (`U` or the Sets/Units menu) so Settings stays in sync.
    public var onUnitChange: ((MeasureUnit) -> Void)?

    public func avoidToolbarOverlap(with otherCapsuleFrame: ScreenCanvasToolbarFrame) {
        toolbar?.avoidOverlap(with: otherCapsuleFrame)
    }

    public private(set) var tool: Tool = .horizontal
    public private(set) var color: RGBA = .red
    public private(set) var dashed = false
    public private(set) var lineWidth: GuideLineWidth = .thin
    public private(set) var layout = LayoutOverlayConfig()
    public private(set) var showsLabels = true
    public private(set) var snapsToGrid = false
    public private(set) var clicksThrough = false
    public private(set) var sets: [GuideSet] = []
    public var unit: MeasureUnit = .points {
        didSet {
            if unit != oldValue {
                redrawAll()
                toolbar?.refresh()
            }
        }
    }

    /// Snapshot of all displays' guides and layout configuration for Undo/Redo.
    private struct Snapshot: Equatable {
        var guidesByDisplay: [String: [ScreenGuide]]
        var layout: LayoutOverlayConfig
    }

    private var boards: [GuidesBoard] = []
    private var toolbar: GuidesToolbar?
    private var canvasInputEnabled = true
    /// Guides persisted per display key (`String(displayID)`), preserved across sessions and screen disconnects.
    private var storedGuidesByDisplay: [String: [ScreenGuide]] = [:]
    private var selected: (display: CGDirectDisplayID, id: UUID)?
    private var previewDisplay: CGDirectDisplayID?
    private var history: [Snapshot] = []
    private var future: [Snapshot] = []
    private var screensObserver: (any NSObjectProtocol)?
    private let defaults: UserDefaults
    private static let workspaceKey = "guides.workspace.v1"
    private static let toolKey = "guides.tool"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tool = defaults.string(forKey: Self.toolKey).flatMap(Tool.init(rawValue:)) ?? .horizontal
        loadPersistence()
    }

    /// All active canvas panels' window IDs (never includes the toolbar).
    public var canvasWindowIDs: Set<CGWindowID> {
        Set(boards.compactMap { $0.panel.windowNumber > 0 ? CGWindowID($0.panel.windowNumber) : nil })
    }

    public var canUndo: Bool { !history.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var hasGuides: Bool {
        if boards.isEmpty {
            return storedGuidesByDisplay.values.contains { !$0.isEmpty }
        }
        return boards.contains { !$0.view.guides.isEmpty }
    }

    // MARK: Lifecycle

    public func toggle() {
        isActive ? stop() : start()
    }

    public func start() {
        guard !isActive else { return }
        isActive = true
        clicksThrough = false
        canvasInputEnabled = true
        history = []
        future = []
        selected = nil
        boards = NSScreen.screens.map { screen in
            let board = GuidesBoard(screen: screen, controller: self)
            board.view.guides = storedGuidesByDisplay[displayKey(board.display)] ?? []
            return board
        }
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first {
            let toolbar = GuidesToolbar(controller: self)
            toolbar.show(on: screen)
            self.toolbar = toolbar
        }
        board(at: pointer)?.takeKeyboard()
        screensObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        VoiceOver.announce(String(localized: "Guides & Layout active. Press Escape to hide.", bundle: .module))
        onChange?()
        onCanvasesShown?()
    }

    public func stop() {
        guard isActive else { return }
        syncBoardsToStorage()
        savePersistence()
        isActive = false
        if let screensObserver { NotificationCenter.default.removeObserver(screensObserver) }
        screensObserver = nil
        HoverTag.shared.dismiss()
        toolbar?.dismissPopover()
        for board in boards { board.close() }
        boards = []
        canvasInputEnabled = true
        toolbar?.orderOut(nil)
        toolbar?.close()
        toolbar = nil
        selected = nil
        previewDisplay = nil
        history = []
        future = []
        onChange?()
    }

    func dismissPopover() {
        toolbar?.dismissPopover()
    }

    private func screensChanged() {
        guard isActive else { return }
        syncBoardsToStorage()
        let screens = NSScreen.screens
        let kept = screens.map { screen -> GuidesBoard in
            if let existing = boards.first(where: { $0.display == screen.guideDisplayID }) {
                existing.fit(to: screen)
                return existing
            }
            let board = GuidesBoard(screen: screen, controller: self)
            board.view.guides = storedGuidesByDisplay[displayKey(board.display)] ?? []
            updateCanvasInput(for: board)
            return board
        }
        for board in boards where !kept.contains(where: { $0 === board }) { board.close() }
        let added = kept.contains { board in !boards.contains { $0 === board } }
        boards = kept
        if let toolbar, !screens.contains(where: { $0.frame.intersects(toolbar.capsuleFrame) }), let screen = NSScreen.main ?? screens.first {
            toolbar.place(on: screen)
        }
        toolbar?.refresh()
        if added { onCanvasesShown?() }
    }

    // MARK: Tools & Style Choices

    public func choose(_ tool: Tool) {
        self.tool = tool
        defaults.set(tool.rawValue, forKey: Self.toolKey)
        if clicksThrough {
            updateClickThroughState(false)
            VoiceOver.announce(String(localized: "Editing guides", bundle: .module))
        }
        redrawAll()
        toolbar?.refresh()
        onToolSelected?()
    }

    public func choose(_ color: RGBA) {
        self.color = color
        if let sel = selected, let board = board(for: sel.display),
           let index = board.view.guides.firstIndex(where: { $0.id == sel.id }),
           !board.view.guides[index].isLocked {
            willChange()
            board.view.guides[index].color = color
            syncAndSave()
        } else {
            savePersistence()
        }
        redrawAll()
        toolbar?.refresh()
    }

    public func toggleDashed() {
        dashed.toggle()
        if let sel = selected, let board = board(for: sel.display),
           let index = board.view.guides.firstIndex(where: { $0.id == sel.id }),
           !board.view.guides[index].isLocked {
            willChange()
            board.view.guides[index].dashed = dashed
            syncAndSave()
        } else {
            savePersistence()
        }
        redrawAll()
        toolbar?.refresh()
    }

    public func choose(_ lineWidth: GuideLineWidth) {
        self.lineWidth = lineWidth
        savePersistence()
        redrawAll()
        toolbar?.refresh()
    }

    public func cycleLineWidth() {
        let all = GuideLineWidth.allCases
        let nextIndex = ((all.firstIndex(of: lineWidth) ?? 0) + 1) % all.count
        choose(all[nextIndex])
    }

    public func stepLineWidth(up: Bool) {
        let all = GuideLineWidth.allCases
        let index = all.firstIndex(of: lineWidth) ?? 1
        let target = up ? min(index + 1, all.count - 1) : max(index - 1, 0)
        choose(all[target])
    }

    public func toggleLayout() {
        willChange()
        layout.isEnabled.toggle()
        syncAndSave()
        redrawAll()
        toolbar?.refresh()
        VoiceOver.announce(layout.isEnabled
            ? String(localized: "Layout overlay on", bundle: .module)
            : String(localized: "Layout overlay off", bundle: .module))
    }

    public func updateLayout(_ next: LayoutOverlayConfig, recordUndo: Bool = true) {
        let clamped = next.clamped
        guard clamped != layout else { return }
        if recordUndo { willChange() }
        layout = clamped
        syncAndSave()
        redrawAll()
        toolbar?.refresh()
    }

    public func applyLayoutPreset(_ preset: LayoutPreset) {
        willChange()
        layout = preset.apply(preservingColor: layout.color, opacity: layout.opacity)
        syncAndSave()
        redrawAll()
        toolbar?.refresh()
    }

    public func toggleLabels() {
        showsLabels.toggle()
        savePersistence()
        redrawAll()
        toolbar?.refresh()
    }

    public func toggleSnapToGrid() {
        snapsToGrid.toggle()
        savePersistence()
        redrawAll()
        toolbar?.refresh()
    }

    public func setUnit(_ newUnit: MeasureUnit) {
        guard newUnit != unit else { return }
        unit = newUnit
        onUnitChange?(newUnit)
    }

    /// What the toolbar's note and VoiceOver say while Click Through is on: the canvas has given the keyboard up with
    /// the clicks, so T and Escape cannot bring editing back, and a click on the toolbar does.
    static var clickThroughNote: String {
        String(localized: "Clicks and keys go to the apps. Pick a tool to edit guides again.", bundle: .module)
    }

    public func setClicksThrough(_ on: Bool) {
        let shouldSelectCanvas = !on && clicksThrough && !canvasInputEnabled
        updateClickThroughState(on)
        toolbar?.refresh()
        VoiceOver.announce(on ? Self.clickThroughNote : String(localized: "Editing guides", bundle: .module))
        if shouldSelectCanvas { onToolSelected?() }
    }

    private func updateClickThroughState(_ on: Bool) {
        if on { toolbar?.dismissPopover() }
        clicksThrough = on
        for board in boards { updateClickThroughInput(for: board) }
        if !on && canvasInputEnabled {
            board(at: NSEvent.mouseLocation)?.takeKeyboard()
        }
    }

    private func updateClickThroughInput(for board: GuidesBoard) {
        updateCanvasInput(for: board)
        if (clicksThrough || !canvasInputEnabled), board.panel.isKeyWindow {
            board.panel.orderOut(nil)
            board.panel.orderFrontRegardless()
        }
        board.view.needsDisplay = true
    }

    public func setCanvasInputMode(_ mode: CanvasInputMode) {
        let enabled = mode.isEnabled
        guard canvasInputEnabled != enabled else {
            if mode.takesKeyboard { restoreCanvasKeyboardIfNeeded() }
            return
        }
        if !enabled { toolbar?.dismissPopover() }
        canvasInputEnabled = enabled
        for board in boards {
            updateCanvasInput(for: board)
            relinquishCanvasKeyboardIfNeeded(for: board)
        }
        restoreCanvasKeyboardIfNeeded()
    }

    private func relinquishCanvasKeyboardIfNeeded(for board: GuidesBoard) {
        guard !canvasInputEnabled, board.panel.isKeyWindow else { return }
        board.panel.orderOut(nil)
        board.panel.orderFrontRegardless()
    }

    /// The canvas under the pointer takes the keys back, after the Layout popover's fields had them, or another canvas.
    func restoreCanvasKeyboardIfNeeded() {
        guard isActive, canvasInputEnabled && !clicksThrough else { return }
        board(at: NSEvent.mouseLocation)?.takeKeyboard()
    }

    private func updateCanvasInput(for board: GuidesBoard) {
        board.panel.allowsKey = canvasInputEnabled && !clicksThrough
        board.panel.ignoresMouseEvents = !canvasInputEnabled || clicksThrough
    }

    public func capture() {
        toolbar?.dismissPopover()
        onCapture?()
    }

    // MARK: Guide Editing

    func selectGuide(_ id: UUID, on display: CGDirectDisplayID) {
        selected = (display, id)
        for board in boards {
            board.view.selectedGuideID = board.display == display ? id : nil
        }
        toolbar?.refresh()
    }

    func clearSelection() {
        selected = nil
        for board in boards { board.view.selectedGuideID = nil }
        toolbar?.refresh()
    }

    @discardableResult
    public func addGuide(on display: CGDirectDisplayID, axis: ScreenGuide.Axis, position: CGFloat) -> ScreenGuide? {
        guard let board = board(for: display) else { return nil }
        let extent = axis == .horizontal ? board.view.bounds.height : board.view.bounds.width
        let clamped = ScreenGuidesGeometry.clamp(position, within: extent)
        willChange()
        let guide = ScreenGuide(axis: axis, position: clamped, color: color, dashed: dashed)
        board.view.guides.append(guide)
        selectGuide(guide.id, on: display)
        syncAndSave()
        return guide
    }

    public func addCrosshair(on display: CGDirectDisplayID, at point: CGPoint) {
        guard let board = board(for: display) else { return }
        willChange()
        let h = ScreenGuide(axis: .horizontal, position: ScreenGuidesGeometry.clamp(point.y, within: board.view.bounds.height), color: color, dashed: dashed)
        let v = ScreenGuide(axis: .vertical, position: ScreenGuidesGeometry.clamp(point.x, within: board.view.bounds.width), color: color, dashed: dashed)
        board.view.guides.append(contentsOf: [h, v])
        selectGuide(v.id, on: display)
        syncAndSave()
    }

    public func addCenterGuides(on display: CGDirectDisplayID) {
        guard let board = board(for: display) else { return }
        willChange()
        let rect = layout.respectsSafeArea ? board.view.safeArea : board.view.bounds
        let created = ScreenGuidesGeometry.centerGuides(in: rect, color: color, dashed: dashed, backingScale: board.view.backingScale)
        board.view.guides.append(contentsOf: created)
        if let last = created.last { selectGuide(last.id, on: display) }
        syncAndSave()
    }

    public func addCenterGuidesOnActiveDisplay() {
        guard let target = activeBoard() else { return }
        addCenterGuides(on: target.display)
    }

    public func addRuleOfThirdsGuides(on display: CGDirectDisplayID) {
        guard let board = board(for: display) else { return }
        willChange()
        let rect = layout.respectsSafeArea ? board.view.safeArea : board.view.bounds
        let created = ScreenGuidesGeometry.ruleOfThirdsGuides(in: rect, color: color, dashed: dashed, backingScale: board.view.backingScale)
        board.view.guides.append(contentsOf: created)
        if let last = created.last { selectGuide(last.id, on: display) }
        syncAndSave()
    }

    public func addRuleOfThirdsOnActiveDisplay() {
        guard let target = activeBoard() else { return }
        addRuleOfThirdsGuides(on: target.display)
    }

    func flipGuide(_ id: UUID, on display: CGDirectDisplayID, around point: CGPoint?, bounds: CGRect, backingScale: CGFloat) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }),
              !board.view.guides[index].isLocked else { return }
        willChange()
        let nextAxis = board.view.guides[index].axis.toggled
        let newExtent = nextAxis == .horizontal ? bounds.height : bounds.width
        let rawTarget: CGFloat
        if let point {
            rawTarget = nextAxis == .horizontal ? point.y : point.x
        } else {
            rawTarget = min(board.view.guides[index].position, newExtent)
        }
        board.view.guides[index].axis = nextAxis
        board.view.guides[index].position = ScreenGuidesGeometry.deviceAligned(
            ScreenGuidesGeometry.clamp(rawTarget, within: newExtent),
            backingScale: backingScale
        )
        syncAndSave()
    }

    func toggleLock(for id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }) else { return }
        willChange()
        board.view.guides[index].isLocked.toggle()
        board.view.announceGuide(id)
        syncAndSave()
    }

    func setGuideColor(_ swatch: RGBA, for id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }) else { return }
        willChange()
        board.view.guides[index].color = swatch
        syncAndSave()
    }

    func toggleGuideDashed(for id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }) else { return }
        willChange()
        board.view.guides[index].dashed.toggle()
        syncAndSave()
    }

    func duplicateGuide(_ id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let original = board.view.guides.first(where: { $0.id == id }) else { return }
        willChange()
        let step: CGFloat = layout.isEnabled ? layout.clamped.gridSpacing : 16
        let extent = original.axis == .horizontal ? board.view.bounds.height : board.view.bounds.width
        let nextPos = original.position + step <= extent ? original.position + step : max(original.position - step, 0)
        var copy = original
        copy.id = UUID()
        copy.position = ScreenGuidesGeometry.deviceAligned(nextPos, backingScale: board.view.backingScale)
        copy.isLocked = false
        board.view.guides.append(copy)
        selectGuide(copy.id, on: display)
        syncAndSave()
    }

    func deleteGuide(_ id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }) else { return }
        willChange()
        board.view.guides.remove(at: index)
        if selected?.id == id { clearSelection() }
        syncAndSave()
    }

    /// Removes a guide dragged to the display edge (undo snapshot was already captured at drag start).
    func finishEdgeDelete(_ id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display) else { return }
        board.view.guides.removeAll { $0.id == id }
        if selected?.id == id { clearSelection() }
        syncAndSave()
    }

    func commitDirectEdit() {
        syncAndSave()
    }

    public func clearGuides() {
        guard hasGuides else { return }
        willChange()
        for board in boards { board.view.guides = [] }
        // The guides on screen go. Those kept for a display that is not connected now stay for when it is back: they
        // cannot be seen to be meant, and once Guides closes no Undo would bring them back.
        if boards.isEmpty { storedGuidesByDisplay = [:] }
        clearSelection()
        syncAndSave()
    }

    func nudgeSelected(dx: CGFloat, dy: CGFloat) -> Bool {
        guard let sel = selected, let board = board(for: sel.display),
              let index = board.view.guides.firstIndex(where: { $0.id == sel.id }),
              !board.view.guides[index].isLocked else { return false }
        let guide = board.view.guides[index]
        let delta = guide.axis == .horizontal ? dy : dx
        guard abs(delta) > 0 else { return false }
        let extent = guide.axis == .horizontal ? board.view.bounds.height : board.view.bounds.width
        let next = ScreenGuidesGeometry.deviceAligned(
            ScreenGuidesGeometry.clamp(guide.position + delta, within: extent),
            backingScale: board.view.backingScale
        )
        guard abs(next - guide.position) > 0.0001 else { return true }
        willChange()
        board.view.guides[index].position = next
        board.view.announceGuide(sel.id)
        syncAndSave()
        return true
    }

    func selectAdjacentGuide(on display: CGDirectDisplayID, forward: Bool) -> Bool {
        guard let board = board(for: display), !board.view.guides.isEmpty else { return false }
        let list = board.view.guides
        if let current = selected, current.display == display,
           let idx = list.firstIndex(where: { $0.id == current.id }) {
            let nextIdx = forward ? (idx + 1) % list.count : (idx - 1 + list.count) % list.count
            selectGuide(list[nextIdx].id, on: display)
        } else if let target = forward ? list.first : list.last {
            selectGuide(target.id, on: display)
        }
        return true
    }

    // MARK: Guide Sets

    @discardableResult
    public func saveCurrentSet(named rawName: String, fromDisplay display: CGDirectDisplayID? = nil) -> GuideSet? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let guides = currentGuides(on: display)
        let set = GuideSet(name: name, guides: guides, layout: layout)
        sets.append(set)
        savePersistence()
        toolbar?.refresh()
        return set
    }

    public func applySet(id: UUID, onDisplay display: CGDirectDisplayID? = nil) {
        guard let set = sets.first(where: { $0.id == id }) else { return }
        willChange()
        layout = set.layout.clamped
        if let target = display.flatMap(board(for:)) ?? activeBoard() {
            let clampedGuides = set.guides.map { guide -> ScreenGuide in
                var copy = guide
                copy.id = UUID()
                let extent = copy.axis == .horizontal ? target.view.bounds.height : target.view.bounds.width
                copy.position = ScreenGuidesGeometry.clamp(copy.position, within: extent)
                return copy
            }
            target.view.guides = clampedGuides
            clearSelection()
        }
        syncAndSave()
        redrawAll()
        toolbar?.refresh()
    }

    public func overwriteSet(id: UUID, fromDisplay display: CGDirectDisplayID? = nil) {
        guard let index = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[index].guides = currentGuides(on: display)
        sets[index].layout = layout
        savePersistence()
        toolbar?.refresh()
    }

    public func renameSet(id: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[index].name = name
        savePersistence()
        toolbar?.refresh()
    }

    public func deleteSet(id: UUID) {
        sets.removeAll { $0.id == id }
        savePersistence()
        toolbar?.refresh()
    }

    // MARK: Prompts (Save Set, Rename Set, Exact Position)

    func promptSaveCurrentSet() {
        let defaultName = String(localized: "Guide Set \(sets.count + 1)", bundle: .module)
        guard let name = promptText(
            title: String(localized: "Save Guide Set", bundle: .module),
            message: String(localized: "Save the current guides and layout overlay so you can load them again anytime.", bundle: .module),
            initialValue: defaultName,
            confirmTitle: String(localized: "Save", bundle: .module)
        ) else { return }
        saveCurrentSet(named: name)
    }

    func promptRenameSet(id: UUID) {
        guard let existing = sets.first(where: { $0.id == id }) else { return }
        guard let name = promptText(
            title: String(localized: "Rename Guide Set", bundle: .module),
            message: String(localized: "Choose a new name for this guide set.", bundle: .module),
            initialValue: existing.name,
            confirmTitle: String(localized: "Rename", bundle: .module)
        ) else { return }
        renameSet(id: id, to: name)
    }

    func promptExactPosition(for id: UUID, on display: CGDirectDisplayID) {
        guard let board = board(for: display),
              let index = board.view.guides.firstIndex(where: { $0.id == id }),
              !board.view.guides[index].isLocked else { return }
        let guide = board.view.guides[index]
        let scale = board.view.backingScale
        let currentValue = unit == .pixels ? (guide.position * scale).rounded() : guide.position
        let initial = currentValue.truncatingRemainder(dividingBy: 1) == 0
            ? "\(Int(currentValue))"
            : String(format: "%.1f", currentValue)
        let axisLabel = guide.axis == .horizontal
            ? String(localized: "Y position (\(unit.symbol))", bundle: .module)
            : String(localized: "X position (\(unit.symbol))", bundle: .module)
        guard let input = promptText(
            title: String(localized: "Set Guide Position", bundle: .module),
            message: axisLabel,
            initialValue: initial,
            confirmTitle: String(localized: "Move", bundle: .module)
        ), let parsed = Double(input.trimmingCharacters(in: .whitespacesAndNewlines)), parsed.isFinite else { return }
        let points = unit == .pixels ? CGFloat(parsed) / scale : CGFloat(parsed)
        let extent = guide.axis == .horizontal ? board.view.bounds.height : board.view.bounds.width
        willChange()
        board.view.guides[index].position = ScreenGuidesGeometry.deviceAligned(
            ScreenGuidesGeometry.clamp(points, within: extent),
            backingScale: scale
        )
        syncAndSave()
    }

    private func promptText(title: String, message: String, initialValue: String, confirmTitle: String) -> String? {
        toolbar?.dismissPopover()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initialValue
        alert.accessoryView = field
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if !clicksThrough {
            activeBoard()?.takeKeyboard()
        }
        guard response == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    // MARK: Undo / Redo

    private var currentSnapshot: Snapshot {
        syncBoardsToStorage()
        return Snapshot(guidesByDisplay: storedGuidesByDisplay, layout: layout)
    }

    private func restore(_ snapshot: Snapshot) {
        storedGuidesByDisplay = snapshot.guidesByDisplay
        layout = snapshot.layout.clamped
        for board in boards {
            board.view.guides = storedGuidesByDisplay[displayKey(board.display)] ?? []
        }
        if let sel = selected, board(for: sel.display)?.view.guides.contains(where: { $0.id == sel.id }) != true {
            clearSelection()
        }
        savePersistence()
        redrawAll()
        toolbar?.refresh()
    }

    func willChange() {
        history.append(currentSnapshot)
        if history.count > 200 { history.removeFirst() }
        future = []
    }

    public func undo() {
        guard let last = history.popLast() else { return NSSound.beep() }
        future.append(currentSnapshot)
        restore(last)
    }

    public func redo() {
        guard let next = future.popLast() else { return NSSound.beep() }
        history.append(currentSnapshot)
        restore(next)
    }

    // MARK: Keyboard Handling

    /// Handles keys while a guide canvas has focus.
    public func handle(_ event: NSEvent, onDisplay display: CGDirectDisplayID? = nil) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.function, .numericPad, .capsLock])
        let key = event.charactersIgnoringModifiers?.lowercased()
        let activeDisplay = display ?? activeBoard()?.display

        // Escape: close layout popover first, else close Guides & Layout.
        if event.keyCode == 53, flags.isEmpty {
            if toolbar?.isPopoverShown == true {
                toolbar?.dismissPopover()
            } else {
                stop()
            }
            return true
        }

        // Arrow keys: nudge selected guide (1 pt, Shift = 10 pt, Option = 1 px), or nudge placement preview.
        if [123, 124, 125, 126].contains(event.keyCode),
           flags.isSubset(of: [.shift, .option]) {
            return handleArrow(event, flags: flags, onDisplay: display)
        }

        // Tab / Shift-Tab cycles guide selection on the display.
        if event.keyCode == 48, (flags.isEmpty || flags == .shift), let activeDisplay {
            return selectAdjacentGuide(on: activeDisplay, forward: !flags.contains(.shift))
        }

        // Space / Return / Keypad Enter places a preview guide.
        if [49, 36, 76].contains(event.keyCode), flags.isEmpty, tool != .select, !clicksThrough, let board = placementBoard(receiving: display) {
            if board.panel.isVisible, !board.panel.isKeyWindow { board.takeKeyboard() }
            return board.view.commitPreviewGuide()
        }

        // Delete / Forward Delete: plain deletes selected guide; Command-Delete clears all guides.
        if event.keyCode == 51 || event.keyCode == 117 {
            return handleDelete(flags: flags)
        }

        return handleShortcut(key, flags: flags)
    }

    private func handleArrow(_ event: NSEvent, flags: NSEvent.ModifierFlags, onDisplay display: CGDirectDisplayID?) -> Bool {
        func delta(on board: GuidesBoard) -> CGSize {
            let step: CGFloat = flags.contains(.shift) ? 10 : flags.contains(.option) ? (1 / max(board.view.backingScale, 1)) : 1
            return CGSize(width: event.keyCode == 123 ? -step : event.keyCode == 124 ? step : 0,
                          height: event.keyCode == 126 ? -step : event.keyCode == 125 ? step : 0)
        }
        if let selected, let board = board(for: selected.display) {
            let step = delta(on: board)
            if nudgeSelected(dx: step.width, dy: step.height) { return true }
        }
        if tool != .select, let board = placementBoard(receiving: display) {
            let step = delta(on: board)
            board.view.nudgePreview(dx: step.width, dy: step.height)
            return true
        }
        return false
    }

    private func handleDelete(flags: NSEvent.ModifierFlags) -> Bool {
        if flags == .command {
            clearGuides()
            return true
        }
        guard flags.isEmpty, let sel = selected else { return false }
        guard let board = board(for: sel.display),
              let guide = board.view.guides.first(where: { $0.id == sel.id }),
              !guide.isLocked else {
            NSSound.beep()
            return true
        }
        deleteGuide(sel.id, on: sel.display)
        return true
    }

    private func handleShortcut(_ key: String?, flags: NSEvent.ModifierFlags) -> Bool {
        switch (key, flags) {
        case ("z", .command):
            undo()
        case ("z", [.command, .shift]):
            redo()
        case ("d", .command):
            if let sel = selected { duplicateGuide(sel.id, on: sel.display) }
        default:
            guard flags.isEmpty else { return false }
            return handleToolShortcut(key)
        }
        return true
    }

    private func handleToolShortcut(_ key: String?) -> Bool {
        switch key {
        case "1":
            choose(.select)
        case "2":
            choose(.horizontal)
        case "3":
            choose(.vertical)
        case "4":
            choose(.crosshair)
        case "o":
            flipSelectedGuideOrTool()
        default:
            return handleLayoutShortcut(key)
        }
        return true
    }

    private func flipSelectedGuideOrTool() {
        if let sel = selected, let board = board(for: sel.display) {
            flipGuide(sel.id, on: sel.display, around: nil, bounds: board.view.bounds, backingScale: board.view.backingScale)
        } else if tool == .horizontal {
            choose(.vertical)
        } else if tool == .vertical {
            choose(.horizontal)
        }
    }

    private func handleLayoutShortcut(_ key: String?) -> Bool {
        switch key {
        case "g":
            toggleLayout()
        case "l":
            toggleLabels()
        case "s":
            toggleSnapToGrid()
        case "d":
            toggleDashed()
        case "u":
            setUnit(unit.toggled)
        case "t":
            setClicksThrough(!clicksThrough)
        case "[", "]":
            stepLineWidth(up: key == "]")
        default:
            return false
        }
        return true
    }

    // MARK: Persistence & Helpers

    private func displayKey(_ display: CGDirectDisplayID) -> String {
        String(display)
    }

    private func board(for display: CGDirectDisplayID) -> GuidesBoard? {
        boards.first { $0.display == display }
    }

    private func board(at point: CGPoint) -> GuidesBoard? {
        boards.first { NSMouseInRect(point, $0.panel.frame, false) }
    }

    func previewChanged(on display: CGDirectDisplayID, visible: Bool) {
        if visible, previewDisplay != display {
            let previous = previewDisplay
            previewDisplay = display
            previous.flatMap(board(for:))?.view.clearPreview()
        } else if !visible, previewDisplay == display {
            previewDisplay = nil
        }
    }

    private func placementBoard(receiving display: CGDirectDisplayID?) -> GuidesBoard? {
        if let previewDisplay, let board = board(for: previewDisplay), board.view.previewPoint != nil { return board }
        return display.flatMap(board(for:)) ?? board(at: NSEvent.mouseLocation) ?? boards.first
    }

    private func activeBoard() -> GuidesBoard? {
        if let sel = selected, let board = board(for: sel.display) { return board }
        let pointer = NSEvent.mouseLocation
        return board(at: pointer) ?? boards.first
    }

    private func currentGuides(on display: CGDirectDisplayID?) -> [ScreenGuide] {
        if let display, let board = board(for: display) { return board.view.guides }
        if let board = activeBoard() { return board.view.guides }
        return storedGuidesByDisplay.values.first ?? []
    }

    private func redrawAll() {
        for board in boards { board.view.needsDisplay = true }
    }

    private func syncBoardsToStorage() {
        for board in boards {
            storedGuidesByDisplay[displayKey(board.display)] = board.view.guides
        }
    }

    private func syncAndSave() {
        syncBoardsToStorage()
        savePersistence()
        toolbar?.refresh()
    }

    private func loadPersistence() {
        guard let data = defaults.data(forKey: Self.workspaceKey),
              let saved = try? JSONDecoder().decode(ScreenGuidesPersistence.self, from: data) else {
            return
        }
        storedGuidesByDisplay = saved.guidesByDisplay
        layout = saved.layout.clamped
        sets = saved.sets
        showsLabels = saved.showsLabels
        snapsToGrid = saved.snapsToGrid
        dashed = saved.dashed
        lineWidth = saved.lineWidth
        color = saved.color
    }

    private func savePersistence() {
        let payload = ScreenGuidesPersistence(
            guidesByDisplay: storedGuidesByDisplay,
            layout: layout,
            sets: sets,
            showsLabels: showsLabels,
            snapsToGrid: snapsToGrid,
            dashed: dashed,
            lineWidth: lineWidth,
            color: color
        )
        if let encoded = try? JSONEncoder().encode(payload) {
            defaults.set(encoded, forKey: Self.workspaceKey)
        }
    }

    #if DEBUG
    /// Attaches an off-screen board for headless unit testing without putting panels on screen.
    @discardableResult
    func debugAttachBoard(
        frame: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
        safeArea: CGRect? = nil,
        backingScale: CGFloat = 2,
        display: CGDirectDisplayID? = nil
    ) -> GuidesCanvasView {
        let id = display ?? CGDirectDisplayID(boards.count + 1)
        let board = GuidesBoard(headlessFrame: frame, safeArea: safeArea, backingScale: backingScale, display: id, controller: self)
        board.view.guides = storedGuidesByDisplay[displayKey(id)] ?? []
        boards.append(board)
        isActive = true
        return board.view
    }

    var debugGuides: [[ScreenGuide]] { boards.map(\.view.guides) }
    var debugSelectedGuideID: UUID? { selected?.id }
    #endif
}
