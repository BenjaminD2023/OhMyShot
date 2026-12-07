import AppKit
import OMSCapture
import OMSCore

extension CaptureCoordinator {
    func rememberedAllInOneArea(for captureOptions: ResolvedCaptureOptions?) -> CGRect? {
        guard captureOptions?.selection.fixedPixelSize == nil,
              settings.allInOneRemembersArea,
              let saved = settings.allInOneArea,
              let pointerDisplay = displays.layout.pointerDisplay,
              saved.displayID == pointerDisplay.id,
              let rect = saved.area(in: displays.layout),
              !rect.intersection(pointerDisplay.frame).isEmpty else {
            return nil
        }
        return rect
    }

    func handleAllInOneOverlayOutcome(
        _ outcome: OverlayController.Outcome, scrollingWindowID: CGWindowID?, context: OverlayCaptureContext,
        desktopHide: TemporaryDesktopHide?
    ) {
        switch outcome {
        case .allInOne(let choice, let rect, let display, let frozen):
            handleAllInOne(
                choice, windows: [], area: rect, display: display, frozen: frozen,
                windowID: scrollingWindowID, context: context, desktopHide: desktopHide
            )
        case .allInOneWindows(let choice, let targets, let rect, let display, let frozen):
            handleAllInOne(
                choice, windows: targets, area: rect, display: display, frozen: frozen,
                windowID: scrollingWindowID, context: context, desktopHide: desktopHide
            )
        default:
            desktopHide?.release()
            handleAllInOneDirectOutcome(outcome, context: context)
        }
    }

    private func handleAllInOneDirectOutcome(_ outcome: OverlayController.Outcome, context: OverlayCaptureContext) {
        if captureWindowOutcome(outcome, context: context, desktopHide: nil) { return }
        switch outcome {
        case .allInOneWindowSnapshots:
            handleAllInOneWindowSnapshots(outcome, context: context)
        case .record(let target, let display, let choices):
            finishAllInOneRecord(target, on: display, choices: choices, app: context.app)
        case .color(let color, let point, _, let modifiers, let keyboard):
            onColor?(color, point, modifiers, keyboard)
        case .cancelled:
            if overlay.didSetUpRecording { recordingSetupCancelled?() }
        case .region, .annotated, .scroll, .allInOne, .allInOneWindows, .window, .windows:
            break
        }
    }

    private func finishAllInOneRecord(
        _ target: RecordingTarget, on display: DisplayInfo, choices: RecordingChoices, app: String?
    ) {
        var appName = app
        if case .area(let rect) = target {
            remember(rect, on: display)
            appName = overlay.window(framing: rect)?.ownerName ?? app
        }
        onRecord?(target, display, choices, appName)
    }

    private func handleAllInOne(
        _ choice: AllInOneChoice, windows: [WindowTarget], area: CGRect, display: DisplayInfo, frozen: CapturedFrame?,
        windowID: CGWindowID?, context: OverlayCaptureContext, desktopHide: TemporaryDesktopHide?
    ) {
        remember(area, on: display)
        switch choice {
        case .screenshot(let action):
            takeAllInOneScreenshot(action, windows: windows, area: area, display: display, frozen: frozen,
                                   context: context, desktopHide: desktopHide)
        case .text:
            desktopHide?.release()
            readAllInOneText(windows: windows, area: area, frozen: frozen, context: context)
        case .translate:
            desktopHide?.release()
            translateAllInOne(windows: windows, area: area, frozen: frozen, context: context)
        case .selfTimer(let delay):
            desktopHide?.release()
            startAllInOneSelfTimer(delay: delay, windows: windows, area: area, context: context)
        case .scroll:
            desktopHide?.release()
            startAllInOneScroll(area, windowID: windowID, context: context)
        case .record, .markUp, .color:
            desktopHide?.release()
        }
    }

    private func takeAllInOneScreenshot(
        _ action: CaptureAction?, windows: [WindowTarget], area: CGRect, display: DisplayInfo, frozen: CapturedFrame?,
        context: OverlayCaptureContext, desktopHide: TemporaryDesktopHide?
    ) {
        previousArea = area
        var followUp = context.followUp
        followUp.action = action
        if !windows.isEmpty {
            desktopHide?.release()
            captureAllInOneWindows(windows, display: display, copiesToClipboard: context.copiesToClipboard, followUp: followUp)
            return
        }
        if let frozen {
            desktopHide?.release()
            runCaptureTask(for: followUp) { [self, followUp] in
                await deliver(
                    frozen, appName: context.app, windowTitle: context.title, copiesToClipboard: context.copiesToClipboard, area: area,
                    followUp: followUp
                )
            }
        } else {
            let transientSnapshots = overlay.transientCaptureSnapshots
            runCaptureTask(for: followUp, desktopHide: desktopHide) { [self, followUp] in
                await captureArea(
                    area, appName: context.app, windowTitle: context.title, copiesToClipboard: context.copiesToClipboard,
                    followUp: followUp, transientSnapshots: transientSnapshots, desktopHide: desktopHide
                )
            }
        }
    }

    private func captureAllInOneWindows(_ windows: [WindowTarget], display: DisplayInfo, copiesToClipboard: Bool, followUp: CaptureFollowUp) {
        runCaptureTask(for: followUp) { [self] in
            if windows.count == 1 {
                await captureWindow(windows[0], copiesToClipboard: copiesToClipboard, followUp: followUp, clipTo: display)
            } else {
                await captureWindows(windows, copiesToClipboard: copiesToClipboard, followUp: followUp)
            }
        }
    }

    private func readAllInOneText(windows: [WindowTarget], area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if windows.isEmpty {
            return readAllInOneArea(area, frozen: frozen, context: context)
        }
        if let frozen, let allInOneTextWithPolicy {
            allInOneTextWithPolicy(area, frozen, windows, context.copiesToClipboard, context.allowsCloud)
            return
        }
        if let onCaptureWindowsTextWithPolicy {
            onCaptureWindowsTextWithPolicy(windows, context.copiesToClipboard, context.allowsCloud)
        } else if context.allowsCloud, let onCaptureWindowsText {
            onCaptureWindowsText(windows, context.copiesToClipboard)
        } else {
            reportCaptureFailure()
        }
    }

    private func readAllInOneArea(_ area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if let allInOneTextWithPolicy {
            allInOneTextWithPolicy(area, frozen, [], context.copiesToClipboard, context.allowsCloud)
        } else if context.allowsCloud, let allInOneText {
            allInOneText(area, frozen, [])
        }
        else { reportCaptureFailure() }
    }

    private func translateAllInOne(windows: [WindowTarget], area: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext) {
        if windows.isEmpty {
            if let allInOneTranslateWithPolicy {
                allInOneTranslateWithPolicy(area, frozen, [], context.allowsCloud)
            } else {
                reportCaptureFailure()
            }
            return
        }
        if let frozen, let allInOneTranslateWithPolicy {
            allInOneTranslateWithPolicy(area, frozen, windows, context.allowsCloud)
            return
        }
        if let onTranslateWindowsWithPolicy {
            onTranslateWindowsWithPolicy(windows, context.allowsCloud)
        } else {
            reportCaptureFailure()
        }
    }

    private func startAllInOneSelfTimer(delay: Int?, windows: [WindowTarget], area: CGRect, context: OverlayCaptureContext) {
        let effective = effectiveOptions(context.followUp.options)
        let seconds = max(delay ?? effective.selfTimerDelay, 1)
        let target: SelfTimerTarget
        if windows.isEmpty {
            noteLastArea(area)
            target = .area(area)
        } else if windows.count == 1 {
            target = .window(windows[0], [])
        } else {
            target = .windows(windows, [])
        }
        countDown(to: target, seconds: seconds, copiesToClipboard: context.copiesToClipboard, followUp: context.followUp)
    }

    private func startAllInOneScroll(_ area: CGRect, windowID: CGWindowID?, context: OverlayCaptureContext) {
        let options = context.followUp.options
        let needsOptions = context.copiesToClipboard || options != nil || allInOneScroll == nil
        if let allInOneScrollWithOptions, needsOptions {
            allInOneScrollWithOptions(area, windowID, options, context.copiesToClipboard)
        } else if let allInOneScroll, options == nil { allInOneScroll(area) }
        else { reportCaptureFailure() }
    }

    /// Keeps All-In-One's area for next time, while Settings say to; the whole display is no area to keep.
    func remember(_ area: CGRect, on display: DisplayInfo) {
        guard settings.allInOneRemembersArea, area != display.frame else { return }
        settings.allInOneArea = RememberedArea(area: area, on: display)
    }
}
