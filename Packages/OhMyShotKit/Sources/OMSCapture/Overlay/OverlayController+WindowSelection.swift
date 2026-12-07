import AppKit
import OMSCore

extension OverlayController {
    static func framedWindow(_ framed: (window: WindowTarget, area: CGRect)?, matching area: CGRect) -> WindowTarget? {
        guard let framed, framed.area == area else { return nil }
        return framed.window
    }

    static func displayForSetup(targets: [WindowTarget], in layout: DisplayLayout) -> DisplayInfo? {
        layout.displays.max { first, second in
            func coveredArea(on display: DisplayInfo) -> CGFloat {
                targets.reduce(0) { total, target in
                    let part = target.frame.intersection(display.frame)
                    return total + (part.isNull ? 0 : part.width * part.height)
                }
            }
            return coveredArea(on: first) < coveredArea(on: second)
        }.flatMap { display in
            targets.contains { $0.frame.intersects(display.frame) } ? display : nil
        }
    }

    static func toggledWindow(_ target: WindowTarget, in selected: [WindowTarget]) -> [WindowTarget] {
        if let index = selected.firstIndex(of: target) {
            var selected = selected
            selected.remove(at: index)
            return selected
        }
        return selected + [target]
    }

    func validateLiveTargets(_ targets: [WindowTarget]) -> Bool {
        guard !holdsStill, !targets.isEmpty else { return true }
        let visible = windowSnapshot(currentLayout, windowsExcluded)
        guard targets.allSatisfy({ target in
            if purpose == .screenshot, allInOneMode != .record, allInOneMode != .scroll,
               target.isFocusSensitive, pregrabbedWindow(for: target) != nil { return true }
            return visible.contains { current in
                guard current.id == target.id, target.pid == nil || current.pid == target.pid else { return false }
                return current.frame == target.frame || (target.isOnScreenPopup && current.frame.insetBy(dx: -1, dy: -1).contains(target.frame))
            }
        }) else {
            previousApp = nil
            cancel()
            return false
        }
        return true
    }

    private var framesScreenshotWindows: Bool {
        isAllInOne && allInOneMode == nil && purpose == .screenshot
    }

    private func visibleArea(of rect: CGRect, on display: DisplayInfo) -> CGRect? {
        let area = rect.intersection(display.frame)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return nil }
        return area
    }

    func overlayView(_ view: OverlayView, didSelectWindow target: WindowTarget, modifiers: NSEvent.ModifierFlags) {
        guard validateLiveTargets([target]) else { return }
        let targetDisplay = target.display(in: currentLayout) ?? view.display
        if isAllInOne, let mode = allInOneMode {
            switch mode {
            case .record:
                guard !target.isOnScreenPopup else { return }
                setUpRecording(on: targetDisplay, target: .window(target))
            case .markUp:
                guard let area = visibleArea(of: target.frame, on: targetDisplay) else { return }
                startAllInOneAnnotation(on: targetDisplay, area: area)
            case .color:
                turnToColor()
            case .selfTimer(let seconds):
                finishVisibleWindows(.selfTimer(currentSelfTimerDelay ?? seconds), in: target.frame, on: targetDisplay, targets: [target], windowID: target.id)
            case .scroll, .text, .translate, .screenshot:
                finishVisibleWindows(mode, in: target.frame, on: targetDisplay, targets: [target], windowID: target.id)
            }
            return
        }
        switch purpose {
        case .record:
            startRecordingSetup(on: targetDisplay, target: .window(target))
        case .scroll:
            // A window's frame where it is on screen: its title bar and toolbar stay put, as a header does.
            startScrollingSetup(on: targetDisplay, area: target.frame, windowID: target.id)
        case .annotate:
            // A window is annotated where it is on the frozen screen.
            annotateVisibleWindow(target.frame, on: targetDisplay)
        case .screenshot, .text, .color, .measure:
            end(.window(target, modifiers: modifiers))
        }
    }

    func overlayView(_ view: OverlayView, didSelectWindows targets: [WindowTarget], modifiers: NSEvent.ModifierFlags) {
        guard let first = targets.first else { return }
        if targets.count == 1, !framesScreenshotWindows {
            overlayView(view, didSelectWindow: first, modifiers: modifiers)
            return
        }
        guard validateLiveTargets(targets) else { return }
        let unionFrame = targets.dropFirst().reduce(first.frame) { $0.union($1.frame) }
        if framesScreenshotWindows {
            frameWindows(targets, in: unionFrame)
            return
        }
        if isAllInOne, let mode = allInOneMode {
            let targetDisplay = Self.displayForSetup(targets: targets, in: currentLayout) ?? view.display
            switch mode {
            case .record: recordWindows(in: unionFrame, from: view.display, fallback: targetDisplay)
            case .markUp:
                guard let area = visibleArea(of: unionFrame, on: targetDisplay) else { return }
                startAllInOneAnnotation(on: targetDisplay, area: area)
            case .color:
                turnToColor()
            case .selfTimer(let seconds):
                finishVisibleWindows(.selfTimer(currentSelfTimerDelay ?? seconds), in: unionFrame, on: targetDisplay, targets: targets)
            case .scroll, .text, .translate, .screenshot:
                finishVisibleWindows(mode, in: unionFrame, on: targetDisplay, targets: targets)
            }
            return
        }
        if purpose == .annotate {
            let targetDisplay = Self.displayForSetup(targets: targets, in: currentLayout) ?? view.display
            annotateVisibleWindow(unionFrame, on: targetDisplay)
            return
        }
        end(.windows(targets, modifiers: modifiers))
    }

    private func frameWindows(_ targets: [WindowTarget], in unionFrame: CGRect) {
        guard let display = Self.displayForSetup(targets: targets, in: currentLayout) else { return }
        startAllInOneSetup(on: display, area: unionFrame.intersection(display.frame), targets: targets)
    }

    private func finishVisibleWindows(_ mode: AllInOneChoice, in rect: CGRect, on display: DisplayInfo,
                                      targets: [WindowTarget], windowID: CGWindowID? = nil) {
        guard let area = visibleArea(of: rect, on: display) else { return }
        endAllInOne(mode, area, on: display, windowID: windowID, targets: mode == .text ? targets : nil)
    }

    private func annotateVisibleWindow(_ rect: CGRect, on display: DisplayInfo) {
        guard let area = visibleArea(of: rect, on: display) else { return }
        startAnnotating(on: display.id, area: area)
    }

    private func recordWindows(in unionFrame: CGRect, from display: DisplayInfo, fallback: DisplayInfo) {
        let recordDisplay = AreaFrame.fitted(unionFrame, in: display.frame) != nil
            ? display
            : (startDisplay(of: unionFrame) ?? fallback)
        if let fitted = AreaFrame.fitted(unionFrame, in: recordDisplay.frame) {
            setUpRecording(on: recordDisplay, target: fitted == recordDisplay.frame ? .display : .area(fitted))
        } else {
            setUpRecording(on: recordDisplay, target: .display)
        }
    }

    func overlayView(_ view: OverlayView, cycleAutomaticWindowBackward backward: Bool) -> Bool {
        guard canSelectAutomaticWindow else { return false }
        let point = pointer ?? NSEvent.mouseLocation
        let candidates = hoverWindows.filter { AreaFrame.fitted($0.frame, in: view.display.frame) != nil }
        guard let target = WindowCatalog.cycledTarget(
            from: hovered?.window, at: point, in: candidates, backward: backward, hits: pointerHitsWindow
        ),
              let area = AreaFrame.fitted(target.frame, in: view.display.frame) else { return false }
        pointer = point
        pointerSelectionWasCycled = true
        hovered = HoveredWindow(window: target, area: area, display: view.display)
        showHover()
        view.announceValue()
        return true
    }

    func overlayView(_ view: OverlayView, confirmAutomaticWindowWith modifiers: NSEvent.ModifierFlags) -> Bool {
        guard canSelectAutomaticWindow, let hovered, hovered.display.id == view.display.id else { return false }
        frameWindow(hovered, modifiers: modifiers)
        return true
    }

    func overlayView(_ view: OverlayView, didCycleWindow target: WindowTarget?) {
        pointerSelectionWasCycled = true
        for entry in entries.values where entry.view !== view {
            entry.view.setHoveredWindow(target)
        }
        if let targetDisplay = target?.display(in: currentLayout), targetDisplay.id != view.display.id {
            giveKeyboard(to: targetDisplay)
        }
    }
}
