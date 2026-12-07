import AppKit
import OMSCore

extension OverlayView {
    func handleShortcut(_ event: NSEvent) {
        if handlesKeyHelp(event) { return }
        let character = event.charactersIgnoringModifiers?.lowercased()
        if character == "h", purpose == .screenshot || purpose == .annotate || purpose == .record,
           let onToolbarVisibilityToggle,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            onToolbarVisibilityToggle()
            return
        }
        if chooseTimerShortcut(character, event: event) { return }
        if openWindowPicker(character, event: event) { return }
        if changeTolerance(character, event: event) { return }
        if handleNavigationKey(event) { return }
        handleCharacter(character, event: event)
    }

    private func openWindowPicker(_ character: String?, event: NSEvent) -> Bool {
        guard character == "w", event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
              !isDraggingSelection, purpose == .screenshot || purpose == .record else { return false }
        delegate?.overlayViewDidRequestWindowPicker(self)
        return true
    }

    private func chooseTimerShortcut(_ character: String?, event: NSEvent) -> Bool {
        guard selfTimerDelay != nil, !isDraggingSelection,
              event.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty,
              let character else { return false }
        if character == "d", !isAllInOne {
            if !event.isARepeat { chooseSelfTimerDelay(selfTimerBar.cycleNext()) }
            return true
        }
        guard let digit = Int(character), (1...9).contains(digit), let next = selfTimerBar.delay(atPresetIndex: digit - 1) else { return false }
        chooseSelfTimerDelay(next)
        return true
    }

    private func changeTolerance(_ character: String?, event: NSEvent) -> Bool {
        guard purpose == .measure, let measure,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let tolerance: MeasureTolerance? = switch character {
        case "t": measure.tolerance.next
        case "=", "+": measure.tolerance.increased
        case "-": measure.tolerance.decreased
        default: nil
        }
        guard let tolerance else { return false }
        delegate?.overlayView(self, didChangeTolerance: tolerance)
        return true
    }

    private func handleNavigationKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53:
            cancelFromKeyboard()
        case 51, 117:
            guard isDraggingSelection, mode == .area else { return false }
            delegate?.overlayViewDidResetDrag(self)
        case 49:
            guard !purpose.picksPixels else { return false }
            delegate?.overlayView(self, didPressSpace: event.isARepeat)
        case 123, 124, 125, 126:
            nudgeFromKeyboard(event)
        case 36, 76:
            confirmSelection(with: event)
        case 48:
            return handleTab(event)
        default:
            return false
        }
        return true
    }

    private func cancelFromKeyboard() {
        if purpose == .measure, isDraggingMeasureBox {
            measure?.cancelBox()
            setAccessibilityValue(measure?.accessibilityValue)
            return
        }
        delegate?.overlayViewDidCancel(self)
    }

    private func nudgeFromKeyboard(_ event: NSEvent) {
        // While picking a color or measuring, the arrows move the crosshair a pixel at a time, ten with Shift; so
        // they do while choosing an area (before a drag, the crosshair; during one, the corner being dragged), but
        // not when choosing a window, which has no crosshair.
        guard purpose.picksPixels || mode == .area else { return super.keyDown(with: event) }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let direction: CGVector = switch event.keyCode {
        case 123: CGVector(dx: -1, dy: 0)
        case 124: CGVector(dx: 1, dy: 0)
        case 125: CGVector(dx: 0, dy: 1)
        default: CGVector(dx: 0, dy: -1)
        }
        let pixels = CGVector(dx: direction.dx * step, dy: direction.dy * step)
        if let next = measure?.nudgeKeyboardBox(by: pixels) {
            delegate?.overlayView(self, didMovePointerTo: global(next))
            announceValue()
        } else {
            delegate?.overlayView(self, didNudge: pixels)
        }
    }

    private func handleTab(_ event: NSEvent) -> Bool {
        let backward = event.modifierFlags.contains(.shift)
        if purpose == .color {
            cycleColorFormat(backward: backward)
        } else if purpose == .measure {
            _ = toggleRulerUnit()
        } else if canCycleWindow {
            cycleWindow(backward: backward)
        } else if mode == .area, isAllInOne, !isDraggingSelection {
            if delegate?.overlayView(self, cycleAutomaticWindowBackward: backward) != true { super.keyDown(with: event) }
        } else if mode == .area, purpose.opensSizeControl(allInOne: isAllInOne) {
            delegate?.overlayViewDidRequestSizing(self)
        } else {
            return false
        }
        return true
    }

    private var canCycleWindow: Bool { mode == .window && !windows.isEmpty }

    private func toggleRulerUnit() -> Bool {
        guard let measure else { return false }
        delegate?.overlayView(self, didChangeUnit: measure.unit.toggled)
        return true
    }

    private func cycleColorFormat(backward: Bool) {
        let all = ColorFormat.allCases
        guard let index = all.firstIndex(of: colorFormat) else { return }
        let step = backward ? -1 : 1
        delegate?.overlayView(self, didChangeColorFormat: all[(index + step + all.count) % all.count])
    }

    private func handleCharacter(_ character: String?, event: NSEvent) {
        if canCycleWindow, character == "[" || character == "]",
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            cycleWindow(backward: character == "[")
            return
        }
        if handleMeasureCharacter(character, event: event) { return }
        if isAllInOne, !event.modifierFlags.contains(.command), let choice = character.flatMap(AllInOneBar.Choice.init(key:)) {
            if choice != .area || !event.isARepeat { toolbarChose(choice) }
            return
        }
        handleAreaCharacter(character, event: event)
    }

    private func handleMeasureCharacter(_ character: String?, event: NSEvent) -> Bool {
        guard purpose == .measure else { return false }
        if character == "u" { return toggleRulerUnit() }
        guard character == "f", event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        if let imprint = measure?.imprint { delegate?.overlayView(self, didCaptureMeasurement: imprint.measurement, of: imprint.frame) }
        return true
    }

    private func handleAreaCharacter(_ character: String?, event: NSEvent) {
        guard !event.modifierFlags.contains(.command), mode == .area else { return super.keyDown(with: event) }
        if character == "l", !isDraggingSelection, purpose.recallsLastArea {
            delegate?.overlayViewDidRequestLastArea(self)
        } else if character == "c", purpose.picksColorWithC, let pointer = currentPointer, frame() != nil {
            delegate?.overlayView(self, didPickColorAt: global(pointer), modifiers: event.modifierFlags.intersection(.option), keyboard: true)
        } else {
            super.keyDown(with: event)
        }
    }
}
