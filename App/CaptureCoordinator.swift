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
    let displays: DisplayTopology
    let capturer: ScreenCapturer
    let overlay: OverlayController
    let history: HistoryStore
    /// Saves and copies screenshots in the format Settings choose.
    let files: ScreenshotFiles
    /// Receives every finished capture, already in the history; the composition root decides whether
    /// it gets a Quick Access card (with an optional per-shortcut override).
    var onCaptured: ((QuickAccessItem, Bool?) -> Void)?
    var acquireDeliveryLease: ((UUID) -> (() -> Void))?
    /// Every screenshot kept in the history, with a card or without one (pinned, opened in the editor, or with
    /// Quick Access off).
    var onKept: ((HistoryItem) -> Void)?
    /// A capture was kept and is to be uploaded: Settings says so, or its follow-up's action does. The default
    /// destination gets it, optionally converted with a custom shortcut's output settings.
    var uploadKept: ((HistoryItem, ScreenshotOutput?) -> Void)?
    /// Registers a custom shortcut's export/clipboard profile for a kept capture so later card actions follow it.
    var onDeliveryProfile: ((UUID, ScreenshotFiles.OutputProfile) -> Void)?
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
            let previous = cover
            cover = nil
            previous?.endTemporaryHide()
        }

        func waitForRefresh() async {
            await cover?.waitForRefresh()
        }

        isolated deinit {
            cover?.endTemporaryHide()
        }
    }

    private final class CaptureWork {
        let followUp: CaptureFollowUp
        var desktopHide: TemporaryDesktopHide?
        var task: Task<Void, Never>?

        init(_ followUp: CaptureFollowUp, desktopHide: TemporaryDesktopHide?) {
            self.followUp = followUp
            self.desktopHide = desktopHide
        }

        func cancel() {
            task?.cancel()
            desktopHide?.release()
            followUp.finish(nil)
        }
    }

    private var preparation: CaptureWork?
    var preparingRequestID: UUID? { preparation?.followUp.requestID }
    private var overlayRequestID: UUID?
    private var captureTasks: [UUID: CaptureWork] = [:]

    private func runWithTemporaryDesktopCover(
        hidesDesktopIcons: Bool, followUp: CaptureFollowUp, _ action: @escaping (TemporaryDesktopHide?) -> Void
    ) {
        guard preparation == nil else { return followUp.finish(nil) }
        guard hidesDesktopIcons, let cover = desktopIcons else { return action(nil) }
        let hide = TemporaryDesktopHide(cover)
        let work = CaptureWork(followUp, desktopHide: hide)
        preparation = work
        work.task = Task { [weak self] in
            await hide.waitForRefresh()
            guard !Task.isCancelled else { return }
            guard let self else { hide.release(); return followUp.finish(nil) }
            guard preparation === work else { return }
            preparation = nil
            action(hide)
        }
    }

    func runCaptureTask(
        for followUp: CaptureFollowUp, desktopHide: TemporaryDesktopHide? = nil, _ capture: @escaping @MainActor () async -> Void
    ) {
        let id = followUp.requestID
        guard captureTasks[id] == nil else { desktopHide?.release(); return followUp.finish(nil) }
        let work = CaptureWork(followUp, desktopHide: desktopHide)
        captureTasks[id] = work
        work.task = Task {
            defer {
                work.desktopHide?.release()
                if captureTasks[id] === work { captureTasks[id] = nil }
            }
            guard !Task.isCancelled else { return }
            await capture()
        }
    }

    /// Self-Timer's countdown, between choosing what to capture and capturing it.
    private let countdown = SelfTimerCountdown()
    /// Says by where a window was that it closed before it could be captured.
    lazy var notice = CopiedHUD()
    /// What waits for the capture Self-Timer is counting down to, told nil when it is cancelled.
    private var timerFollowUp: CaptureFollowUp?
    /// The in-place annotation on screen: a display change hands its marks to the editor, and scripted checks drive it.
    private(set) weak var inPlaceView: InPlaceAnnotationView?
    #if DEBUG
    /// Stands in for Self-Timer's capture at zero, for scripted checks that must not read the screen.
    var selfTimerCapture: ((CGRect) -> CapturedFrame?)?
    #endif
    lazy var shutter = NSSound(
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
        // Opened the way it was last left while Settings › Capture › Selecting say so; an area given ahead is an area.
        let remembers = area == nil && settings.remembersCaptureMethod
        let method = remembers ? settings.captureAreaMethod : .area
        begin(
            mode: method == .window ? .window : .area, copiesToClipboard: copiesToClipboard, freezes: freezes, area: area,
            followUp: followUp, includingLauncherWindowID: includingLauncherWindowID, remembersMethod: remembers
        )
    }

    /// The URL API's `capture-area` with an area: captured at once, as it is on screen, without the overlay. It is
    /// what Capture Previous Area takes next.
    func captureArea(at rect: CGRect, followUp: CaptureFollowUp = .none, includedWindowIDs: Set<CGWindowID> = []) {
        guard !overlay.isActive, preparation == nil else { return followUp.finish(nil) }
        cancelSelfTimer()
        previousArea = rect
        lastArea = rect
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        runCaptureTask(for: followUp) { [self] in
            await captureArea(rect, appName: app, windowTitle: title, followUp: followUp, includedWindowIDs: includedWindowIDs)
        }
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
        overlay.onCaptureMethodChange = { [weak self] method in self?.settings.lastCaptureMethod = method }
        overlay.hiddenChrome = settings.screenshotHiddenChrome
        overlay.onWindowSnapshotError = { [weak self] frame in
            guard let self else { return }
            let message = String(localized: "The window couldn’t be captured. Try again.")
            NSSound.beep()
            notice.show(message, near: displays.layout.visibleCenter(of: frame) ?? NSEvent.mouseLocation)
        }
    }

    /// The area last taken since OhMyShot opened, in Capture Area (or by the URL API's `capture-area`) or in All-In-One
    /// whatever it was for: what L brings back, ahead of an area Settings keep for All-In-One.
    private var lastArea: CGRect?

    // MARK: All-In-One

    /// All-In-One's area's text, with selected windows for attribution and the frozen area, when held still.
    var allInOneText: ((CGRect, CapturedFrame?, [WindowTarget]) -> Void)?
    var allInOneTextWithPolicy: ((CGRect, CapturedFrame?, [WindowTarget], _ copiesToClipboard: Bool, _ allowsCloud: Bool) -> Void)?
    var onCaptureWindowsText: (([WindowTarget], _ copiesToClipboard: Bool) -> Void)?
    var onCaptureWindowsTextWithPolicy: (([WindowTarget], _ copiesToClipboard: Bool, _ allowsCloud: Bool) -> Void)?
    /// A scrolling capture of All-In-One's area, started at once.
    var allInOneScroll: ((CGRect) -> Void)?
    var allInOneScrollWithOptions: ((CGRect, CGWindowID?, ResolvedCaptureOptions?, Bool) -> Void)?
    /// All-In-One about to turn into Measure, with whether its session may touch the clipboard.
    var allInOneWillMeasure: ((Bool) -> Void)?
    var allInOneWillMeasureWithOptions: ((Bool, ResolvedCaptureOptions?) -> Void)?
    /// A recording All-In-One set up: what, where, with what, and the app in front.
    var onRecord: ((RecordingTarget, DisplayInfo, RecordingChoices, String?) -> Void)?
    /// All-In-One asked to translate the text in an area (or composited window frame).
    var allInOneTranslateWithPolicy: ((CGRect, CapturedFrame?, [WindowTarget], Bool) -> Void)?
    /// All-In-One asked to translate selected windows directly.
    var onTranslateWindowsWithPolicy: (([WindowTarget], Bool) -> Void)?
    /// A recording All-In-One set up was cancelled, leaving a camera preview to put away.
    var recordingSetupCancelled: (() -> Void)?
    /// Whether an upload destination is set up, for All-In-One's Upload.
    var canUpload: (() -> Bool)?

    struct OverlayCaptureContext {
        let app: String?
        let title: String?
        let copiesToClipboard: Bool
        let allowsCloud: Bool
        let followUp: CaptureFollowUp
    }

    /// All-In-One: choose an area, adjust it, then take it any way: capture it (and copy, save, annotate, pin, or
    /// upload it), read its text, capture it scrolling, or record it. A window or the whole screen is captured at
    /// once. The area last taken comes back framed while Settings keep it; `area` (global points, the URL API's)
    /// comes instead.
    /// - Parameters:
    ///   - copiesToClipboard: false for scripted checks, which never touch the clipboard.
    ///   - freezes: whether the screen holds still; nil follows the setting.
    func allInOne(
        choosing area: CGRect? = nil, copiesToClipboard: Bool = true, freezes: Bool? = nil,
        options captureOptions: ResolvedCaptureOptions? = nil, allowsCloud: Bool = true
    ) {
        guard !overlay.isActive, preparation == nil else { return }
        cancelSelfTimer()
        let context = OverlayCaptureContext(
            app: NSWorkspace.shared.frontmostApplication?.localizedName,
            title: frontWindowTitle(),
            copiesToClipboard: copiesToClipboard,
            allowsCloud: allowsCloud,
            followUp: CaptureFollowUp(options: captureOptions)
        )
        let effective = effectiveOptions(captureOptions)
        overlay.freezesScreen = freezes ?? effective.freezesScreen
        let options = OverlayController.SessionOptions(
            allInOne: .init(
                offersUpload: canUpload?() ?? false, showsCopy: !effective.copies,
                windowSnapshots: .init(shadow: effective.windowShadow, showsCursor: effective.showsPointer),
                selfTimerDelay: effective.selfTimerDelay
            ),
            overrides: sessionOverrides(for: captureOptions)
        )
        let start = area ?? rememberedAllInOneArea(for: captureOptions)
        runWithTemporaryDesktopCover(hidesDesktopIcons: effective.hidesDesktopIcons, followUp: context.followUp) { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); return }
            overlay.onAnnotate = { [weak self] request in
                desktopHide?.release()
                self?.annotateInPlace(
                    request, appName: context.app, windowTitle: context.title,
                    copiesToClipboard: copiesToClipboard, options: captureOptions, remembersAllInOneArea: true
                )
            }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlay.onWillMeasure = { [weak self] in
                guard let self else { return }
                if let allInOneWillMeasureWithOptions { allInOneWillMeasureWithOptions(copiesToClipboard, captureOptions) }
                else if captureOptions == nil { allInOneWillMeasure?(copiesToClipboard) }
                else { overlay.onCaptureMeasurement = nil }
            }
            overlayRequestID = context.followUp.requestID
            overlay.begin(mode: .area, options: options, choosing: start) { [weak self] outcome, scrollingWindowID in
                guard let self else { desktopHide?.release(); return }
                if overlayRequestID == context.followUp.requestID { overlayRequestID = nil }
                if let area = outcome.takenArea { lastArea = area }
                handleAllInOneOverlayOutcome(outcome, scrollingWindowID: scrollingWindowID, context: context, desktopHide: desktopHide)
            }
        }
    }


    func handleAllInOneWindowSnapshots(_ outcome: OverlayController.Outcome, context: OverlayCaptureContext) {
        guard case .allInOneWindowSnapshots(let snapshots, let action, let area, let display, let attribution, let modifiers) = outcome else {
            return
        }
        if let area {
            noteLastArea(area)
            if let display { remember(area, on: display) }
        }
        var followUp = context.followUp
        followUp.action = action
        let layout = displays.layout
        runCaptureTask(for: followUp) { [self] in
            await deliverWindowSnapshots(
                snapshots, layout: layout, attribution: attribution, modifiers: modifiers,
                copiesToClipboard: context.copiesToClipboard, followUp: followUp
            )
        }
    }


    private func deliverWindowSnapshots(
        _ snapshots: [WindowSnapshot], layout: DisplayLayout, attribution: WindowTarget, modifiers: NSEvent.ModifierFlags,
        copiesToClipboard: Bool, followUp: CaptureFollowUp
    ) async {
        guard let frame = WindowSnapshot.composite(snapshots, in: layout) else {
            Log.capture.error("Window snapshot composition failed for \(attribution.ownerName, privacy: .private)")
            reportCaptureFailure()
            return followUp.finish(nil)
        }
        let pictureFrame = WindowSnapshot.outputPictureFrame(snapshots, in: layout)
        let scale = WindowSnapshot.outputScale(snapshots)
        let background = await windowBackground(
            for: frame, optionHeld: modifiers.contains(.option), pixelsPerPoint: scale, pictureFrame: pictureFrame, options: followUp.options
        )
        await deliver(
            frame, appName: attribution.ownerName, windowTitle: attribution.title, copiesToClipboard: copiesToClipboard,
            background: background, pixelsPerPoint: scale, followUp: followUp
        )
    }

    /// Keeps All-In-One's area for next time, while Settings say to; the whole display is no area to keep.
    func annotateArea(copiesToClipboard: Bool = true, options: ResolvedCaptureOptions? = nil) {
        guard !overlay.isActive, preparation == nil else { return }
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        let effective = effectiveOptions(options)
        let followUp = CaptureFollowUp(options: options)
        runWithTemporaryDesktopCover(hidesDesktopIcons: effective.hidesDesktopIcons, followUp: followUp) { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); return }
            overlay.onAnnotate = { [weak self] request in
                desktopHide?.release()
                self?.annotateInPlace(request, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard, options: options)
            }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlayRequestID = followUp.requestID
            overlay.begin(mode: .area, purpose: .annotate, options: .init(overrides: sessionOverrides(for: options))) { [weak self] outcome in
                desktopHide?.release()
                guard let self else { return }
                if overlayRequestID == followUp.requestID { overlayRequestID = nil }
                if case .color(let color, let point, _, let modifiers, let keyboard) = outcome { onColor?(color, point, modifiers, keyboard) }
            }
        }
    }

    private struct InPlaceContext {
        let display: DisplayInfo
        let appName: String?
        let windowTitle: String?
        let copiesToClipboard: Bool
        let options: ResolvedCaptureOptions?
        let remembersAllInOneArea: Bool

        func capturedFrame(from result: InPlaceAnnotationView.Result) -> CapturedFrame {
            CapturedFrame(image: result.capture, hdrImage: nil, displayID: display.id, frame: CGRect(
                x: display.frame.minX + result.area.minX, y: display.frame.maxY - result.area.maxY,
                width: result.area.width, height: result.area.height
            ))
        }
    }

    private enum InPlaceFinish {
        case copy
        case save
        case openInEditor
        case pin
        case upload
    }

    private func annotateInPlace(
        _ request: OverlayController.AnnotationRequest, appName: String?, windowTitle: String?,
        copiesToClipboard: Bool, options: ResolvedCaptureOptions? = nil, remembersAllInOneArea: Bool = false
    ) {
        let display = request.display
        let host = request.host
        // The overlay is y up in global points; the frozen frame is y down from the display's corner.
        let area = CGRect(
            x: request.area.minX - display.frame.minX, y: display.frame.maxY - request.area.maxY,
            width: request.area.width, height: request.area.height
        )
        let scale = CGFloat(request.frame.image.width) / max(display.frame.width, 1)
        let context = InPlaceContext(
            display: display, appName: appName, windowTitle: windowTitle,
            copiesToClipboard: copiesToClipboard, options: options, remembersAllInOneArea: remembersAllInOneArea
        )
        let actions = makeInPlaceActions(context: context)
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

    private func makeInPlaceActions(context: InPlaceContext) -> InPlaceAnnotationView.Actions {
        var actions = InPlaceAnnotationView.Actions(
            copy: { [weak self] in self?.finishInPlace($0, mode: .copy, context: context) },
            save: { [weak self] in self?.finishInPlace($0, mode: .save, context: context) },
            openInEditor: { [weak self] in self?.finishInPlace($0, mode: .openInEditor, context: context) },
            cancel: { [weak self] in self?.overlay.cancel() }
        )
        // Pin as Capture Area and Pin does (kept with the marks, no card, nothing copied), and Upload as the URL API's
        // upload does, offered only while there is somewhere to upload to.
        actions.pin = { [weak self] in self?.finishInPlace($0, mode: .pin, context: context) }
        if canUpload?() == true {
            actions.upload = { [weak self] in self?.finishInPlace($0, mode: .upload, context: context) }
        }
        return actions
    }

    private func finishInPlace(_ result: InPlaceAnnotationView.Result, mode: InPlaceFinish, context: InPlaceContext) {
        // The overlay goes first, so the screen comes back at once; the result renders after.
        let captured = context.capturedFrame(from: result)
        noteLastArea(captured.frame)
        if context.remembersAllInOneArea { remember(captured.frame, on: context.display) }
        overlay.finishAnnotation()
        Task {
            switch mode {
            case .copy:
                await deliver(
                    captured, appName: context.appName, windowTitle: context.windowTitle,
                    copiesToClipboard: context.copiesToClipboard, marks: result.document, copy: .always, area: captured.frame,
                    followUp: CaptureFollowUp(options: context.options)
                )
            case .save:
                await deliver(
                    captured, appName: context.appName, windowTitle: context.windowTitle,
                    copiesToClipboard: context.copiesToClipboard, marks: result.document, savesCopy: true, area: captured.frame,
                    followUp: CaptureFollowUp(options: context.options)
                )
            case .openInEditor:
                await deliver(
                    captured, appName: context.appName, windowTitle: context.windowTitle,
                    marks: result.document, playsSound: false, area: captured.frame,
                    followUp: CaptureFollowUp(action: .annotate, options: context.options)
                )
            case .pin:
                await deliver(
                    captured, appName: context.appName, windowTitle: context.windowTitle,
                    marks: result.document, area: captured.frame, followUp: CaptureFollowUp(action: .pin, options: context.options)
                )
            case .upload:
                await deliver(
                    captured, appName: context.appName, windowTitle: context.windowTitle,
                    copiesToClipboard: context.copiesToClipboard, marks: result.document, area: captured.frame,
                    followUp: CaptureFollowUp(action: .upload, options: context.options)
                )
            }
        }
    }

    /// The displays changed: what is being chosen is cancelled, as the screen it was chosen on is not the one showing
    /// now, but in-place annotation goes on while its display is there as it was. Once it is not, marks drawn there are
    /// not thrown away unasked, as Escape and Cancel never do: they go on in the editor, as Open in Editor takes them.
    func displaysChanged(to layout: DisplayLayout) {
        if let id = preparingRequestID { cancelRequest(id) }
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
        var followUp = followUp
        followUp.action = .pin
        begin(
            mode: .area, freezes: freezes, followUp: followUp,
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
    func selfTimer(
        copiesToClipboard: Bool = true, freezes: Bool? = nil, delay: Int? = nil, cancelKeys: String? = nil,
        followUp: CaptureFollowUp = .none
    ) {
        if countdown.isRunning {
            cancelSelfTimer()
            return followUp.finish(nil)
        }
        guard !overlay.isActive, preparation == nil else { return followUp.finish(nil) }
        let effective = effectiveOptions(followUp.options)
        overlay.freezesScreen = freezes ?? effective.freezesScreen
        configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
        let initialDelay = delay ?? effective.selfTimerDelay
        // What is captured is the screen once the time is up: the frozen one, pointer or not, is only for choosing on.
        let sessionOptions = OverlayController.SessionOptions(
            recapturesLive: true, selfTimerDelay: initialDelay, overrides: sessionOverrides(for: followUp.options)
        )
        overlayRequestID = followUp.requestID
        overlay.begin(mode: .area, options: sessionOptions) { [weak self] outcome in
            guard let self else { return followUp.finish(nil) }
            handleSelfTimerOutcome(outcome, initialDelay: initialDelay, copiesToClipboard: copiesToClipboard,
                                   cancelKeys: cancelKeys, followUp: followUp)
        }
    }

    private func handleSelfTimerOutcome(
        _ outcome: OverlayController.Outcome, initialDelay: Int, copiesToClipboard: Bool, cancelKeys: String?, followUp: CaptureFollowUp
    ) {
        if overlayRequestID == followUp.requestID { overlayRequestID = nil }
        let seconds = self.overlay.currentSelfTimerDelay ?? initialDelay
        if let target = SelfTimerTarget(outcome) {
            if case .area(let rect) = target { noteLastArea(rect) }
            return countDown(to: target, seconds: seconds, copiesToClipboard: copiesToClipboard, cancelKeys: cancelKeys, followUp: followUp)
        }
        if case .color(let color, let point, _, let modifiers, let keyboard) = outcome { onColor?(color, point, modifiers, keyboard) }
        followUp.finish(nil)
    }

    /// Stops a running Self-Timer; nothing is captured.
    func cancelSelfTimer() {
        guard countdown.isRunning else { return }
        countdown.cancel()
        finishCancelledSelfTimer()
    }

    /// Cancels an active capture overlay or running Self-Timer countdown (e.g. when a Shortcuts intent is cancelled).
    func cancelInteractiveCapture() {
        if let preparation { cancelRequest(preparation.followUp.requestID) }
        for id in Array(captureTasks.keys) { cancelRequest(id) }
        if overlay.isActive { overlay.cancel() }
        cancelSelfTimer()
    }

    func cancelInteractiveCapture(requestID: UUID) {
        cancelRequest(requestID)
    }

    func cancelRequest(_ id: UUID) {
        if let work = preparation, work.followUp.requestID == id {
            preparation = nil
            work.cancel()
        }
        if overlayRequestID == id { overlay.cancel() }
        if timerFollowUp?.requestID == id { cancelSelfTimer() }
        captureTasks.removeValue(forKey: id)?.cancel()
    }

    private func finishCancelledSelfTimer() {
        let cancelled = timerFollowUp
        timerFollowUp = nil
        cancelled?.finish(nil)
        Log.capture.notice("Self-Timer cancelled")
        VoiceOver.announce(String(localized: "Self-Timer cancelled."))
    }

    func countDown(
        to target: SelfTimerTarget, seconds: Int, copiesToClipboard: Bool, cancelKeys: String? = nil, followUp: CaptureFollowUp
    ) {
        let keys = cancelKeys ?? selfTimerKeys?()
        VoiceOver.announce(keys.map { String(localized: "Capturing in \(seconds) seconds. Press \($0) again to cancel.") }
            ?? String(localized: "Capturing in \(seconds) seconds. Choose Cancel Self-Timer in the menu bar to cancel."))
        timerFollowUp = followUp
        countdown.start(seconds: seconds, area: target.outline, layout: displays.layout, onCancel: { [weak self] in
            self?.finishCancelledSelfTimer()
        }) { [weak self] in
            guard let self else { return followUp.finish(nil) }
            fireSelfTimer(target, copiesToClipboard: copiesToClipboard, followUp: followUp)
        }
    }

    private func fireSelfTimer(_ target: SelfTimerTarget, copiesToClipboard: Bool, followUp: CaptureFollowUp) {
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
        if fireDemoTimer(target, followUp: followUp) { return }
        #endif
        runCaptureTask(for: followUp) {
            switch target {
            case .area(let rect): await self.captureArea(rect, appName: app, windowTitle: title, copiesToClipboard: copiesToClipboard, followUp: followUp)
            case .window(let window, let modifiers):
                await self.captureWindow(window, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers)
            case .windows(let windows, let modifiers):
                await self.captureWindows(windows, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers)
            }
        }
    }

    #if DEBUG
    private func fireDemoTimer(_ target: SelfTimerTarget, followUp: CaptureFollowUp) -> Bool {
        guard let stand = selfTimerCapture, case .area(let rect) = target else { return false }
        if let frame = stand(rect) {
            runCaptureTask(for: followUp) { await self.deliver(frame, appName: "Demo", copiesToClipboard: false, followUp: followUp) }
        } else { followUp.finish(nil) }
        return true
    }
    #endif

    /// The area last chosen for a capture, in global points: what Capture Previous Area takes again.
    var previousArea: CGRect?

    /// Captures the area chosen last, as it is on screen now, falling back to the remembered area across launches.
    /// Does nothing, but beep, before any was chosen.
    func capturePreviousArea(followUp: CaptureFollowUp = .none) {
        guard !overlay.isActive, preparation == nil, let rect = previousArea ?? settings.allInOneArea?.area(in: displays.layout) else {
            NSSound.beep()
            return followUp.finish(nil)
        }
        noteLastArea(rect)
        cancelSelfTimer()
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        runCaptureTask(for: followUp) { [self] in await captureArea(rect, appName: app, windowTitle: title, followUp: followUp) }
    }

    /// Preview an app's window, including full-screen Spaces, then capture it independently.
    func captureWindow(followUp: CaptureFollowUp = .none) {
        begin(mode: .windowPicker, followUp: followUp)
    }

    /// Captures the whole display under the pointer.
    func captureFullscreen(followUp: CaptureFollowUp = .none, includedWindowIDs: Set<CGWindowID> = []) {
        cancelSelfTimer()
        if let preparation { cancelRequest(preparation.followUp.requestID) }
        if overlay.annotationDisplay != nil, let inPlaceView {
            inPlaceView.openInEditorIfMarked()
            guard overlay.annotationDisplay == nil || inPlaceView.session.document.items.isEmpty else { return followUp.finish(nil) }
        }
        if overlay.isActive { overlay.cancel() }
        guard let display = displays.layout.pointerDisplay else { return followUp.finish(nil) }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName
        let title = frontWindowTitle()
        let effective = effectiveOptions(followUp.options)
        let desktopHide = effective.hidesDesktopIcons ? desktopIcons.map(TemporaryDesktopHide.init) : nil
        runCaptureTask(for: followUp, desktopHide: desktopHide) { [self] in
            await desktopHide?.waitForRefresh()
            guard !Task.isCancelled else { return followUp.finish(nil) }
            let probe = LatencyProbe("capture.fullscreen")
            do {
                let frame = try await capturer.captureDisplay(
                    display, dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: effective.wantsHDR, on: display),
                    showsCursor: effective.showsPointer, includedWindowIDs: includedWindowIDs,
                    hiding: settings.screenshotHiddenChrome
                )
                desktopHide?.release()
                probe.end()
                try Task.checkCancellation()
                await deliver(frame, appName: app, windowTitle: title, followUp: followUp)
            } catch {
                desktopHide?.release()
                guard !Task.isCancelled else { return followUp.finish(nil) }
                Log.capture.error("Fullscreen capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
                reportCaptureFailure()
                followUp.finish(nil)
            }
        }
    }

    /// Says the failure by the pointer, which VoiceOver hears read; the beep alone told a sighted user nothing.
    func reportCaptureFailure() {
        NSSound.beep()
        notice.show(String(localized: "The capture failed."), near: NSEvent.mouseLocation, duration: .milliseconds(2500))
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
        desktopHide existingDesktopHide: TemporaryDesktopHide? = nil, includedWindowIDs: Set<CGWindowID> = []
    ) async {
        let effective = effectiveOptions(followUp.options)
        let desktopHide: TemporaryDesktopHide?
        if let existingDesktopHide {
            desktopHide = existingDesktopHide
        } else if effective.hidesDesktopIcons, let cover = desktopIcons {
            desktopHide = TemporaryDesktopHide(cover)
            captureTasks[followUp.requestID]?.desktopHide = desktopHide
            await desktopHide?.waitForRefresh()
        } else {
            desktopHide = nil
        }
        guard !Task.isCancelled else { desktopHide?.release(); return followUp.finish(nil) }
        let probe = LatencyProbe("capture.region")
        let cursor = effective.showsPointer ? Self.cursorOverlay(at: NSEvent.mouseLocation) : nil
        let drawsCursor = !transientSnapshots.isEmpty && cursor != nil
        let capturedShowsCursor = effective.showsPointer && !drawsCursor
        do {
            let visibleBefore = Set(WindowCatalog.snapshot(layout: displays.layout, excludingPID: getpid()).map(\.id))
            let captured = try await capturer.captureArea(
                rect, in: displays.layout, wantsHDR: effective.wantsHDR, showsCursor: capturedShowsCursor, includedWindowIDs: includedWindowIDs,
                hiding: settings.screenshotHiddenChrome
            )
            try Task.checkCancellation()
            let visibleAfter = Set(WindowCatalog.snapshot(layout: displays.layout, excludingPID: getpid()).map(\.id))
            let patchesToRestore = transientSnapshots.filter {
                $0.needsRestoration(visibleBefore: visibleBefore, visibleAfter: visibleAfter)
            }
            let restored = captured.restoringTransientContent(from: patchesToRestore, cursor: drawsCursor ? cursor : nil)
            let frame: CapturedFrame
            if let restored {
                frame = restored
            } else if effective.showsPointer && !capturedShowsCursor {
                frame = try await capturer.captureArea(
                    rect, in: displays.layout, wantsHDR: effective.wantsHDR, showsCursor: true, includedWindowIDs: includedWindowIDs,
                    hiding: settings.screenshotHiddenChrome
                )
            } else {
                frame = captured
            }
            desktopHide?.release()
            probe.end()
            try Task.checkCancellation()
            await deliver(frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, area: rect, followUp: followUp)
        } catch {
            desktopHide?.release()
            guard !Task.isCancelled else { return followUp.finish(nil) }
            Log.capture.error("Region capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            reportCaptureFailure()
            followUp.finish(nil)
        }
    }

    /// Takes a finished measurement from its frozen screen through the normal screenshot settings.
    /// The overlay has already gone; this never reads the screen again.
    func deliverMeasuredCapture(_ frame: CapturedFrame, appName: String?, windowTitle: String?, copiesToClipboard: Bool = true, options: ResolvedCaptureOptions? = nil) {
        previousArea = frame.frame
        Task { await self.deliver(frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard, followUp: CaptureFollowUp(options: options)) }
    }

    // MARK: Private

    func effectiveOptions(_ options: ResolvedCaptureOptions?) -> ResolvedCaptureOptions {
        options ?? ResolvedCaptureOptions(settings: settings)
    }

    private func sessionOverrides(for options: ResolvedCaptureOptions?) -> OverlayController.SessionOverrides {
        options.map(OverlayController.SessionOverrides.init(resolved:)) ?? OverlayController.SessionOverrides()
    }

    private func begin(
        mode: OverlayController.Mode, copiesToClipboard: Bool = true, freezes: Bool? = nil, area: CGRect? = nil,
        followUp: CaptureFollowUp = .none, includingLauncherWindowID: CGWindowID? = nil, remembersMethod: Bool = false
    ) {
        guard !overlay.isActive, preparation == nil else { return followUp.finish(nil) }
        // A new capture replaces a Self-Timer still counting down, rather than leaving it under the overlay.
        cancelSelfTimer()
        let context = OverlayCaptureContext(
            app: NSWorkspace.shared.frontmostApplication?.localizedName,
            title: frontWindowTitle(),
            copiesToClipboard: copiesToClipboard,
            allowsCloud: false,
            followUp: followUp
        )
        let effective = effectiveOptions(followUp.options)
        overlay.freezesScreen = freezes ?? effective.freezesScreen
        let sessionOptions = OverlayController.SessionOptions(
            windowSelectionSnapshots: .init(shadow: effective.windowShadow, showsCursor: effective.showsPointer),
            overrides: sessionOverrides(for: followUp.options), remembersMethod: remembersMethod
        )
        let startOverlay: (TemporaryDesktopHide?) -> Void = { [weak self] desktopHide in
            guard let self, !overlay.isActive else { desktopHide?.release(); followUp.finish(nil); return }
            configureCaptureOverlay(copiesToClipboard: copiesToClipboard)
            overlayRequestID = followUp.requestID
            overlay.begin(
                mode: mode, options: sessionOptions, choosing: area, includingOwnWindowID: includingLauncherWindowID,
                transientCaptureWantsHDR: effective.wantsHDR
            ) { [weak self] outcome in
                guard let self else { desktopHide?.release(); return followUp.finish(nil) }
                if overlayRequestID == followUp.requestID { overlayRequestID = nil }
                let transientSnapshots = overlay.transientCaptureSnapshots
                if let area = outcome.takenArea { lastArea = area }
                handleBeginOutcome(outcome, context: context, transientSnapshots: transientSnapshots, desktopHide: desktopHide)
            }
        }
        // Capture Window uses the Window Picker and captures desktop-independent windows, so skip temporary desktop cover.
        if mode == .windowPicker {
            startOverlay(nil)
        } else {
            runWithTemporaryDesktopCover(hidesDesktopIcons: effective.hidesDesktopIcons, followUp: followUp, startOverlay)
        }
    }

    private func handleBeginOutcome(
        _ outcome: OverlayController.Outcome, context: OverlayCaptureContext,
        transientSnapshots: [TransientCaptureSnapshot], desktopHide: TemporaryDesktopHide?
    ) {
        if captureWindowOutcome(outcome, context: context, desktopHide: desktopHide) { return }
        switch outcome {
        case .region(let rect, _, _, let frozen):
            handleRegionOutcome(rect, frozen: frozen, context: context, transientSnapshots: transientSnapshots, desktopHide: desktopHide)
        case .color(let color, let point, _, let modifiers, let keyboard):
            desktopHide?.release()
            onColor?(color, point, modifiers, keyboard)
            context.followUp.finish(nil)
        case .annotated, .record, .scroll, .allInOne, .allInOneWindows, .allInOneWindowSnapshots, .window, .windows, .cancelled:
            desktopHide?.release()
            context.followUp.finish(nil)
        }
    }

    private func handleRegionOutcome(
        _ rect: CGRect, frozen: CapturedFrame?, context: OverlayCaptureContext,
        transientSnapshots: [TransientCaptureSnapshot], desktopHide: TemporaryDesktopHide?
    ) {
        previousArea = rect
        if let frozen {
            desktopHide?.release()
            runCaptureTask(for: context.followUp) { [self] in
                await deliver(
                    frozen, appName: context.app, windowTitle: context.title, copiesToClipboard: context.copiesToClipboard, area: rect,
                    followUp: context.followUp
                )
            }
        } else {
            runCaptureTask(for: context.followUp, desktopHide: desktopHide) { [self] in
                await captureArea(
                    rect, appName: context.app, windowTitle: context.title, copiesToClipboard: context.copiesToClipboard,
                    followUp: context.followUp, transientSnapshots: transientSnapshots, desktopHide: desktopHide
                )
            }
        }
    }

    func captureWindowOutcome(_ outcome: OverlayController.Outcome, context: OverlayCaptureContext, desktopHide: TemporaryDesktopHide?) -> Bool {
        switch outcome {
        case .window(let target, let modifiers):
            captureSingleWindowOutcome(target, modifiers: modifiers, context: context, desktopHide: desktopHide)
        case .windows(let targets, let modifiers):
            captureMultipleWindowsOutcome(targets, modifiers: modifiers, context: context, desktopHide: desktopHide)
        default: return false
        }
        return true
    }

    private func captureSingleWindowOutcome(
        _ target: WindowTarget, modifiers: NSEvent.ModifierFlags, context: OverlayCaptureContext,
        desktopHide: TemporaryDesktopHide?
    ) {
        desktopHide?.release()
        let pregrab = overlay.pregrabbedWindow(for: target)
        let fallback = overlay.frozenWindowSnapshot(for: target)
        runCaptureTask(for: context.followUp) { [self] in
            await captureWindow(
                target, copiesToClipboard: context.copiesToClipboard, followUp: context.followUp,
                modifiers: modifiers, pregrab: pregrab, fallback: fallback
            )
        }
    }

    private func captureMultipleWindowsOutcome(
        _ targets: [WindowTarget], modifiers: NSEvent.ModifierFlags, context: OverlayCaptureContext,
        desktopHide: TemporaryDesktopHide?
    ) {
        desktopHide?.release()
        let ordered = overlay.orderedForComposition(targets)
        let pregrabs = targets.compactMap { overlay.pregrabbedWindow(for: $0) }
        let fallbacks = targets.compactMap { overlay.frozenWindowSnapshot(for: $0) }
        let selectionPixels = pregrabs.isEmpty && fallbacks.isEmpty ? nil : (pregrabs, fallbacks)
        runCaptureTask(for: context.followUp) { [self] in
            await captureWindows(
                ordered, copiesToClipboard: context.copiesToClipboard, followUp: context.followUp,
                modifiers: modifiers, selectionPixels: selectionPixels, attribution: targets.first
            )
        }
    }

    /// Captures a window on its own, with its shadow while Settings keep it, on the background Settings choose for
    /// windows; `modifiers` with Option, as the window was clicked, takes it the other way round.
    func captureWindow(
        _ target: WindowTarget, copiesToClipboard: Bool = true, followUp: CaptureFollowUp = .none,
        modifiers: NSEvent.ModifierFlags = [], clipTo: DisplayInfo? = nil,
        pregrab: WindowSnapshot? = nil, fallback: WindowSnapshot? = nil
    ) async {
        let probe = LatencyProbe("capture.window")
        let effective = effectiveOptions(followUp.options)
        do {
            var frame: CapturedFrame
            let scale: CGFloat
            var pictureFrame: CGRect?
            if let snapshot = try await captureSelectionSnapshotIfAvailable(
                target, pregrab: pregrab, fallback: fallback, effective: effective
            ) {
                frame = snapshot.frame
                scale = snapshot.pixelsPerPoint
                pictureFrame = snapshot.pictureFrame
            } else {
                frame = try await capturer.captureWindow(
                    target, shadow: effective.windowShadow, layout: displays.layout, showsCursor: effective.showsPointer
                )
                // Shadows can make the image larger than its window bounds.
                scale = displays.layout.display(id: frame.displayID)?.pixelsPerPoint ?? frame.pixelsPerPoint
                pictureFrame = frame.windowPictureFrame
            }
            try Task.checkCancellation()
            if let clipTo, !clipTo.frame.contains(frame.frame) {
                let sourcePicture = pictureFrame ?? WallpaperCrop.pictureFrame(
                    of: frame.image, window: frame.frame, pixelsPerPoint: scale
                )
                guard let clipped = frame.cropped(to: clipTo.frame, mappedFrom: sourcePicture, pixelsPerPoint: scale) else {
                    throw CaptureError.emptyResult
                }
                frame = CapturedFrame(image: clipped.image, hdrImage: clipped.hdrImage, displayID: clipTo.id, frame: clipped.frame)
                pictureFrame = clipped.frame
            }
            probe.end()
            let background = await windowBackground(
                for: frame, optionHeld: modifiers.contains(.option), pixelsPerPoint: scale,
                pictureFrame: pictureFrame, options: effective
            )
            await deliver(
                frame, appName: target.ownerName, windowTitle: target.title, copiesToClipboard: copiesToClipboard,
                background: background, pixelsPerPoint: scale, followUp: followUp
            )
        } catch CaptureError.windowNotFound {
            guard !Task.isCancelled else { return followUp.finish(nil) }
            tellWindowClosed(at: target.frame)
            followUp.finish(nil)
        } catch {
            guard !Task.isCancelled else { return followUp.finish(nil) }
            Log.capture.error("Window capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            reportCaptureFailure()
            followUp.finish(nil)
        }
    }

    private func captureSelectionSnapshotIfAvailable(
        _ target: WindowTarget, pregrab: WindowSnapshot?, fallback: WindowSnapshot?, effective: ResolvedCaptureOptions
    ) async throws -> WindowSnapshot? {
        if target.isOnScreenPopup {
            return try await captureSelectionSnapshot(target, pregrab: pregrab, fallback: fallback, effective: effective)
        }
        if pregrab != nil {
            return try await captureSelectionSnapshot(target, pregrab: pregrab, fallback: fallback, effective: effective)
        }
        guard fallback != nil else { return nil }
        return try await captureSelectionSnapshot(target, pregrab: pregrab, fallback: fallback, effective: effective)
    }

    private func captureSelectionSnapshot(
        _ target: WindowTarget, pregrab: WindowSnapshot?, fallback: WindowSnapshot?, effective: ResolvedCaptureOptions
    ) async throws -> WindowSnapshot {
        if let snapshot = pregrab ?? (target.isFocusSensitiveWindow ? fallback : nil) { return snapshot }
        do {
            return try await capturer.captureWindowSelectionSnapshot(
                target, shadow: effective.windowShadow, layout: displays.layout, showsCursor: effective.showsPointer
            )
        } catch {
            try Task.checkCancellation()
            guard let fallback else { throw error }
            return fallback
        }
    }

    func captureWindows(
        _ targets: [WindowTarget], copiesToClipboard: Bool = true, followUp: CaptureFollowUp = .none,
        modifiers: NSEvent.ModifierFlags = [],
        selectionPixels: (pregrabs: [WindowSnapshot], fallbacks: [WindowSnapshot])? = nil,
        attribution: WindowTarget? = nil
    ) async {
        guard let first = targets.first else { return followUp.finish(nil) }
        let source = attribution ?? first
        if targets.count == 1 {
            await captureWindow(
                first, copiesToClipboard: copiesToClipboard, followUp: followUp, modifiers: modifiers,
                pregrab: selectionPixels?.pregrabs.first, fallback: selectionPixels?.fallbacks.first
            )
            return
        }
        let probe = LatencyProbe("capture.window")
        let effective = effectiveOptions(followUp.options)
        do {
            let frame: CapturedFrame
            let scale: CGFloat?
            let pictureFrame: CGRect?
            if let selectionPixels {
                var snapshots: [WindowSnapshot] = []
                for target in targets {
                    snapshots.append(try await captureSelectionSnapshot(
                        target,
                        pregrab: selectionPixels.pregrabs.first { $0.target.id == target.id },
                        fallback: selectionPixels.fallbacks.first { $0.target.id == target.id },
                        effective: effective
                    ))
                }
                guard let composite = WindowSnapshot.composite(snapshots) else { throw CaptureError.emptyResult }
                frame = composite
                scale = WindowSnapshot.outputScale(snapshots)
                pictureFrame = snapshots.reduce(CGRect.null) { $0.union($1.pictureFrame) }
            } else {
                frame = try await capturer.captureWindows(
                    targets, shadow: effective.windowShadow, layout: displays.layout, showsCursor: effective.showsPointer
                )
                scale = displays.layout.display(id: frame.displayID)?.pixelsPerPoint
                pictureFrame = nil
            }
            try Task.checkCancellation()
            probe.end()
            let background = await windowBackground(
                for: frame, optionHeld: modifiers.contains(.option), pixelsPerPoint: scale, pictureFrame: pictureFrame, options: effective
            )
            await deliver(
                frame, appName: source.ownerName, windowTitle: source.title, copiesToClipboard: copiesToClipboard, background: background,
                pixelsPerPoint: scale, followUp: followUp
            )
        } catch CaptureError.windowNotFound {
            guard !Task.isCancelled else { return followUp.finish(nil) }
            tellWindowClosed(at: targets.combinedFrame ?? first.frame)
            followUp.finish(nil)
        } catch {
            guard !Task.isCancelled else { return followUp.finish(nil) }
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
}
