import AppKit
import OMSCore
import OMSDesign
import SwiftUI
import UniformTypeIdentifiers

/// The editor's working area: the canvas filling it, the tool rail standing at its left edge, and the
/// style capsule beside the selected mark, or at the rail's foot for the next mark.
final class EditorContentView: NSView, NSPopoverDelegate {
    let session: AnnotationSession
    let canvas: AnnotationCanvasView
    /// After the picture moves or zooms.
    var onViewportChange: (() -> Void)?
    var onClosePreview: (() -> Void)?
    private(set) var presentation: AnnotationEditorWindowController.Presentation
    var availableTools: [AnnotationTool] { rail.tools }
    private let rail = ToolRail()
    private let capsule = StyleCapsule()
    /// What the capsule was last placed for, so a new selection fades it in while a zoom just moves it.
    private var capsuleAnchor: [Annotation.ID]?
    /// The background's adjustments, while their popover is open.
    private var adjustments: BackdropAdjustments?
    private weak var adjustPopover: NSPopover?
    /// Tracks a locked tool unlocked by the first click of a double-click so click 2 does not re-lock it.
    private var unlockedOnFirstClick: (tool: AnnotationTool, at: ContinuousClock.Instant)?

    private static let railInset: CGFloat = 12
    /// The band along the bottom where the capsule rests when nothing is selected.
    private static let foot: CGFloat = 12 + StyleCapsule.height + 12

    init(session: AnnotationSession, presentation: AnnotationEditorWindowController.Presentation = .editor) {
        self.session = session
        self.presentation = presentation
        canvas = AnnotationCanvasView(session: session)
        super.init(frame: .zero)
        canvas.contentInsets = NSEdgeInsets(top: 24, left: Self.railInset + ToolRail.width + 18, bottom: Self.foot, right: 28)
        addSubview(canvas)
        addSubview(rail)
        addSubview(capsule)
        capsule.alphaValue = 0

        rail.showPreviewTools(presentation == .preview)
        rail.select(session.tool, locked: session.isToolLocked)
        rail.onSelect = { [weak self] tool in self?.choose(tool) }
        rail.onLock = { [weak self] tool in self?.lock(tool) }
        rail.keyedColors = { [weak self] in self?.canvas.keyedColors ?? [] }
        rail.markTarget = canvas
        capsule.bind(to: session, canvas: canvas) { [weak self] in self?.refreshCapsule() }
        capsule.onCropReset = { [weak self] in self?.canvas.resetCrop() }
        capsule.onCropCancel = { [weak self] in self?.canvas.cancelCrop() }
        capsule.onCropRatio = { [weak self] ratio in self?.canvas.chooseCropRatio(ratio) }
        capsule.onCropDone = { [weak self] in
            guard let self else { return }
            canvas.commitCrop()
            session.leavePictureMode()
        }
        capsule.onBackdropFill = { [weak self] fill in self?.setFill(fill) }
        capsule.onBackdropChoosePicture = { [weak self] in self?.choosePicture() }
        capsule.onBackdropAdjust = { [weak self] chip in self?.showAdjustments(from: chip) }
        capsule.onBackdropPresets = { [weak self] chip in self?.showPresets(from: chip) }
        canvas.onViewportChange = { [weak self] in
            self?.placeCapsule()
            self?.onViewportChange?()
        }
        session.observe { [weak self] event in self?.sessionChanged(event) }
        refreshCapsule()
    }

    /// The canvas and its text editor stay attached while the surrounding controls expand.
    func setPresentation(_ presentation: AnnotationEditorWindowController.Presentation) {
        guard self.presentation != presentation else { return }
        self.presentation = presentation
        rail.showPreviewTools(presentation == .preview)
        refreshCapsule()
        needsLayout = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // The canvas handles Escape during a draw, crop, selection, or text edit first. Space reaches
        // here only when no text field consumes it; it never competes with typing or a live gesture.
        if presentation == .preview, event.keyCode == 53 || event.keyCode == 49, flags.isEmpty,
           !canvas.isEditingText, !canvas.isDragging, !session.isInLiveChange, let onClosePreview {
            onClosePreview()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if presentation == .preview, !canvas.isEditingText, !canvas.isDragging,
           !session.isInLiveChange, let onClosePreview {
            onClosePreview()
            return
        }
        super.cancelOperation(sender)
    }

    /// The shared color panel must not point at a capsule that is going away, nor a popover outlive it.
    func releaseColorPanel() {
        capsule.releaseColorPanel()
        adjustPopover?.close()
    }

    private func choose(_ tool: AnnotationTool) {
        if session.tool == tool, session.isToolLocked {
            session.isToolLocked = false
            unlockedOnFirstClick = (tool, .now)
        } else {
            unlockedOnFirstClick = nil
            session.tool = tool
        }
        window?.makeFirstResponder(canvas)
    }

    private func lock(_ tool: AnnotationTool) {
        guard tool.isPutDownAfterMark else { return }
        if let recent = unlockedOnFirstClick, recent.tool == tool,
           recent.at.duration(to: .now) <= .seconds(NSEvent.doubleClickInterval) {
            unlockedOnFirstClick = nil
            VoiceOver.announce(String(localized: "\(tool.name) unlocked", bundle: .module), from: rail)
            window?.makeFirstResponder(canvas)
            return
        }
        unlockedOnFirstClick = nil
        if session.tool == tool, session.isToolLocked {
            session.isToolLocked = false
            VoiceOver.announce(String(localized: "\(tool.name) unlocked", bundle: .module), from: rail)
        } else {
            session.lockTool(tool)
            VoiceOver.announce(String(localized: "\(tool.name) locked", bundle: .module), from: rail)
        }
        window?.makeFirstResponder(canvas)
    }

    private func sessionChanged(_ event: AnnotationSession.Event) {
        switch event {
        case .tool:
            rail.select(session.tool, locked: session.isToolLocked)
            if session.tool != .background { adjustPopover?.close() }
            refreshCapsule()
        case .selection, .settings:
            refreshCapsule()
        case .document:
            // The selected mark may have changed kind of settings (undo, a restyle elsewhere), or the
            // background its fill, or the next counter number advanced.
            if !session.selection.isEmpty || session.tool == .background || session.tool == .counter || capsule.countsStaleSuggestions(of: session) { refreshCapsule() }
            adjustments?.refresh()
        case .history:
            break
        case .suggestions:
            if session.tool == .redact || session.currentKind == .redact { refreshCapsule() }
        case .textLines:
            if session.tool == .highlighter {
                refreshCapsule()
            } else if selectsTextHighlight {
                placeCapsule()
            }
        }
    }

    private func refreshCapsule() {
        if session.tool == .background {
            capsule.showBackground(StyleCapsule.BackgroundState(
                backdrop: session.document.backdrop,
                lastPicture: BackdropPresets.shared.lastPicture,
                blur: session.blurredCapture,
                isPickingColor: canvas.isPickingColor
            ))
        } else {
            capsule.refresh(from: session, canvas: canvas)
        }
        placeCapsule()
    }

    /// Switches to Background mode and opens the Adjust popover scrolled/focused on Watermark.
    func showWatermarkAdjustments() {
        if session.tool != .background { session.tool = .background }
        layoutSubtreeIfNeeded()
        guard let chip = capsule.adjustChip else { return }
        if let adjustPopover, adjustPopover.isShown {
            adjustments?.focusWatermark()
            return
        }
        showAdjustments(from: chip, focusingWatermark: true)
    }

    #if DEBUG
    /// Opens the background's adjustments, as their chip does.
    func debugShowAdjustments() {
        if let chip = capsule.adjustChip { showAdjustments(from: chip) }
    }
    #endif

    // MARK: Background

    private func setFill(_ fill: Backdrop.Fill?) {
        if let fill {
            session.changeBackdrop(String(localized: "Background", bundle: .module)) { $0.fill = fill }
        } else if session.document.backdrop != nil {
            session.setBackdrop(nil, actionName: String(localized: "Remove Background", bundle: .module))
        }
    }

    /// Chooses a picture for the background, starting among the system's desktop pictures the first time.
    private func choosePicture() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Use Picture", bundle: .module)
        panel.message = String(localized: "Choose a picture to set the capture on.", bundle: .module)
        if BackdropPresets.shared.lastPicture == nil {
            let pictures = URL(filePath: "/System/Library/Desktop Pictures", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: pictures.path(percentEncoded: false)) { panel.directoryURL = pictures }
        }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                let name = try PictureStore.shared.add(url)
                BackdropPresets.shared.lastPicture = name
                setFill(.picture(name))
                // The chip offers the new picture even when the fill was a picture already.
                refreshCapsule()
            } catch {
                NSSound.beep()
            }
        }
    }

    private func showAdjustments(from chip: NSView, focusingWatermark: Bool = false) {
        if let adjustPopover, adjustPopover.isShown {
            if focusingWatermark {
                adjustments?.focusWatermark()
            } else {
                adjustPopover.close()
            }
            return
        }
        let model = BackdropAdjustments(session: session, focusingWatermark: focusingWatermark)
        let hosting = NSHostingController(rootView: BackdropAdjustView(model: model))
        hosting.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self
        adjustments = model
        adjustPopover = popover
        // Above the chip: the capsule rests at the window's foot. Edges are in the chip's own
        // coordinates, and a button's are flipped.
        popover.show(relativeTo: chip.bounds, of: chip, preferredEdge: chip.isFlipped ? .minY : .maxY)
    }

    private func showPresets(from chip: NSView) {
        let presets = BackdropPresets.shared
        let menu = NSMenu()
        let current = session.document.backdrop
        for preset in presets.choices {
            let item = NSMenuItem(title: preset.name, action: #selector(applyPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            item.state = preset.backdrop == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let save = NSMenuItem(title: String(localized: "Save as Preset…", bundle: .module), action: #selector(savePreset(_:)), keyEquivalent: "")
        save.target = self
        save.isEnabled = current != nil
        menu.addItem(save)
        if !presets.all.isEmpty {
            let delete = NSMenuItem(title: String(localized: "Delete Preset", bundle: .module), action: nil, keyEquivalent: "")
            let deleteMenu = NSMenu()
            for preset in presets.all {
                let item = NSMenuItem(title: preset.name, action: #selector(deletePreset(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = preset.id
                deleteMenu.addItem(item)
            }
            delete.submenu = deleteMenu
            menu.addItem(delete)
        }
        menu.addItem(.separator())
        let automatic = NSMenuItem(title: String(localized: "Use for New Screenshots", bundle: .module), action: nil, keyEquivalent: "")
        let automaticMenu = NSMenu()
        let none = NSMenuItem(title: String(localized: "None", bundle: .module), action: #selector(setAutomaticPreset(_:)), keyEquivalent: "")
        none.target = self
        none.state = presets.automatic == nil ? .on : .off
        automaticMenu.addItem(none)
        automaticMenu.addItem(.separator())
        for preset in presets.choices {
            let item = NSMenuItem(title: preset.name, action: #selector(setAutomaticPreset(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.id
            item.state = presets.automatic?.id == preset.id ? .on : .off
            automaticMenu.addItem(item)
        }
        automatic.submenu = automaticMenu
        menu.addItem(automatic)
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: chip.isFlipped ? chip.bounds.maxY + 4 : -4), in: chip)
    }

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let preset = BackdropPresets.shared.choices.first(where: { $0.id == id }) else { return }
        session.setBackdrop(preset.backdrop, actionName: String(localized: "Background", bundle: .module))
    }

    @objc private func savePreset(_ sender: NSMenuItem) {
        guard let window, let backdrop = session.document.backdrop else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Save Background as Preset", bundle: .module)
        alert.informativeText = String(localized: "Set it again from Presets, or on every new screenshot.", bundle: .module)
        let field = NSTextField(string: Self.suggestedName(for: backdrop))
        field.frame = CGRect(x: 0, y: 0, width: 240, height: 22)
        alert.accessoryView = field
        alert.addButton(withTitle: String(localized: "Save", bundle: .module))
        alert.addButton(withTitle: String(localized: "Cancel", bundle: .module))
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            BackdropPresets.shared.add(name: name.isEmpty ? Self.suggestedName(for: backdrop) : name, backdrop: backdrop)
        }
    }

    @objc private func deletePreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        BackdropPresets.shared.remove(id)
    }

    @objc private func setAutomaticPreset(_ sender: NSMenuItem) {
        BackdropPresets.shared.setAutomatic(sender.representedObject as? UUID)
    }

    /// A preset's first name: its fill's.
    private static func suggestedName(for backdrop: Backdrop) -> String {
        switch backdrop.fill {
        case .clear: String(localized: "Transparent", bundle: .module)
        case .gradient(let gradient): StyleCapsule.name(of: gradient)
        case .color: String(localized: "Color", bundle: .module)
        case .blur: String(localized: "Blurred Capture", bundle: .module)
        case .picture: String(localized: "Picture", bundle: .module)
        }
    }

    override func layout() {
        super.layout()
        canvas.frame = bounds
        let size = rail.fittingSize
        // Centered in the space above the capsule's band, never closer than the inset to the top.
        let free = bounds.height - Self.foot
        let y = max(Self.railInset, (free - size.height) / 2)
        rail.frame = CGRect(x: Self.railInset, y: y.rounded(), width: size.width, height: size.height)
        placeCapsule()
    }

    /// Whether a highlight is among the selected marks: snapped to text, or drawn freely over it, whose capsule would
    /// cover the next line to highlight just the same.
    private var selectsTextHighlight: Bool {
        session.selectedItems.contains {
            switch $0.shape {
            case .textHighlight, .highlighter: true
            default: false
            }
        }
    }

    /// Beside the selection: 10 pt below it, above it without room, inside the view's bottom when it
    /// fills the view; beside a highlight, clear of the text around it as well. With nothing selected, in
    /// the band at the rail's foot. Hidden while a mark is dragged, so nothing trails the pointer.
    private func placeCapsule() {
        let hasContent = !(session.currentKind == .select && session.selection.isEmpty)
        let size = capsule.fittingSize
        let visible = hasContent && !canvas.isDragging
        var frame: CGRect
        let anchorKey = session.selection
        if presentation == .preview {
            // A fixed bottom band keeps styles predictable in the smaller window and gives every
            // control the full width, including a person's saved colors.
            frame = CGRect(x: max(Self.railInset, (bounds.width - size.width) / 2), y: bounds.maxY - 12 - size.height, width: size.width, height: size.height)
        } else if let selection = canvas.selectionFrame, !session.selection.isEmpty {
            let minX = rail.frame.maxX + 8
            let x = max(min(max(selection.midX - size.width / 2, minX), bounds.maxX - 8 - size.width), minX)
            var y = selection.maxY + 10
            if y + size.height > bounds.maxY - 8 {
                y = selection.minY - 10 - size.height
                if y < 8 { y = bounds.maxY - 8 - size.height }
            }
            // A highlight's capsule would cover the line under it, the next one to highlight.
            if selectsTextHighlight,
               let clear = Self.top(of: size, at: x, beside: selection, clearOf: canvas.textLineFrames, within: 8...(bounds.maxY - 8)) {
                y = clear
            }
            frame = CGRect(x: x, y: y, width: size.width, height: size.height)
        } else {
            frame = CGRect(x: Self.railInset, y: bounds.maxY - 12 - size.height, width: size.width, height: size.height)
        }
        frame = frame.integral
        let anchorChanged = capsuleAnchor != anchorKey
        capsuleAnchor = anchorKey
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !visible {
            capsule.alphaValue = 0
            capsule.frame = frame
            return
        }
        if anchorChanged || capsule.alphaValue == 0 {
            capsule.frame = frame
            if reduceMotion {
                capsule.alphaValue = 1
            } else {
                capsule.alphaValue = 0
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Theme.Motion.fade
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    capsule.animator().alphaValue = 1
                }
            }
        } else {
            capsule.frame = frame
        }
    }
}

extension EditorContentView {
    /// The top of a capsule of `size` at `x` beside `selection` that covers none of `lines` (with 6 pt to
    /// spare): 10 pt below the selection, or past the lines under it to the first gap that holds it; or as
    /// much above, past the lines over it; whichever is nearer, below when they tie. Nil when neither fits
    /// within `limits`, the room for its top and bottom.
    static func top(of size: CGSize, at x: CGFloat, beside selection: CGRect, clearOf lines: [CGRect], within limits: ClosedRange<CGFloat>) -> CGFloat? {
        let spare: CGFloat = 6
        let inTheWay = lines.filter { $0.maxX > x && $0.minX < x + size.width }
        func covered(at top: CGFloat) -> [CGRect] {
            inTheWay.filter { $0.maxY + spare > top && $0.minY - spare < top + size.height }
        }
        var below: CGFloat?
        var top = selection.maxY + 10
        while top + size.height <= limits.upperBound {
            guard let lowest = covered(at: top).map(\.maxY).max() else {
                below = top
                break
            }
            top = lowest + spare
        }
        var above: CGFloat?
        top = selection.minY - 10 - size.height
        while top >= limits.lowerBound {
            guard let highest = covered(at: top).map(\.minY).min() else {
                above = top
                break
            }
            top = highest - spare - size.height
        }
        switch (below, above) {
        case let (below?, above?): return below - selection.maxY <= selection.minY - (above + size.height) ? below : above
        case let (below?, nil): return below
        case let (nil, above?): return above
        case (nil, nil): return nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        adjustments?.finish()
        adjustments = nil
    }
}
