import AppKit
import Foundation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSDesign
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// Turns a capture request into a history item: shows the overlay, captures the chosen region or window,
/// encodes it off the main actor, keeps it in the history, copies it, and hands it to Quick Access.
/// Nothing is written to the Desktop unless the user saves or turns on saving after capture.
final class CaptureCoordinator {
    let settings: SettingsStore
    private let displays: DisplayTopology
    private let capturer: ScreenCapturer
    private let overlay: OverlayController
    private let history: HistoryStore
    /// Saves and copies screenshots in the format Settings choose.
    private let files: ScreenshotFiles
    /// Receives every finished capture, already in the history; the composition root decides whether
    /// it gets a Quick Access card.
    var onCaptured: ((QuickAccessItem) -> Void)?
    /// Every screenshot kept in the history, with a card or without one (pinned, opened in the editor, or with
    /// Quick Access off).
    var onKept: ((HistoryItem) -> Void)?
    /// A capture was kept and is to be uploaded: Settings says so, or its follow-up's action does. The default
    /// destination gets it. Not called, after Settings, for a pin or a capture opened in the editor, which are kept
    /// without a card.
    var uploadKept: ((HistoryItem) -> Void)?
    /// Opens a capture in the annotation editor: its record and its pixels per point.
    var openInEditor: ((HistoryItem, CGFloat) -> Void)?
    /// Opens a capture History couldn't take in the editor all the same: the picture as it was taken, its marks and
    /// background, its pixels per point, the name it was to have, History's record of it as it was taken when History took
    /// that much, and what adds it to History again and returns its record.
    var openNotKeptInEditor: ((CGImage, AnnotationDocument?, CGFloat, String, HistoryItem?, @escaping () throws -> HistoryItem) -> Void)?
    /// Saving after a capture failed: why, and the capture, to say it on its card when it has one; called once a card is up.
    var saveFailed: ((ExportFailure, UUID?) -> Void)?
    /// A color taken with C over the magnifier while capturing: where it was, and the keys held then.
    var onColor: ((ScreenColor, CGPoint, NSEvent.ModifierFlags, Bool) -> Void)?
    /// Receives a capture to pin where it was taken, with its record in the history and, when it was put on a background,
    /// the capture as kept (a PNG), which the pin over the area shows without it. Set by the composition root, which has
    /// the pins.
    var onPin: ((CapturedFrame, HistoryItem?, Data?) -> Void)?
    /// How Self-Timer is cancelled, told to VoiceOver when it starts: the keys of its shortcut, or nil
    /// when it has none and the menu bar is the way. Set by the composition root.
    var selfTimerKeys: (() -> String?)?
    /// Ephemeral desktop icon cover used when "Hide desktop icons while capturing" is turned on.
    var desktopIcons: DesktopCover?

    final class TemporaryDesktopHide {
        private weak var cover: DesktopCover?

        init(_ cover: DesktopCover) {
            self.cover = cover
            cover.beginTemporaryHide()
        }

        func release() {
            cover?.endTemporaryHide()
            cover = nil
        }

        isolated deinit {
            cover?.endTemporaryHide()
        }
    }

    /// Guards against overlapping overlay starts while awaiting an ephemeral desktop cover refresh.
    private var preparingOverlay = false

    /// Runs `action` synchronously when ephemeral desktop hiding is off, or after the cover has refreshed when on.
    private func runWithTemporaryDesktopCover(_ action: @escaping (TemporaryDesktopHide?) -> Void) {
        guard settings.hidesDesktopIconsWhileCapturing, let cover = desktopIcons else {
            action(nil)
            return
        }
        guard !preparingOverlay else {
            action(nil)
            return
        }
        preparingOverlay = true
        let token = TemporaryDesktopHide(cover)
        Task { [weak self] in
            await cover.waitForRefresh()
            self?.preparingOverlay = false
            action(token)
        }
    }

    /// Self-Timer's countdown, between choosing what to capture and capturing it.
    private let countdown = SelfTimerCountdown()
    /// Says by where a window was that it closed before it could be captured.
    private lazy var notice = CopiedHUD()
    /// What waits for the capture Self-Timer is counting down to, told nil when it is cancelled.
    private var timerFollowUp: CaptureFollowUp?
    /// The in-place annotation on screen: a display change hands its marks to the editor, and scripted checks drive it.
    private(set) weak var inPlaceView: InPlaceAnnotationView?
    #if DEBUG
    /// Stands in for Self-Timer's capture at zero, for scripted checks that must not read the screen.
    var selfTimerCapture: ((CGRect) -> CapturedFrame?)?
    #endif
    private lazy var shutter = NSSound(
        contentsOfFile: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        byReference: true
    )

    init(
        settings: SettingsStore, displays: DisplayTopology, capturer: ScreenCapturer, overlay: OverlayController, history: HistoryStore,
        files: ScreenshotFiles
    ) {
        self.settings = settings
        self.displays = displays
        self.capturer = capturer
        self.overlay = overlay
        self.history = history
        self.files = files
    }

    /// - Parameters:
    ///   - copiesToClipboard: false for scripted checks, which never touch the clipboard.
    ///   - freezes: whether the screen holds still while selecting; nil follows the setting. Scripted
    ///     checks on drawn screens pass true, so the real screen is never captured.
    /// - Parameters:
    ///   - area: chosen already, in global points (the URL API's `all-in-one` with an area): it shows chosen, and
    ///     Return takes it.
    ///   - followUp: the URL API's action, and whoever waits for the capture.
    func captureArea(
        copiesToClipboard: Bool = true, freezes: Bool? = nil, choosing area: CGRect? = nil,
        followUp: CaptureFollowUp = .none, includingLauncherWindowID: CGWindowID? = nil
    ) {
        begin(
            mode: .area, copiesToClipboard: copiesToClipboard, freezes: freezes, area: area, followUp: followUp,
            includingLauncherWindowID: includingLauncherWindowID
        )
    }

    /// The URL API's `capture-area` with an area: captured at once, as it is on screen, without the overlay. It is
    /// what Capture Previous Area takes next.
    func captureArea(at rect: CGRect, followUp: CaptureFollowUp = .none) {
        guard !overlay.isActive else { return followUp.finish(nil) }
        cancelSelfTimer()
        previousArea = rect
        lastArea = rect
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        Task { await captureArea(rect, appName: app, windowTitle: title, followUp: followUp) }
    }

    /// The title of the front window of the app in front, for file names that use it; read before the overlay takes
    /// the focus. Nil when no pattern asks for it.
    func frontWindowTitle() -> String? {
        guard settings.fileNamePattern.contains(FilenameTemplate.Token.window.placeholder),
              let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        return WindowCatalog.frontWindowTitle(ofProcess: pid)
    }

    /// The area recalled by `L` or Capture Previous Area: the last in-memory area, or the persisted remembered area.
    var lastRecalledArea: CGRect? {
        lastArea ?? previousArea ?? settings.allInOneArea?.area(in: displays.layout)
    }

    /// Remembers an area chosen in another overlay flow (such as Scrolling Capture) for `L` and Capture Previous Area.
    func noteLastArea(_ rect: CGRect) {
        previousArea = rect
        lastArea = rect
    }

    /// Read session appearance directly so a changed preference applies before observation is delivered.
    private func configureCaptureOverlay(copiesToClipboard: Bool) {
        overlay.colorCopyGesture = copiesToClipboard ? settings.colorCopyGesture : .disabled
        overlay.captureLoupeSize = settings.captureLoupeSize
        overlay.captureLoupeMagnification = settings.captureLoupeMagnification
        overlay.measureTolerance = settings.measureTolerance
        overlay.lastArea = lastRecalledArea
    }

    /// The area last taken since OhMyShot opened, in Capture Area (or by the URL API's `capture-area`) or in All-In-One
    /// whatever it was for: what L brings back, ahead of an area Settings keep for All-In-One.
    private var lastArea: CGRect?

    // MARK: All-In-One

    /// All-In-One's area's text, with the area as it was frozen when the screen held still.
    var allInOneText: ((CGRect, CapturedFrame?) -> Void)?
    /// A scrolling capture of All-In-One's area, started at once.
    var allInOneScroll: ((CGRect) -> Void)?
    /// All-In-One about to turn into Measure, with whether its session may touch the clipboard.
    var allInOneWillMeasure: ((Bool) -> Void)?
    /// A recording All-In-One set up: what, where, with what, and the app in front.
    var onRecord: ((RecordingTarget, DisplayInfo, RecordingChoices, String?) -> Void)?
    /// A recording All-In-One set up was cancelled, leaving a camera preview to put away.
    var recordingSetupCancelled: (() -> Void)?
    /// Whether an upload destination is set up, for All-In-One's Upload.
    var canUpload: (() -> Bool)?

    /// All-In-One: choose an area, adjust it, then take it any way: capture it (and copy, save, annotate, pin, or
    /// upload it), read its text, capture it scrolling, or record it. A window or the whole screen is captured at
    /// once. The area last taken comes back framed while Settings keep it; `area` (global points, the URL API's)
    /// comes instead.
    /// - Parameters:
    ///   - copiesToClipboard: false for scripted checks, which never touch the clipboard.
    ///   - freezes: whether the screen holds still; nil follows the setting.
    func allInOne(choosing area: CGRect? = nil, copiesToClipboard: Bool = true, freezes: Bool? = nil) {
        guard !overlay.isActive else { return }
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        overlay.freezesScreen = freezes ?? settings.freezeScreen
        let options = OverlayController.SessionOptions(allInOne: .init(offersUpload: canUpload?() ?? false, showsCopy: !settings.copyAfterCapture))
        let remembered: CGRect? = if settings.allInOneRemembersArea,
                                     let saved = settings.allInOneArea,
                                     let pointerDisplay = displays.layout.pointerDisplay,
                                     saved.displayID == pointerDisplay.id,
                                     let rect = saved.area(in: displays.layout),
                                     !rect.intersection(pointerDisplay.frame).isEmpty {
            rect
        } else {
            nil
        }
        let start = area ?? remembered
        runWithTemporaryDesktopCover { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); return }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlay.onWillMeasure = { [weak self] in self?.allInOneWillMeasure?(copiesToClipboard) }
            overlay.begin(mode: .area, options: options, choosing: start) { [weak self] outcome in
                guard let self else { desktopHide?.release(); return }
                if let area = outcome.takenArea { lastArea = area }
                switch outcome {
                case .allInOne(let choice, let rect, let display, let frozen):
                    handleAllInOne(
                        choice, windows: [], area: rect, display: display, frozen: frozen,
                        app: app, title: title, copiesToClipboard: copiesToClipboard, desktopHide: desktopHide
                    )
                case .allInOneWindows(let choice, let targets, let rect, let display, let frozen):
                    handleAllInOne(
                        choice, windows: targets, area: rect, display: display, frozen: frozen,
                        app: app, title: title, copiesToClipboard: copiesToClipboard, desktopHide: desktopHide
                    )
                case .window(let target, let modifiers):
                    desktopHide?.release()
                    Task { await self.captureWindow(target, copiesToClipboard: copiesToClipboard, modifiers: modifiers) }
                case .windows(let targets, let modifiers):
                    desktopHide?.release()
                    Task { await self.captureWindows(targets, copiesToClipboard: copiesToClipboard, modifiers: modifiers) }
                case .record(let target, let display, let choices):
                    desktopHide?.release()
                    var appName = app
                    if case .area(let rect) = target {
                        remember(rect, on: display)
                        appName = overlay.window(framing: rect)?.ownerName ?? app
                    }
                    onRecord?(target, display, choices, appName)
                case .color(let color, let point, _, let modifiers, let keyboard):
                    desktopHide?.release()
                    onColor?(color, point, modifiers, keyboard)
                case .cancelled:
                    desktopHide?.release()
                    if overlay.didSetUpRecording { recordingSetupCancelled?() }
                case .region, .annotated, .scroll:
                    desktopHide?.release()
                }
            }
        }
    }

    private func handleAllInOne(
        _ choice: AllInOneChoice, windows: [WindowTarget], area: CGRect, display: DisplayInfo, frozen: CapturedFrame?,
        app: String?, title: String?, copiesToClipboard: Bool, desktopHide: TemporaryDesktopHide?
    ) {
        remember(area, on: display)
        switch choice {
        case .screenshot(let action):
            previousArea = area
            let followUp = CaptureFollowUp(action: action)
            if !windows.isEmpty {
                desktopHide?.release()
                if windows.count == 1 {
                    Task { await captureWindow(windows[0], copiesToClipboard: copiesToClipboard, followUp: followUp, clipTo: display) }
                } else {
                    Task { await captureWindows(windows, copiesToClipboard: copiesToClipboard, followUp: followUp) }
                }
                return
            }
            let window = overlay.window(framing: area)
            let appName = window?.ownerName ?? app, windowTitle = window.map(\.title) ?? title
            if let window {
                desktopHide?.release()
                Task { await captureWindow(window, copiesToClipboard: copiesToClipboard, followUp: followUp, clipTo: display) }
            } else if let frozen {
                desktopHide?.release()
                Task { await deliver(frozen, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, followUp: followUp) }
            } else {
                Task {
                    await captureArea(
                        area, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard,
                        followUp: followUp, desktopHide: desktopHide
                    )
                }
            }
        case .text:
            desktopHide?.release()
            allInOneText?(area, frozen)
        case .scroll:
            desktopHide?.release()
            allInOneScroll?(area)
        case .record:
            desktopHide?.release()
        }
    }

    /// Keeps All-In-One's area for next time, while Settings say to; the whole display is no area to keep.
    private func remember(_ area: CGRect, on display: DisplayInfo) {
        guard settings.allInOneRemembersArea, area != display.frame else { return }
        settings.allInOneArea = RememberedArea(area: area, on: display)
    }

    /// Choose an area (or a window) and mark it up in place, on the frozen screen; then copy it, save
    /// it, or carry on in the editor.
    /// - Parameter copiesToClipboard: false for scripted checks, which never touch the clipboard.
    func annotateArea(copiesToClipboard: Bool = true) {
        guard !overlay.isActive else { return }
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        runWithTemporaryDesktopCover { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); return }
            overlay.onAnnotate = { [weak self] request in
                desktopHide?.release()
                self?.annotateInPlace(request, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard)
            }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlay.begin(mode: .area, purpose: .annotate) { [weak self] outcome in
                desktopHide?.release()
                if case .color(let color, let point, _, let modifiers, let keyboard) = outcome { self?.onColor?(color, point, modifiers, keyboard) }
            }
        }
    }

    private func annotateInPlace(_ request: OverlayController.AnnotationRequest, appName: String?, windowTitle: String?, copiesToClipboard: Bool) {
        let display = request.display
        let host = request.host
        // The overlay is y up in global points; the frozen frame is y down from the display's corner.
        let area = CGRect(
            x: request.area.minX - display.frame.minX, y: display.frame.maxY - request.area.maxY,
            width: request.area.width, height: request.area.height
        )
        let scale = CGFloat(request.frame.image.width) / max(display.frame.width, 1)
        // Back to global points, y up, from wherever the selection was moved or resized to.
        let frame = { (result: InPlaceAnnotationView.Result) in
            CapturedFrame(image: result.capture, hdrImage: nil, displayID: display.id, frame: CGRect(
                x: display.frame.minX + result.area.minX, y: display.frame.maxY - result.area.maxY,
                width: result.area.width, height: result.area.height
            ))
        }
        var actions = InPlaceAnnotationView.Actions(
            copy: { [weak self] result in
                // The overlay goes first, so the screen comes back at once; the result renders after.
                let captured = frame(result)
                self?.noteLastArea(captured.frame)
                self?.overlay.finishAnnotation()
                Task { await self?.deliver(captured, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, marks: result.document, copy: .always) }
            },
            save: { [weak self] result in
                let captured = frame(result)
                self?.noteLastArea(captured.frame)
                self?.overlay.finishAnnotation()
                Task { await self?.deliver(captured, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, marks: result.document, savesCopy: true) }
            },
            openInEditor: { [weak self] result in
                let captured = frame(result)
                self?.noteLastArea(captured.frame)
                self?.overlay.finishAnnotation()
                Task { await self?.deliver(captured, appName: appName, windowTitle: windowTitle, marks: result.document, playsSound: false, followUp: CaptureFollowUp(action: .annotate)) }
            },
            cancel: { [weak self] in self?.overlay.cancel() }
        )
        // Pin as Capture Area and Pin does (kept with the marks, no card, nothing copied), and Upload as the URL API's
        // upload does, offered only while there is somewhere to upload to.
        actions.pin = { [weak self] result in
            let captured = frame(result)
            self?.noteLastArea(captured.frame)
            self?.overlay.finishAnnotation()
            Task { await self?.deliver(captured, appName: appName, windowTitle: windowTitle, marks: result.document, followUp: CaptureFollowUp(action: .pin)) }
        }
        if canUpload?() == true {
            actions.upload = { [weak self] result in
                let captured = frame(result)
                self?.noteLastArea(captured.frame)
                self?.overlay.finishAnnotation()
                Task { await self?.deliver(captured, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, marks: result.document, followUp: CaptureFollowUp(action: .upload)) }
            }
        }
        let view = InPlaceAnnotationView(frame: request.frame.image, scale: scale, size: host.bounds.size, selection: area, actions: actions)
        view.frame = host.bounds
        view.codeFinder = request.codes
        // Only the lens closure, not the request: that holds the whole frozen frame.
        let showEdgeLoupe = request.showEdgeLoupe
        view.onEdgeDrag = { [weak host, weak view] point in
            guard let host, let view else { return }
            showEdgeLoupe(point.map { host.convert($0, from: view) })
        }
        host.addSubview(view)
        view.begin()
        inPlaceView = view
    }

    /// The displays changed: what is being chosen is cancelled, as the screen it was chosen on is not the one showing
    /// now, but in-place annotation goes on while its display is there as it was. Once it is not, marks drawn there are
    /// not thrown away unasked, as Escape and Cancel never do: they go on in the editor, as Open in Editor takes them.
    func displaysChanged(to layout: DisplayLayout) {
        if let display = overlay.annotationDisplay {
            if OverlayController.keepsAnnotating(on: display, in: layout) { return }
            inPlaceView?.openInEditorIfMarked()
        }
        overlay.cancel()
    }

    // MARK: Capture Area and Pin

    /// Capture Area and Pin: choose an area (or a window), and it stays on screen as a pin where it was,
    /// at its own size. It is kept in the history like any capture, without a Quick Access card or the
    /// clipboard: the pin is where it went.
    /// - Parameter freezes: whether the screen holds still while choosing; nil follows the setting.
    func pinArea(freezes: Bool? = nil, followUp: CaptureFollowUp = .none, includingLauncherWindowID: CGWindowID? = nil) {
        begin(
            mode: .area, freezes: freezes,
            followUp: CaptureFollowUp(action: .pin, asksForName: followUp.asksForName, kept: followUp.kept, done: followUp.done),
            includingLauncherWindowID: includingLauncherWindowID
        )
    }

    // MARK: Self-Timer

    var isSelfTimerRunning: Bool {
        countdown.isRunning
    }

    /// Self-Timer: choose an area, a window, or the screen as for a screenshot; it is captured once the
    /// delay is over, as it is on screen then, so a menu or a hover card can be opened meanwhile.
    /// Pressing the shortcut again while it counts down cancels it.
    /// - Parameters:
    ///   - copiesToClipboard: false for scripted checks, which never touch the clipboard.
    ///   - freezes: whether the screen holds still while choosing; nil follows the setting.
    ///   - delay: seconds to wait; nil follows the setting. Scripted checks keep it short.
    ///   - followUp: the URL API's action, and whoever waits for the capture.
    func selfTimer(copiesToClipboard: Bool = true, freezes: Bool? = nil, delay: Int? = nil, followUp: CaptureFollowUp = .none) {
        if countdown.isRunning {
            cancelSelfTimer()
            return followUp.finish(nil)
        }
        guard !overlay.isActive else { return followUp.finish(nil) }
        overlay.freezesScreen = freezes ?? settings.freezeScreen
        configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
        let initialDelay = delay ?? settings.selfTimerDelay
        // What is captured is the screen once the time is up: the frozen one, pointer or not, is only for choosing on.
        overlay.begin(mode: .area, options: .init(recapturesLive: true, selfTimerDelay: initialDelay)) { [weak self] outcome in
            guard let self else { return followUp.finish(nil) }
            let seconds = self.overlay.currentSelfTimerDelay ?? initialDelay
            if let target = SelfTimerTarget(outcome) {
                if case .area(let rect) = target { noteLastArea(rect) }
                return countDown(to: target, seconds: seconds, copiesToClipboard: copiesToClipboard, followUp: followUp)
            }
            if case .color(let color, let point, _, let modifiers, let keyboard) = outcome { onColor?(color, point, modifiers, keyboard) }
            followUp.finish(nil)
        }
    }

    /// Stops a running Self-Timer; nothing is captured.
    func cancelSelfTimer() {
        guard countdown.isRunning else { return }
        countdown.cancel()
        finishCancelledSelfTimer()
    }

    /// Cancels an active capture overlay or running Self-Timer countdown (e.g. when a Shortcuts intent is cancelled).
    func cancelInteractiveCapture() {
        if overlay.isActive { overlay.cancel() }
        cancelSelfTimer()
    }

    private func finishCancelledSelfTimer() {
        timerFollowUp?.finish(nil)
        timerFollowUp = nil
        Log.capture.notice("Self-Timer cancelled")
        VoiceOver.announce(String(localized: "Self-Timer cancelled."))
    }

    private func countDown(to target: SelfTimerTarget, seconds: Int, copiesToClipboard: Bool, followUp: CaptureFollowUp) {
        let keys = selfTimerKeys?()
        VoiceOver.announce(keys.map { String(localized: "Capturing in \(seconds) seconds. Press \($0) again to cancel.") }
            ?? String(localized: "Capturing in \(seconds) seconds. Choose Cancel Self-Timer in the menu bar to cancel."))
        timerFollowUp = followUp
        countdown.start(seconds: seconds, area: target.outline, layout: displays.layout, onCancel: { [weak self] in
            self?.finishCancelledSelfTimer()
        }) { [weak self] in
            guard let self else { return followUp.finish(nil) }
            timerFollowUp = nil
            // Another capture is being chosen: not captured under its overlay.
            guard !overlay.isActive else {
                Log.capture.notice("Self-Timer skipped: another capture was being chosen")
                return followUp.finish(nil)
            }
            // Named after what is in front now, which is what the capture shows.
            let app = NSWorkspace.shared.frontmostApplication?.localizedName
            let title = frontWindowTitle()
            #if DEBUG
            if let stand = selfTimerCapture, case .area(let rect) = target {
                if let frame = stand(rect) { Task { await self.deliver(frame, appName: "Demo", copiesToClipboard: false, followUp: followUp) } } else { followUp.finish(nil) }
                return
            }
            #endif
            Task {
                switch target {
                case .area(let rect): await self.captureArea(rect, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard, followUp: followUp)
                case .window(let window, let modifiers):
                    await self.captureWindow(window, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers)
                case .windows(let windows, let modifiers):
                    await self.captureWindows(windows, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers)
                }
            }
        }
    }

    /// The area last chosen for a capture, in global points: what Capture Previous Area takes again.
    private(set) var previousArea: CGRect?

    /// Captures the area chosen last, as it is on screen now, falling back to the remembered area across launches.
    /// Does nothing, but beep, before any was chosen.
    func capturePreviousArea(followUp: CaptureFollowUp = .none) {
        guard !overlay.isActive, let rect = previousArea ?? settings.allInOneArea?.area(in: displays.layout) else {
            NSSound.beep()
            return followUp.finish(nil)
        }
        noteLastArea(rect)
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        Task { await captureArea(rect, appName: app, windowTitle: title, followUp: followUp) }
    }

    /// Preview an app's window, including full-screen Spaces, then capture it independently.
    func captureWindow(followUp: CaptureFollowUp = .none) {
        begin(mode: .windowPicker, followUp: followUp)
    }

    /// Captures the whole display under the pointer.
    func captureFullscreen(followUp: CaptureFollowUp = .none) {
        cancelSelfTimer()
        if overlay.isActive { overlay.cancel() }
        guard let display = displays.layout.pointerDisplay else { return followUp.finish(nil) }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        Task {
            let desktopHide: TemporaryDesktopHide?
            if settings.hidesDesktopIconsWhileCapturing, let cover = desktopIcons {
                let token = TemporaryDesktopHide(cover)
                await cover.waitForRefresh()
                desktopHide = token
            } else {
                desktopHide = nil
            }
            let probe = LatencyProbe("capture.fullscreen")
            do {
                let frame = try await capturer.captureDisplay(
                    display, dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: wantsHDR, on: display), showsCursor: settings.screenshotShowsCursor
                )
                desktopHide?.release()
                probe.end()
                await deliver(frame, appName: app, windowTitle: title, followUp: followUp)
            } catch {
                desktopHide?.release()
                Log.capture.error("Fullscreen capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                reportCaptureFailure()
                followUp.finish(nil)
            }
        }
    }

    private func reportCaptureFailure() {
        NSSound.beep()
        VoiceOver.announce(String(localized: "The capture failed."))
    }

    /// Whether a capture asks for the extended-range copy of the screen: only a HEIC kept as the display shows it can
    /// use one (an sRGB conversion would throw its brightness away), so the others do not pay for it.
    private var wantsHDR: Bool {
        settings.screenshotFormat == .heic && !settings.convertsToSRGB
    }

    private static func cursorOverlay(at point: CGPoint) -> (image: CGImage, frame: CGRect)? {
        let cursor = NSCursor.arrow
        let size = cursor.image.size
        var proposedRect = CGRect(origin: .zero, size: size)
        guard let image = cursor.image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else { return nil }
        return (
            image,
            CGRect(x: point.x - cursor.hotSpot.x, y: point.y - size.height + cursor.hotSpot.y, width: size.width, height: size.height)
        )
    }

    /// Captures an area, on one display or across several, and delivers it, as the overlay does after a
    /// drag on a live screen. Also used by scripted checks.
    /// - Parameter copiesToClipboard: false leaves the clipboard alone whatever the settings say, so
    ///   scripted test captures never replace what the user copied.
    func captureArea(
        _ rect: CGRect, appName: String?, windowTitle: String? = nil, copiesToClipboard: Bool = true,
        followUp: CaptureFollowUp = .none, transientSnapshots: [TransientCaptureSnapshot] = [],
        desktopHide existingDesktopHide: TemporaryDesktopHide? = nil
    ) async {
        let desktopHide: TemporaryDesktopHide?
        if let existingDesktopHide {
            desktopHide = existingDesktopHide
        } else if settings.hidesDesktopIconsWhileCapturing, let cover = desktopIcons {
            let token = TemporaryDesktopHide(cover)
            await cover.waitForRefresh()
            desktopHide = token
        } else {
            desktopHide = nil
        }
        let probe = LatencyProbe("capture.region")
        let cursor = settings.screenshotShowsCursor ? Self.cursorOverlay(at: NSEvent.mouseLocation) : nil
        let drawsCursor = !transientSnapshots.isEmpty && cursor != nil
        let capturedShowsCursor = settings.screenshotShowsCursor && !drawsCursor
        do {
            let captured = try await capturer.captureArea(rect, in: displays.layout, wantsHDR: wantsHDR, showsCursor: capturedShowsCursor)
            let restored = captured.restoringTransientContent(from: transientSnapshots, cursor: drawsCursor ? cursor : nil)
            let frame: CapturedFrame
            if let restored {
                frame = restored
            } else if settings.screenshotShowsCursor && !capturedShowsCursor {
                frame = try await capturer.captureArea(rect, in: displays.layout, wantsHDR: wantsHDR, showsCursor: true)
            } else {
                frame = captured
            }
            desktopHide?.release()
            probe.end()
            await deliver(frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, followUp: followUp)
        } catch {
            desktopHide?.release()
            Log.capture.error("Region capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            reportCaptureFailure()
            followUp.finish(nil)
        }
    }

    /// Takes a finished measurement from its frozen screen through the normal screenshot settings.
    /// The overlay has already gone; this never reads the screen again.
    func deliverMeasuredCapture(_ frame: CapturedFrame, appName: String?, windowTitle: String?, copiesToClipboard: Bool = true) {
        previousArea = frame.frame
        Task { await self.deliver(frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard) }
    }

    /// Keeps a scrolling capture's picture as a screenshot is kept: History, the clipboard as the settings say,
    /// a card, the shutter. `area` is where the capture began (global points), `pixelsPerPoint` its display's.
    @discardableResult
    func deliverScrollingCapture(
        _ image: CGImage, area: CGRect, pixelsPerPoint: CGFloat, displayID: CGDirectDisplayID, appName: String?, copiesToClipboard: Bool = true
    ) async -> HistoryItem? {
        let size = CGSize(width: CGFloat(image.width) / pixelsPerPoint, height: CGFloat(image.height) / pixelsPerPoint)
        let frame = CapturedFrame(
            image: image, hdrImage: nil, displayID: displayID,
            frame: CGRect(x: area.minX, y: area.maxY - size.height, width: size.width, height: size.height)
        )
        // Kept as captured: the background chosen for every screenshot pads by the picture's size and grows it to its
        // shape, which for a picture tens of thousands of pixels long is gigabytes; the editor still adds one.
        return await deliver(frame, appName: appName, copiesToClipboard: copiesToClipboard, background: .none)
    }

    /// Keeps the display Measure measured on, as its frozen frame shows it, with the measurement drawn on it as marks the
    /// editor can change: History, the clipboard and a card as the settings say, the shutter, as any capture is kept.
    func deliverMeasured(_ frame: CapturedFrame, marks: AnnotationDocument, appName: String?, windowTitle: String?, copiesToClipboard: Bool) async {
        await deliver(frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, marks: marks)
    }

    #if DEBUG
    /// Delivers a drawn picture as if it were a capture (history and a card), never touching the
    /// clipboard: for scripted checks that must not read the screen.
    @discardableResult
    func deliverDemo(_ image: CGImage, displayID: CGDirectDisplayID, followUp: CaptureFollowUp = .none) async -> HistoryItem? {
        let frame = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        return await deliver(frame, appName: "Demo", copiesToClipboard: false, followUp: followUp)
    }
    #endif

    // MARK: Private

    private func begin(
        mode: OverlayController.Mode, copiesToClipboard: Bool = true, freezes: Bool? = nil, area: CGRect? = nil,
        followUp: CaptureFollowUp = .none, includingLauncherWindowID: CGWindowID? = nil
    ) {
        guard !overlay.isActive, !preparingOverlay else { return followUp.finish(nil) }
        // A new capture replaces a Self-Timer still counting down, rather than leaving it under the overlay.
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        overlay.freezesScreen = freezes ?? settings.freezeScreen
        let startOverlay: (TemporaryDesktopHide?) -> Void = { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); followUp.finish(nil); return }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlay.begin(
                mode: mode, choosing: area, includingOwnWindowID: includingLauncherWindowID, transientCaptureWantsHDR: wantsHDR
            ) { [weak self] outcome in
                guard let self else { desktopHide?.release(); return followUp.finish(nil) }
                let transientSnapshots = overlay.transientCaptureSnapshots
                if let area = outcome.takenArea { lastArea = area }
                switch outcome {
                case .region(let rect, _, _, let frozen?):
                    // The screen was held still: the selection is kept as it was seen.
                    desktopHide?.release()
                    previousArea = rect
                    Task { await self.deliver(frozen, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard, followUp: followUp) }
                case .region(let rect, _, _, nil):
                    previousArea = rect
                    Task {
                        await self.captureArea(
                            rect, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard,
                            followUp: followUp, transientSnapshots: transientSnapshots, desktopHide: desktopHide
                        )
                    }
                case .window(let target, let modifiers):
                    // A window is captured on its own, frozen or not: with its shadow and its transparent
                    // corners, which the frozen screen does not have.
                    desktopHide?.release()
                    Task { await self.captureWindow(target, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers) }
                case .windows(let targets, let modifiers):
                    desktopHide?.release()
                    Task { await self.captureWindows(targets, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers) }
                case .color(let color, let point, _, let modifiers, let keyboard):
                    desktopHide?.release()
                    onColor?(color, point, modifiers, keyboard)
                    followUp.finish(nil)
                case .annotated, .record, .scroll, .allInOne, .allInOneWindows, .cancelled:
                    desktopHide?.release()
                    followUp.finish(nil)
                }
            }
        }
        // Capture Window uses the Window Picker and captures desktop-independent windows, so skip temporary desktop cover.
        if mode == .windowPicker {
            startOverlay(nil)
        } else {
            runWithTemporaryDesktopCover(startOverlay)
        }
    }

    /// Captures a window on its own, with its shadow while Settings keep it, on the background Settings choose for
    /// windows; `modifiers` with Option, as the window was clicked, takes it the other way round.
    private func captureWindow(
        _ target: WindowTarget, copiesToClipboard: Bool = true, followUp: CaptureFollowUp = .none,
        modifiers: NSEvent.ModifierFlags = [], clipTo: DisplayInfo? = nil
    ) async {
        let probe = LatencyProbe("capture.window")
        do {
            var captured = try await capturer.captureWindow(target, shadow: settings.windowShadow, layout: displays.layout, showsCursor: settings.screenshotShowsCursor)
            let captureScale = displays.layout.display(id: captured.displayID)?.pixelsPerPoint ?? captured.pixelsPerPoint
            if let clipTo, !clipTo.frame.contains(captured.frame) {
                let pictureFrame = WallpaperCrop.pictureFrame(of: captured.image, window: captured.frame, pixelsPerPoint: captureScale)
                guard let clipped = captured.cropped(to: clipTo.frame, mappedFrom: pictureFrame, pixelsPerPoint: captureScale) else {
                    throw CaptureError.emptyResult
                }
                captured = CapturedFrame(image: clipped.image, hdrImage: clipped.hdrImage, displayID: clipTo.id, frame: clipped.frame)
            }
            let frame = captured
            probe.end()
            let background = await windowBackground(for: frame, optionHeld: modifiers.contains(.option), pixelsPerPoint: captureScale)
            // The display's scale: the capture is larger than the window's frame by its shadow.
            await deliver(
                frame, appName: target.ownerName, windowTitle: target.title, copiesToClipboard: copiesToClipboard, background: background,
                pixelsPerPoint: captureScale, followUp: followUp
            )
        } catch CaptureError.windowNotFound {
            tellWindowClosed(at: target.frame)
            followUp.finish(nil)
        } catch {
            Log.capture.error("Window capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            reportCaptureFailure()
            followUp.finish(nil)
        }
    }

    private func captureWindows(
        _ targets: [WindowTarget], copiesToClipboard: Bool = true, followUp: CaptureFollowUp = .none, modifiers: NSEvent.ModifierFlags = []
    ) async {
        guard let first = targets.first else { return followUp.finish(nil) }
        if targets.count == 1 {
            await captureWindow(first, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers)
            return
        }
        let probe = LatencyProbe("capture.window")
        do {
            let frame = try await capturer.captureWindows(targets, shadow: settings.windowShadow, layout: displays.layout, showsCursor: settings.screenshotShowsCursor)
            probe.end()
            let scale = displays.layout.display(id: frame.displayID)?.pixelsPerPoint
            let background = await windowBackground(for: frame, optionHeld: modifiers.contains(.option), pixelsPerPoint: scale)
            await deliver(
                frame, appName: first.ownerName, windowTitle: first.title, copiesToClipboard: copiesToClipboard, background: background,
                pixelsPerPoint: scale, followUp: followUp
            )
        } catch CaptureError.windowNotFound {
            tellWindowClosed(at: targets.combinedFrame ?? first.frame)
            followUp.finish(nil)
        } catch {
            Log.capture.error("Multi-window capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            reportCaptureFailure()
            followUp.finish(nil)
        }
    }

    /// A window chosen to be captured closed before it was, as one can while Self-Timer counts down: nothing is captured,
    /// since the screen where it was is not what was chosen, and that is said by where it was, on the part of it a display
    /// showed, or by the pointer when none did.
    private func tellWindowClosed(at frame: CGRect) {
        Log.capture.notice("Window capture skipped: a chosen window was closed")
        NSSound.beep()
        notice.show(
            String(localized: "A window you chose was closed, so nothing was captured."),
            near: displays.layout.visibleCenter(of: frame) ?? NSEvent.mouseLocation
        )
    }

    /// What a window screenshot is put on: Settings' choice for windows, flipped by Option as it was clicked. Rounded
    /// Corners and Shadow is not put on a window, which keeps its own corners and shadow. The desktop picture is taken
    /// around the window as the display shows it now and kept with the pictures backgrounds use, so the capture can be
    /// marked up and kept the same later.
    private func windowBackground(for frame: CapturedFrame, optionHeld: Bool, pixelsPerPoint: CGFloat? = nil) async -> CaptureBackground {
        let resolved = settings.windowBackground.resolved(automaticPreset: BackdropPresets.shared.automaticForWindows != nil, optionHeld: optionHeld)
        switch resolved {
        case .none: return .none
        case .preset: return .automatic
        case .wallpaper:
            guard let backdrop = await wallpaperBackdrop(around: frame, pixelsPerPoint: pixelsPerPoint) else {
                Log.capture.notice("Window screenshot without the desktop picture: it could not be taken")
                return .none
            }
            return .backdrop(backdrop)
        }
    }

    #if DEBUG
    /// A drawn window (`image`, at `frame` in global points) put on the desktop picture as a window screenshot would
    /// be, rendered and returned; nothing is kept. For scripted checks.
    func debugWindowOnWallpaper(_ image: CGImage, frame: CGRect, displayID: CGDirectDisplayID) async -> CGImage? {
        let captured = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: frame)
        guard let backdrop = await wallpaperBackdrop(around: captured) else { return nil }
        let scale = displays.layout.display(id: displayID)?.pixelsPerPoint ?? 2
        guard let composed = try? await composed(image, scale: scale, marks: nil, background: .backdrop(backdrop)),
              let document = try? JSONDecoder().decode(AnnotationDocument.self, from: composed.document) else { return nil }
        Log.capture.notice("debug window-on-wallpaper: background \(String(describing: document.backdrop?.fill), privacy: .public), \(composed.image.width, privacy: .public)x\(composed.image.height, privacy: .public)")
        // The piece of the wallpaper it stored is in no capture's marks: the next sweep takes it.
        return composed.image
    }
    #endif

    /// The desktop picture around a window capture as a background: as much of it as the finished picture covers.
    private func wallpaperBackdrop(around frame: CapturedFrame, pixelsPerPoint: CGFloat? = nil) async -> Backdrop? {
        let layout = displays.layout
        guard let display = layout.display(id: frame.displayID) ?? layout.display(at: CGPoint(x: frame.frame.midX, y: frame.frame.midY)),
              let wallpaper = try? await capturer.captureWallpapers(of: [display])[display.id] else { return nil }
        let padding = CaptureBackground.wallpaperPadding
        let imageScale = pixelsPerPoint ?? display.pixelsPerPoint
        let picture = WallpaperCrop.pictureFrame(of: frame.image, window: frame.frame, pixelsPerPoint: imageScale)
        guard let region = WallpaperCrop.region(
            around: picture, picturePixels: CGSize(width: frame.image.width, height: frame.image.height),
            pixelsPerPoint: imageScale, padding: padding, on: display
        ), let crop = wallpaper.cropping(to: region) else { return nil }
        // A background is soft: a JPEG of it, no larger than a background is ever read, keeps the pictures folder
        // small. The same picture is kept once.
        guard let data = try? await ImageExporter.encode(Self.shrunk(crop, toAtMost: PictureStore.backgroundLimit), as: .jpeg),
              let name = try? PictureStore.shared.add(data, fileExtension: "jpg", prefix: CaptureBackground.wallpaperPrefix)
        else {
            return nil
        }
        var backdrop = Backdrop(fill: .picture(name), padding: padding)
        // Without the window's shadow, none is drawn under a window with square corners either.
        if !settings.windowShadow { backdrop.shadow = 0 }
        return backdrop
    }

    /// `image` with its longer side at most `limit` pixels, its shape kept.
    private nonisolated static func shrunk(_ image: CGImage, toAtMost limit: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > limit else { return image }
        let factor = CGFloat(limit) / CGFloat(longest)
        let width = max(Int((CGFloat(image.width) * factor).rounded()), 1), height = max(Int((CGFloat(image.height) * factor).rounded()), 1)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Whether a delivered capture goes to the clipboard: as the settings say, always (copying is what
    /// finishing in-place annotation means), or never (it carries on in the editor).
    enum Copy {
        case asSet
        case always
        case never
    }

    /// Keeps a capture in the history, copies it, saves it, and gives it a Quick Access card, as the
    /// settings say. `marks` are drawn on it first (in-place annotation); the background chosen for
    /// every screenshot is set under them. Returns its record.
    /// `followUp`'s action comes on top of the settings: copy copies whatever they say, save saves; annotate and
    /// pin keep the capture as the editor and Capture Area and Pin do, off the clipboard, unsaved, and without a card;
    /// upload skips copying the image when Settings copy the uploaded link instead. A capture
    /// for the editor that can't be kept opens there all the same, outside History until History takes it, so what was
    /// drawn on it is not lost.
    /// `pixelsPerPoint` is the capture's scale where its frame does not give it (a window's, larger by its shadow).
    @discardableResult
    private func deliver(
        _ frame: CapturedFrame, appName: String?, windowTitle: String? = nil, copiesToClipboard: Bool = true,
        marks: AnnotationDocument? = nil, copy: Copy = .asSet, savesCopy: Bool = false, showsCard: Bool = true, playsSound: Bool = true,
        background: CaptureBackground = .automatic, pixelsPerPoint: CGFloat? = nil, followUp: CaptureFollowUp = .none
    ) async -> HistoryItem? {
        let action = followUp.action
        let carded = showsCard && action != .annotate && action != .pin
        let copying: Copy = switch action {
        case .copy: .always
        case .annotate, .pin: .never
        case .upload: settings.copyLinkAfterUpload ? .never : copy
        case .save, nil: copy
        }
        let saving = savesCopy || action == .save || (settings.saveAfterCapture && carded)
        if settings.playSounds, playsSound { shutter?.play() }
        let probe = LatencyProbe("capture.deliver")
        // The picture still to be put on the clipboard, with the file beside it, once the file is there.
        var waiting: (picture: ScreenshotFiles.Picture, png: Data, scale: Double)?
        var copiedAt: Int?
        let scale = pixelsPerPoint ?? (frame.frame.width > 0 ? CGFloat(frame.image.width) / frame.frame.width : 1)
        // One moment for the name and the record, which a copy saved later is named from again.
        let takenAt = Date.now
        let name = settings.nextFileName(date: takenAt, appName: appName, windowTitle: windowTitle)
        // The capture as it was taken, kept in the history under that name.
        let add = { [history] (png: Data) in
            try history.add(
                data: png, name: name, fileExtension: ImageExporter.Format.png.fileExtension, kind: .screenshot,
                pixelWidth: frame.image.width, pixelHeight: frame.image.height, appName: appName, pixelsPerPoint: Double(scale),
                windowTitle: windowTitle, isTemplateNamed: true, date: takenAt
            )
        }
        // What there is of the capture should keeping it fail: its PNG, the document drawn on it, and its record once
        // History has it without them.
        var png: Data?
        var document: Data?
        var added: HistoryItem?
        do {
            let encoded = try await ImageExporter.encode(frame.image, as: .png, pixelsPerPoint: Double(scale))
            png = encoded
            // Marks drawn in place, and the background chosen for every screenshot, are drawn in first. The
            // capture's file then shows them while the capture and the document stay beside it, as edits
            // do, so the editor can change or remove them.
            var shown = (image: frame.image, png: encoded)
            if let composed = try await composed(frame.image, scale: scale, marks: marks, background: background) {
                shown = (composed.image, try await ImageExporter.encode(composed.image, as: .png, pixelsPerPoint: Double(scale)))
                document = composed.document
            }
            let copies = switch copying {
            case .asSet: copiesToClipboard && settings.copyAfterCapture
            case .always: copiesToClipboard
            case .never: false
            }
            // The extended-range copy goes only with the picture as it was captured: marks or a background change it.
            let picture = ScreenshotFiles.Picture(shown.image, hdr: document == nil ? frame.hdrImage : nil)
            // On the clipboard before anything is written, so the picture is not lost if keeping it fails; with the
            // file beside it, once the file is there.
            if copies, settings.clipboardFormat == .fileAndPicture {
                waiting = (picture, shown.png, Double(scale))
            } else if copies {
                if await files.copy(picture, png: shown.png, name: name, scale: Double(scale)) {
                    copiedAt = NSPasteboard.general.changeCount
                }
            }
            var entry = try add(encoded)
            added = entry
            if let document {
                entry = try history.replaceImage(
                    of: entry, with: shown.png, pixelWidth: shown.image.width, pixelHeight: shown.image.height, annotations: document
                )
            }
            // Before a card, or its absence, can let it go.
            followUp.kept?(entry)
            if let pending = waiting {
                waiting = nil
                if await files.copy(pending.picture, png: pending.png, name: (entry.fileName as NSString).deletingPathExtension, scale: pending.scale, historyFile: history.fileURL(for: entry)) {
                    copiedAt = NSPasteboard.general.changeCount
                }
            }
            var item = QuickAccessItem(
                entry, fileURL: history.fileURL(for: entry),
                thumbnail: await HistoryStore.cardThumbnail(of: shown.image, maxPixels: QuickAccessItem.thumbnailPixels) ?? shown.image,
                displayID: frame.displayID
            )
            var saveFailure: ExportFailure?
            if saving {
                // Asking for the name is for someone at the keyboard: All-In-One's Save is asked, a save the URL API or a
                // shortcut asked for is not.
                let saved = await files.saveScreenshot(
                    fileAt: item.fileURL, entry: entry, scale: Double(scale), picture: picture, asks: followUp.asksForName
                )
                item.savedURL = saved.url
                item.ownSavedURL = saved.url
                saveFailure = saved.failure
            }
            probe.end()
            // A card can be dragged out from now on: the converted copy it hands over is made meanwhile.
            if carded { files.prepareHandOver(item.fileURL, scale: Double(scale)) }
            Log.capture.notice("Captured \(frame.image.width, privacy: .public)x\(frame.image.height, privacy: .public) into history as \(entry.fileName, privacy: .private)\(marks.map { " with \($0.items.count) mark(s)" } ?? "", privacy: .public)")
            // Before the card, so a follow-up that holds the capture (an upload) is in place when the card
            // decides whether anything else still needs the file.
            if action == .upload || (settings.uploadAfterCapture && carded) { uploadKept?(entry) }
            switch action {
            case .annotate: openInEditor?(entry, scale)
            case .pin:
                // The background is the capture's alone: the pin lies over the area without it, and keeps the capture as the
                // history keeps it, on that background, to hand over in place of the capture's file.
                let decorated = document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) }?.backdrop != nil
                let onBackground = decorated ? shown.png : nil
                // Marks drawn in place are on the pin too, or a redaction made there would show the original.
                if let marks, !marks.items.isEmpty {
                    if let pinned = await CaptureRendition.pinned(marks, on: frame.image) {
                        onPin?(CapturedFrame(image: pinned, hdrImage: nil, displayID: frame.displayID, frame: frame.frame), entry, onBackground)
                    } else {
                        NSSound.beep()
                    }
                } else {
                    onPin?(frame, entry, onBackground)
                }
            case .copy, .save, .upload, nil: break
            }
            if carded {
                if let deliverCard = followUp.deliverCard {
                    deliverCard(item, copiedAt == NSPasteboard.general.changeCount)
                } else { onCaptured?(item) }
            }
            if let saveFailure { saveFailed?(saveFailure, entry.id) }
            onKept?(entry)
            followUp.finish(entry)
            return entry
        } catch {
            Log.capture.error("Keeping the capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            // The picture is still copied, without a file.
            if let pending = waiting {
                await files.copy(pending.picture, png: pending.png, name: "OhMyShot", scale: pending.scale, withFile: false)
            }
            NSSound.beep()
            if action == .annotate, let openNotKeptInEditor {
                // The editor holds it, with its marks, and tries History again as it keeps them: on the record History
                // already has of it, which the editor holds from now on, or adding the capture as taken first.
                let marked = document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) } ?? marks
                openNotKeptInEditor(frame.image, marked, scale, name, added) { [png] in
                    try add(png ?? ImageExporter.encoded(frame.image, as: .png, pixelsPerPoint: Double(scale)))
                }
                notice.show(String(localized: "The capture couldn’t be added to History. It’s open in the editor."), near: NSEvent.mouseLocation)
            } else {
                // Said out loud too: the overlay is gone, and nothing else would show that the capture was not kept.
                VoiceOver.announce(String(localized: "The capture couldn’t be kept."))
            }
            followUp.finish(nil)
            return nil
        }
    }

    /// The capture as it is kept: with marks drawn in place and the background chosen for every new
    /// screenshot set under them, and the document that recreates it; nil when it is kept as captured.
    private func composed(_ image: CGImage, scale: CGFloat, marks: AnnotationDocument?, background: CaptureBackground) async throws -> (image: CGImage, document: Data)? {
        let document = marks ?? AnnotationDocument(pixelSize: CGSize(width: image.width, height: image.height), scale: scale)
        let backdrop: Backdrop? = switch background {
        case .automatic: BackdropPresets.shared.automatic?.backdrop
        case .none: nil
        case .backdrop(let backdrop): backdrop
        }
        return try await CaptureRendition.render(marks: document, adding: backdrop, to: image)
    }
}

/// What else happens to a capture once it is kept, beyond what Settings says: the URL API's `action`, and a
/// shortcut's action waiting for the capture.
struct CaptureFollowUp {
    var action: CaptureAction?
    /// A request's own card delivery, before retention cleanup. The first-use practice shows one card even when
    /// the user's usual setting hides them; every other capture uses the coordinator's normal delivery.
    var deliverCard: ((QuickAccessItem, _ isCopied: Bool) -> Void)?
    /// Told the capture's record as soon as it is kept, before a card or its absence can let it go: a shortcut holds it
    /// with this until it has read the file.
    var kept: ((HistoryItem) -> Void)?
    /// Told the capture's record once it is kept, or nil when none is: it was cancelled, or failed.
    var done: ((HistoryItem?) -> Void)?
    /// Whether saving the capture asks for the file's name first, when Settings say to. Someone at the keyboard is
    /// asked (All-In-One's Save too); a save the URL API or a shortcut asked for is nobody's to answer, so it is not.
    var asksForName: Bool

    static let none = CaptureFollowUp()

    init(
        action: CaptureAction? = nil, asksForName: Bool = true, deliverCard: ((QuickAccessItem, Bool) -> Void)? = nil,
        kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil
    ) {
        self.action = action
        self.deliverCard = deliverCard
        self.asksForName = asksForName
        self.kept = kept
        self.done = done
    }

    func finish(_ entry: HistoryItem?) {
        done?(entry)
    }
}

/// What a kept capture is put on: the background chosen for every new screenshot, none, or one of its own (a window
/// screenshot on the desktop picture).
enum CaptureBackground {
    case automatic
    case none
    case backdrop(Backdrop)

    /// The room around a window on the desktop picture, as a fraction of its measure.
    static let wallpaperPadding: CGFloat = 0.08
    /// What the desktop pictures' pieces kept for window screenshots are named with, so they can go again once
    /// nothing uses them.
    nonisolated static let wallpaperPrefix = "wallpaper-"
}
