import AppKit
import OMSCore
import OSLog

extension OverlayController {
    /// Frames All-In-One's area on its display with the bar of every way to take it, as a scrolling capture's area is
    /// framed. `sizing` is Capture Area's (or Annotate Area's) own frame, opened with Tab: the same frame with only
    /// Capture, the size, and the shape on its bar, keeping `ratio`. False, and nothing framed, when too little of the
    /// area is on the display.
    @discardableResult
    func startAllInOneSetup(
        on display: DisplayInfo, area: CGRect, sizing: Bool = false, ratio: AspectRatio? = nil, targets: [WindowTarget] = [], restoring: Bool = false
    ) -> Bool {
        let fitted = restoring
            ? AreaFrame.fitted(area, in: display.frame, minimum: 1 / display.pixelsPerPoint, pixelsPerPoint: display.pixelsPerPoint)
            : setupArea(area, on: display)
        guard let entry = entries[display.id], var area = fitted else { return false }
        if restoring, let ratio = options.overrides.lockedAspectRatio {
            area = AreaFrame.framed(area, on: display, keeping: ratio, cropping: true)
            guard !area.isEmpty else { return false }
        }
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = targets
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        keepOnly(entry)
        let setup = AllInOneSetupView(
            display: display, area: area, offersUpload: (options.allInOne?.offersUpload ?? false) && !sizing,
            showsCopy: options.allInOne?.showsCopy ?? true, kind: sizing ? .sizing : .allInOne,
            ratio: (sizing ? ratio : nil) ?? options.overrides.lockedAspectRatio, windowFrames: targets.map(\.frame),
            toolbarHidden: toolbarHiddenByUser, annotates: sizing && purpose == .annotate,
            defaultSelfTimerDelay: options.allInOne?.selfTimerDelay ?? 5
        )
        setup.onShapeKept = { [weak self] shape in self?.keepShapeIfUnlocked(shape) }
        setup.onAreaAdjusted = { [weak self, weak setup] _ in
            self?.allInOneCaptureWindows = []
            self?.framed = nil
            self?.clearAllInOneSetupSnapshots()
            if let setup { self?.updateSecondaryWindowOutlines([], excluding: setup.display.id) }
            setup?.setWindowSnapshotStatus(nil)
        }
        setup.codeFinder = codes
        setup.edgeTolerance = measureTolerance
        if !sizing { configureReturnToSelection(for: setup, on: display) }
        configureSelectionAction(for: setup, on: display, sizing: sizing)
        host(setup, in: entry)
        prepareAllInOneSetupSnapshots(setup, targets: targets)
        return true
    }

    func configureReturnToSelection(for setup: AllInOneSetupView, on display: DisplayInfo) {
        setup.onReturnToSelection = { [weak self, weak setup] target in
            guard let self else { return }
            setup?.removeFromSuperview()
            self.setup = nil
            allInOneCaptureWindows = []
            framed = nil
            clearAllInOneSetupSnapshots()
            switch target {
            case .area:
                returnToAllInOneSelection(mode: .area, from: display)
            case .window:
                returnToAllInOneSelection(mode: .window, from: display)
            case .windowPicker:
                showWindowPicker(on: display, returningTo: .area)
            }
        }
    }

    func configureSelectionAction(for setup: AllInOneSetupView, on display: DisplayInfo, sizing: Bool) {
        setup.onChoose = { [weak self, weak setup] choice, area, wholeDisplay in
            guard let self else { return }
            guard prepareAllInOneChoice(choice, wholeDisplay: wholeDisplay) else { return }
            if sizing {
                // Taken as the drag would have taken it. In-place annotation hosts its interface in the overlay's view,
                // which the frame no longer covers.
                setup?.removeFromSuperview()
                select(area, startingOn: display, modifiers: [])
            } else if choice == .markUp {
                setup?.removeFromSuperview()
                self.setup = nil
                startAllInOneAnnotation(on: display, area: area)
            } else if choice == .color {
                turnToColor()
            } else if choice == .record {
                allInOneCaptureWindows = []
                clearAllInOneSetupSnapshots()
                setup?.removeFromSuperview()
                setUpRecording(on: display, target: area == display.frame ? .display : .area(area))
            } else if case .selfTimer(let seconds) = choice {
                endAllInOne(.selfTimer(seconds ?? currentSelfTimerDelay), area, on: display)
            } else {
                endAllInOne(choice, area, on: display)
            }
        }
    }

    private func prepareAllInOneChoice(_ choice: AllInOneChoice, wholeDisplay: Bool) -> Bool {
        guard wholeDisplay else {
            return setupForWindowSnapshotCapture(choice) != nil || validateLiveTargets(allInOneCaptureWindows)
        }
        framed = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        clearAllInOneSetupSnapshots()
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        return true
    }

    func selectAllInOne(_ rect: CGRect, on display: DisplayInfo, targets: [WindowTarget], scrollingWindowID: CGWindowID?) {
        switch allInOneMode {
        case .record?: setUpRecording(on: display, target: rect == display.frame ? .display : .area(rect))
        case .markUp?: startAllInOneAnnotation(on: display, area: rect)
        case .color?: turnToColor()
        case .selfTimer(let seconds)?:
            endAllInOne(
                .selfTimer(currentSelfTimerDelay ?? seconds), rect, on: display,
                windowID: scrollingWindowID ?? (targets.count == 1 ? targets[0].id : nil),
                targets: targets
            )
        case let mode?:
            endAllInOne(
                mode, rect, on: display,
                windowID: scrollingWindowID ?? (targets.count == 1 ? targets[0].id : nil),
                targets: targets
            )
        case nil: startAllInOneSetup(on: display, area: rect, targets: targets)
        }
    }

    /// Transitions an All-In-One area into in-place annotation over the overlay, freezing the display first if the
    /// session started live so marks always stay aligned with the pixels underneath.
    func startAllInOneAnnotation(on display: DisplayInfo, area: CGRect) {
        allInOneCaptureWindows = []
        clearAllInOneSetupSnapshots()
        updateSecondaryWindowOutlines([], excluding: display.id)
        guard let entry = entries[display.id] else { return }
        purpose = .annotate
        if entry.view.isFrozen, entry.view.frame() != nil {
            startAnnotating(on: display.id, area: area)
            return
        }
        // When running live (freezeScreen == false), capture a fresh display frame now so the frozen backdrop matches
        // what is on screen at the moment Mark Up is chosen.
        let currentSession = session
        let showsCursor = options.overrides.showsPointer ?? showsPointer
        Task { [weak self] in
            guard let self, self.isActive, self.session == currentSession else { return }
            if let fresh = try? await self.captureOverlayDisplay(display, showsCursor: showsCursor, includingOwnWindowID: nil) {
                guard self.isActive, self.session == currentSession else { return }
                entry.view.show(fresh, frozen: true)
                self.startAnnotating(on: display.id, area: area)
            } else if let existing = entry.view.frame() {
                entry.view.show(existing, frozen: true)
                self.startAnnotating(on: display.id, area: area)
            } else {
                self.startAnnotating(on: display.id, area: area)
            }
        }
    }

    /// Ends All-In-One with what to do with `area`: on a frozen screen, the area as it was frozen goes along.
    func endAllInOne(
        _ choice: AllInOneChoice, _ area: CGRect, on display: DisplayInfo,
        windowID: CGWindowID? = nil, targets explicitTargets: [WindowTarget]? = nil
    ) {
        let captureWindows = explicitTargets ?? allInOneCaptureWindows
        allInOneCaptureWindows = captureWindows
        let selectedID = windowID ?? (captureWindows.count == 1 ? captureWindows[0].id : nil)
        let scrollingWindowID = choice == .scroll ? selectedID : nil
        if let setup = setupForWindowSnapshotCapture(choice) {
            finishWindowSnapshotCapture(choice, area: area, display: display, setup: setup)
            return
        }
        if (choice == .text || choice == .translate), captureWindows.contains(where: { $0.isPopupMenu || $0.isFocusSensitive }) {
            captureAllInOneTextWithFocusSensitiveTargets(captureWindows, choice: choice, area: area, display: display)
            return
        }
        let frozen = holdsStill && !((choice == .text || choice == .translate) && !captureWindows.isEmpty) ? frozenArea(area, on: [display]) : nil
        Log.capture.notice("All-In-One \(String(describing: choice), privacy: .public) on \(NSStringFromRect(area), privacy: .public)")
        if captureWindows.isEmpty {
            end(.allInOne(choice, area, display: display, frozen: frozen), scrollingWindowID: scrollingWindowID)
        } else {
            end(.allInOneWindows(choice, captureWindows, area, display: display, frozen: frozen), scrollingWindowID: scrollingWindowID)
        }
    }
}
