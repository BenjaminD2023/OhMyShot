import AppKit
import OMSCore
import OMSDesign

extension OverlayView {
    var supportsKeyboardFraming: Bool {
        mode == .area && purpose.supportsKeyboardFraming(allInOneAreaOnly: isAllInOne && toolbar.areaOnly)
    }

    var isKeyboardFraming: Bool {
        (isDraggingSelection && selection.usesKeyboard) || measure?.isKeyboardFraming == true
    }

    var keyboardAreaReading: String {
        let size = selection.pixelSize
        return String(localized: "\(size.width) by \(size.height) pixels", bundle: .module)
    }

    func confirmSelection(with event: NSEvent) {
        if handleKeyboardFrameReturn(event) { return }
        if confirmAutomaticSelection(with: event.modifierFlags) { return }
        if confirmWindowSelection(with: event.modifierFlags) { return }
        confirmReading(with: event)
    }

    private func confirmReading(with event: NSEvent) {
        switch purpose {
        case .color:
            if let pointer = currentPointer { delegate?.overlayView(self, didPickColorAt: global(pointer), modifiers: event.modifierFlags, keyboard: true) }
        case .measure:
            if !event.isARepeat, let text = measure?.measurement { delegate?.overlayView(self, didCopyMeasurement: text, ending: true) }
        case .screenshot, .text, .annotate, .record, .scroll:
            super.keyDown(with: event)
        }
    }

    private func handleKeyboardFrameReturn(_ event: NSEvent) -> Bool {
        guard supportsKeyboardFraming else { return false }
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        if isKeyboardFraming {
            confirmKeyboardFrame(with: event, modifiers: modifiers)
            return true
        }
        guard modifiers == .shift, !isDraggingSelection, !isDraggingMeasureBox else { return false }
        guard !event.isARepeat else { return true }
        let corner = currentPointer ?? CGPoint(x: bounds.midX, y: bounds.midY)
        if let measure {
            measure.beginBox(at: corner, usingKeyboard: true)
        } else {
            delegate?.overlayView(self, didAnchorKeyboardAt: global(corner))
        }
        VoiceOver.announce(String(localized: "First corner set. Use the arrows to extend the other corner, then press Return.", bundle: .module), from: self)
        return true
    }

    private func confirmKeyboardFrame(with event: NSEvent, modifiers: NSEvent.ModifierFlags) {
        guard !event.isARepeat, modifiers != .shift else { return }
        guard modifiers.isEmpty || modifiers == .option else { return super.keyDown(with: event) }
        if let measure {
            if measure.hasBoxArea { finishMeasureBox(with: modifiers) }
            else { announceMissingCorner() }
            return
        }
        guard let rect = selection.rect, !selection.isTooSmall else { return announceMissingCorner() }
        let minimum = delegate?.minimumKeyboardAreaSide(for: self) ?? 0
        guard min(rect.width, rect.height) >= minimum else {
            showMinimumSize(minimum, under: rect)
            return
        }
        delegate?.overlayView(self, didReleaseWith: modifiers)
    }

    private func showMinimumSize(_ minimum: CGFloat, under rect: CGRect) {
        let pixels = Int((minimum * selection.pixelsPerPoint).rounded(.up))
        let message = String(localized: "Make both sides at least \(pixels) pixels long, then press Return.", bundle: .module)
        withoutAnimation {
            sizePill.maximumTextWidth = max(bounds.width - 34, 1)
            sizePill.text = message
            positionSizePill(under: local(rect))
        }
        setAccessibilityValue(message)
        VoiceOver.announce(message, from: self)
    }

    private func announceMissingCorner() {
        VoiceOver.announce(String(localized: "Move the other corner until the area has both width and height.", bundle: .module), from: self)
    }

    private func confirmAutomaticSelection(with modifiers: NSEvent.ModifierFlags) -> Bool {
        guard mode == .area, isAllInOne, !isDraggingSelection else { return false }
        if purpose == .screenshot, !selectedWindows.isEmpty {
            delegate?.overlayView(self, didSelectWindows: selectedWindows, modifiers: modifiers.subtracting(.shift))
            return true
        }
        return delegate?.overlayView(self, confirmAutomaticWindowWith: modifiers) == true
    }

    private func confirmWindowSelection(with modifiers: NSEvent.ModifierFlags) -> Bool {
        guard mode == .window else { return false }
        if selectedWindows.count == 1 {
            delegate?.overlayView(self, didSelectWindow: selectedWindows[0], modifiers: modifiers)
        } else if !selectedWindows.isEmpty {
            delegate?.overlayView(self, didSelectWindows: selectedWindows, modifiers: modifiers)
        } else if let element = pickedElement {
            delegate?.overlayView(self, didSelectElement: element.frame, modifiers: modifiers)
        } else if let hoveredWindow {
            delegate?.overlayView(self, didSelectWindow: hoveredWindow, modifiers: modifiers)
        } else {
            return false
        }
        return true
    }
}
