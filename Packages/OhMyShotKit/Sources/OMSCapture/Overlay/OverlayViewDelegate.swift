import AppKit
import OMSCore

protocol OverlayViewDelegate: AnyObject {
    /// A press in area mode, at a point in global space: a selection begins. The selection is the
    /// controller's, shared by every display, since a drag may carry it onto another one.
    func overlayView(_ view: OverlayView, didPressAt point: CGPoint)
    func overlayView(_ view: OverlayView, didAnchorKeyboardAt point: CGPoint)
    func minimumKeyboardAreaSide(for view: OverlayView) -> CGFloat
    /// The pointer dragged on, perhaps onto another display.
    func overlayView(_ view: OverlayView, didDragTo point: CGPoint, modifiers: NSEvent.ModifierFlags)
    /// The press ended; `modifiers` are the keys held then.
    func overlayView(_ view: OverlayView, didReleaseWith modifiers: NSEvent.ModifierFlags)
    /// Shift or Option changed; the key view hears it, wherever the drag is.
    func overlayView(_ view: OverlayView, didChangeModifiers modifiers: NSEvent.ModifierFlags)
    /// The pointer moved, wherever it is: the key panel hears every move, even over another display.
    func overlayView(_ view: OverlayView, didMovePointerTo point: CGPoint)
    /// Space went down: it moves a selection being dragged, or else switches modes.
    func overlayView(_ view: OverlayView, didPressSpace isRepeat: Bool)
    func overlayViewDidReleaseSpace(_ view: OverlayView)
    /// The whole display, chosen with the All-In-One bar.
    func overlayViewDidRequestDisplayCapture(_ view: OverlayView)
    func overlayView(_ view: OverlayView, didSelect rect: CGRect, modifiers: NSEvent.ModifierFlags)
    /// A part of a window chosen with the scroll wheel, in global points.
    func overlayView(_ view: OverlayView, didSelectElement rect: CGRect, modifiers: NSEvent.ModifierFlags)
    func overlayView(_ view: OverlayView, didSelectWindow target: WindowTarget, modifiers: NSEvent.ModifierFlags)
    func overlayView(_ view: OverlayView, didSelectWindows targets: [WindowTarget], modifiers: NSEvent.ModifierFlags)
    /// Multi-window selection changed on one display; the controller mirrors it across all displays.
    func overlayView(_ view: OverlayView, didChangeSelectedWindows targets: [WindowTarget])
    func pointerHitsWindow(_ target: WindowTarget, at point: CGPoint) -> Bool
    /// Keyboard cycling changed the hovered window; the controller mirrors it across all displays and moves focus.
    func overlayView(_ view: OverlayView, didCycleWindow target: WindowTarget?)
    func overlayView(_ view: OverlayView, cycleAutomaticWindowBackward backward: Bool) -> Bool
    func overlayView(_ view: OverlayView, confirmAutomaticWindowWith modifiers: NSEvent.ModifierFlags) -> Bool
    func overlayView(_ view: OverlayView, didSwitchTo mode: OverlayView.Mode)
    func overlayViewDidRequestAutomaticSelection(_ view: OverlayView)
    func overlayViewDidRequestWindowPicker(_ view: OverlayView)
    func overlayViewDidCancel(_ view: OverlayView)
    /// A color taken at a point in global space (a click, Return, or C), with the keys held then; `keyboard`
    /// says it was a key, so what follows can take the keyboard too.
    func overlayView(_ view: OverlayView, didPickColorAt point: CGPoint, modifiers: NSEvent.ModifierFlags, keyboard: Bool)
    func overlayView(_ view: OverlayView, copyColorAt point: CGPoint) -> Bool

    /// Tab cycled the color notation while picking a color.
    func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat)
    /// The arrow keys moved the crosshair by whole pixels, down positive: the corner being dragged, when an area is
    /// being dragged out.
    func overlayView(_ view: OverlayView, didNudge pixels: CGVector)
    /// Tab: the area being chosen (or one around the crosshair) is framed for a size typed and a shape kept.
    func overlayViewDidRequestSizing(_ view: OverlayView)
    /// L: recalls the last captured area, framed to adjust or take again.
    func overlayViewDidRequestLastArea(_ view: OverlayView)
    /// Backspace or right-click during a drag: resets the current drag back to the crosshair without closing the overlay.
    func overlayViewDidResetDrag(_ view: OverlayView)
    /// The ruler's measurement, to copy; `ending` closes the overlay after it (Return).
    func overlayView(_ view: OverlayView, didCopyMeasurement text: String, ending: Bool)
    /// F: the display's frozen frame, to keep as a capture with the ruler's measurement on it as marks.
    func overlayView(_ view: OverlayView, didCaptureMeasurement measurement: RulerMeasurement, of frame: CapturedFrame)
    func overlayView(_ view: OverlayView, didChangeUnit unit: MeasureUnit)
    func overlayView(_ view: OverlayView, didChangeTolerance tolerance: MeasureTolerance)
    /// All-In-One's bar or keys chose what the next area is for: its text, a scrolling capture, or a recording.
    func overlayView(_ view: OverlayView, didChooseMode choice: AllInOneChoice)
    /// All-In-One's Measure (M): the overlay turns into Measure, on the screen as it is held.
    func overlayViewDidRequestMeasure(_ view: OverlayView)
    /// All-In-One's Pick Color (I): the overlay turns into Pick Color, on the screen as it is held.
    func overlayViewDidRequestColor(_ view: OverlayView)
    /// The user switched the temporary Self-Timer delay from the overlay's delay bar or keyboard shortcuts.
    func overlayView(_ view: OverlayView, didChangeSelfTimerDelay seconds: Int)
    /// ?: the keys of the overlay's purpose show by the edge of the display under the pointer, or go when they show.
    func overlayViewDidToggleKeys(_ view: OverlayView)
    /// A key other than ?: the keys go wherever they show. True when they showed.
    func overlayViewDidPutKeysAway(_ view: OverlayView) -> Bool
}

extension OverlayViewDelegate {
    func overlayView(_ view: OverlayView, didAnchorKeyboardAt point: CGPoint) {}
    func minimumKeyboardAreaSide(for view: OverlayView) -> CGFloat { 0 }
    func overlayViewDidRequestDisplayCapture(_ view: OverlayView) {
        overlayView(view, didSelect: view.display.frame, modifiers: [])
    }
    func overlayView(_ view: OverlayView, didSelectElement rect: CGRect, modifiers: NSEvent.ModifierFlags) {
        overlayView(view, didSelect: rect, modifiers: modifiers)
    }
    func overlayView(_ view: OverlayView, didSelectWindows targets: [WindowTarget], modifiers: NSEvent.ModifierFlags) {
        if let first = targets.first {
            overlayView(view, didSelectWindow: first, modifiers: modifiers)
        }
    }
    func overlayView(_ view: OverlayView, didChangeSelectedWindows targets: [WindowTarget]) {}
    func pointerHitsWindow(_ target: WindowTarget, at point: CGPoint) -> Bool { target.frame.contains(point) }
    func overlayView(_ view: OverlayView, didCycleWindow target: WindowTarget?) {}
    func overlayView(_ view: OverlayView, cycleAutomaticWindowBackward backward: Bool) -> Bool { false }
    func overlayView(_ view: OverlayView, confirmAutomaticWindowWith modifiers: NSEvent.ModifierFlags) -> Bool { false }
    func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat) {}
    func overlayViewDidRequestAutomaticSelection(_ view: OverlayView) {}
    func overlayViewDidRequestWindowPicker(_ view: OverlayView) {}
    func overlayViewDidRequestColor(_ view: OverlayView) {}
    func overlayViewDidRequestLastArea(_ view: OverlayView) {}
    func overlayViewDidResetDrag(_ view: OverlayView) {}
    func overlayView(_ view: OverlayView, didChangeSelfTimerDelay seconds: Int) {}
    func overlayViewDidToggleKeys(_ view: OverlayView) { view.toggleKeys(view.keyHelp) }
    func overlayViewDidPutKeysAway(_ view: OverlayView) -> Bool { view.putKeysAway() }
}
