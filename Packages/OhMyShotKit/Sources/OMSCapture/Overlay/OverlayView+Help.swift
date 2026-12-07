import AppKit
import OMSCore
import OMSDesign

extension OverlayView {
    /// The keys of what is being chosen, for VoiceOver's help and for ? to show: the purpose's while an area is chosen, and
    /// while pointing at a window, the window controls.
    func updateHelp() {
        var help = selectionHelp
        if isAllInOne, mode == .area {
            let selectionKeys = toolbar.areaOnly
                ? String(localized: "Area only. Press Space or click Auto for automatic selection.", bundle: .module)
                : String(localized: "Press Space or A for area only. Use Tab to cycle windows and Return to choose.", bundle: .module)
            help = Sentences.joined(help, selectionKeys)
        }
        if supportsKeyboardFraming { help = keyboardFramingHelp(after: help) }
        if offersToolbar { help = Sentences.joined(help, String(localized: "Press H to hide or show the toolbar.", bundle: .module)) }
        if selfTimerDelay != nil {
            help = Sentences.joined(help, String(localized: "Press D or 1–5 to change the Self-Timer delay for this capture.", bundle: .module))
        }
        setAccessibilityHelp(help)
    }

    private var selectionHelp: String {
        if mode == .window {
            return String(localized: "Click a window to choose it, or press Tab to go through the windows and Return to choose one. Press Space to drag over an area instead. Press Escape to cancel.", bundle: .module)
        }
        let help = areaSelectionHelp
        guard snapsToText else { return help }
        return Sentences.joined(help, String(localized: "The selection’s edges snap to text; hold Command to place them freely.", bundle: .module))
    }

    private func keyboardFramingHelp(after help: String) -> String {
        let help = Sentences.joined(help, String(localized: "Use the arrow keys to move to the first corner, then press Shift-Return to set it. Use the arrows to extend the other corner one pixel, ten with Shift, then press Return to confirm.", bundle: .module))
        guard purpose == .measure else { return help }
        return Sentences.joined(help, String(localized: "Option-Return keeps the box exactly as drawn. Return again copies the measurement and closes.", bundle: .module))
    }

    private var areaSelectionHelp: String {
        switch purpose {
        case .text: String(localized: "Drag over text to copy it. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .annotate: String(localized: "Drag over an area to mark it up. The arrow keys move the corner a pixel, ten with Shift. Hold Shift to keep its shape. Press Tab to type a size, or Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .screenshot where isAllInOne: String(localized: "Drag to select an area. In Auto, you can also click a window. Press W to choose a window, F to capture the whole screen, E to mark up, O to copy text, T to translate, S for a scrolling capture, R to record, D for a self-timer, I to pick a color, or M to measure. Press Escape to cancel.", bundle: .module)
        case .screenshot: String(localized: "Drag to capture an area. The arrow keys move the corner a pixel, ten with Shift. Hold Shift to keep its shape. Press Tab to type a size, or Space to capture a window instead. Press Escape to cancel.", bundle: .module)
        case .color: String(localized: "Click or press Return to copy the color under the crosshair; with Option, see it in every notation. Press Tab to switch notations. The arrow keys move the crosshair a pixel, ten with Shift. Press Escape to cancel.", bundle: .module)
        case .measure: String(localized: "Point at something to measure it, or drag a box around it. Click inside the selected box to take a screenshot. Command-C copies the measurement, Return copies it and closes, F captures the screen with the measurement on it, and Tab switches between points and pixels. T cycles edge tolerance; plus and minus adjust it. The arrow keys move a pixel. Press Escape to cancel.", bundle: .module)
        case .record: String(localized: "Drag over an area to record it, or click to record the whole screen. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        case .scroll: String(localized: "Drag over the part that scrolls to capture all of it as one long picture. Press Space to choose a window instead. Press Escape to cancel.", bundle: .module)
        }
    }

    /// The keys of the overlay's purpose, as its VoiceOver help says them.
    var keyHelp: String { accessibilityHelp() ?? "" }

    /// Whether the keys show on this display.
    var showsKeys: Bool { !keyList.layer.isHidden }

    /// What the keys show, a sentence a line, for tests.
    var debugKeys: String { keyList.text }

    /// Shows `help`'s keys a sentence a line in a reading capsule near this display's edge (`keysFrame`), over everything
    /// the overlay shows; it is part of the overlay, so it is never in a capture.
    func showKeys(_ help: String) {
        let lines = Sentences.split(help)
        guard !lines.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        withoutAnimation {
            keyList.maximumTextWidth = max(bounds.width - 2 * Self.keysInset - 22, 160)
            keyList.text = lines.joined(separator: "\n")
            let avoidingBar = visibleOverlayControls.reduce(nil as CGRect?) { area, rect in area.map { $0.union(rect) } ?? rect }
            keyList.layer.frame = Self.keysFrame(
                size: keyList.layer.bounds.size, pointer: display.frame.contains(mouse) ? local(mouse) : currentPointer, in: bounds,
                avoiding: avoidingBar
            )
            keyList.layer.isHidden = false
        }
        VoiceOver.announce(help, from: self)
    }

    func handlesKeyHelp(_ event: NSEvent) -> Bool {
        // ? shows the keys of what is being chosen by the display's edge; Escape, or any other key, puts them away, and
        // Escape does nothing more then.
        if event.charactersIgnoringModifiers == "?", event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            delegate?.overlayViewDidToggleKeys(self)
            return true
        }
        return delegate?.overlayViewDidPutKeysAway(self) == true && event.keyCode == 53
    }

    /// Shows `help`'s keys, or puts them away when they show.
    func toggleKeys(_ help: String) {
        if !putKeysAway() { showKeys(help) }
    }

    /// Puts the keys away; true when they showed.
    @discardableResult
    func putKeysAway() -> Bool {
        guard showsKeys else { return false }
        withoutAnimation { keyList.layer.isHidden = true }
        return true
    }

    var visibleOverlayControls: [CGRect] {
        [
            (!toolbar.isHidden && toolbar.alphaValue > 0) ? toolbar.frame : nil,
            (!selfTimerBar.isHidden && selfTimerBar.alphaValue > 0) ? selfTimerBar.frame : nil,
            !hintPill.layer.isHidden ? hintPill.layer.frame : nil,
        ].compactMap(\.self)
    }

    /// Where the keys go (y up, as this view lays out): centered across `bounds`, `keysInset` in from its top or bottom
    /// edge, whichever is further from `pointer` (the bottom without one), so they never cover what it points at; at the
    /// bottom, 12 pt over `bar` when it shows. Kept 6 pt inside, as every reading is.
    static func keysFrame(size: CGSize, pointer: CGPoint?, in bounds: CGRect, avoiding bar: CGRect?) -> CGRect {
        let bottom = max(bounds.minY + keysInset, (bar?.maxY ?? -.greatestFiniteMagnitude) + 12)
        let top = bounds.maxY - keysInset - size.height
        let pointsLow = pointer.map { $0.y < bounds.midY } ?? false
        let y = pointsLow ? top : bottom
        let room = bounds.insetBy(dx: 6, dy: 6)
        return CGRect(
            x: min(max(bounds.midX - size.width / 2, room.minX), room.maxX - size.width),
            y: min(max(y, room.minY), room.maxY - size.height), width: size.width, height: size.height
        )
    }

    /// Tells VoiceOver what the crosshair is on now (the color, or the measurement), for keys that move it
    /// or change the reading; the pointer's own moves only update the value.
    func announceValue() {
        if supportsKeyboardFraming, purpose != .measure, !isDraggingSelection, let pointer = currentPointer {
            let pixel = pixelCoordinate(at: pointer)
            setAccessibilityValue(String(localized: "Crosshair at \(pixel.x), \(pixel.y) pixels from the top left.", bundle: .module))
        }
        guard let value = accessibilityValue() as? String, !value.isEmpty else { return }
        VoiceOver.announce(value, from: self, priority: .medium)
    }

    /// Shows a compact, non-intrusive shortcut hint capsule at bottom-center in Pick Color and Window modes, and,
    /// before an area is chosen, for the purposes nothing else names (`OverlayController.Purpose.hintName`);
    /// hidden while dragging, annotating, or when the pointer is on another display.
    func updateHintPill() {
        guard let text = pointerHint else {
            hintPill.layer.isHidden = true
            return
        }
        hintPill.text = text
        let pillSize = hintPill.layer.bounds.size
        let toolbarVisible = !toolbar.isHidden && toolbar.alphaValue > 0
        let selfTimerVisible = !selfTimerBar.isHidden && selfTimerBar.alphaValue > 0
        var y = hintOriginY(for: pillSize, toolbarVisible: toolbarVisible, timerVisible: selfTimerVisible)
        let maxX = max(6, bounds.maxX - pillSize.width - 6)
        let maxY = max(6, bounds.maxY - pillSize.height - 6)
        let x = min(max((bounds.width - pillSize.width) / 2, 6), maxX)
        y = min(max(y, 6), maxY)
        if selfTimerVisible,
           CGRect(x: x, y: y, width: pillSize.width, height: pillSize.height).intersects(selfTimerBar.frame.insetBy(dx: -4, dy: -4)) {
            y = min(selfTimerBar.frame.maxY + 8, maxY)
        }
        hintPill.layer.frame.origin = CGPoint(x: x, y: y)
        hintPill.layer.isHidden = false
    }

    private var pointerHint: String? {
        guard !isAnnotating, !isDraggingSelection, currentPointer != nil else { return nil }
        if mode == .window {
            if purpose.takesPicture && purpose.choosesSeveralWindows {
                return String(localized: "Scroll Element · Tab Cycle · ⇧ Click Multi-select", bundle: .module)
            }
            return purpose.choosesSeveralWindows ? String(localized: "Tab Cycle · ⇧ Click Multi-select", bundle: .module) : String(localized: "Tab Cycle", bundle: .module)
        }
        if purpose == .color { return String(localized: "⌥ Click for details · Tab Format", bundle: .module) }
        guard selection.rect == nil, let name = purpose.hintName else { return nil }
        return String(localized: "\(name) · ? Keys · Esc Cancel", bundle: .module)
    }

    private func hintOriginY(for pillSize: CGSize, toolbarVisible: Bool, timerVisible: Bool) -> CGFloat {
        if toolbarVisible {
            let below = toolbar.frame.minY - pillSize.height - 8
            if below >= 6 { return below }
            return timerVisible ? max(toolbar.frame.maxY, selfTimerBar.frame.maxY) + 8 : toolbar.frame.maxY + 8
        }
        guard timerVisible else { return 18 }
        let below = selfTimerBar.frame.minY - pillSize.height - 8
        return below >= 6 ? below : selfTimerBar.frame.maxY + 8
    }
}
