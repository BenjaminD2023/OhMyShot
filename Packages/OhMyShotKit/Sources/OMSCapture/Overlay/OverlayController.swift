import AppKit
import ScreenCaptureKit
import CoreGraphics
import OMSCore
import OMSDesign
import OSLog
import QuartzCore

/// Runs one selection session across every display.
///
/// The overlay appears first and the captures follow: the panels order front on the hotkey, then each
/// display's frame loads in the background (the pointer's display first), for the loupe, or as the
/// backdrop when the screen is frozen. A frozen session lets the pointer through its panels and leaves
/// the keyboard where it is until the pointer's display is captured: whatever had them (a hover card, a
/// tooltip, an open menu) is still there when the frame is taken. Only then does the overlay take them.
public final class OverlayController {
    public enum Outcome: Sendable {
        /// `modifiers` are the keys held when the mouse was released (Capture Text opens the OCR panel
        /// with Option), read from that event: a later global read would race the keys' release.
        /// The area may cross displays; `display` is the one holding most of it. `frozen` is the area as it
        /// was frozen on screen, put together from each display's part; nil when the screen was live (or a
        /// display's frame had not arrived), and the area is captured now instead.
        case region(CGRect, display: DisplayInfo, modifiers: NSEvent.ModifierFlags, frozen: CapturedFrame?)
        case window(WindowTarget, modifiers: NSEvent.ModifierFlags)
        case windows([WindowTarget], modifiers: NSEvent.ModifierFlags)
        /// In-place annotation finished (`finishAnnotation`); its own handler has the result.
        case annotated
        /// A color taken off the frozen screen (the color picker, or C over a capture's magnifier), where
        /// it was, the keys held as it was taken (Option asks for the color card), and whether a key took it,
        /// so what follows can take the keyboard too.
        case color(ScreenColor, at: CGPoint, display: DisplayInfo, modifiers: NSEvent.ModifierFlags, keyboard: Bool)
        /// What to record and what to record with it, set on the recording bar; Record was pressed.
        case record(RecordingTarget, display: DisplayInfo, choices: RecordingChoices)
        /// The area of a scrolling capture, in global points, set on the scrolling bar; Start (or Auto-scroll,
        /// `autoScrolls`) was pressed.
        case scroll(CGRect, display: DisplayInfo, autoScrolls: Bool)
        /// All-In-One's area (global points, on one display) and what to do with it; `frozen` as for a region. A
        /// recording chosen there is set up in the same session, and ends it as `record`.
        case allInOne(AllInOneChoice, CGRect, display: DisplayInfo, frozen: CapturedFrame?)
        /// All-In-One's selected windows are framed by the setup bar before the final action. The area is their union
        /// for text and scrolling actions; screenshots use the original targets for native multi-window capture.
        case allInOneWindows(AllInOneChoice, [WindowTarget], CGRect, display: DisplayInfo, frozen: CapturedFrame?)
        /// Confirmed source pixels, in back-to-front drawing order.
        case allInOneWindowSnapshots(
            [WindowSnapshot], action: CaptureAction?, area: CGRect?, display: DisplayInfo?,
            attribution: WindowTarget, modifiers: NSEvent.ModifierFlags
        )
        case cancelled

        /// The area this outcome took, in global points, for L to bring back: a region, All-In-One's area whatever it
        /// was for, a scrolling capture's, or what was recorded unless it was a window; nil for a window, a color, an
        /// annotation, or nothing.
        public var takenArea: CGRect? {
            switch self {
            case .region(let rect, _, _, _), .allInOne(_, let rect, _, _), .allInOneWindows(_, _, let rect, _, _), .scroll(let rect, _, _): rect
            case .allInOneWindowSnapshots(_, _, let area, _, _, _): area
            case .record(.area(let rect), _, _): rect
            case .record(.display, let display, _): display.frame
            case .record(.window, _, _), .window, .windows, .annotated, .color, .cancelled: nil
            }
        }
    }

    /// What the capture is for: a screenshot, or text to copy. Text gets a lighter overlay: no All-In-One
    /// bar (its modes are screenshot modes), no dimming, no magnifier or readings, the system crosshair.
    public enum Purpose: Sendable {
        case screenshot
        case text
        /// Mark up the selection in place: the screen freezes, and once an area (or a window) is chosen
        /// the overlay stays, handing its display's frozen frame to `onAnnotate`.
        case annotate
        /// Take a color off the frozen screen: a click, Return, or C takes the pixel under the crosshair.
        case color
        /// Measure the frozen screen: from the pointer out to the nearest edges, or a box snapped to what it
        /// holds.
        case measure
        /// Choose what to record on the live screen: an area of one display, a window, or a click for the
        /// whole display. The overlay then stays, the choice framed with the recording bar under it, until
        /// Record or Escape.
        case record
        /// Choose the part of the live screen that scrolls, an area of one display or a window's frame, for a
        /// scrolling capture. The overlay then stays, the area framed with the scrolling bar under it, until
        /// Start or Escape.
        case scroll
    }

    /// What in-place annotation is given once its area is chosen: the view to host its interface (the
    /// overlay of that display, y up, covering the display), the display, the chosen area in global
    /// points, and the display's frozen frame. End it with `finishAnnotation()` or `cancel()`.
    public struct AnnotationRequest {
        public let host: NSView
        public let display: DisplayInfo
        public let area: CGRect
        public let frame: CapturedFrame
        /// Shows the overlay's magnifier on a point in `host`'s points while the selection's edge is dragged; nil
        /// hides it.
        public let showEdgeLoupe: (CGPoint?) -> Void
        /// Finds the codes in the selection, for chips over them.
        public let codes: CodeFinder?
    }

    /// Capture Area changed between choosing an area and pointing at windows (Space, or the bar's Area and Window),
    /// in a session begun with `SessionOptions.remembersMethod`: the way it opens next time.
    public var onCaptureMethodChange: ((CaptureMethod) -> Void)?

    /// Starts in-place annotation over the overlay; set by whoever owns the annotation interface.
    public var onAnnotate: ((AnnotationRequest) -> Void)?

    /// What the recording bar starts with; it changes as the bar is used.
    public var recordingChoices = RecordingChoices()
    /// What is chosen to record changed: a choice on the recording bar (to be remembered), or the area once
    /// it is adjusted; also told once when the bar appears.
    public var onRecordingSetupChange: ((RecordingTarget, DisplayInfo, RecordingChoices) -> Void)?
    /// The recording bar's camera menu asked the camera's bubble to move to a corner or to fill what is recorded.
    public var onRecordingCameraCommand: ((CameraBubbleCommand) -> Void)?
    /// Whether the camera fills what is recorded, for the camera menu's checkmark.
    public var recordingCameraFills: () -> Bool = { false }

    public enum Mode: Sendable {
        case area
        case window
        /// Start directly in the app preview chooser, without capturing or covering every display.
        case windowPicker
    }

    /// What one session is begun with besides its purpose: given to `begin`, gone again when the session ends.
    public struct SessionOptions: Sendable {
        /// All-In-One: a screenshot session whose area is framed to adjust, with a bar of every way to take it, rather
        /// than captured as the mouse goes up; its bar and letter keys also offer text, scrolling, and recording. A
        /// screenshot's alone: with any other purpose `begin` lets it go.
        public var allInOne: AllInOneOptions?
        /// Capture Window keeps the preview pixels through confirmation.
        public var windowSelectionSnapshots: WindowSnapshotOptions?
        /// A scrolling capture starts as soon as its area is chosen, without the scrolling bar (the URL API's
        /// `start=true`).
        public var startsScrollingAtOnce: Bool
        /// The area chosen is captured again once the overlay has gone (the Self-Timer's), so what the screen was
        /// frozen as is only what choosing is done on, and carries no pointer.
        public var recapturesLive: Bool
        /// Active Self-Timer countdown delay (in seconds) for this session, shown in the overlay's temporary
        /// switcher bar above the mode toolbar; nil for non-timer sessions.
        public var selfTimerDelay: Int?
        /// Per-session behavior overrides (e.g. from a custom capture shortcut).
        public var overrides: SessionOverrides
        /// Capture Area, while Settings › Capture › Selecting keeps how it was last left: each change between choosing
        /// an area and pointing at windows is told to `onCaptureMethodChange`.
        public var remembersMethod: Bool

        public init(
            allInOne: AllInOneOptions? = nil, startsScrollingAtOnce: Bool = false, recapturesLive: Bool = false,
            selfTimerDelay: Int? = nil, windowSelectionSnapshots: WindowSnapshotOptions? = nil,
            overrides: SessionOverrides = SessionOverrides(), remembersMethod: Bool = false
        ) {
            self.allInOne = allInOne
            self.windowSelectionSnapshots = windowSelectionSnapshots
            self.startsScrollingAtOnce = startsScrollingAtOnce
            self.recapturesLive = recapturesLive
            self.selfTimerDelay = selfTimerDelay
            self.overrides = overrides
            self.remembersMethod = remembersMethod
        }
    }

    public struct WindowSnapshotOptions: Sendable, Equatable {
        public let shadow: Bool
        public let showsCursor: Bool

        public init(shadow: Bool, showsCursor: Bool) {
            self.shadow = shadow
            self.showsCursor = showsCursor
        }
    }

    /// What All-In-One's bar offers besides what it always does.
    public struct AllInOneOptions: Sendable, Equatable {
        /// Upload: only while a destination is set up.
        public var offersUpload: Bool
        /// A Copy chip: not while Settings copy every capture, which Capture then does.
        public var showsCopy: Bool

        public var windowSnapshots: WindowSnapshotOptions?
        /// Default Self-Timer countdown delay (seconds) offered by All-In-One's timer tool.
        public var selfTimerDelay: Int

        public init(
            offersUpload: Bool = false, showsCopy: Bool = true, windowSnapshots: WindowSnapshotOptions? = nil,
            selfTimerDelay: Int = 5
        ) {
            self.offersUpload = offersUpload
            self.showsCopy = showsCopy
            self.windowSnapshots = windowSnapshots
            self.selfTimerDelay = max(selfTimerDelay, 1)
        }
    }

    /// A window All-In-One highlights under the pointer before anything is chosen: the window, and its part on the
    /// display there, which a click frames as the area.
    struct HoveredWindow: Equatable {
        let window: WindowTarget
        let area: CGRect
        let display: DisplayInfo
    }

    /// Hold the screen still while selecting, so hover states and menus can be captured.
    public var freezesScreen = false
    /// The menu bar and the Dock a screenshot leaves out (Settings › Screenshots): the frozen screen is taken without
    /// them, so what is chosen on is what is kept. Other purposes take the screen as it shows.
    public var hiddenChrome = HiddenChrome.none
    private var sessionHiddenChrome: HiddenChrome { purpose == .screenshot ? hiddenChrome : .none }
    /// Transient window pixels captured before a live area selection took input.
    public private(set) var transientCaptureSnapshots: [TransientCaptureSnapshot] = []
    /// Whether screenshots show the pointer. A frozen screen is captured with it, where it was when the shortcut was
    /// pressed, so the area is cut from a screen that has it; a live one is captured later, by whoever began.
    public var showsPointer = false
    /// The session's options, as `begin` took them: All-In-One's only with a screenshot.
    var options = SessionOptions()
    /// An All-In-One session, which only a screenshot's is.
    var isAllInOne: Bool { options.allInOne != nil }
    /// The shape Shift keeps while an area is dragged out; nil for a square. Set from Settings.
    public var keptShape: AspectRatio?
    /// The area last captured, recalled with L before a drag begins.
    public var lastArea: CGRect?
    /// A shape chosen on Capture Area's size control, which Shift keeps from now on: whoever keeps the setting sets
    /// `keptShape` to it.
    public var onKeptShapeChange: ((AspectRatio) -> Void)?
    /// Snaps a selection's edges to the blocks of text on a frozen screen when its `isOn` says so as a session
    /// begins; set once by whoever has a text detector.
    public var textBlocks: TextBlockFinder?
    /// Finds the QR codes and barcodes in a selection that stays on a frozen screen (in-place annotation, All-In-One's
    /// frame), for chips over them; set once by whoever has a decoder.
    public var codes: CodeFinder?
    /// A recording is about to be set up outside Record Screen (from All-In-One): whoever records sets
    /// `recordingChoices` and `onRecordingSetupChange` for it.
    public var onWillSetUpRecording: (() -> Void)?
    /// All-In-One is about to turn into Measure (M), in its own session: whoever measures sets the ruler's unit,
    /// tolerance, and snapping, and what hears them and copies the measurement, as Measure would.
    public var onWillMeasure: (() -> Void)?
    /// Called whenever an active overlay session finishes or is cancelled, so shortcut trackers can clear state.
    public var onDidEnd: (() -> Void)?
    /// Whether this session (or the one just ended) set up a recording, so whoever began it knows a cancel left a
    /// camera preview to put away.
    public private(set) var didSetUpRecording = false
    /// What All-In-One's next area is for, when a mode was chosen before dragging; nil frames it to choose then.
    private(set) var allInOneMode: AllInOneChoice?
    // Direct window pointing still uses OverlayView.Mode.window. This is the policy when returning to area mode.
    private var allInOneAreaOnly = false
    /// An area given to `begin`, taken once the overlay has the keyboard: a frozen session gets it a moment later.
    private var chosenAhead: (area: CGRect, display: DisplayInfo)?
    /// The notation picked colors are copied in: the magnifier's reading shows it while picking.
    /// Tab cycles it during a Pick Color session, and `onColorFormatChange` hears it.
    public var colorFormat: ColorFormat = .hex
    public var onColorFormatChange: ((ColorFormat) -> Void)?
    /// The temporary Self-Timer delay (in seconds) active for the current session; nil when not a Self-Timer
    /// session. Switching it on the overlay updates this value and fires `onSelfTimerDelayChange` immediately.
    public private(set) var currentSelfTimerDelay: Int?
    public var onSelfTimerDelayChange: ((Int) -> Void)?
    /// A local modifier-click that copies a color before choosing an area, or while picking colors.
    public var colorCopyGesture: ColorCopyGesture = .option
    /// Copies a color at the mouse press while keeping the overlay and its selection session open.
    public var onCopyColor: ((ScreenColor, CGPoint) -> Void)?
    /// The centered magnifier's size for screenshot and annotation sessions.

    public var captureLoupeStyle: CaptureLoupeStyle = .actualSize
    public var captureLoupeSize: CaptureLoupeSize = .small
    /// How much the centered screenshot and annotation picker enlarges device pixels.
    public var captureLoupeMagnification: CaptureLoupeMagnification = .four
    /// What the ruler reads in. Tab switches it during a session, and `onMeasureUnitChange` hears it.
    public var measureUnit: MeasureUnit = .points
    public var onMeasureUnitChange: ((MeasureUnit) -> Void)?
    /// The ruler's pixel boundary tolerance. T cycles it during a session.
    public var measureTolerance: MeasureTolerance = .medium
    public var onMeasureToleranceChange: ((MeasureTolerance) -> Void)?
    /// Whether a drawn measurement box snaps to its content when released.
    public var measureSnapsToContent = true
    /// The ruler's measurement to copy, where the crosshair is (global space), and whether the overlay is
    /// closing after it (Return) rather than staying, with "Copied" in its reading (⌘C).
    public var onCopyMeasurement: ((String, CGPoint?, Bool) -> Void)?
    /// The display's frozen frame and what the ruler measured on it, to keep as a capture (F). The overlay has
    /// closed by then.
    public var onCaptureMeasurement: ((CapturedFrame, RulerMeasurement) -> Void)?
    private let cursorVisibility = OverlayCursorVisibility()
    /// A session's choice is shared across displays, including the one with no visible bar.
    var toolbarHiddenByUser = false
    /// Mouse input's location, separate from the crosshair the arrow keys may nudge.
    private var systemCursorPoint: CGPoint?

    public private(set) var isActive = false
    /// Whether the overlay has the keyboard and the pointer: at once on a live screen, once the
    /// pointer's display is captured on a frozen one.
    private var hasInput = false

    /// Whether this session shows the screen as it was when it began; in-place annotation, picking a
    /// color, and measuring always do: they read the frozen frame's pixels.
    var holdsStill: Bool {
        purpose.holdsStill(freezesScreen: freezesScreen)
    }

    struct Entry {
        let panel: OverlayPanel
        let view: OverlayView
    }

    private let layoutProvider: () -> DisplayLayout
    private let capturer: ScreenCapturer
    private let spaceNotifications: NotificationCenter
    private let panelRefreshDelay: Duration
    private let panelRefreshSleep: OverlayPanelLifecycle.Sleep
    private lazy var panelLifecycle = OverlayPanelLifecycle(
        notificationCenter: spaceNotifications,
        delay: panelRefreshDelay,
        sleep: panelRefreshSleep,
        currentDisplays: { [weak self] in self?.currentLayout.displays ?? [] },
        isActive: { [weak self] in self?.isActive ?? false },
        refreshPanels: { [weak self] displayIDs in
            guard let self else { return }
            self.refreshPanels(refreshing: displayIDs)
        },
        activeSpaceChange: { [weak self] in self?.cancelStaleLiveSessionAfterSpaceChange() }
    )
    private(set) var windowSnapshot: @Sendable (DisplayLayout, pid_t?) -> [WindowTarget] = WindowCatalog.snapshot
    var currentLayout: DisplayLayout { layoutProvider() }
    private(set) var entries: [CGDirectDisplayID: Entry] = [:]
    private var completion: ((Outcome, CGWindowID?) -> Void)?
    var captureOwnWindowID: CGWindowID?
    private var windowCaptureScene: WindowCatalog.CaptureScene?
    private var frozenWindowDisplays: [CGDirectDisplayID: (frame: CapturedFrame, targets: [WindowTarget], capturedAt: Date)] = [:]
    private var transientWindowSnapshots: [CGWindowID: WindowSnapshot] = [:]
    private var transientWindowTask: Task<Void, Never>?
    private var frameLoadingTask: Task<Void, Never>?
    private var startupWatchdog: Task<Void, Never>?
    private var confirmedPickerSnapshot: WindowSnapshot?
    private var pickerHandoff: [WindowSnapshot] = []
    private var frozenWindowSnapshots: [CGWindowID: WindowSnapshot] = [:]
    private var captureTransientWantsHDR = false
    var previousApp: NSRunningApplication?
    var session = 0
    private var displayFrameArrived = false
    private var frameLeases: [CGDirectDisplayID: ActiveResources.Lease] = [:]
    private var windowLease: ActiveResources.Lease?
    private var windows: [WindowTarget] = []
    /// Windows locked with Shift-click across all displays during a multi-window selection session.
    private var selectedWindows: [WindowTarget] = []
    /// The windows All-In-One highlights under the pointer, front to back, OhMyShot's own left out: read off the main
    /// thread once the overlay has input, so neither its panels nor its frozen frame wait for the window list.
    private(set) var hoverWindows: [WindowTarget] = []
    private var hoverCatalogRequested = false
    private var hoverCatalogRequestID = UUID()
    /// The window highlighted under the pointer while All-In-One has nothing chosen and no button is down.
    var hovered: HoveredWindow?
    /// The window under the press, which the release frames while the press stays a click.
    var pressedWindow: HoveredWindow?
    /// Windows selected with Shift while All-In-One stays in its live, area-mode hover picker.
    var allInOneSelectedWindows: [WindowTarget] = []
    /// The selected windows carried through All-In-One's frozen setup bar, until its final action is chosen.
    var allInOneCaptureWindows: [WindowTarget] = []
    /// Attribution for recording an area framed by a window click.
    var framed: (window: WindowTarget, area: CGRect)?
    private var windowPicker: WindowPickerController?
    private var isWindowPickerSession = false
    private let snapshotScheduler = WindowSnapshotScheduler()
    private let pointerSnapshotScheduler = WindowSnapshotScheduler()
    private var snapshotStore: WindowSnapshotStore?
    private var cursorSnapshotStore: WindowSnapshotStore?
    private var refreshSnapshotCatalog: (() async throws -> Void)?
    private var pointerHitTester: WindowPointerHitTester?
    var pointerSelectionWasCycled = false
    private var loadSnapshotChoices: ((Bool) async throws -> [WindowCatalog.Choice])?
    private var hoverSnapshotTask: Task<Void, Never>?
    private var startupSnapshotTask: Task<Void, Never>?
    private var hoverSnapshotTarget: WindowTarget?
    private var selectionSnapshotTask: Task<Void, Never>?
    private var setupSnapshots: [WindowSnapshot]?
    private var deferredCapture: AllInOneChoice?
    /// An error from an interactive window capture; selecting or confirming the window again lets the user retry.
    public var onWindowSnapshotError: ((CGRect) -> Void)?
    /// What a key could not do (no last area to bring back, no edges to fit to, no upload destination), for the app
    /// to say by the pointer: a beep alone says nothing to someone who can see.
    public var onNotice: ((String) -> Void)?
    /// The display whose panel currently holds keyboard focus.
    private(set) var keyDisplayID: CGDirectDisplayID?
    /// False in unit tests so panels never order onto screen or alter the real cursor/activation.
    var presentsPanels = true
    var purpose: Purpose = .screenshot
    /// This app's windows are no window to scroll: a scrolling capture's stream never sees them, and Auto-scroll
    /// would scroll what is behind them.
    var windowsExcluded: pid_t? { purpose == .scroll ? getpid() : nil }
    /// An area chosen for annotation before its display's frame arrived.
    private var pendingAnnotation: (display: CGDirectDisplayID, area: CGRect)?
    /// The display in-place annotation was handed, once it was: a frame set up there with its bar is not annotation.
    private var annotatedDisplay: CGDirectDisplayID?
    /// The frame with its bar hosted over a display (`host`), while its view holds it.
    weak var setup: NSView?
    /// The selection being dragged out: one for every display, since a drag may carry it onto another.
    /// In-place annotation keeps it on the display it began on, where its interface lives.
    private var selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
    /// The display the last drag began on, which the selection it left stays on.
    private var dragDisplay: DisplayInfo?

    /// A drag going on.
    private struct Drag {
        /// Where the pointer is now, in global space, and the highest it went.
        var point: CGPoint
        var top: CGFloat
        /// Space held moves the selection instead of resizing it.
        var spaceHeld = false
        var crossedSelectionThreshold = false
        /// The keys held at the last move or change of keys: the arrow keys redraw the selection under them.
        var modifiers: NSEvent.ModifierFlags = []
    }

    /// Nil while no drag is going on.
    private var drag: Drag?
    /// Whether this session snaps selections to text, the blocks found so far on each display (global points),
    /// the snapping they make once any are, and the detections still running.
    private var snapsToText = false
    private var textBlocksByDisplay: [CGDirectDisplayID: [CGRect]] = [:]
    private var textSnap: TextSnap?
    private var textDetections: [Task<[CGRect], Never>] = []
    /// The pointer in global space, and whether the arrow keys moved the crosshair since the mouse last
    /// did: then a color is taken at the crosshair, not under the hidden pointer.
    var pointer: CGPoint?
    private var nudged = false
    #if DEBUG
    /// Frames to show instead of capturing the screen, for scripted checks of the overlay that must never
    /// record what is on screen.
    public var injectedFrames: [CGDirectDisplayID: CapturedFrame]?
    var injectedDisplayCapture: ((DisplayInfo) async throws -> CapturedFrame)?
    var injectedPreFocusDisplays: Set<CGDirectDisplayID>?
    var injectedFramePresented: ((CGDirectDisplayID) -> Void)?
    var disablesStartupWatchdogForTesting = false
    func debugPanel(for displayID: CGDirectDisplayID) -> OverlayPanel? { entries[displayID]?.panel }
    var debugHasScheduledPanelRefresh: Bool { panelLifecycle.hasScheduledRefresh }
    var debugCompletedPanelRefreshTasks: Int { panelLifecycle.completedRefreshTaskCount }
    #endif

    public convenience init(topology: DisplayTopology, capturer: ScreenCapturer) {
        self.init(layoutProvider: { topology.layout }, capturer: capturer)
    }

    init(
        layoutProvider: @escaping () -> DisplayLayout, capturer: ScreenCapturer,
        spaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter,
        panelRefreshDelay: Duration = .milliseconds(500),
        panelRefreshSleep: @escaping OverlayPanelLifecycle.Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.layoutProvider = layoutProvider
        self.capturer = capturer
        self.spaceNotifications = spaceNotifications
        self.panelRefreshDelay = panelRefreshDelay
        self.panelRefreshSleep = panelRefreshSleep
        _ = panelLifecycle
    }

    /// Creates the panels for the current displays ahead of time, so the hotkey only has to show them.
    public func prepare() {
        panelLifecycle.prepare()
    }

    /// Recreates invalid panels and prepares panels for newly attached displays.
    private func refreshPanels(refreshing displayIDs: Set<CGDirectDisplayID>) {
        guard !isActive else {
            panelLifecycle.invalidate(displays: currentLayout.displays.map(\.id))
            return
        }
        let layout = currentLayout
        let connectedIDs = Set(layout.displays.map(\.id))
        for (id, entry) in entries {
            if connectedIDs.contains(id), !displayIDs.contains(id),
               let current = layout.display(id: id),
               current.frame == entry.view.display.frame,
               current.pixelSize == entry.view.display.pixelSize,
               current.backingScale == entry.view.display.backingScale {
                continue
            }
            entry.panel.orderOut(nil)
            entry.panel.close()
            entries[id] = nil
        }
        for display in layout.displays where entries[display.id] == nil {
            let panel = OverlayPanel(frame: display.frame)
            let view = OverlayView(display: display)
            view.delegate = self
            view.onCanvasCursorUpdate = { [weak self] point in self?.updateCursorVisibility(at: point) }
            view.onToolbarVisibilityToggle = { [weak self] in self?.toggleToolbarVisibility() }
            panel.contentView = view
            entries[display.id] = Entry(panel: panel, view: view)
        }
    }

    private func cancelStaleLiveSessionAfterSpaceChange() {
        guard !holdsStill, !isWindowPickerSession, windowPicker == nil else { return }
        previousApp = nil
        cancel()
    }

    /// - Parameters:
    ///   - options: what this session alone is begun with; All-In-One's only with a screenshot, let go otherwise.
    ///   - area: an area chosen already, in global points (the URL API's): a recording or a scrolling capture frames it
    ///     with its bar at once; a screenshot or text shows it chosen, and Return takes it, or a drag chooses another.
    ///   - includingOwnWindowID: an app-owned window the capture owner explicitly identified, for an area screenshot only.
    public func begin(
        mode: Mode = .area, purpose: Purpose = .screenshot, options: SessionOptions = SessionOptions(), choosing area: CGRect? = nil,
        includingOwnWindowID: CGWindowID? = nil, transientCaptureWantsHDR: Bool = false,
        completion: @escaping (Outcome) -> Void
    ) {
        begin(mode: mode, purpose: purpose, options: options, choosing: area, includingOwnWindowID: includingOwnWindowID,
              transientCaptureWantsHDR: transientCaptureWantsHDR) { outcome, _ in completion(outcome) }
    }

    /// Delivers the explicitly selected window ID alongside a scrolling outcome, including All-In-One scrolling.
    public func begin(
        mode: Mode = .area, purpose: Purpose = .screenshot, options: SessionOptions = SessionOptions(), choosing area: CGRect? = nil,
        includingOwnWindowID: CGWindowID? = nil, transientCaptureWantsHDR: Bool = false,
        completion: @escaping (Outcome, CGWindowID?) -> Void
    ) {
        beginSession(
            mode: mode, purpose: purpose, options: options, choosing: area, includingOwnWindowID: includingOwnWindowID,
            transientCaptureWantsHDR: transientCaptureWantsHDR, restoringAllInOneMode: nil,
            restoringAllInOneAreaOnly: false, completion: completion
        )
    }

    private func beginSession(
        mode: Mode, purpose: Purpose, options: SessionOptions, choosing area: CGRect?,
        includingOwnWindowID: CGWindowID?, transientCaptureWantsHDR: Bool,
        restoringAllInOneMode: AllInOneChoice?, restoringAllInOneAreaOnly: Bool,
        completion: @escaping (Outcome, CGWindowID?) -> Void
    ) {
        guard !isActive else { return }
        cursorVisibility.end()
        toolbarHiddenByUser = false
        systemCursorPoint = nil
        let beginning = LatencyProbe("overlay.begin")
        let visible = LatencyProbe("overlay.visible")
        let frozen = LatencyProbe("overlay.frozen")
        cursorVisibility.end()
        prepare()
        let handoff = startSession(
            mode: mode, purpose: purpose, options: options, includingOwnWindowID: includingOwnWindowID,
            transientCaptureWantsHDR: transientCaptureWantsHDR, completion: completion
        )
        allInOneMode = restoringAllInOneMode
        allInOneAreaOnly = restoringAllInOneAreaOnly

        let layout = currentLayout
        let pointer = NSEvent.mouseLocation
        let pointerDisplay = layout.display(at: pointer) ?? layout.primary
        if presentsPanels, purpose == .screenshot, !self.options.recapturesLive {
            let current = WindowCatalog.captureScene(layout: layout, excludingPID: windowsExcluded)
            windowCaptureScene = current.retainingTransientTargets(handoff.map(\.target))
        }
        configureWindowSnapshots(in: layout)
        let session = self.session
        if let pointerDisplay {
            startTransientWindowPregrab(near: pointer, on: pointerDisplay, session: session, capturesFallbackDisplays: mode == .windowPicker || !holdsStill)
        }
        configurePointerHitTesting(mode: mode, layout: layout)
        if beginWindowPickerIfNeeded(mode: mode, pointerDisplay: pointerDisplay, session: session) {
            visible.end()
            frozen.end()
            beginning.end()
            return
        }
        isWindowPickerSession = false

        // Standard window targets are read only for window mode; live area screenshots check for transient panels separately.
        windows = mode == .window ? windowSelectionTargets(in: layout) : []
        selectedWindows = []
        let viewMode: OverlayView.Mode = mode == .window ? .window : .area
        let holdsStill = holdsStill
        hasInput = false
        chosenAhead = initialChosenArea(mode: mode, explicit: area, pointer: pointer, on: pointerDisplay).flatMap(choose)
        let firstDisplay = holdsStill ? chosenAhead?.display ?? pointerDisplay : pointerDisplay
        let ordered = orderedCaptureDisplays(
            from: layout.displays, prioritizing: firstDisplay,
            includesOtherDisplays: purpose != .text || freezesScreen
        )
        let requestedOwnWindowID = captureOwnWindowID
        let transientWindows = snapshotLiveTransientWindows(layout: layout, mode: mode, holdsStill: holdsStill)
        let capturesTransients = Self.shouldCaptureLiveTransientContent(
            mode: mode, purpose: purpose, holdsStill: holdsStill, allInOne: isAllInOne, windowCount: transientWindows.count
        )
        // Only a frozen screen holds still for its text to be found; the live one may change under a snapped edge.
        cancelTextDetections()
        snapsToText = self.options.overrides.resolvesTextSnap(holdsStill: holdsStill, purpose: purpose, finder: textBlocks)
        for (id, entry) in entries {
            entry.panel.level = OverlayPanel.selectionLevel
            entry.view.reset(
                pointer: pointer, mode: viewMode, windows: windows,
                showsToolbar: id == pointerDisplay?.id && purpose.showsModeBar,
                showsPointer: !holdsStill,
                purpose: purpose,
                colorFormat: colorFormat,
                captureLoupeStyle: self.options.overrides.captureLoupeStyle ?? captureLoupeStyle,
                captureLoupeSize: self.options.overrides.captureLoupeSize ?? captureLoupeSize,
                measureUnit: measureUnit,
                measureTolerance: measureTolerance,
                measureSnapsToContent: measureSnapsToContent,
                allInOne: isAllInOne,
                snapsToText: snapsToText,
                selfTimerDelay: currentSelfTimerDelay
            )
            entry.view.displayLayout = layout
            if !handoff.isEmpty { showPreservedTransientWindows(on: entry.view) }
        }
        startSessionFrameLoading(
            holdsStill: holdsStill, capturesTransients: capturesTransients, ordered: ordered,
            transientWindows: transientWindows, pointerDisplay: pointerDisplay, firstDisplay: firstDisplay,
            session: session, requestedOwnWindowID: requestedOwnWindowID, probes: (visible, frozen)
        )
        #if DEBUG
        let shouldScheduleWatchdog = !disablesStartupWatchdogForTesting
        #else
        let shouldScheduleWatchdog = true
        #endif
        if shouldScheduleWatchdog {
            startupWatchdog = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    try Task.checkCancellation()
                    self?.watchdog(session: session)
                } catch {
                    // The session ended before its deadline.
                }
            }
        }
        beginning.end()
    }

    private var windowSnapshotOptions: WindowSnapshotOptions? {
        guard purpose == .screenshot, !options.recapturesLive else { return nil }
        return options.allInOne?.windowSnapshots ?? options.windowSelectionSnapshots
    }

    private func configurePointerHitTesting(mode: Mode, layout: DisplayLayout) {
        guard presentsPanels, mode != .windowPicker else { return }
        let sessionID = UUID()
        let source = capturer.windowSnapshotSource(sessionID: sessionID, layout: layout, shadow: false, showsCursor: false)
        // Hit testing must leave export pixels and export scheduling alone.
        let store = WindowSnapshotStore(
            sessionID: sessionID, scheduler: pointerSnapshotScheduler, budgetBytes: 128 * 1024 * 1024
        ) { target in
            let snapshot = try await source.capture(target)
            return PopupWindowPixels.processingNativeSnapshot(snapshot)
        }
        let options = windowSnapshotOptions
        let cleanExportStore = options?.shadow == false && options?.showsCursor == false ? snapshotStore : nil
        pointerHitTester = WindowPointerHitTester(store: store, layout: layout, cachedSnapshot: { [weak self] target in
            let hasCleanPregrab = options?.showsCursor != true
                && (self?.transientWindowSnapshots[target.id]?.target.hasPaddedPopupBounds == true || options?.shadow != true)
            let pregrab = hasCleanPregrab ? self?.pregrabbedWindow(for: target) : nil
            guard let snapshot = pregrab ?? cleanExportStore?.peek(target), !snapshot.isFrozenDisplayCrop else { return nil }
            return snapshot
        }) { [weak self] in
            self?.refreshPointerHit()
        }
    }

    private func configureWindowSnapshots(in layout: DisplayLayout) {
        guard let snapshotOptions = windowSnapshotOptions else { return }
        let sessionID = UUID()
        let source = capturer.windowSnapshotSource(
            sessionID: sessionID, layout: layout, shadow: snapshotOptions.shadow,
            showsCursor: !isAllInOne && snapshotOptions.showsCursor
        )
        if isAllInOne, snapshotOptions.showsCursor {
            cursorSnapshotStore = WindowSnapshotStore(sessionID: sessionID, scheduler: snapshotScheduler) { target in
                PopupWindowPixels.processingNativeSnapshot(try await source.capture(target, showsCursor: true))
            }
        }
        snapshotStore = WindowSnapshotStore(sessionID: sessionID, scheduler: snapshotScheduler) { [weak self] target in
            try await Self.captureSelectionSnapshot(
                target, sessionID: sessionID, native: { try await source.capture($0) },
                pregrab: { self?.pregrabbedWindow(for: target) },
                fallback: { self?.frozenWindowSnapshot(for: target) }
            )
        }
        refreshSnapshotCatalog = { try await source.refreshWindowCatalog() }
        loadSnapshotChoices = { [weak self] refreshing in
            guard let self else { return [] }
            return try await self.loadWindowSnapshotChoices(from: source, refreshing: refreshing)
        }
    }

    private func loadWindowSnapshotChoices(
        from source: ScreenCapturer.WindowSnapshotSource, refreshing: Bool
    ) async throws -> [WindowCatalog.Choice] {
        let visible = visibleWindowSnapshotChoices(refreshing: refreshing)
        do {
            let choices = try await source.availableWindows(refreshing: refreshing)
            return WindowCatalog.mergingVisible(visible, with: choices)
        } catch {
            try Task.checkCancellation()
            guard !visible.isEmpty else { throw error }
            return WindowCatalog.mergingVisible(visible, with: [])
        }
    }

    private func visibleWindowSnapshotChoices(refreshing: Bool) -> [WindowTarget] {
        windowCaptureScene?.targets.filter { target in
            target.isFocusSensitive && (!refreshing || pregrabbedWindow(for: target) != nil
                || frozenWindowSnapshot(for: target) != nil)
        }.map { resolvedWindowTarget($0) } ?? []
    }

    private func beginWindowPickerIfNeeded(
        mode: Mode, pointerDisplay: DisplayInfo?, session: Int
    ) -> Bool {
        guard mode == .windowPicker, let pointerDisplay,
              purpose == .screenshot || purpose == .record else { return false }
        isWindowPickerSession = true
        hasInput = true
        windowLease = ActiveResources.shared.acquire(.window)
        guard let pending = transientWindowTask else {
            showWindowPicker(on: pointerDisplay)
            return true
        }
        Task { [weak self] in
            await pending.value
            guard let self, isActive, session == self.session else { return }
            showWindowPicker(on: pointerDisplay)
        }
        return true
    }

    private func orderedCaptureDisplays(
        from displays: [DisplayInfo], prioritizing firstDisplay: DisplayInfo?, includesOtherDisplays: Bool
    ) -> [DisplayInfo] {
        let prioritized = [firstDisplay].compactMap(\.self)
        guard includesOtherDisplays else { return prioritized }
        return prioritized + displays.filter { $0.id != firstDisplay?.id }
    }

    private func preFocusDisplays(fallback: DisplayInfo?) -> Set<CGDirectDisplayID> {
        #if DEBUG
        if let injectedPreFocusDisplays { return injectedPreFocusDisplays }
        #endif
        return Set(fallback.map { [$0.id] } ?? [])
    }

    private func startSessionFrameLoading(
        holdsStill: Bool, capturesTransients: Bool, ordered: [DisplayInfo], transientWindows: [TransientWindow],
        pointerDisplay: DisplayInfo?, firstDisplay: DisplayInfo?, session: Int,
        requestedOwnWindowID: CGWindowID?, probes: (visible: LatencyProbe, frozen: LatencyProbe)
    ) {
        if holdsStill {
            freezeDisplays(
                ordered, givingInputTo: firstDisplay, session: session,
                includingOwnWindowID: requestedOwnWindowID, probes: probes
            )
        } else if capturesTransients {
            showPanels(probe: probes.visible, acceptingInput: false, suppressingInputUntilComparison: true)
            frameLoadingTask = Task { [weak self] in
                await self?.captureTransientFrames(
                    transientWindows, displays: ordered, pointerDisplay: pointerDisplay,
                    session: session, probe: probes.frozen, requestedOwnWindowID: requestedOwnWindowID
                )
            }
        } else {
            showPanels(probe: probes.visible, acceptingInput: false, suppressingInputUntilComparison: true)
            takeInputAfterTransientPregrab(pointerDisplay: pointerDisplay, session: session)
            let prioritized = preFocusDisplays(fallback: pointerDisplay)
            frameLoadingTask = Task { [weak self] in
                await self?.loadFrames(
                    for: ordered, session: session, probe: probes.frozen,
                    cancelsOnFirstFailure: holdsStill, preFocusDisplays: prioritized
                ) {}
            }
        }
    }

    private func freezeDisplays(_ ordered: [DisplayInfo], givingInputTo firstDisplay: DisplayInfo?, session: Int,
                                includingOwnWindowID requestedOwnWindowID: CGWindowID?, probes: (visible: LatencyProbe, frozen: LatencyProbe)) {
        // The capture request goes out on the next turn, ahead of the panels' first flush; the panels
        // follow on the turn after, letting the pointer through, and the overlay takes the keyboard
        // and the pointer once the pointer's display is captured.
        let prioritized = preFocusDisplays(fallback: firstDisplay)
        frameLoadingTask = Task { [weak self] in
            await self?.loadFrames(
                for: ordered, session: session, probe: probes.frozen, includingOwnWindowID: requestedOwnWindowID,
                preFocusDisplays: prioritized
            ) { [weak self] in
                self?.takeInputAfterTransientPregrab(pointerDisplay: firstDisplay, session: session)
            }
        }
        Task { [weak self] in
            guard let self, isActive, session == self.session else { return }
            showPanels(probe: probes.visible, acceptingInput: false)
        }
    }

    private func resetOverlayViews(in layout: DisplayLayout, mode: OverlayView.Mode, purpose: Purpose,
                                   at pointer: (point: CGPoint, display: DisplayInfo?), holdsStill: Bool) {
        // Only a frozen screen holds still for its text to be found; the live one may change under a snapped edge.
        cancelTextDetections()
        snapsToText = self.options.overrides.resolvesTextSnap(holdsStill: holdsStill, purpose: purpose, finder: textBlocks)
        for (id, entry) in entries {
            entry.panel.level = OverlayPanel.selectionLevel
            entry.view.reset(
                pointer: pointer.point, mode: mode, windows: windows,
                showsToolbar: id == pointer.display?.id && purpose.showsModeBar,
                showsPointer: !holdsStill,
                purpose: purpose,
                colorFormat: colorFormat,
                colorCopyGesture: colorCopyGesture,
                captureLoupeStyle: self.options.overrides.captureLoupeStyle ?? captureLoupeStyle,
                captureLoupeSize: self.options.overrides.captureLoupeSize ?? captureLoupeSize,
                captureLoupeMagnification: captureLoupeMagnification,
                measureUnit: measureUnit,
                measureTolerance: measureTolerance,
                measureSnapsToContent: measureSnapsToContent,
                allInOne: isAllInOne,
                snapsToText: snapsToText,
                selfTimerDelay: currentSelfTimerDelay
            )
            entry.view.setToolbarHidden(false)
            entry.view.displayLayout = layout
        }
    }

    private func startSession(
        mode: Mode, purpose: Purpose, options: SessionOptions, includingOwnWindowID: CGWindowID?,
        transientCaptureWantsHDR: Bool, completion: @escaping (Outcome, CGWindowID?) -> Void
    ) -> [WindowSnapshot] {
        isActive = true
        session += 1
        displayFrameArrived = false
        self.purpose = purpose
        captureOwnWindowID = Self.scopedOwnWindowID(mode: mode, purpose: purpose, requested: includingOwnWindowID)
        captureTransientWantsHDR = mode == .area && purpose == .screenshot && transientCaptureWantsHDR
        transientCaptureSnapshots = []
        windowCaptureScene = nil
        frozenWindowDisplays = [:]
        let handoff = pickerHandoff
        pickerHandoff = []
        transientWindowSnapshots = Dictionary(uniqueKeysWithValues: handoff.map { ($0.target.id, $0) })
        confirmedPickerSnapshot = nil
        frozenWindowSnapshots = [:]
        // Said once here, so nothing after asks the purpose again: All-In-One's modes are a screenshot's.
        self.options = options
        if !purpose.mayBeAllInOne { self.options.allInOne = nil }
        self.currentSelfTimerDelay = options.selfTimerDelay.map { max($0, 1) }
        self.options.selfTimerDelay = self.currentSelfTimerDelay
        pendingAnnotation = nil
        selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
        dragDisplay = nil
        drag = nil
        pointer = nil
        nudged = false
        self.completion = completion
        allInOneMode = nil
        allInOneAreaOnly = false
        didSetUpRecording = false
        chosenAhead = nil
        keyDisplayID = nil
        hoverWindows = []
        hoverCatalogRequested = false
        hoverCatalogRequestID = UUID()
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        framed = nil
        previousApp = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        return handoff
    }

    /// Shows `area` chosen, as a drag over it would leave it, and returns it as placed (on its display's pixels).
    private func choose(_ area: CGRect) -> (area: CGRect, display: DisplayInfo)? {
        guard let display = startDisplay(of: area) else { return nil }
        place(area, startingOn: display)
        guard let placed = selection.rect, !selection.isTooSmall else {
            selection.reset()
            showSelection()
            return nil
        }
        Log.capture.notice("Area chosen ahead: \(NSStringFromRect(placed), privacy: .public) on display \(display.id, privacy: .public)")
        return (placed, display)
    }



    /// Puts the session's panels on screen, suppressing input until transient comparison when requested.
    private func showPanels(
        probe: LatencyProbe, acceptingInput: Bool, suppressingInputUntilComparison: Bool = false
    ) {
        // The panels are reused: the reset layers are committed before any panel is ordered in, so none
        // shows a frame of its previous session.
        CATransaction.flush()
        for entry in entries.values {
            entry.panel.configureInput(
                acceptingInput: acceptingInput || hasInput,
                suppressingInputUntilComparison: suppressingInputUntilComparison
            )
            if presentsPanels { entry.panel.orderFrontRegardless() }
        }
        probe.end()
        windowLease = ActiveResources.shared.acquire(.window)
    }

    /// Gives the overlay the keyboard and the pointer; once.
    private func takeInput(pointerDisplay: DisplayInfo?, suppressingInput: Bool = false) {
        guard isActive, !hasInput else { return }
        hasInput = true
        let pointer = NSEvent.mouseLocation
        self.pointer = pointer
        systemCursorPoint = pointer
        preparePanelsForInput(pointer: pointer, pointerDisplay: pointerDisplay, suppressingInput: suppressingInput)
        giveKeyboard(to: pointerDisplay)
        configureCursorForInput(pointer: pointer, pointerDisplay: pointerDisplay)
        CATransaction.flush()
        logKeyFocusAfterInput()
        completeInputHandoff(pointer: pointer)
    }

    private func preparePanelsForInput(
        pointer: CGPoint, pointerDisplay: DisplayInfo?, suppressingInput: Bool
    ) {
        // A nonactivating panel takes key focus without activating OhMyShot, which could leave a game's full-screen Space.
        for entry in entries.values {
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: suppressingInput)
            entry.view.movePointer(to: pointer)
        }
        if let id = pointerDisplay?.id, let view = entries[id]?.view {
            VoiceOver.announce(announcement, from: view)
        }
    }

    private func configureCursorForInput(pointer: CGPoint, pointerDisplay: DisplayInfo?) {
        // The overlay draws its own pointer except over controls; text keeps the system crosshair from the start.
        if presentsPanels {
            BackgroundCursor.allow(true)
            (purpose == .text ? NSCursor.crosshair : NSCursor.arrow).set()
            cursorVisibility.begin(drawsPointer: purpose != .text, overControls: wantsSystemCursor(at: pointer))
            for entry in entries.values { entry.view.beginCanvasCursorOwnership(at: pointer) }
        }
    }

    private func logKeyFocusAfterInput() {
        // Log key focus after AppKit has processed the nonactivating panel's request.
        let session = self.session
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, isActive, session == self.session else { return }
            Log.capture.notice("Overlay shown (\(self.holdsStill ? "frozen" : "live", privacy: .public)): app active \(NSApp?.isActive ?? false, privacy: .public), keyboard \(NSApp?.keyWindow is OverlayPanel, privacy: .public)")
        }
    }

    private func completeInputHandoff(pointer: CGPoint) {
        // All-In-One highlights the window under the pointer until something is chosen; an area given to `begin` is chosen now.
        if chosenAhead == nil {
            loadHoverWindows(prefetchingOn: currentLayout.display(at: pointer), near: pointer)
            if isAllInOne { updateHover(at: pointer) }
        }
        // An area given to `begin` is framed now: its bar takes the keyboard and pointer from the overlay.
        if let chosen = chosenAhead {
            chosenAhead = nil
            applyChosenAhead(chosen)
        }
    }

    /// Gives the overlay on `display` the keyboard, so its view hears the keys: they act on what is under the crosshair
    /// there.
    func giveKeyboard(to display: DisplayInfo?) {
        guard let id = display?.id, let entry = entries[id] else { return }
        keyDisplayID = id
        if presentsPanels, !entry.panel.isKeyWindow { entry.panel.makeKey() }
        if entry.panel.firstResponder !== entry.view { entry.panel.makeFirstResponder(entry.view) }
    }

    /// Moves keyboard focus to the display covering `point` when the user is hovering freely across displays,
    /// so keyboard shortcuts (`Return`, `⌘C`, `C`, `F`, `W`, `Tab`, `[`, `]`) act on the pointer's display.
    private func focusDisplay(at point: CGPoint) {
        guard isActive, hasInput, drag == nil, setup?.superview == nil, windowPicker == nil, !isAnnotating,
              !entries.values.contains(where: { $0.view.isDraggingMeasureBox }),
              (!presentsPanels || NSEvent.pressedMouseButtons == 0),
              let target = currentLayout.display(at: point),
              let entry = entries[target.id] else { return }
        if keyDisplayID == target.id, (!presentsPanels || entry.panel.isKeyWindow), entry.panel.firstResponder === entry.view {
            return
        }
        keyDisplayID = target.id
        if presentsPanels { entry.panel.makeKey() }
        entry.panel.makeFirstResponder(entry.view)
    }

    /// The window a click in All-In-One framed `area` from, in this session or the one just ended; nil for any other
    /// area, dragged out or changed after it was framed. Recording uses its app name for attribution.
    public func window(framing area: CGRect) -> WindowTarget? {
        Self.framedWindow(framed, matching: area)
    }

    /// What VoiceOver says as the overlay takes input, or as All-In-One turns into Measure.
    private var announcement: String {
        switch purpose {
        case .text: String(localized: "Drag over text to copy it, or press Space to choose a window.", bundle: .module)
        case .annotate: String(localized: "Drag over an area to mark it up, or press Space to choose a window.", bundle: .module)
        case .screenshot where isAllInOne && allInOneAreaOnly: String(localized: "Area only. Press Space or click Auto for automatic selection.", bundle: .module)
        case .screenshot where isAllInOne: String(localized: "All-In-One. Click a window or drag over an area, then choose what to do with it.", bundle: .module)
        case .screenshot: String(localized: "Drag to capture an area, or press Space to capture a window.", bundle: .module)
        case .color: String(localized: "Click or press Return to copy the color under the crosshair. The arrow keys move it a pixel.", bundle: .module)
        case .measure: String(localized: "Point at something to measure it, or drag a box around it. Command-C copies the measurement.", bundle: .module)
        case .record: String(localized: "Drag over an area to record it, click to record the whole screen, or press Space to choose a window.", bundle: .module)
        case .scroll: String(localized: "Drag over the part that scrolls, or press Space to choose a window.", bundle: .module)
        }
    }

    /// Reads the windows All-In-One highlights, off the main thread, then highlights the one under the pointer.
    private func loadHoverWindows(prefetchingOn display: DisplayInfo? = nil, near start: CGPoint? = nil) {
        guard isAllInOne, !allInOneAreaOnly, !hoverCatalogRequested, windowPicker == nil,
              entries.values.allSatisfy({ $0.view.mode == .area }) else { return }
        hoverCatalogRequested = true
        let requestID = UUID()
        hoverCatalogRequestID = requestID
        let session = self.session, layout = currentLayout
        let snapshot = windowSnapshot
        let probe = LatencyProbe("overlay.windows")
        let sceneTargets = windowCaptureScene?.targets.filter { $0.pid != getpid() }
        Task { [weak self] in
            let windows: [WindowTarget]
            if let sceneTargets {
                windows = sceneTargets
            } else {
                windows = await Task.detached(priority: .userInitiated) {
                    snapshot(layout, getpid())
                }.value
            }
            probe.end()
            guard let self, isActive, session == self.session, hoverCatalogRequestID == requestID, windowPicker == nil else { return }
            hoverWindows = windows.map { resolvedWindowTarget($0) }
            updateHover(at: pointer ?? NSEvent.mouseLocation)
            if let display, let start {
                startWindowPrefetch(hoverWindows.filter { !$0.isPopupMenu }, on: display, near: start)
            }
        }
    }

    public func cancel() {
        end(.cancelled)
    }

    private func wantsSystemCursor(at point: CGPoint) -> Bool {
        entries.values.contains { $0.view.wantsSystemCursor(at: point) }
    }

    private func updateCursorVisibility(at point: CGPoint) {
        systemCursorPoint = point
        cursorVisibility.update(overControls: wantsSystemCursor(at: point))
        if let display = currentLayout.display(at: point) {
            entries[display.id]?.view.refreshCanvasCursor(at: point)
        }
    }

    private func toggleToolbarVisibility() {
        guard isActive else { return }
        toolbarHiddenByUser.toggle()
        for entry in entries.values { entry.view.setToolbarHidden(toolbarHiddenByUser) }
        let point = systemCursorPoint ?? NSEvent.mouseLocation
        for entry in entries.values { entry.view.movePointer(to: pointer ?? point) }
        updateCursorVisibility(at: point)
    }

    /// Ends in-place annotation: the overlay goes away and the previous app gets the keyboard back.
    public func finishAnnotation() {
        end(.annotated)
    }

    /// Whether in-place annotation is showing, for scripted checks.
    public var isAnnotating: Bool {
        isActive && entries.values.contains { $0.view.isAnnotating }
    }

    /// The display in-place annotation is showing on, while it is; nil while a frame is set up with its bar (All-In-One,
    /// recording, scrolling, a typed size), which is not marked on.
    public var annotationDisplay: DisplayInfo? {
        guard isActive, let annotatedDisplay else { return nil }
        return entries[annotatedDisplay]?.view.display
    }

    /// Whether in-place annotation on `display` can go on once the displays are `layout`: only while that display is there
    /// as it was (where it was, as large, at the same scale), as the marks are drawn on its frozen frame. Displays
    /// plugged in, taken away, or moved around it leave it be, and so does its name changing, as macOS numbers it once
    /// a second display of its model is plugged in.
    public static func keepsAnnotating(on display: DisplayInfo, in layout: DisplayLayout) -> Bool {
        guard let now = layout.display(id: display.id) else { return false }
        return now.frame == display.frame && now.pixelSize == display.pixelSize && now.backingScale == display.backingScale
    }

    /// The recording bar's view while a choice is framed, for scripted checks.
    var recordingSetup: RecordingSetupView? { hostedSetup() }

    /// All-In-One's frame while its area is framed, for scripted checks.
    var allInOneSetup: AllInOneSetupView? { hostedSetup() }

    /// The scrolling bar's view while an area is framed, for scripted checks.
    var scrollingSetup: ScrollingSetupView? { hostedSetup() }

    /// The overlay view for `displayID`, for tests.
    func overlayView(for displayID: CGDirectDisplayID) -> OverlayView? {
        entries[displayID]?.view
    }

    /// The first responder on `displayID`'s panel, for tests.
    func firstResponder(on displayID: CGDirectDisplayID) -> NSResponder? {
        entries[displayID]?.panel.firstResponder
    }

    /// The active window picker, for tests.
    var activeWindowPicker: WindowPickerController? { windowPicker }

    func injectWindowSnapshots(
        includesCursor: Bool = false,
        capture: @escaping @MainActor (UUID, WindowTarget) async throws -> WindowSnapshot
    ) {
        let sessionID = UUID()
        let store = WindowSnapshotStore(sessionID: sessionID, scheduler: snapshotScheduler) { target in
            try await capture(sessionID, target)
        }
        if includesCursor {
            cursorSnapshotStore?.close()
            cursorSnapshotStore = store
        } else {
            snapshotStore?.close()
            snapshotStore = store
        }
    }

    func injectWindowSnapshotChoices(_ load: @escaping (Bool) async throws -> [WindowCatalog.Choice]) {
        loadSnapshotChoices = load
    }

    func injectHoverWindows(_ targets: [WindowTarget]) {
        hoverCatalogRequestID = UUID()
        windowSnapshot = { _, _ in targets }
        hoverWindows = targets
        hoverCatalogRequested = true
    }

    func injectPregrabbedWindow(_ snapshot: WindowSnapshot) {
        transientWindowSnapshots[snapshot.target.id] = snapshot
    }

    /// The frame with its bar the overlay hosts now, when it is a `Setup`: one at a time, and gone once it is taken
    /// down (a frame that hands over to the next) or the overlay is cleared.
    private func hostedSetup<Setup: NSView>() -> Setup? {
        guard isActive, let setup, setup.superview != nil else { return nil }
        return setup as? Setup
    }

    /// Draws a selection and pointer without mouse input, for scripted checks of the rendering.
    public func simulate(selection rect: CGRect, pointer: CGPoint) {
        guard isActive, let display = startDisplay(of: rect) else { return }
        place(rect, startingOn: display)
        if let under = currentLayout.display(at: pointer) { entries[under.id]?.view.simulate(pointer: pointer) }
    }

    #if DEBUG
    /// Whether this controller currently owns one native cursor hide, for checks of bar handoffs.
    public var debugCursorIsHidden: Bool { cursorVisibility.isHidden }

    /// Chooses an area as a drag ending there would, without mouse input, for scripted checks. The area
    /// may cross displays.
    public func simulateSelection(_ rect: CGRect) {
        guard isActive, purpose != .annotate, let display = startDisplay(of: rect) else { return }
        place(rect, startingOn: display)
        guard let placed = selection.rect else { return }
        select(placed, startingOn: display, modifiers: [])
    }

    /// Drives the recording bar while a choice is framed, for scripted checks: "record", "cancel", "video",
    /// "gif", or a choice to toggle ("systemAudio", "microphone", "clicks"); nil only reads. Returns what is
    /// framed and the choices, or nil when no choice is framed.
    public func debugRecordingSetup(_ action: String?) -> String? {
        guard let setup = recordingSetup else { return nil }
        let summary = "target=\(setup.target) choices=\(setup.choices)"
        switch action {
        case "record": setup.debugRecord()
        case "cancel": cancel()
        case "systemAudio": setup.debugToggle(.systemAudio)
        case "microphone": setup.debugToggle(.microphone)
        case "clicks": setup.debugToggle(.clicks)
        case "keystrokes": setup.debugToggle(.keystrokes)
        case "video": setup.debugChoose(.video)
        case "gif": setup.debugChoose(.gif)
        case "studio": setup.debugChoose(.studio)
        default: break
        }
        return summary
    }

    /// Drives the scrolling bar while an area is framed, for scripted checks: "start", "auto", or "cancel"; nil
    /// only reads. Returns the area, or nil when none is framed.
    public func debugScrollingSetup(_ action: String?) -> String? {
        guard let setup = scrollingSetup else { return nil }
        let summary = "area=\(NSStringFromRect(setup.area))"
        switch action {
        case "start": setup.debugStart(autoScrolls: false)
        case "auto": setup.debugStart(autoScrolls: true)
        case "cancel": cancel()
        default: break
        }
        return summary
    }

    /// Presses a key in All-In-One's frame (`return`, `escape`, a letter, `cmd-c`, `left`, `opt-right`…), or with
    /// nil only reads, for scripted checks. Returns the frame's area, or nil when none is framed.
    public func debugAllInOneSetup(_ action: String?) -> String? {
        allInOneSetup?.debugAct(action)
    }

    /// Chooses All-In-One's mode before an area, as its bar or its letter key would: "markup", "text", "translate",
    /// "scroll", "record", "timer".
    public func debugChooseAllInOneMode(_ name: String) {
        guard let view = entries.values.first?.view else { return }
        if name == "color" {
            overlayViewDidRequestColor(view)
            return
        }
        let choice: AllInOneChoice? = switch name {
        case "markup": .markUp
        case "text": .text
        case "translate": .translate
        case "scroll": .scroll
        case "record": .record
        case "timer": .selfTimer(nil)
        default: nil
        }
        if let choice { overlayView(view, didChooseMode: choice) }
    }

    /// Puts the crosshair at a point in global space without the mouse, for scripted checks; the real
    /// (hidden) pointer cannot move it after that.
    public func simulatePointer(_ point: CGPoint) {
        guard isActive else { return }
        pointer = point
        nudged = true
        for entry in entries.values {
            if entry.view.display.frame.contains(point) { entry.view.simulate(pointer: point) } else { entry.view.movePointer(to: point) }
        }
    }

    /// Takes the color at a point in global space as a click there would, for scripted checks.
    public func simulatePick(at point: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard isActive, purpose != .text, let display = currentLayout.display(at: point), let view = entries[display.id]?.view else { return }
        pointer = point
        nudged = true
        overlayView(view, didPickColorAt: point, modifiers: modifiers, keyboard: false)
    }

    /// Drags the ruler's box over `rect` in global space and lets go, for scripted checks.
    public func simulateMeasureBox(_ rect: CGRect) {
        guard isActive, purpose == .measure, let display = startDisplay(of: rect), let view = entries[display.id]?.view else { return }
        view.debugMeasureBox(rect)
    }

    /// Where the crosshair is, in global space, for scripted checks.
    public var debugPointer: CGPoint? { pointer }

    /// Copies the ruler's measurement as ⌘C does, for scripted checks.
    public func debugCopyMeasurement() {
        guard let point = pointer, let display = currentLayout.display(at: point) else { return }
        entries[display.id]?.view.debugCopyMeasurement()
    }

    /// The ruler's measurement on the display under the crosshair, for scripted checks.
    public var debugMeasurement: String? {
        guard let point = pointer, let display = currentLayout.display(at: point) else { return nil }
        return entries[display.id]?.view.debugMeasurement
    }

    /// Chooses an area for in-place annotation without mouse input, for scripted checks.
    public func simulateAnnotation(selection rect: CGRect) {
        guard isActive, purpose == .annotate, let display = startDisplay(of: rect) else { return }
        place(rect, startingOn: display)
        guard let placed = selection.rect else { return }
        startAnnotating(on: display.id, area: placed)
    }
    #endif

    private func windowSelectionTargets(in layout: DisplayLayout) -> [WindowTarget] {
        let targets = windowCaptureScene?.targets ?? windowSnapshot(layout, windowsExcluded)
        return Self.filterWindowSelectionTargets(targets, purpose: purpose, allInOneMode: allInOneMode)
            .map { resolvedWindowTarget($0) }
    }

    static func filterWindowSelectionTargets(
        _ targets: [WindowTarget], purpose: Purpose, allInOneMode: AllInOneChoice?
    ) -> [WindowTarget] {
        targets.filter {
            !($0.isOnScreenPopup && (purpose == .record || purpose == .scroll || allInOneMode == .record || allInOneMode == .scroll))
        }
    }

    static func previewSnapshot(
        for target: WindowTarget, store: WindowSnapshotStore, cursorStore: WindowSnapshotStore?
    ) async throws -> WindowSnapshot {
        if let cursorSnapshot = try await cursorPreviewSnapshot(for: target, cursorStore: cursorStore) {
            return cursorSnapshot
        }
        let snapshot = try await store.snapshot(for: target, priority: .selection)
        try Task.checkCancellation()
        try store.pin(snapshot)
        return snapshot
    }

    private static func cursorPreviewSnapshot(
        for target: WindowTarget, cursorStore: WindowSnapshotStore?
    ) async throws -> WindowSnapshot? {
        guard let cursorStore, !target.isFocusSensitive, !target.isOnScreenPopup else { return nil }
        do {
            let snapshot = try await cursorStore.snapshot(for: target, priority: .selection)
            try Task.checkCancellation()
            try cursorStore.pin(snapshot)
            return snapshot
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func resolvedWindowTarget(_ target: WindowTarget) -> WindowTarget {
        guard target.hasPaddedPopupBounds, let snapshot = pregrabbedWindow(for: target),
              snapshot.frame.frame != snapshot.target.frame else { return target }
        var tight = WindowTarget(id: target.id, frame: snapshot.frame.frame, ownerName: target.ownerName,
                                 title: target.title, pid: target.pid)
        tight.isPopupMenu = target.isPopupMenu
        tight.hasPaddedPopupBounds = target.hasPaddedPopupBounds
        tight.isFocusSensitive = target.isFocusSensitive
        tight.isElevatedDisplayCovering = target.isElevatedDisplayCovering
        tight.globalAlpha = target.globalAlpha
        return tight
    }

    private static func matchesWindowFrame(_ captured: CGRect, _ expected: CGRect) -> Bool {
        abs(captured.minX - expected.minX) <= 1 && abs(captured.minY - expected.minY) <= 1
            && abs(captured.maxX - expected.maxX) <= 1 && abs(captured.maxY - expected.maxY) <= 1
    }

    private func windowFallbackDisplays(in layout: DisplayLayout, onlyFocusSensitive: Bool = false) -> Set<CGDirectDisplayID> {
        Set(windowCaptureScene?.unobscured.compactMap { target in
            guard !onlyFocusSensitive || target.isFocusSensitive else { return nil }
            return layout.displays.first { $0.frame.contains(target.frame) }?.id
        } ?? [])
    }

    private func retainFrozenWindowDisplay(_ frame: CapturedFrame) {
        guard let scene = windowCaptureScene, frozenWindowDisplays[frame.displayID] == nil,
              let display = currentLayout.display(id: frame.displayID), frame.frame == display.frame,
              abs(CGFloat(frame.image.height) - frame.frame.height * frame.pixelsPerPoint) <= 1 else { return }
        let candidates = scene.unobscured.filter { frame.frame.contains($0.frame) }
        guard !candidates.isEmpty else { return }
        // Compare before and after the capture. The visible scene must still have the same window
        // bounds and no foreground intersection. The overlay panels are excluded from the pixels.
        let overlays = Set(entries.values.map { CGWindowID(clamping: $0.panel.windowNumber) })
        let current = WindowCatalog.captureScene(layout: currentLayout, excludingOccluders: overlays)
        let verified = candidates.filter { current.unobscured.contains($0) }
        guard !verified.isEmpty else { return }
        frozenWindowDisplays[frame.displayID] = (frame, verified, Date())
    }

    static func transientPregrabTargets(_ targets: [WindowTarget], near pointer: CGPoint, on display: DisplayInfo) -> [WindowTarget] {
        let candidates = targets.filter { $0.isFocusSensitive && !$0.isElevatedDisplayCovering }
        let underPointer = candidates.filter { $0.frame.contains(pointer) }
        let nearby = candidates.filter { !$0.frame.contains(pointer) && $0.frame.intersects(display.frame) }
        let elsewhere = candidates.filter { !$0.frame.intersects(display.frame) && !$0.frame.contains(pointer) }
        return Array((underPointer + nearby + elsewhere).prefix(3))
    }

    private func startTransientWindowPregrab(
        near pointer: CGPoint, on display: DisplayInfo, session: Int, capturesFallbackDisplays: Bool
    ) {
        let pending = windowCaptureScene?.targets.filter { pregrabbedWindow(for: $0) == nil } ?? []
        let targets = Self.transientPregrabTargets(pending, near: pointer, on: display)
        guard !targets.isEmpty else { return }
        let settings = options.allInOne?.windowSnapshots ?? options.windowSelectionSnapshots
        let layout = currentLayout
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: layout, shadow: settings?.shadow ?? false, showsCursor: false,
            loadWindows: { try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).windows }
        )
        let fallbackDisplays = transientFallbackDisplays(
            for: targets, in: layout, capturesFallbackDisplays: capturesFallbackDisplays
        )
        transientWindowTask = Task { [weak self] in
            await self?.captureTransientPregrabs(
                targets, pointer: pointer, session: session, settings: settings,
                source: source, fallbackDisplays: fallbackDisplays
            )
        }
    }

    private func transientFallbackDisplays(
        for targets: [WindowTarget], in layout: DisplayLayout, capturesFallbackDisplays: Bool
    ) -> [DisplayInfo] {
        guard capturesFallbackDisplays else { return [] }
        let fallbackIDs = windowFallbackDisplays(in: layout)
        return layout.displays.filter { candidate in
            guard fallbackIDs.contains(candidate.id) else { return false }
            return targets.contains { candidate.frame.contains($0.frame) }
        }
    }

    private func captureTransientPregrabs(
        _ targets: [WindowTarget], pointer: CGPoint, session: Int, settings: WindowSnapshotOptions?,
        source: ScreenCapturer.WindowSnapshotSource, fallbackDisplays: [DisplayInfo]
    ) async {
        let captures = transientWindowCaptureTasks(
            targets, pointer: pointer, session: session, settings: settings, source: source
        ) + transientDisplayCaptureTasks(fallbackDisplays, session: session)
        await Self.beforeTakingFocus {
            for capture in captures { await capture.value }
        }
        captures.forEach { $0.cancel() }
        guard !Task.isCancelled, isActive, session == self.session else { return }
        hoverWindows = hoverWindows.map(resolvedWindowTarget)
        windows = windows.map(resolvedWindowTarget)
        for entry in entries.values { updateAfterTransientPregrab(entry.view) }
    }

    private func transientWindowCaptureTasks(
        _ targets: [WindowTarget], pointer: CGPoint, session: Int, settings: WindowSnapshotOptions?,
        source: ScreenCapturer.WindowSnapshotSource
    ) -> [Task<Void, Never>] {
        targets.map { target in
            Task { [weak self] in
                guard let self else { return }
                let showsCursor = settings?.showsCursor == true && target.frame.contains(pointer)
                guard let raw = await transientWindowSnapshot(target, source: source, showsCursor: showsCursor) else { return }
                guard !Task.isCancelled else { return }
                guard isActive else { return }
                guard session == self.session else { return }
                guard Self.matchesWindowFrame(raw.frame.frame, target.frame) else { return }
                transientWindowSnapshots[target.id] = PopupWindowPixels.processingNativeSnapshot(raw)
            }
        }
    }

    private func transientWindowSnapshot(
        _ target: WindowTarget, source: ScreenCapturer.WindowSnapshotSource, showsCursor: Bool
    ) async -> WindowSnapshot? {
        let initial = try? await source.capture(target, showsCursor: showsCursor)
        if let initial { return initial }
        guard !Task.isCancelled else { return nil }
        guard WindowCatalog.owner(of: target.id) == target.pid else { return nil }
        // A just-opened menu can reach WindowServer before it is shareable. Give it one more turn while focused.
        try? await Task.sleep(for: .milliseconds(45))
        return try? await source.capture(target, showsCursor: showsCursor, refreshing: true)
    }

    private func transientDisplayCaptureTasks(
        _ displays: [DisplayInfo], session: Int
    ) -> [Task<Void, Never>] {
        displays.map { display in
            Task { [weak self] in
                guard let self else { return }
                guard let frame = try? await captureOverlayDisplay(display, showsCursor: false, includingOwnWindowID: nil) else { return }
                guard !Task.isCancelled else { return }
                guard isActive else { return }
                guard session == self.session else { return }
                retainFrozenWindowDisplay(frame)
            }
        }
    }

    private func updateAfterTransientPregrab(_ view: OverlayView) {
        if view.mode == .window { view.switchMode(to: .window, windows: windows) }
        guard !holdsStill else { return }
        if isAllInOne {
            showPreservedTransientWindows(on: view)
            return
        }
        if view.mode == .window { showPreservedTransientWindows(on: view) }
    }

    // ScreenCaptureKit requests can outlive cancellation. Release the UI at the deadline
    // and discard any result that finishes after we let the overlay take focus.
    static func beforeTakingFocus(
        timeout: Duration = .milliseconds(400), capture: @escaping @MainActor () async -> Void
    ) async {
        let (completion, signal) = AsyncStream<Void>.makeStream()
        let work = Task {
            await capture()
            signal.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            signal.finish()
        }
        var iterator = completion.makeAsyncIterator()
        _ = await iterator.next()
        work.cancel()
        deadline.cancel()
    }

    private func takeInputAfterTransientPregrab(pointerDisplay: DisplayInfo?, session: Int) {
        guard isActive, session == self.session, !hasInput, windowPicker == nil else { return }
        guard let pending = transientWindowTask else {
            takeInput(pointerDisplay: pointerDisplay)
            return
        }
        Task { [weak self] in
            await pending.value
            guard let self, isActive, session == self.session, windowPicker == nil else { return }
            takeInput(pointerDisplay: pointerDisplay)
        }
    }

    public func pregrabbedWindow(for target: WindowTarget) -> WindowSnapshot? {
        if let confirmedPickerSnapshot, confirmedPickerSnapshot.target == target { return confirmedPickerSnapshot }
        guard target.isFocusSensitive, let snapshot = transientWindowSnapshots[target.id],
              snapshot.target.pid == target.pid,
              snapshot.target.frame == target.frame || snapshot.frame.frame == target.frame else { return nil }
        return snapshot
    }

    public func frozenWindowSnapshot(for target: WindowTarget) -> WindowSnapshot? {
        if let snapshot = frozenWindowSnapshots[target.id], snapshot.target == target { return snapshot }
        guard let display = frozenWindowDisplays.values.first(where: { $0.targets.contains(target) }),
              let crop = display.frame.cropped(to: target.frame) else { return nil }
        let snapshot = WindowSnapshot(
            sessionID: UUID(), target: target, frame: crop, pictureFrame: crop.frame,
            pixelsPerPoint: display.frame.pixelsPerPoint, capturedAt: display.capturedAt, isFrozenDisplayCrop: true
        )
        frozenWindowSnapshots[target.id] = snapshot
        return snapshot
    }

    static func captureSelectionSnapshot(
        _ target: WindowTarget, sessionID: UUID, native: (WindowTarget) async throws -> WindowSnapshot,
        pregrab: () -> WindowSnapshot?, fallback: () -> WindowSnapshot?
    ) async throws -> WindowSnapshot {
        let selected: WindowSnapshot
        if let snapshot = pregrab() ?? (target.isFocusSensitive ? fallback() : nil) {
            selected = snapshot
        } else {
            do {
                return PopupWindowPixels.processingNativeSnapshot(try await native(target))
            } catch {
                try Task.checkCancellation()
                guard let snapshot = pregrab() ?? fallback() else { throw error }
                selected = snapshot
            }
        }
        return WindowSnapshot(
            sessionID: sessionID, target: target, frame: selected.frame, pictureFrame: selected.pictureFrame,
            pixelsPerPoint: selected.pixelsPerPoint, capturedAt: selected.capturedAt,
            isFrozenDisplayCrop: selected.isFrozenDisplayCrop
        )
    }

    private func showPreservedTransientWindows(on view: OverlayView) {
        let patches = windowCaptureScene?.targets.filter(\.isPopupMenu).reversed().compactMap { target -> TransientCaptureSnapshot? in
            if let snapshot = pregrabbedWindow(for: target) {
                let frame = CapturedFrame(
                    image: snapshot.frame.image, hdrImage: snapshot.frame.hdrImage,
                    displayID: snapshot.frame.displayID, frame: snapshot.pictureFrame
                )
                let visible = snapshot.frame.frame.intersection(view.display.frame)
                guard !visible.isEmpty else { return nil }
                return TransientCaptureSnapshot(frame: frame, regions: [visible], compositing: .over, windowID: target.id)
            }
            guard let frame = frozenWindowSnapshot(for: target)?.frame, frame.displayID == view.display.id else { return nil }
            return TransientCaptureSnapshot(frame: frame, regions: [frame.frame], windowID: target.id)
        } ?? []
        let visiblePatches = Self.mergingTransientCaptureSnapshots(transientCaptureSnapshots, with: patches)
        if !holdsStill { transientCaptureSnapshots = visiblePatches }
        view.showTransientContent(from: visiblePatches, showsInWindowMode: true)
    }

    private func showPreservedTransientWindows(on view: OverlayView, whenReturningTo mode: OverlayView.Mode) {
        guard mode == .window else { return }
        showPreservedTransientWindows(on: view)
    }

    static func mergingTransientCaptureSnapshots(
        _ snapshots: [TransientCaptureSnapshot], with additions: [TransientCaptureSnapshot]
    ) -> [TransientCaptureSnapshot] {
        var merged = snapshots
        for addition in additions {
            let repeats = merged.contains {
                $0.regions == addition.regions && $0.frame.frame == addition.frame.frame
                    && $0.compositing == addition.compositing && $0.windowID == addition.windowID
            }
            guard !repeats else { continue }
            // A desktop patch already contains the popup composited with the desktop.
            // Blending the same translucent pixels over it would increase their opacity.
            let visible = addition.regions.filter { region in
                addition.compositing == .replace || !merged.contains { snapshot in
                    snapshot.compositing == .replace && snapshot.frame.frame.contains(region)
                        && snapshot.regions.contains { $0.contains(region) }
                }
            }
            guard !visible.isEmpty else { continue }
            merged.append(TransientCaptureSnapshot(
                frame: addition.frame, regions: visible, compositing: addition.compositing, windowID: addition.windowID
            ))
        }
        return merged
    }

    /// Whether every display's frame has arrived, for scripted checks.
    public var hasFrames: Bool { frameLeases.count == entries.count }

    /// Panel visibility per display, for scripted checks.
    public var panelStates: String {
        entries.map { id, entry in
            "\(id): visible=\(entry.panel.isVisible) onActiveSpace=\(entry.panel.isOnActiveSpace) occluded=\(!entry.panel.occlusionState.contains(.visible)) key=\(entry.panel.isKeyWindow)"
        }.sorted().joined(separator: "; ")
    }

    static func shouldCaptureLiveTransientContent(
        mode: Mode, purpose: Purpose, holdsStill: Bool, allInOne: Bool, windowCount: Int
    ) -> Bool {
        mode == .area && purpose == .screenshot && !holdsStill && !allInOne && windowCount > 0
    }

    static func shouldObserveTransientDisappearance(
        _ candidates: [TransientWindow], onScreenOwners: [OnScreenWindowOwner]
    ) -> Bool {
        candidates.contains { candidate in
            !candidate.keepsWhenPresent && onScreenOwners.contains {
                $0.id == candidate.id && $0.ownerPID == candidate.ownerPID
            }
        }
    }

    #if DEBUG
    static func captureFrame(
        injected: CapturedFrame?, using capture: () async throws -> CapturedFrame
    ) async throws -> CapturedFrame {
        if let injected { return injected }
        return try await capture()
    }
    #endif

    static func scopedOwnWindowID(mode: Mode, purpose: Purpose, requested: CGWindowID?) -> CGWindowID? {
        mode == .area && purpose == .screenshot ? requested : nil
    }

    private func captureTransientFrames(
        _ windows: [TransientWindow], displays: [DisplayInfo], pointerDisplay: DisplayInfo?,
        session: Int, probe: LatencyProbe, requestedOwnWindowID: CGWindowID?
    ) async {
        guard isActive, session == self.session else { return }
        let transientProbe = LatencyProbe("overlay.transient")
        guard let resolved = await transientCaptureTargets(windows, requestedOwnWindowID: requestedOwnWindowID, session: session) else { return }
        let candidates = resolved.windows
        let capturedFrames = await captureTransientDisplayFrames(
            candidates, displays: displays, ownWindowID: resolved.ownWindowID, session: session
        )
        guard isActive, session == self.session else { return }
        await finishTransientCapture(
            candidates, capturedFrames: capturedFrames, displays: displays, pointerDisplay: pointerDisplay,
            session: session, probe: probe, transientProbe: transientProbe
        )
    }

    private func transientCaptureTargets(
        _ windows: [TransientWindow], requestedOwnWindowID: CGWindowID?, session: Int
    ) async -> (windows: [TransientWindow], ownWindowID: CGWindowID?)? {
        guard let requestedOwnWindowID, windows.contains(where: { $0.id == requestedOwnWindowID }) else {
            return (windows, nil)
        }
        do {
            let canIncludeWindow = try await capturer.hasOwnWindow(withID: requestedOwnWindowID)
            guard isActive, session == self.session else { return nil }
            if canIncludeWindow { return (windows, requestedOwnWindowID) }
        } catch {
            guard isActive, session == self.session else { return nil }
        }
        return (windows.filter { $0.id != requestedOwnWindowID }, nil)
    }

    private func captureTransientDisplayFrames(
        _ candidates: [TransientWindow], displays: [DisplayInfo], ownWindowID: CGWindowID?, session: Int
    ) async -> [CapturedFrame] {
        var capturedFrames: [CapturedFrame] = []
        let fallbackDisplays = windowFallbackDisplays(in: currentLayout)
        await Self.beforeTakingFocus {
            for display in displays {
                guard !Task.isCancelled else { return }
                guard self.isActive else { return }
                guard session == self.session else { return }
                let regions = candidates.filter { $0.frame.intersects(display.frame) }.map(\.frame)
                if regions.isEmpty, !fallbackDisplays.contains(display.id) { continue }
                if let frame = await self.captureTransientDisplayFrame(
                    display, regions: regions, ownWindowID: ownWindowID, session: session
                ) { capturedFrames.append(frame) }
            }
        }
        return capturedFrames
    }

    private func captureTransientDisplayFrame(
        _ display: DisplayInfo, regions: [CGRect], ownWindowID: CGWindowID?, session: Int
    ) async -> CapturedFrame? {
        do {
            let frame: CapturedFrame
            #if DEBUG
            frame = try await Self.captureFrame(injected: injectedFrames?[display.id]) {
                try await capturer.captureDisplay(
                    display, dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: captureTransientWantsHDR, on: display),
                    includingOwnWindowID: ownWindowID, hiding: sessionHiddenChrome
                )
            }
            #else
            frame = try await capturer.captureDisplay(
                display, dynamicRange: ScreenCapturer.dynamicRange(wantsHDR: captureTransientWantsHDR, on: display),
                includingOwnWindowID: ownWindowID, hiding: sessionHiddenChrome
            )
            #endif
            guard !Task.isCancelled else { return nil }
            guard isActive else { return nil }
            guard session == self.session else { return nil }
            retainFrozenWindowDisplay(frame)
            displayFrameArrived = true
            return regions.isEmpty ? nil : frame
        } catch {
            guard !Task.isCancelled else { return nil }
            guard isActive else { return nil }
            guard session == self.session else { return nil }
            Log.capture.error("Transient frame for display \(display.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func finishTransientCapture(
        _ candidates: [TransientWindow], capturedFrames: [CapturedFrame], displays: [DisplayInfo],
        pointerDisplay: DisplayInfo?, session: Int, probe: LatencyProbe, transientProbe: LatencyProbe
    ) async {
        guard isActive, session == self.session else { return }
        await transientWindowTask?.value
        guard isActive, session == self.session else { return }
        takeInput(pointerDisplay: pointerDisplay, suppressingInput: true)
        await nextAppKitEventLoopTurn()
        guard isActive, session == self.session else { return }
        var visibleOwners = WindowCatalog.onScreenWindowOwners()
        if Self.shouldObserveTransientDisappearance(candidates, onScreenOwners: visibleOwners) {
            try? await Task.sleep(for: .milliseconds(100))
            guard isActive, session == self.session else { return }
            visibleOwners = WindowCatalog.onScreenWindowOwners()
        }
        let retainedWindows = WindowCatalog.transientWindowsToRestore(candidates, onScreenOwners: visibleOwners)
        let snapshots = Self.transientCaptureSnapshots(for: retainedWindows, capturedFrames: capturedFrames)
        transientProbe.end()
        guard isActive, session == self.session else { return }
        transientCaptureSnapshots = Self.mergingTransientCaptureSnapshots(snapshots, with: transientCaptureSnapshots)
        for entry in entries.values { entry.view.showTransientContent(from: transientCaptureSnapshots) }
        for entry in entries.values {
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
        }
        let prioritized = preFocusDisplays(fallback: pointerDisplay)
        frameLoadingTask?.cancel()
        frameLoadingTask = Task { [weak self] in
            await self?.loadFrames(
                for: displays, session: session, probe: probe, cancelsOnFirstFailure: false,
                preFocusDisplays: prioritized
            ) {}
        }
    }

    static func transientCaptureSnapshots(
        for windows: [TransientWindow], capturedFrames: [CapturedFrame]
    ) -> [TransientCaptureSnapshot] {
        capturedFrames.flatMap { frame in
            windows.compactMap { window in
                let region = window.frame.intersection(frame.frame)
                guard !region.isNull, !region.isEmpty else { return nil }
                return TransientCaptureSnapshot(frame: frame, regions: [region], windowID: window.id)
            }
        }
    }

    private func nextAppKitEventLoopTurn() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    /// Captures the frozen preframe's display first, otherwise the pointer's. Input starts once that frame is shown.
    private func loadFrames(
        for displays: [DisplayInfo], session: Int, probe: LatencyProbe, includingOwnWindowID: CGWindowID? = nil,
        cancelsOnFirstFailure: Bool = true, preFocusDisplays: Set<CGDirectDisplayID> = [], onFirstFrame: @escaping () -> Void
    ) async {
        guard isActive, session == self.session, windowPicker == nil else { return }
        let showsCursor = Self.framesShowPointer(options.overrides.showsPointer ?? showsPointer, purpose: purpose, holdsStill: holdsStill, allInOne: isAllInOne, recaptured: options.recapturesLive)
        let focusIndex = displays.lastIndex { preFocusDisplays.contains($0.id) } ?? 0
        let earlyCaptures = startEarlyFrameCaptures(
            for: displays, through: focusIndex, showsCursor: showsCursor,
            includingOwnWindowID: includingOwnWindowID, session: session
        )
        var focusDeadline: Task<Void, Never>?
        var didAcceptInput = false
        func acceptInput() {
            guard !didAcceptInput else { return }
            didAcceptInput = true
            acceptFrameInputIfCurrent(
                focusDeadline: focusDeadline, session: session, probe: probe, onFirstFrame: onFirstFrame
            )
        }
        func scheduleFocusDeadline() {
            focusDeadline = Task {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                acceptInput()
            }
        }
        defer {
            focusDeadline?.cancel()
            for capture in earlyCaptures.values { capture.cancel() }
        }
        await loadFramesInOrder(
            displays, session: session, probe: probe, focusIndex: focusIndex, earlyCaptures: earlyCaptures,
            showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID,
            cancelsOnFirstFailure: cancelsOnFirstFailure, acceptInput: acceptInput,
            scheduleFocusDeadline: scheduleFocusDeadline
        )
    }

    private func loadFramesInOrder(
        _ displays: [DisplayInfo], session: Int, probe: LatencyProbe, focusIndex: Int,
        earlyCaptures: [CGDirectDisplayID: Task<CapturedFrame, Error>], showsCursor: Bool,
        includingOwnWindowID: CGWindowID?, cancelsOnFirstFailure: Bool,
        acceptInput: () -> Void, scheduleFocusDeadline: () -> Void
    ) async {
        for (index, display) in displays.enumerated() {
            guard canLoadFrames(index: index, session: session) else { return }
            guard !shouldSkipFrame(index: index, displayID: display.id) else { continue }
            if let frame = await captureFrameForLoading(
                display, index: index, earlyCaptures: earlyCaptures, showsCursor: showsCursor,
                includingOwnWindowID: includingOwnWindowID
            ) {
                guard presentLoadedFrameIfCurrent(
                    frame, on: display, index: index, focusIndex: focusIndex, session: session,
                    acceptInput: acceptInput, scheduleFocusDeadline: scheduleFocusDeadline
                ) else { return }
            } else if !continueAfterFrameFailure(
                    index: index, focusIndex: focusIndex, session: session,
                    cancelsOnFirstFailure: cancelsOnFirstFailure, acceptInput: acceptInput
            ) {
                return
            }
        }
    }

    private func shouldSkipFrame(index: Int, displayID: CGDirectDisplayID) -> Bool {
        index > 0 && !needsFrame(on: displayID)
    }

    func presentLoadedFrameIfCurrent(
        _ frame: CapturedFrame, on display: DisplayInfo, index: Int, focusIndex: Int, session: Int,
        acceptInput: () -> Void, scheduleFocusDeadline: () -> Void
    ) -> Bool {
        guard canLoadFrames(index: index, session: session) else { return false }
        guard !shouldSkipFrame(index: index, displayID: display.id) else { return true }
        presentLoadedFrame(
            frame, on: display, index: index, focusIndex: focusIndex, session: session,
            acceptInput: acceptInput, scheduleFocusDeadline: scheduleFocusDeadline
        )
        return true
    }

    private func canLoadFrames(index: Int, session: Int) -> Bool {
        guard !Task.isCancelled else { return false }
        guard isActive else { return false }
        guard session == self.session else { return false }
        guard windowPicker == nil else { return false }
        guard index > 0 else { return true }
        // Continue to the frozen setup's host. The per-display filter skips intervening displays.
        if setup is AllInOneSetupView { return holdsStill }
        guard setup == nil else { return false }
        return !isAnnotating
    }

    private func captureFrameForLoading(
        _ display: DisplayInfo, index: Int, earlyCaptures: [CGDirectDisplayID: Task<CapturedFrame, Error>],
        showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) async -> CapturedFrame? {
        let capturing = index == 0 ? LatencyProbe("overlay.capture") : nil
        do {
            let frame: CapturedFrame
            if let early = earlyCaptures[display.id] {
                frame = try await early.value
            } else {
                frame = try await captureOverlayDisplay(
                    display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
                )
            }
            capturing?.end()
            return frame
        } catch {
            Log.capture.error("Overlay frame for display \(display.id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func continueAfterFrameFailure(
        index: Int, focusIndex: Int, session: Int, cancelsOnFirstFailure: Bool, acceptInput: () -> Void
    ) -> Bool {
        guard !Task.isCancelled else { return false }
        guard !cancelForFirstFrameFailure(index: index, session: session, cancelsOnFirstFailure: cancelsOnFirstFailure) else {
            return false
        }
        if index == focusIndex {
            acceptInput()
            return true
        }
        acceptInputAfterLiveFirstFrameFailure(index: index, cancelsOnFirstFailure: cancelsOnFirstFailure, acceptInput: acceptInput)
        return true
    }

    private func cancelForFirstFrameFailure(index: Int, session: Int, cancelsOnFirstFailure: Bool) -> Bool {
        guard cancelsOnFirstFailure else { return false }
        guard index == 0 else { return false }
        guard isActive else { return false }
        guard session == self.session else { return false }
        guard windowPicker == nil else { return false }
        end(.cancelled)
        return true
    }

    private func acceptInputAfterLiveFirstFrameFailure(
        index: Int, cancelsOnFirstFailure: Bool, acceptInput: () -> Void
    ) {
        guard index == 0 else { return }
        guard !cancelsOnFirstFailure else { return }
        acceptInput()
    }

    private func acceptFrameInputIfCurrent(
        focusDeadline: Task<Void, Never>?, session: Int, probe: LatencyProbe, onFirstFrame: () -> Void
    ) {
        guard focusDeadline?.isCancelled != true else { return }
        guard isActive else { return }
        guard session == self.session else { return }
        guard windowPicker == nil else { return }
        focusDeadline?.cancel()
        probe.end()
        onFirstFrame()
    }

    private func presentLoadedFrame(
        _ frame: CapturedFrame, on display: DisplayInfo, index: Int, focusIndex: Int, session: Int,
        acceptInput: () -> Void, scheduleFocusDeadline: () -> Void
    ) {
        presentFrame(frame, on: display)
        if index == focusIndex {
            acceptInput()
        } else if index == 0 {
            scheduleFocusDeadline()
        }
        #if DEBUG
        injectedFramePresented?(display.id)
        #endif
        // The next display's frame does not wait for text detection on this one.
        findTextBlocks(in: frame, on: display, session: session)
        if let pending = pendingAnnotation, pending.display == display.id {
            pendingAnnotation = nil
            startAnnotating(on: display.id, area: pending.area)
        }
    }

    private func startEarlyFrameCaptures(
        for displays: [DisplayInfo], through focusIndex: Int, showsCursor: Bool,
        includingOwnWindowID: CGWindowID?, session: Int
    ) -> [CGDirectDisplayID: Task<CapturedFrame, Error>] {
        Dictionary(uniqueKeysWithValues: displays.dropFirst().prefix(focusIndex).map { display in
            (display.id, Task {
                let frame = try await self.captureOverlayDisplay(
                    display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID
                )
                if !Task.isCancelled, isActive, session == self.session, !hasInput {
                    retainFrozenWindowDisplay(frame)
                }
                return frame
            })
        })
    }

    private func presentFrame(_ frame: CapturedFrame, on display: DisplayInfo) {
        if !hasInput { retainFrozenWindowDisplay(frame) }
        let previewFrame = transientCaptureSnapshots.isEmpty
            ? frame
            : frame.restoringTransientContent(from: transientCaptureSnapshots) ?? frame
        if !holdsStill, !hasInput, let view = entries[display.id]?.view, view.mode == .window {
            showPreservedTransientWindows(on: view)
        }
        entries[display.id]?.view.show(previewFrame, frozen: holdsStill)
        frameLeases[display.id] = ActiveResources.shared.acquire(.frameBuffer)
        displayFrameArrived = true
    }

    func captureOverlayDisplay(
        _ display: DisplayInfo, showsCursor: Bool, includingOwnWindowID: CGWindowID?
    ) async throws -> CapturedFrame {
        #if DEBUG
        if let frame = injectedFrames?[display.id] { return frame }
        if let injectedDisplayCapture { return try await injectedDisplayCapture(display) }
        #endif
        return try await capturer.captureDisplay(
            display, showsCursor: showsCursor, includingOwnWindowID: includingOwnWindowID, hiding: sessionHiddenChrome
        )
    }

    private func needsFrame(on displayID: CGDirectDisplayID) -> Bool {
        guard let hostID = (setup?.superview as? OverlayView)?.display.id ?? annotatedDisplay else { return true }
        return holdsStill && hostID == displayID && entries[displayID]?.view.frame() == nil
    }

    /// Whether the frames captured for a session carry the pointer: only a screenshot's frozen ones, which are what is
    /// kept (a live screen is captured after the overlay has gone, as is a Self-Timer's area). Picking a color and
    /// measuring read the frames' pixels, and text is read from them, so the pointer would only be in the way: that is
    /// why All-In-One's, which may take its area's text, carry none either.
    static func framesShowPointer(_ setting: Bool, purpose: Purpose, holdsStill: Bool, allInOne: Bool = false, recaptured: Bool = false) -> Bool {
        setting && holdsStill && !allInOne && !recaptured && purpose.takesPicture
    }

    static func watchdogShouldDismiss(
        firstFrameArrived: Bool, windowPickerIsOpen: Bool, holdsStill: Bool = true,
        hasInput: Bool = false, hasNativeWindowSnapshot: Bool = false
    ) -> Bool {
        let liveWindowIsReady = !holdsStill && hasInput && hasNativeWindowSnapshot
        return !firstFrameArrived && !windowPickerIsOpen && !liveWindowIsReady
    }

    /// Finds the blocks of text in a display's frozen frame, off the main actor and at low priority, when this
    /// session snaps selections to text. Nothing snaps until the blocks are in; a session that has ended, or
    /// that a new one replaced, drops them.
    private func findTextBlocks(in frame: CapturedFrame, on display: DisplayInfo, session: Int) {
        guard snapsToText, let find = textBlocks?.find else { return }
        let image = frame.image, area = frame.frame, scale = frame.pixelsPerPoint
        let probe = LatencyProbe("overlay.textblocks")
        let detection = Task.detached(priority: .utility) { await find(image) }
        textDetections.append(detection)
        Task { [weak self] in
            let found = await detection.value
            guard !detection.isCancelled else { return }
            probe.end()
            guard let self, isActive, session == self.session else { return }
            textBlocksByDisplay[display.id] = found.map { TextSnap.block(fromPixels: $0, in: area, pixelsPerPoint: scale) }
            textSnap = TextSnap(blocks: textBlocksByDisplay.values.flatMap(\.self))
            Log.capture.notice("Text blocks: \(found.count, privacy: .public) found on display \(display.id, privacy: .public)")
        }
    }

    private func cancelTextDetections() {
        textDetections.forEach { $0.cancel() }
        textDetections = []
        textBlocksByDisplay = [:]
        textSnap = nil
    }

    /// The first frame normally lands within about 50 ms. If it has not after half a second, macOS is
    /// most likely asking the user to confirm Screen Recording, and the overlay would hide that prompt.
    private func watchdog(session: Int) {
        guard isActive, session == self.session,
              Self.watchdogShouldDismiss(
                  firstFrameArrived: displayFrameArrived, windowPickerIsOpen: windowPicker != nil,
                  holdsStill: holdsStill, hasInput: hasInput,
                  hasNativeWindowSnapshot: transientWindowSnapshots.values.contains { !$0.isFrozenDisplayCrop }
              )
        else { return }
        Log.capture.notice("Overlay dismissed: no frame after 500 ms")
        end(.cancelled)
    }

    /// Hands `entry`'s display over to what is set up on it, a frame with its bar or in-place annotation: the pointer
    /// is the system's again (for the frame's resize cursors; marks need the arrow, the I-beam, and the resize
    /// cursors), only this display stays (the others would start selections of their own), and the overlay's own
    /// selection, readings, crosshair, and bar step aside, since what is set up draws its own.
    func keepOnly(_ entry: Entry, windowFrames: [CGRect] = []) {
        cursorVisibility.end()
        if windowFrames.isEmpty {
            for (id, other) in entries where id != entry.view.display.id {
                other.panel.orderOut(nil)
                other.view.clear()
                frameLeases[id] = nil
            }
        } else {
            updateSecondaryWindowOutlines(windowFrames, excluding: entry.view.display.id)
        }
        entry.view.enterAnnotation()
        entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
        entry.panel.level = OverlayPanel.annotationLevel
        keyDisplayID = entry.view.display.id
        if presentsPanels { entry.panel.makeKey() }
    }

    func updateSecondaryWindowOutlines(_ frames: [CGRect], excluding setupDisplay: CGDirectDisplayID) {
        for (id, entry) in entries where id != setupDisplay {
            guard frames.contains(where: { $0.intersects(entry.view.display.frame) }) else {
                entry.panel.orderOut(nil)
                continue
            }
            entry.panel.configureInput(acceptingInput: false, suppressingInputUntilComparison: false)
            entry.view.enterAnnotation()
            entry.view.showConfirmedWindowOutlines(frames)
            if presentsPanels, !entry.panel.isVisible { entry.panel.orderFrontRegardless() }
        }
    }

    /// Puts `setup` over `entry`'s display, which `keepOnly` has handed over, and gives it the keyboard; Escape there
    /// cancels the session.
    func host<Bar>(_ setup: AreaSetupView<Bar>, in entry: Entry, begins: Bool = true) {
        setup.minimumSide = min(options.overrides.minimumAreaSide(on: entry.view.display),
                                setup.adjustableArea.map { min($0.width, $0.height) } ?? AreaFrame.smallest)
        setup.frame = entry.view.bounds
        setup.onCancel = { [weak self] in self?.cancel() }
        setup.onNotice = { [weak self] text in self?.onNotice?(text) }
        entry.view.addSubview(setup)
        entry.panel.makeFirstResponder(setup)
        self.setup = setup
        if begins { setup.begin() }
        setup.refreshCodes()
    }

    func setupArea(_ area: CGRect, on display: DisplayInfo) -> CGRect? {
        AreaFrame.fitted(area, in: display.frame, minimum: options.overrides.minimumAreaSide(on: display), pixelsPerPoint: display.pixelsPerPoint)
    }

    /// Frames what is to be recorded on its display, with the recording bar under it.
    func startRecordingSetup(on display: DisplayInfo, target: RecordingTarget) {
        if case .window(let window) = target, window.isOnScreenPopup { return }
        guard let entry = entries[display.id] else { return }
        keepOnly(entry)
        let setup = RecordingSetupView(display: display, target: target, choices: recordingChoices)
        setup.onChange = { [weak self] target, choices in
            self?.recordingChoices = choices
            self?.onRecordingSetupChange?(target, display, choices)
        }
        setup.onRecord = { [weak self] target, choices in
            guard let self else { return }
            if case .window(let window) = target, !validateLiveTargets([window]) { return }
            end(.record(target, display: display, choices: choices))
        }
        setup.onCameraCommand = { [weak self] command in self?.onRecordingCameraCommand?(command) }
        setup.cameraFills = { [weak self] in self?.recordingCameraFills() ?? false }
        host(setup, in: entry)
    }

    /// Frames the area of a scrolling capture on its display, with the scrolling bar under it, as a recording's
    /// choice is framed. False, and nothing framed, when too little of the area is on the display.
    @discardableResult
    func startScrollingSetup(on display: DisplayInfo, area: CGRect, windowID: CGWindowID? = nil) -> Bool {
        guard let entry = entries[display.id], let area = setupArea(area, on: display) else { return false }
        if options.startsScrollingAtOnce {
            end(.scroll(area, display: display, autoScrolls: false), scrollingWindowID: windowID)
            return true
        }
        keepOnly(entry)
        let setup = ScrollingSetupView(display: display, area: area, ratio: options.overrides.lockedAspectRatio, windowID: windowID)
        setup.onStart = { [weak self] area, autoScrolls, windowID in
            self?.end(.scroll(area, display: display, autoScrolls: autoScrolls), scrollingWindowID: windowID)
        }
        host(setup, in: entry)
        return true
    }

    /// Frames All-In-One's area on its display with the bar of every way to take it, as a scrolling capture's area is
    /// framed. `sizing` is Capture Area's (or Annotate Area's) own frame, opened with Tab: the same frame with only
    /// Capture, the size, and the shape on its bar, keeping `ratio`. False, and nothing framed, when too little of the
    /// area is on the display.

    /// Exits All-In-One's framed area without ending the session, restoring the selection overlay across all
    /// displays in `mode` (`.area` for Delete/Backspace, `.window` for Space) while keeping the display's frozen frame.
    func returnToAllInOneSelection(mode: OverlayView.Mode, from display: DisplayInfo) {
        guard isActive else { return }
        setup?.removeFromSuperview()
        setup = nil
        selection.reset()
        selectedWindows = []
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        framed = nil
        drag = nil
        dragDisplay = nil
        allInOneMode = nil
        let pointer = NSEvent.mouseLocation
        self.pointer = pointer
        nudged = false
        let layout = currentLayout
        let pointerDisplay = layout.display(at: pointer) ?? display
        if mode == .window, windows.isEmpty {
            windows = windowSnapshot(layout, windowsExcluded)
        }
        CATransaction.flush()
        for (id, entry) in entries {
            entry.panel.level = OverlayPanel.selectionLevel
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
            entry.view.leaveAnnotation(
                mode: mode,
                windows: windows,
                showsToolbar: id == pointerDisplay.id && purpose.showsModeBar,
                pointer: pointer
            )
            showPreservedTransientWindows(on: entry.view, whenReturningTo: mode)
            entry.view.markPurpose(nil)
            if presentsPanels, !entry.panel.isVisible {
                entry.panel.orderFrontRegardless()
            }
        }
        if let active = entries[pointerDisplay.id] {
            keyDisplayID = pointerDisplay.id
            if presentsPanels { active.panel.makeKey() }
            active.panel.makeFirstResponder(active.view)
            let announcement = mode == .window
                ? String(localized: "Click a window to capture it, or press Space to select an area.", bundle: .module)
                : self.announcement
            VoiceOver.announce(announcement, from: active.view)
        }
        if presentsPanels {
            BackgroundCursor.allow(true)
            NSCursor.arrow.set()
            cursorVisibility.begin(drawsPointer: purpose != .text && mode == .area, overControls: wantsSystemCursor(at: pointer))
        }
        if isAllInOne {
            loadHoverWindows()
            updateHover(at: pointer)
        }
        CATransaction.flush()
        let missing = layout.displays.filter { entries[$0.id]?.view.frame() == nil }
        if !missing.isEmpty {
            let session = self.session
            Task { [weak self] in
                await self?.loadFrames(for: missing, session: session, probe: LatencyProbe("overlay.refreeze"), cancelsOnFirstFailure: false) {}
            }
        }
    }


    func setupForWindowSnapshotCapture(_ choice: AllInOneChoice) -> AllInOneSetupView? {
        guard choice.usesWindowSnapshots else { return nil }
        guard snapshotStore != nil else { return nil }
        guard !allInOneCaptureWindows.isEmpty else { return nil }
        return allInOneSetup
    }

    func finishWindowSnapshotCapture(
        _ choice: AllInOneChoice, area: CGRect, display: DisplayInfo, setup: AllInOneSetupView
    ) {
        if let setupSnapshots {
            endWithSetupSnapshots(setupSnapshots, choice: choice, area: area, display: display)
            return
        }
        deferredCapture = choice
        if selectionSnapshotTask == nil {
            prepareSetupSnapshots(setup, targets: allInOneCaptureWindows, retrying: true)
        }
    }


    /// A recording chosen in All-In-One, set up in the same session (another would have to take the keyboard back):
    /// the screen goes live again, as a recording shows it, and the recording bar frames what is chosen.
    func setUpRecording(on display: DisplayInfo, target: RecordingTarget) {
        onWillSetUpRecording?()
        didSetUpRecording = true
        entries[display.id]?.view.showLive()
        startRecordingSetup(on: display, target: target)
    }

    /// Hands the chosen area to in-place annotation, once its display's frozen frame is there.
    func startAnnotating(on displayID: CGDirectDisplayID, area: CGRect) {
        guard let entry = entries[displayID] else { return }
        guard let frame = entry.view.frame(), let onAnnotate else {
            pendingAnnotation = (displayID, area)
            return
        }
        keepOnly(entry)
        annotatedDisplay = displayID
        onAnnotate(AnnotationRequest(
            host: entry.view, display: entry.view.display, area: area, frame: frame,
            showEdgeLoupe: { [weak view = entry.view] point in view?.showEdgeLoupe(at: point) },
            codes: codes
        ))
    }

    func end(_ outcome: Outcome, scrollingWindowID: CGWindowID? = nil) {
        guard isActive else { return }
        cursorVisibility.end()
        closeSessionResources()
        clearOverlayStateForEnd()
        dismissPanelsForEnd()
        restoreAppFocusAfterEnd()
        hasInput = false
        previousApp = nil
        MemoryRelief.returnFreedPages()
        let completion = self.completion
        let endedSession = session
        self.completion = nil
        onDidEnd?()
        completion?(outcome, scrollingWindowID)
        if session == endedSession { clearEndedSessionData() }
        panelLifecycle.sessionDidEnd()
    }

    private func closeSessionResources() {
        windowPicker?.close()
        windowPicker = nil
        transientWindowTask?.cancel()
        transientWindowTask = nil
        frameLoadingTask?.cancel()
        frameLoadingTask = nil
        startupWatchdog?.cancel()
        startupWatchdog = nil
        cancelHoverSnapshot()
        cancelStartupSnapshots()
        clearSelectionSnapshots()
        pointerHitTester?.close()
        pointerHitTester = nil
        pointerSelectionWasCycled = false
        snapshotStore?.close()
        snapshotStore = nil
        cursorSnapshotStore?.close()
        cursorSnapshotStore = nil
        loadSnapshotChoices = nil
        refreshSnapshotCatalog = nil
    }

    private func clearOverlayStateForEnd() {
        isActive = false
        isWindowPickerSession = false
        options = SessionOptions()
        allInOneMode = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        chosenAhead = nil
        pendingAnnotation = nil
        annotatedDisplay = nil
        drag = nil
        pointer = nil
        nudged = false
        keyDisplayID = nil
        cancelTextDetections()
        snapsToText = false
        #if DEBUG
        injectedFrames = nil
        #endif
    }

    private func dismissPanelsForEnd() {
        for entry in entries.values {
            entry.panel.configureInput(acceptingInput: false, suppressingInputUntilComparison: false)
            entry.panel.orderOut(nil)
            entry.view.clear()
        }
        toolbarHiddenByUser = false
        systemCursorPoint = nil
        // The pointer comes back as the arrow, and is the active app's again.
        if presentsPanels, hasInput { NSCursor.arrow.set() }
        cursorVisibility.end()
        if presentsPanels { BackgroundCursor.allow(false) }

        frameLeases.removeAll()
        windowLease = nil
        windows = []
        selectedWindows = []
        hoverWindows = []
        hovered = nil
        pressedWindow = nil
    }

    private func restoreAppFocusAfterEnd() {
        // Nonactivating panels return key focus themselves. Only yield activation if a child control
        // actually activated us; reactivating the old app unconditionally can switch Spaces again.
        guard presentsPanels else { return }
        guard hasInput else { return }
        guard NSApp?.isActive == true else { return }
        guard let previousApp else { return }
        guard !previousApp.isActive else { return }
        NSApp.yieldActivation(to: previousApp)
        previousApp.activate(from: .current, options: [])
    }

    private func clearEndedSessionData() {
        currentSelfTimerDelay = nil
        transientCaptureSnapshots = []
        windowCaptureScene = nil
        frozenWindowDisplays = [:]
        transientWindowSnapshots = [:]
        confirmedPickerSnapshot = nil
        frozenWindowSnapshots = [:]
        captureOwnWindowID = nil
        captureTransientWantsHDR = false
    }
}

// MARK: - All-In-One window pixels

extension OverlayController {
    /// Bounds are a conservative overlap estimate for startup priority only. All candidates remain selectable.
    static func startupWindowTargets(
        _ windows: [WindowTarget], on display: DisplayInfo, near pointer: CGPoint, shadow: Bool
    ) -> [WindowTarget] {
        let visible = windows.map { $0.frame.intersection(display.frame) }
        let clear = windows.indices.filter { index in
            let part = visible[index]
            return !part.isEmpty && !part.isNull
                && !visible[..<index].contains { !$0.intersection(part).isEmpty }
        }
        let underPointer = clear.first { visible[$0].contains(pointer) }
        let order = underPointer.map { [$0] + clear.filter { $0 != underPointer } } ?? clear
        let allowance: CGFloat = shadow ? 128 : 0
        var remainingPixels: CGFloat = 12_000_000
        var targets: [WindowTarget] = []
        for index in order {
            let target = windows[index]
            let width = ceil((target.frame.width + allowance) * display.pixelsPerPoint)
            let height = ceil((target.frame.height + allowance) * display.pixelsPerPoint)
            let pixels = width * height
            guard pixels.isFinite, pixels > 0, pixels <= remainingPixels else { continue }
            targets.append(target)
            remainingPixels -= pixels
            if targets.count == 3 { break }
        }
        return targets
    }

    func startWindowPrefetch(_ windows: [WindowTarget], on display: DisplayInfo, near pointer: CGPoint) {
        guard !allInOneAreaOnly, allInOneMode == nil, drag == nil, allInOneSetup == nil, windowPicker == nil,
              let store = snapshotStore else { return }
        let targets = Self.startupWindowTargets(windows, on: display, near: pointer, shadow: options.allInOne?.windowSnapshots?.shadow ?? false)
        guard !targets.isEmpty else { return }
        cancelStartupSnapshots()
        startupSnapshotTask = Task {
            let probe = LatencyProbe("overlay.window-startup-prefetch")
            defer { probe.end() }
            for target in targets { await prefetchStartupSnapshot(target, from: store) }
        }
    }

    private func prefetchStartupSnapshot(_ target: WindowTarget, from store: WindowSnapshotStore) async {
        guard !Task.isCancelled else { return }
        guard let snapshot = try? await store.snapshot(for: target, priority: .prefetch) else { return }
        guard !Task.isCancelled else { return }
        store.retainStartupSnapshot(snapshot)
    }

    private func cancelStartupSnapshots() {
        startupSnapshotTask?.cancel()
        startupSnapshotTask = nil
    }

    private func cancelHoverSnapshot() {
        hoverSnapshotTask?.cancel()
        hoverSnapshotTask = nil
        hoverSnapshotTarget = nil
    }

    func prepareAllInOneSetupSnapshots(_ setup: AllInOneSetupView, targets: [WindowTarget]) {
        cancelHoverSnapshot()
        clearSelectionSnapshots(retaining: holdsStill ? targets : [])
        if !holdsStill { snapshotStore?.discardUnpinned() }
        if !targets.isEmpty { prepareSetupSnapshots(setup, targets: targets) }
    }

    func clearAllInOneSetupSnapshots() {
        clearSelectionSnapshots()
    }

    private func updateHoverSnapshot(for target: WindowTarget?) {
        renderWindowPreviews(hovering: target)
        guard hoverSnapshotTarget != target else { return }
        cancelHoverSnapshot()
        guard let target, let snapshotStore else { return }
        hoverSnapshotTarget = target
        guard snapshotStore.cached(target) == nil else { return }
        hoverSnapshotTask = Task {
            let probe = LatencyProbe("overlay.window-hover-ready")
            do {
                try await Task.sleep(for: .milliseconds(120))
                _ = try await snapshotStore.snapshot(for: target, priority: .prefetch)
                try Task.checkCancellation()
                guard hoverSnapshotTarget == target, windowPicker == nil, allInOneSetup == nil else { return }
                renderWindowPreviews(hovering: target)
                probe.end()
            } catch {
                // An explicit selection retries unavailable hover frames at selection priority.
            }
        }
    }

    private func renderWindowPreviews(hovering target: WindowTarget?) {
        guard allInOneSetup == nil else { return }
        var selected = allInOneSelectedWindows
        if let target, !selected.contains(target) { selected.append(target) }
        let targets = selected.count > 1 ? orderedForComposition(selected) : selected
        let catalog = hoverWindows.isEmpty ? windows : hoverWindows
        let snapshots = targets.compactMap { snapshotStore?.cached($0) ?? pregrabbedWindow(for: $0) }
        let renderedIDs = Set(snapshots.map(\.target.id))
        // Keyboard cycling reaches windows behind the one under the pointer, which then does cover them.
        let passedThrough = pointerSelectionWasCycled ? nil : pointer
        var occlusion = Dictionary(uniqueKeysWithValues: snapshots.compactMap { snapshot -> (CGWindowID, [CGRect])? in
            let overlaps = Self.coveringRects(
                over: snapshot.target, picture: snapshot.selectionPictureFrame(in: currentLayout), in: catalog,
                skipping: renderedIDs, passedThroughAt: snapshot.target.id == target?.id ? passedThrough : nil
            )
            return overlaps.isEmpty ? nil : (snapshot.target.id, overlaps)
        })
        // The hovered window's covered edges are marked before its own pixels arrive, so they never wait on a rest.
        if let target, !renderedIDs.contains(target.id) {
            let overlaps = Self.coveringRects(
                over: target, picture: target.frame, in: catalog, skipping: renderedIDs, passedThroughAt: passedThrough
            )
            if !overlaps.isEmpty { occlusion[target.id] = overlaps }
        }
        for entry in entries.values {
            entry.view.showWindowPreviews(snapshots, occlusion: occlusion)
        }
    }

    /// The parts of `picture` that windows in front of `window` in `catalog` cover. A window drawn fully transparent
    /// covers nothing, nor does a display-sized overlay above the windows, nor one the pointer passed through to reach
    /// `window` at `pointer` (transparent where it points, as a full-screen app's overlay can be across its bounds).
    static func coveringRects(
        over window: WindowTarget, picture: CGRect, in catalog: [WindowTarget],
        skipping rendered: Set<CGWindowID> = [], passedThroughAt pointer: CGPoint? = nil
    ) -> [CGRect] {
        guard let index = catalog.firstIndex(where: { $0.id == window.id }) else { return [] }
        return catalog[..<index].compactMap { front -> CGRect? in
            guard front.globalAlpha > 0, !front.isElevatedDisplayCovering, !rendered.contains(front.id),
                  !(pointer.map(front.frame.contains) ?? false) else { return nil }
            let overlap = front.frame.intersection(picture)
            return overlap.isEmpty ? nil : overlap
        }
    }

    private func clearSelectionSnapshots(retaining targets: [WindowTarget] = []) {
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = nil
        setupSnapshots = nil
        deferredCapture = nil
        cursorSnapshotStore?.discardUnpinned()
        snapshotStore?.retainPins(for: targets)
        for entry in entries.values { entry.view.showWindowPreviews([]) }
    }

    private func acquireShiftSelectionSnapshots(_ targets: [WindowTarget]) {
        clearSelectionSnapshots(retaining: targets)
        guard let store = snapshotStore, !targets.isEmpty else { return }
        selectionSnapshotTask = Task { [weak self] in
            do {
                for target in targets {
                    let snapshot = try await store.snapshot(for: target, priority: .selection)
                    try Task.checkCancellation()
                    try store.pin(snapshot)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.onWindowSnapshotError?(targets[0].frame)
            }
            guard !Task.isCancelled else { return }
            self?.selectionSnapshotTask = nil
            self?.renderWindowPreviews(hovering: self?.hoverSnapshotTarget)
        }
    }

    /// Drawing order for the selected windows. The selection itself keeps the user's order for attribution.
    public func orderedForComposition(_ targets: [WindowTarget]) -> [WindowTarget] {
        let catalog = hoverWindows.isEmpty ? windows : hoverWindows
        let order = (catalog.isEmpty ? windowSelectionTargets(in: currentLayout) : catalog).map(\.id)
        return targets.sorted {
            (order.firstIndex(of: $0.id) ?? Int.max) > (order.firstIndex(of: $1.id) ?? Int.max)
        }
    }

    /// Use the topmost selected window under the pointer for the one cursor-bearing capture.
    static func cursorSnapshotTarget(in backToFront: [WindowTarget], at point: CGPoint) -> WindowTarget? {
        backToFront.last { $0.frame.contains(point) }
    }

    static func refreshSnapshotCatalogBestEffort(_ refresh: (() async throws -> Void)?) async throws {
        guard let refresh else { return }
        do {
            try await refresh()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }
    }

    private func prepareSetupSnapshots(_ setup: AllInOneSetupView, targets: [WindowTarget], retrying: Bool = false) {
        guard let store = snapshotStore, !targets.isEmpty else { return }
        let ordered = orderedForComposition(targets)
        let cursorTarget = Self.cursorSnapshotTarget(in: ordered, at: pointer ?? NSEvent.mouseLocation)
        let cursorStore = cursorSnapshotStore
        let refreshCatalog = retrying ? refreshSnapshotCatalog : nil
        setup.setWindowSnapshotStatus(String(localized: "Loading preview…", bundle: .module))
        selectionSnapshotTask = Task { [weak self, weak setup] in
            do {
                try await Self.refreshSnapshotCatalogBestEffort(refreshCatalog)
                let snapshots = try await Self.loadSetupSnapshots(ordered, store: store, cursorStore: cursorStore, cursorTarget: cursorTarget)
                guard let self, let setup, self.setup === setup, store === snapshotStore else { return }
                try await showReadySetupSnapshots(snapshots, in: setup)
            } catch {
                guard let self, let setup, self.setup === setup, store === snapshotStore, !Task.isCancelled else { return }
                showSetupSnapshotFailure(error, in: setup)
            }
        }
    }

    private static func loadSetupSnapshots(
        _ ordered: [WindowTarget], store: WindowSnapshotStore, cursorStore: WindowSnapshotStore?, cursorTarget: WindowTarget?
    ) async throws -> [WindowSnapshot] {
        var withCursor: WindowSnapshot?
        if let cursorStore, let cursorTarget, !cursorTarget.isFocusSensitive {
            withCursor = try? await cursorStore.snapshot(for: cursorTarget, priority: .selection)
            try Task.checkCancellation()
        }
        if let withCursor {
            store.retainPins(for: ordered.filter { $0 != withCursor.target })
        }

        var snapshots: [WindowSnapshot] = []
        for target in ordered {
            if let withCursor, withCursor.target == target {
                snapshots.append(withCursor)
                continue
            }
            let snapshot = try await store.snapshot(for: target, priority: .selection)
            try Task.checkCancellation()
            try store.pin(snapshot)
            snapshots.append(snapshot)
        }
        return snapshots
    }

    private func showReadySetupSnapshots(_ snapshots: [WindowSnapshot], in setup: AllInOneSetupView) async throws {
        let layout = currentLayout
        guard WindowSnapshot.fitsCompositeCanvas(snapshots, in: layout) else {
            throw WindowSnapshotStore.StoreError.budgetExceeded
        }
        let frames = snapshots.map { $0.selectionFrame(in: layout) }
        let outputPixelSize = WindowSnapshot.capturePixelSize(snapshots, in: layout)
        let selectionOrder = Dictionary(
            uniqueKeysWithValues: allInOneCaptureWindows.enumerated().map { ($1.id, $0) }
        )
        allInOneCaptureWindows = snapshots.map { snapshot in
            let original = snapshot.target
            var target = WindowTarget(
                id: original.id, frame: snapshot.frame.frame, ownerName: original.ownerName,
                title: original.title, pid: original.pid
            )
            target.isPopupMenu = original.isPopupMenu
            target.hasPaddedPopupBounds = original.hasPaddedPopupBounds
            target.isFocusSensitive = original.isFocusSensitive
            target.isElevatedDisplayCovering = original.isElevatedDisplayCovering
            target.globalAlpha = original.globalAlpha
            return target
        }.sorted {
            (selectionOrder[$0.id] ?? Int.max) < (selectionOrder[$1.id] ?? Int.max)
        }
        if !setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) {
            func overlap(_ display: DisplayInfo) -> CGFloat {
                frames.reduce(0) { total, frame in
                    let intersection = frame.intersection(display.frame)
                    return total + (intersection.isNull ? 0 : intersection.width * intersection.height)
                }
            }
            guard let display = currentLayout.displays.max(by: { overlap($0) < overlap($1) }), overlap(display) > 0,
                  display.id != setup.display.id else {
                throw CaptureError.emptyResult
            }
            let session = self.session
            if entries[display.id]?.view.frame()?.frame != display.frame {
                await loadFrames(
                    for: [display], session: session, probe: LatencyProbe("overlay.setup-rehost"),
                    cancelsOnFirstFailure: false, preFocusDisplays: [display.id]
                ) {}
            }
            try Task.checkCancellation()
            guard isActive, session == self.session, self.setup === setup,
                  let entry = entries[display.id], entry.view.frame()?.frame == display.frame else {
                throw CaptureError.emptyResult
            }
            setup.removeFromSuperview()
            keepOnly(entry, windowFrames: frames)
            if presentsPanels {
                entry.panel.orderFrontRegardless()
                entry.panel.makeKey()
            }
            setup.move(to: display)
            configureReturnToSelection(for: setup, on: display)
            configureSelectionAction(for: setup, on: display, sizing: false)
            host(setup, in: entry, begins: false)
            guard setup.updateConfirmedWindowGeometry(frames, outputPixelSize: outputPixelSize) else {
                throw CaptureError.emptyResult
            }
        }
        selectionSnapshotTask = nil
        setupSnapshots = snapshots
        updateSecondaryWindowOutlines(frames, excluding: setup.display.id)
        for entry in entries.values { entry.view.showWindowPreviews(snapshots) }
        setup.setWindowSnapshotStatus(nil)
        if let choice = deferredCapture {
            endWithSetupSnapshots(snapshots, choice: choice, area: setup.area, display: setup.display)
        }
    }

    private func showSetupSnapshotFailure(_ error: any Error, in setup: AllInOneSetupView) {
        clearSelectionSnapshots()
        snapshotStore?.discardUnpinned()
        let message = (error as? WindowSnapshotStore.StoreError) == .budgetExceeded
            ? String(localized: "Window capture exceeds the memory budget. Choose fewer or smaller windows.", bundle: .module)
            : String(localized: "Window capture unavailable. Confirm to try again.", bundle: .module)
        setup.setWindowSnapshotStatus(message)
        VoiceOver.announce(message, from: setup)
    }

    func compositeWindowTextFrame(from snapshots: [WindowSnapshot]) -> CapturedFrame? {
        let layout = currentLayout
        let contentBounds = snapshots.reduce(CGRect.null) { $0.union($1.selectionFrame(in: layout)) }
        let pictureBounds = WindowSnapshot.outputPictureFrame(snapshots, in: layout)
        guard let composite = WindowSnapshot.composite(snapshots, in: layout) else { return nil }
        if contentBounds == pictureBounds { return composite }
        return composite.cropped(
            to: contentBounds, mappedFrom: pictureBounds, pixelsPerPoint: WindowSnapshot.outputScale(snapshots)
        )
    }

    func captureAllInOneTextWithFocusSensitiveTargets(
        _ selectedTargets: [WindowTarget], choice: AllInOneChoice = .text, area: CGRect, display: DisplayInfo
    ) {
        let ordered = orderedForComposition(selectedTargets)
        guard let cachedSnapshotsByID = isolatedTextPregrabs(for: selectedTargets) else {
            failAllInOneTextSnapshot(at: area)
            return
        }

        let missing = ordered.filter { cachedSnapshotsByID[$0.id] == nil }
        guard !missing.isEmpty else {
            guard let frame = compositeWindowTextFrame(from: ordered.compactMap { cachedSnapshotsByID[$0.id] }) else {
                failAllInOneTextSnapshot(at: area)
                return
            }
            end(.allInOneWindows(choice, selectedTargets, area, display: display, frozen: frame))
            return
        }
        guard let store = snapshotStore else {
            failAllInOneTextSnapshot(at: area)
            return
        }

        let session = self.session
        selectionSnapshotTask?.cancel()
        selectionSnapshotTask = Task { [weak self] in
            do {
                let snapshots = try await Self.loadSetupSnapshots(
                    missing, store: store, cursorStore: nil, cursorTarget: nil
                )
                try Task.checkCancellation()
                guard let self, self.isActive, self.session == session, store === self.snapshotStore else { return }
                var resolvedSnapshotsByID = cachedSnapshotsByID
                for snapshot in snapshots { resolvedSnapshotsByID[snapshot.target.id] = snapshot }
                let orderedSnapshots = ordered.compactMap { resolvedSnapshotsByID[$0.id] }
                guard orderedSnapshots.count == ordered.count,
                      let frame = self.compositeWindowTextFrame(from: orderedSnapshots) else {
                    self.failAllInOneTextSnapshot(at: area)
                    return
                }
                self.end(.allInOneWindows(choice, selectedTargets, area, display: display, frozen: frame))
            } catch {
                guard let self, self.isActive, self.session == session, !Task.isCancelled else { return }
                self.failAllInOneTextSnapshot(at: area)
            }
        }
    }

    private func isolatedTextPregrabs(for targets: [WindowTarget]) -> [CGWindowID: WindowSnapshot]? {
        var snapshotsByID: [CGWindowID: WindowSnapshot] = [:]
        for target in targets {
            let setupSnapshot = setupSnapshots?.first {
                $0.target.id == target.id && $0.target.pid == target.pid
                    && ($0.target.frame == target.frame || $0.frame.frame == target.frame)
                    && !$0.isFrozenDisplayCrop
            }
            guard let snapshot = setupSnapshot ?? pregrabbedWindow(for: target),
                  !snapshot.isFrozenDisplayCrop else {
                if target.isPopupMenu || target.isFocusSensitive { return nil }
                continue
            }
            snapshotsByID[target.id] = snapshot
        }
        return snapshotsByID
    }

    private func failAllInOneTextSnapshot(at area: CGRect) {
        if let onWindowSnapshotError { onWindowSnapshotError(area) }
        else { end(.cancelled) }
    }

    private func endWithSetupSnapshots(
        _ snapshots: [WindowSnapshot], choice: AllInOneChoice, area: CGRect, display: DisplayInfo
    ) {
        switch choice {
        case .screenshot(let action):
            guard let attribution = allInOneCaptureWindows.first else { return }
            end(.allInOneWindowSnapshots(
                snapshots, action: action, area: area, display: display, attribution: attribution, modifiers: []
            ))
        case .text, .translate:
            let hasUnsafeFallback = snapshots.contains {
                $0.isFrozenDisplayCrop && ($0.target.isPopupMenu || $0.target.isFocusSensitive)
            }
            guard !hasUnsafeFallback, let frame = compositeWindowTextFrame(from: snapshots) else {
                if let setup = allInOneSetup {
                    showSetupSnapshotFailure(CaptureError.emptyResult, in: setup)
                }
                onWindowSnapshotError?(area)
                return
            }
            end(.allInOneWindows(choice, allInOneCaptureWindows, area, display: display, frozen: frame))
        case .markUp, .selfTimer, .color, .scroll, .record:
            break
        }
    }

    private func capturePointedWindowSnapshot(_ target: WindowTarget, modifiers: NSEvent.ModifierFlags) {
        guard let store = snapshotStore else { return }
        cancelHoverSnapshot()
        clearSelectionSnapshots(retaining: holdsStill ? [target] : [])
        if !holdsStill { store.discardUnpinned() }
        let point = pointer ?? NSEvent.mouseLocation
        let cursorStore = !target.isFocusSensitive && target.frame.contains(point) ? cursorSnapshotStore : nil
        selectionSnapshotTask = Task { [weak self] in
            do {
                let withCursor = try? await cursorStore?.snapshot(for: target, priority: .selection)
                let snapshot: WindowSnapshot
                if let withCursor {
                    snapshot = withCursor
                } else {
                    snapshot = try await store.snapshot(for: target, priority: .selection)
                }
                try Task.checkCancellation()
                guard let self, store === snapshotStore else { return }
                end(.allInOneWindowSnapshots(
                    [snapshot], action: nil, area: nil, display: nil, attribution: target, modifiers: modifiers
                ))
            } catch {
                guard let self, store === snapshotStore, !Task.isCancelled else { return }
                selectionSnapshotTask = nil
                onWindowSnapshotError?(target.frame)
            }
        }
    }
}

// MARK: - Selecting

extension OverlayController {
    /// A fresh selection for a drag that begins on `display`: free to cross onto every display, at the
    /// sharpest intersected display's pixels, except in place, where it stays on its own display.
    private func startSelection(on display: DisplayInfo) {
        let displays = purpose.selectsOnOneDisplay || isAllInOne ? [display] : currentLayout.displays
        selection = SelectionModel(
            bounds: displays.reduce(CGRect.null) { $0.union($1.frame) },
            pixelsPerPoint: displays.map(\.pixelsPerPoint).max() ?? display.pixelsPerPoint,
            displays: displays.map { .init(frame: $0.frame, pixelsPerPoint: $0.pixelsPerPoint) }
        )
        selection.shape = (options.overrides.lockedAspectRatio ?? keptShape)?.value ?? 1
        dragDisplay = display
    }

    /// Sets the selection to `rect`, as a drag from its top-left corner to its bottom-right would.
    private func place(_ rect: CGRect, startingOn display: DisplayInfo) {
        startSelection(on: display)
        selection.begin(at: CGPoint(x: rect.minX, y: rect.maxY))
        selection.drag(to: CGPoint(x: rect.maxX, y: rect.minY))
        showSelection()
    }

    /// The display a drag over `rect` from its top-left corner would begin on.
    func startDisplay(of rect: CGRect) -> DisplayInfo? {
        let layout = currentLayout
        return layout.display(at: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
            ?? layout.displays.first { !$0.frame.intersection(rect).isEmpty }
    }

    /// Draws the selection on every display, each its own part. The size reading goes on the display
    /// under the middle of the selection's bottom edge, or else the pointer's.
    private func showSelection() {
        let layout = currentLayout
        let reading = selection.rect.flatMap { rect in
            layout.display(at: CGPoint(x: rect.midX, y: rect.minY)) ?? drag.flatMap { layout.display(at: $0.point) } ?? dragDisplay
        }
        for (id, entry) in entries {
            entry.view.show(selection: selection, showsReading: id == reading?.id, isDragging: drag != nil)
        }
    }

    /// Shift keeps the selection's shape (a square, unless Settings keep another); Option grows it from the center,
    /// except when copying text, where Option means "open the OCR panel" when the mouse is released; Command keeps
    /// edges from snapping to text for the rest of the drag.
    private func selectionModifiers(_ flags: NSEvent.ModifierFlags) -> SelectionModel.Modifiers {
        var modifiers: SelectionModel.Modifiers = []
        if flags.contains(.shift) || options.overrides.lockedAspectRatio != nil { modifiers.insert(.square) }
        if flags.contains(.option), purpose != .text { modifiers.insert(.fromCenter) }
        // Command places edges freely: the model keeps them so for the rest of the drag.
        if flags.contains(.command) { modifiers.insert(.unsnapped) }
        return modifiers
    }

    /// What a drag snaps to now.
    private var dragSnap: TextSnap? {
        Self.snap(textSnap, whileChoosing: allInOneMode)
    }

    /// `snap`, unless All-In-One's first drag is choosing a recording's or a scrolling capture's area: that
    /// area is live, so it snaps to nothing.
    static func snap(_ snap: TextSnap?, whileChoosing choice: AllInOneChoice?) -> TextSnap? {
        switch choice {
        case .record?, .scroll?: nil
        case .screenshot?, .markUp?, .selfTimer?, .text?, .translate?, .color?, nil: snap
        }
    }

    /// The window All-In-One highlights at `point` on `display`: the frontmost of `windows` there, cut to the display;
    /// nil where there is none, or too little of it is on the display to frame.
    static func hoveredWindow(
        at point: CGPoint, in windows: [WindowTarget], on display: DisplayInfo,
        hits: ((WindowTarget, CGPoint) -> Bool)? = nil
    ) -> HoveredWindow? {
        guard display.frame.contains(point) else { return nil }
        for window in windows where hits?(window, point) ?? window.frame.contains(point) {
            if let area = AreaFrame.fitted(window.frame, in: display.frame) {
                return HoveredWindow(window: window, area: area, display: display)
            }
        }
        return nil
    }

    /// The window a press keeps to frame as it is released: kept while the selection it drags out is still a click (too
    /// small to be a drag), and let go for good once it is a drag, so a drag brought back to where it began frames nothing.
    static func pressedWindow(_ window: HoveredWindow?, after selection: SelectionModel) -> HoveredWindow? {
        selection.isTooSmall ? window : nil
    }

    /// Whether Auto can select windows in the current overlay state.
    var canSelectAutomaticWindow: Bool {
        isActive && isAllInOne && !allInOneAreaOnly && hasInput && drag == nil && windowPicker == nil
            && setup?.superview == nil && !isAnnotating
            && entries.values.allSatisfy { $0.view.mode == .area }
    }

    private func highlightsWindows(at point: CGPoint) -> Bool {
        canSelectAutomaticWindow && !wantsSystemCursor(at: point)
    }

    /// Highlights the window under `point`, while All-In-One highlights windows, on the display under it.
    private func updateHover(at point: CGPoint) {
        hovered = highlightsWindows(at: point)
            ? currentLayout.display(at: point).flatMap { Self.hoveredWindow(at: point, in: hoverWindows, on: $0, hits: pointerHitsWindow) }
            : nil
        showHover()
    }

    /// Draws the window highlighted (during a press, the one pressed on while the press is a click) on its display alone.
    func showHover() {
        let shown = drag == nil ? hovered : pressedWindow
        let syncSelection = isAllInOne && allInOneMode == nil && entries.values.allSatisfy { $0.view.mode == .area }
        let pointsAtWindow = shown != nil || (syncSelection && !allInOneSelectedWindows.isEmpty)
        updateHoverHighlights(shown: shown, pointsAtWindow: pointsAtWindow, syncingSelection: syncSelection)
        updateHoverSnapshot(for: allInOneMode == nil && windowPicker == nil ? shown?.window : nil)
    }

    private func updateHoverHighlights(
        shown: HoveredWindow?, pointsAtWindow: Bool, syncingSelection: Bool
    ) {
        for (id, entry) in entries {
            if syncingSelection { entry.view.setSelectedWindows(allInOneSelectedWindows) }
            entry.view.highlight(id == shown?.display.id ? shown : nil)
            if isAllInOne {
                entry.view.markSelection(window: pointsAtWindow, areaOnly: allInOneAreaOnly)
            }
        }
    }

    private func toggleAllInOneWindow(_ target: WindowTarget, on view: OverlayView) {
        allInOneSelectedWindows = Self.toggledWindow(target, in: allInOneSelectedWindows)
        acquireShiftSelectionSnapshots(allInOneSelectedWindows)
        showHover()
        view.announceValue()
    }

    /// Frames the window a click in All-In-One was on, its part on the display clicked on, as a drag over it would have:
    /// every way to take an area, and a mode chosen first, apply to it.
    func frameWindow(_ clicked: HoveredWindow, modifiers: NSEvent.ModifierFlags) {
        guard validateLiveTargets([clicked.window]) else { return }
        hovered = nil
        showHover()
        place(clicked.area, startingOn: clicked.display)
        guard let rect = selection.rect, !selection.isTooSmall else { return }
        framed = (clicked.window, rect)
        Log.capture.notice("All-In-One window \(clicked.window.id, privacy: .public) clicked: \(NSStringFromRect(rect), privacy: .public) on display \(clicked.display.id, privacy: .public)")
        select(rect, startingOn: clicked.display, modifiers: modifiers, targets: [clicked.window])
    }

    /// Ends the session with an area: handed to in-place annotation, or kept as it was frozen on screen,
    /// or captured once the overlay has gone. `display` is where the drag began; the outcome names the
    /// display holding most of the area.
    func select(
        _ rect: CGRect, startingOn display: DisplayInfo, modifiers: NSEvent.ModifierFlags,
        targets: [WindowTarget] = [], scrollingWindowID: CGWindowID? = nil
    ) {
        if isAllInOne {
            selectAllInOne(rect, on: display, targets: targets, scrollingWindowID: scrollingWindowID)
            return
        }
        switch purpose {
        case .annotate:
            return startAnnotating(on: display.id, area: rect)
        case .record:
            return startRecordingSetup(on: display, target: rect == display.frame ? .display : .area(rect))
        case .scroll:
            startScrollingSetup(on: display, area: rect, windowID: scrollingWindowID)
            return
        case .screenshot, .text, .color, .measure:
            break
        }
        let involved = currentLayout.displays.filter { !$0.frame.intersection(rect).isEmpty }
        let main = involved.max { Self.area(of: $0.frame.intersection(rect)) < Self.area(of: $1.frame.intersection(rect)) } ?? display
        // What was frozen on screen is what is kept: cut from the frames the selection was made on, not
        // captured again once the overlay has gone and whatever it held still has closed.
        let frozen = holdsStill ? frozenArea(rect, on: involved) : nil
        end(.region(rect, display: main, modifiers: modifiers, frozen: frozen))
    }

    /// The area as it was frozen on screen: cut from one display's frame, or put together from each
    /// display's part. Nil when a display's frame has not arrived; the area is then captured live, by
    /// which time a popup may have closed, so that is logged.
    func frozenArea(_ rect: CGRect, on displays: [DisplayInfo]) -> CapturedFrame? {
        let parts = displays.compactMap { entries[$0.id]?.view.frame()?.cropped(to: rect) }
        guard !parts.isEmpty, parts.count == displays.count else {
            Log.capture.notice("Frozen area incomplete, \(parts.count, privacy: .public) of \(displays.count, privacy: .public) display(s): captured live")
            return nil
        }
        guard parts.count > 1 else { return parts[0] }
        let scale = displays.map(\.pixelsPerPoint).max() ?? parts[0].pixelsPerPoint
        return CapturedFrame.stitched(parts, covering: rect, pixelsPerPoint: scale)
    }

    private static func area(of rect: CGRect) -> CGFloat {
        rect.isNull ? 0 : rect.width * rect.height
    }

    /// One line per selection, for telling where a drag stopped: the area, the last and highest points
    /// the drag reached, and whether each panel covers its whole display.
    private func logSelection(_ rect: CGRect, from display: DisplayInfo, endingAt point: CGPoint, highest top: CGFloat) {
        let panels = entries.values.map { entry in
            entry.panel.frame == entry.view.display.frame
                ? "\(entry.view.display.id) covers its display"
                : "\(entry.view.display.id) at \(NSStringFromRect(entry.panel.frame)) on \(NSStringFromRect(entry.view.display.frame))"
        }.sorted().joined(separator: ", ")
        Log.capture.notice("Selection \(NSStringFromRect(rect), privacy: .public) from display \(display.id, privacy: .public), last point \(NSStringFromPoint(point), privacy: .public), highest y \(top, privacy: .public); panels: \(panels, privacy: .public)")
    }
}

extension OverlayController: OverlayViewDelegate {
    func overlayView(_ view: OverlayView, didPressAt point: CGPoint) {
        beginSelection(on: view, at: point, usingKeyboard: false)
    }

    func overlayView(_ view: OverlayView, didAnchorKeyboardAt point: CGPoint) {
        beginSelection(on: view, at: point, usingKeyboard: true)
    }

    func minimumKeyboardAreaSide(for view: OverlayView) -> CGFloat {
        purpose == .scroll || (isAllInOne && allInOneMode == nil) ? options.overrides.minimumAreaSide(on: view.display) : 0
    }

    private func beginSelection(on view: OverlayView, at point: CGPoint, usingKeyboard: Bool) {
        Log.capture.notice("Selection began at \(NSStringFromPoint(point), privacy: .public) on display \(view.display.id, privacy: .public)")
        if highlightsWindows(at: point) {
            if pointer == point, let hovered, hovered.display.id == view.display.id, hovered.area.contains(point) {
                pressedWindow = hovered
            } else {
                pressedWindow = Self.hoveredWindow(at: point, in: hoverWindows, on: view.display, hits: pointerHitsWindow)
            }
        } else {
            pressedWindow = nil
        }
        startSelection(on: view.display)
        selection.begin(at: point, usingKeyboard: usingKeyboard)
        drag = Drag(point: point, top: point.y)
        pointer = point
        nudged = false
        showHover()
        showSelection()
        updateCursorVisibility(at: point)
    }

    func overlayView(_ view: OverlayView, didDragTo point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard var drag else { return }
        drag.modifiers = modifiers
        if drag.spaceHeld {
            selection.move(by: CGVector(dx: point.x - drag.point.x, dy: point.y - drag.point.y))
        } else {
            selection.drag(to: point, modifiers: selectionModifiers(modifiers), snapping: dragSnap)
        }
        drag.point = point
        drag.top = max(drag.top, point.y)
        self.drag = drag
        commitRegionDragIfNeeded()
        showSelection()
        showCorner(pointer: point)
    }

    private func commitRegionDragIfNeeded() {
        guard isAllInOne, drag?.crossedSelectionThreshold == false, !selection.isTooSmall else { return }
        drag?.crossedSelectionThreshold = true
        cancelStartupSnapshots()
        pressedWindow = nil
        allInOneSelectedWindows = []
        clearSelectionSnapshots()
        showHover()
    }

    /// Puts the crosshair and magnifier on the corner being dragged: the pointer, or where the arrow keys moved the
    /// corner to. Drag events reach only the display the press began on, so they follow the corner onto whichever
    /// display it is over. The crosshair is what a color is taken at (C), so the controller's pointer is the corner too.
    private func showCorner(pointer point: CGPoint) {
        let shown = selection.isNudged ? (selection.corner ?? point) : point
        pointer = shown
        nudged = selection.isNudged
        for entry in entries.values {
            entry.view.movePointer(to: shown)
        }
        updateCursorVisibility(at: point)
    }

    func overlayView(_ view: OverlayView, didReleaseWith modifiers: NSEvent.ModifierFlags) {
        guard let drag, let display = dragDisplay else { return }
        self.drag = nil
        let clicked = drag.crossedSelectionThreshold ? nil : Self.pressedWindow(pressedWindow, after: selection)
        pressedWindow = nil
        guard let rect = selection.rect, !selection.isTooSmall else {
            selection.reset()
            if let clicked {
                if isAllInOne, allInOneMode == nil, purpose == .screenshot, modifiers.contains(.shift) {
                    toggleAllInOneWindow(clicked.window, on: view)
                    updateHover(at: drag.point)
                    showSelection()
                    return
                }
                if isAllInOne, allInOneMode == nil, !allInOneSelectedWindows.isEmpty {
                    var targets = allInOneSelectedWindows
                    if !targets.contains(clicked.window) { targets.append(clicked.window) }
                    overlayView(view, didSelectWindows: targets, modifiers: modifiers)
                    return
                }
                // A click on the window All-In-One highlights frames that window.
                return frameWindow(clicked, modifiers: modifiers)
            }
            showSelection()
            updateCursorVisibility(at: drag.point)
            // A click, not a drag: recording takes the whole display.
            if purpose == .record { startRecordingSetup(on: display, target: .display) }
            updateHover(at: drag.point)
            return
        }
        allInOneSelectedWindows = []
        showHover()
        logSelection(rect, from: display, endingAt: drag.point, highest: drag.top)
        select(rect, startingOn: display, modifiers: modifiers)
    }

    func overlayView(_ view: OverlayView, didChangeModifiers modifiers: NSEvent.ModifierFlags) {
        guard let drag, !drag.spaceHeld else { return }
        self.drag?.modifiers = modifiers
        selection.drag(to: drag.point, modifiers: selectionModifiers(modifiers), snapping: dragSnap)
        commitRegionDragIfNeeded()
        showSelection()
    }

    func pointerHitsWindow(_ target: WindowTarget, at point: CGPoint) -> Bool {
        guard isActive, drag == nil, windowPicker == nil else { return target.frame.contains(point) }
        return pointerHitTester?.hits(target, at: point) ?? target.frame.contains(point)
    }

    private func refreshPointerHit() {
        guard isActive, hasInput, drag == nil, windowPicker == nil, !pointerSelectionWasCycled else { return }
        let point = pointer ?? NSEvent.mouseLocation
        for entry in entries.values where entry.view.mode == .window {
            entry.view.movePointer(to: point)
        }
        updateHover(at: point)
    }

    func overlayView(_ view: OverlayView, didMovePointerTo point: CGPoint) {
        pointerSelectionWasCycled = false
        pointer = point
        nudged = false
        for entry in entries.values {
            entry.view.movePointer(to: point)
        }
        focusDisplay(at: point)
        updateCursorVisibility(at: point)
        updateHover(at: point)
    }

    func overlayView(_ view: OverlayView, copyColorAt point: CGPoint) -> Bool {
        guard isActive, selection.anchor == nil,
              purpose == .screenshot || purpose == .annotate || purpose == .color else { return false }
        // All-In-One keeps its screenshot purpose while its next area is for text or recording.
        switch allInOneMode {
        case .text?, .translate?, .record?, .scroll?: return false
        case .screenshot?, .markUp?, .selfTimer?, .color?, nil: break
        }
        // The mouse press identifies this pixel; an earlier arrow-key nudge belongs only to a keyboard pick.
        // Claim the gesture even before the first frame arrives, so it cannot begin an area by accident.
        if let color = view.color(at: point) { onCopyColor?(color, point) }
        return true
    }

    func overlayView(_ view: OverlayView, didPickColorAt point: CGPoint, modifiers: NSEvent.ModifierFlags, keyboard: Bool) {
        // After the arrow keys the crosshair says where the color is.
        let location = nudged ? (pointer ?? point) : point
        guard isActive, let display = currentLayout.display(at: location), let color = entries[display.id]?.view.color(at: location) else { return }
        Log.capture.notice("Picked \(color.hex, privacy: .public) (\(color.displayP3, privacy: .public)\(color.isInSRGB ? "" : ", outside sRGB", privacy: .public)) at \(NSStringFromPoint(location), privacy: .public)")
        end(.color(color, at: location, display: display, modifiers: modifiers, keyboard: keyboard))
    }

    func overlayView(_ view: OverlayView, didNudge pixels: CGVector) {
        if let drag {
            nudgeDraggedCorner(by: pixels, in: drag)
            return
        }
        let base = pointer ?? NSEvent.mouseLocation
        let layout = currentLayout
        guard let display = layout.display(at: base) ?? layout.primary else { return }
        let scale = entries[display.id]?.view.frame()?.pixelsPerPoint ?? display.pixelsPerPoint
        // Down is positive in pixels and negative in global space. Onto a neighboring display if there is one
        // that way, else kept on this one: a display holds y below its top edge, so the top row stays in reach.
        var next = CGPoint(x: base.x + pixels.dx / scale, y: base.y - pixels.dy / scale)
        if layout.display(at: next) == nil {
            next = CGPoint(
                x: min(max(next.x, display.frame.minX), display.frame.maxX - 0.5 / scale),
                y: min(max(next.y, display.frame.minY), display.frame.maxY - 0.5 / scale)
            )
        }
        pointer = next
        nudged = true
        // The hidden system pointer goes along, so the mouse's next move carries on from the crosshair
        // instead of throwing the nudge away.
        if presentsPanels, let primary = NSScreen.screens.first {
            CGWarpMouseCursorPosition(CGPoint(x: next.x, y: primary.frame.maxY - next.y))
        }
        for entry in entries.values {
            entry.view.movePointer(to: next)
        }
        focusDisplay(at: next)
        updateCursorVisibility(at: next)
        updateHover(at: next)
        if let under = layout.display(at: next) { entries[under.id]?.view.announceValue() }
    }

    /// Moves the corner being dragged by whole pixels (down positive) while the pointer stays where it is, so a selection
    /// can be set to the pixel. The corner stays that far from the pointer for the rest of the drag. Shift and Option
    /// keep their say: the shape still holds, and a selection from the center still grows both ways. While Space moves the
    /// selection, no corner is being set.
    private func nudgeDraggedCorner(by pixels: CGVector, in drag: Drag) {
        guard !drag.spaceHeld else { return }
        let last = drag.point
        let scale = selection.pixelsPerPoint
        selection.nudge(by: CGVector(dx: pixels.dx / scale, dy: -pixels.dy / scale), modifiers: selectionModifiers(drag.modifiers))
        commitRegionDragIfNeeded()
        showSelection()
        showCorner(pointer: last)
        if selection.usesKeyboard, purpose == .text, presentsPanels, let corner = selection.corner {
            CGWarpMouseCursorPosition(currentLayout.flipped(corner))
        }
        // VoiceOver hears the size the corner made.
        let layout = currentLayout
        if let rect = selection.rect, let display = layout.display(at: CGPoint(x: rect.midX, y: rect.minY)) ?? layout.display(at: last) {
            entries[display.id]?.view.announceValue()
        }
    }

    func overlayView(_ view: OverlayView, didCopyMeasurement text: String, ending: Bool) {
        onCopyMeasurement?(text, pointer ?? NSEvent.mouseLocation, ending)
        if ending { end(.cancelled) }
    }

    func overlayView(_ view: OverlayView, didChangeColorFormat format: ColorFormat) {
        guard isActive, purpose == .color else { return }
        colorFormat = format
        for entry in entries.values {
            entry.view.setColorFormat(format)
        }
        onColorFormatChange?(format)
    }

    func overlayView(_ view: OverlayView, didChangeSelfTimerDelay seconds: Int) {
        guard isActive, currentSelfTimerDelay != nil else { return }
        let clamped = max(seconds, 1)
        currentSelfTimerDelay = clamped
        options.selfTimerDelay = clamped
        for entry in entries.values {
            entry.view.setSelfTimerDelay(clamped)
        }
        onSelfTimerDelayChange?(clamped)
    }

    func overlayView(_ view: OverlayView, didChangeSelectedWindows targets: [WindowTarget]) {
        selectedWindows = targets
        for entry in entries.values where entry.view !== view {
            entry.view.setSelectedWindows(targets)
        }
    }

    func overlayView(_ view: OverlayView, didCaptureMeasurement measurement: RulerMeasurement, of frame: CapturedFrame) {
        // The overlay goes first, so the screen comes back at once; the capture is kept after. Ending the session lets
        // its handlers go, so this one is held first.
        let capture = onCaptureMeasurement
        end(.cancelled)
        capture?(frame, measurement)
    }

    func overlayView(_ view: OverlayView, didChangeUnit unit: MeasureUnit) {
        measureUnit = unit
        for entry in entries.values {
            entry.view.setMeasureUnit(unit, announce: entry.view === view)
        }
        onMeasureUnitChange?(unit)
    }

    func overlayView(_ view: OverlayView, didChangeTolerance tolerance: MeasureTolerance) {
        guard isActive, purpose == .measure else { return }
        measureTolerance = tolerance
        for entry in entries.values {
            entry.view.setMeasureTolerance(tolerance, announce: entry.view === view)
        }
        onMeasureToleranceChange?(tolerance)
    }

    func overlayViewDidRequestSizing(_ view: OverlayView) {
        guard isActive, hasInput, purpose.opensSizeControl(allInOne: isAllInOne), !isAnnotating else { return }
        let at = pointer ?? NSEvent.mouseLocation
        let display: DisplayInfo
        var dragged: CGRect?
        if drag != nil, let began = dragDisplay, let rect = selection.rect.flatMap({ AreaFrame.fitted($0, in: began.frame) }) {
            // The drag in hand becomes the frame, on the display it began on.
            display = began
            dragged = rect
        } else {
            // Nothing dragged yet (or too little): a start around the crosshair, for the size to be typed.
            display = currentLayout.display(at: at) ?? view.display
        }
        let start = resolvedSizingStart(dragged: dragged, on: display, around: at, shiftHeld: drag?.modifiers.contains(.shift) ?? false)
        // The press that began the drag may still be down: its moves and its end are no longer the selection's.
        drag = nil
        selection.reset()
        showSelection()
        Log.capture.notice("Area framed to size: \(NSStringFromRect(start.area), privacy: .public) on display \(display.id, privacy: .public)")
        startAllInOneSetup(on: display, area: start.area, sizing: true, ratio: start.ratio)
    }

    func overlayViewDidRequestLastArea(_ view: OverlayView) {
        guard isActive, hasInput, drag == nil, purpose.recallsLastArea, !isAnnotating else {
            NSSound.beep()
            return
        }
        guard let rect = lastArea, let display = startDisplay(of: rect) else {
            NSSound.beep()
            onNotice?(String(localized: "No last area to bring back yet.", bundle: .module))
            return
        }
        switch purpose {
        case .screenshot, .annotate:
            if !startAllInOneSetup(on: display, area: rect, sizing: !isAllInOne, restoring: isAllInOne) {
                NSSound.beep()
            }
        case .record:
            guard let fitted = setupArea(rect, on: display) else {
                NSSound.beep()
                return
            }
            startRecordingSetup(on: display, target: fitted == display.frame ? .display : .area(fitted))
        case .scroll:
            if !startScrollingSetup(on: display, area: rect) {
                NSSound.beep()
            }
        case .text, .color, .measure:
            NSSound.beep()
        }
    }

    func overlayViewDidResetDrag(_ view: OverlayView) {
        guard drag != nil else { return }
        let wasKeyboardFraming = selection.usesKeyboard
        drag = nil
        pressedWindow = nil
        selection.reset()
        showSelection()
        if let pointer {
            if wasKeyboardFraming { focusDisplay(at: pointer) }
            updateCursorVisibility(at: pointer)
            updateHover(at: pointer)
        }
    }

    /// The area the size control opens on, and the shape it keeps. A drag in hand is framed as it is, free; one dragged
    /// with Shift held was kept to a shape, `kept` or a square, and keeps it. With no drag, an area around `point` is
    /// framed free.
    static func sizingStart(
        dragged: CGRect?, on display: DisplayInfo, around point: CGPoint, shapeLocked: Bool, kept: AspectRatio?
    ) -> (area: CGRect, ratio: AspectRatio?) {
        guard let dragged else { return (AreaFrame.starting(around: point, on: display, keeping: nil), nil) }
        let ratio: AspectRatio? = shapeLocked ? kept ?? .square : nil
        return (AreaFrame.framed(dragged, on: display, keeping: ratio), ratio)
    }

    func overlayView(_ view: OverlayView, didPressSpace isRepeat: Bool) {
        if drag != nil {
            drag?.spaceHeld = true
        } else if !isRepeat {
            if isAllInOne, view.mode == .area {
                setAllInOneSelection(areaOnly: !allInOneAreaOnly, purpose: allInOneMode, from: view)
            } else {
                overlayView(view, didSwitchTo: view.mode == .area ? .window : .area)
            }
        }
    }

    func overlayViewDidReleaseSpace(_ view: OverlayView) {
        drag?.spaceHeld = false
    }

    func overlayViewDidRequestDisplayCapture(_ view: OverlayView) {
        framed = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        if isAllInOne, allInOneMode == nil {
            endAllInOne(.screenshot(nil), view.display.frame, on: view.display)
        } else {
            overlayView(view, didSelect: view.display.frame, modifiers: [])
        }
    }

    func overlayView(_ view: OverlayView, didSelect rect: CGRect, modifiers: NSEvent.ModifierFlags) {
        if purpose == .measure {
            // A measured selection belongs to this display's frozen image. A missing frame leaves the
            // measurement up; recapturing live could include the ruler or different screen content.
            guard isActive, entries[view.display.id]?.view === view,
                  let frozen = view.frame()?.cropped(to: rect) else { return }
            end(.region(frozen.frame, display: view.display, modifiers: modifiers, frozen: frozen))
            return
        }
        // All-In-One's Screen (or F) takes the whole display at once; a mode chosen before takes it too.
        if isAllInOne, allInOneMode == nil {
            return endAllInOne(.screenshot(nil), rect, on: view.display)
        }
        select(rect, startingOn: view.display, modifiers: modifiers)
    }

    func overlayView(_ view: OverlayView, didSelectElement rect: CGRect, modifiers: NSEvent.ModifierFlags) {
        if let target = view.hoveredWindow, !validateLiveTargets([target]) { return }
        let targetDisplay = !rect.intersection(view.display.frame).isEmpty ? view.display : (startDisplay(of: rect) ?? view.display)
        select(rect, startingOn: targetDisplay, modifiers: modifiers, scrollingWindowID: view.hoveredWindow?.id)
    }

    func overlayView(_ view: OverlayView, didChooseMode choice: AllInOneChoice) {
        if case .screenshot = choice {
            setAllInOneSelection(areaOnly: true, purpose: nil, from: view, returnsToArea: true)
        } else {
            setAllInOneSelection(areaOnly: allInOneAreaOnly, purpose: choice == allInOneMode ? nil : choice, from: view)
        }
    }

    func overlayViewDidRequestAutomaticSelection(_ view: OverlayView) {
        setAllInOneSelection(areaOnly: false, purpose: allInOneMode, from: view, returnsToArea: true)
    }

    private func setAllInOneSelection(
        areaOnly: Bool, purpose next: AllInOneChoice?, from view: OverlayView, returnsToArea: Bool = false
    ) {
        guard isAllInOne, drag == nil else { return }
        let leavesWindowMode = returnsToArea && view.mode == .window
        guard leavesWindowMode || areaOnly != allInOneAreaOnly || next != allInOneMode else { return }
        allInOneAreaOnly = areaOnly
        pointerSelectionWasCycled = false
        allInOneSelectedWindows = []
        cancelStartupSnapshots()
        allInOneCaptureWindows = []
        clearSelectionSnapshots()
        for entry in entries.values { entry.view.setSelectedWindows([]) }
        allInOneMode = next
        refreshAllInOneWindowSelection(leavingWindowMode: leavesWindowMode)
        if leavesWindowMode { overlayView(view, didSwitchTo: .area) }
        let mark = next.flatMap(AllInOneBar.Choice.init(purpose:))
        if case .selfTimer(let explicit) = next {
            currentSelfTimerDelay = explicit ?? currentSelfTimerDelay ?? options.allInOne?.selfTimerDelay ?? 5
        } else {
            currentSelfTimerDelay = options.selfTimerDelay
        }
        for entry in entries.values {
            entry.view.markPurpose(mark)
            entry.view.setSelfTimerBar(delay: currentSelfTimerDelay)
        }
        loadHoverWindows()
        updateHover(at: pointer ?? NSEvent.mouseLocation)
        VoiceOver.announce(allInOneSelectionAnnouncement, from: view)
    }

    private func refreshAllInOneWindowSelection(leavingWindowMode: Bool) {
        guard !leavingWindowMode, entries.values.contains(where: { $0.view.mode == .window }) else { return }
        windows = windowSelectionTargets(in: currentLayout)
        for entry in entries.values where entry.view.mode == .window {
            entry.view.switchMode(to: .window, windows: windows)
            if windowCaptureScene?.targets.contains(where: \.isFocusSensitive) == true {
                showPreservedTransientWindows(on: entry.view)
            }
        }
    }

    private var allInOneSelectionAnnouncement: String {
        switch allInOneMode {
        case nil where allInOneAreaOnly: String(localized: "Area only. Press Space or click Auto for automatic selection.", bundle: .module)
        case .markUp?: String(localized: "Mark Up. Drag over an area to mark it up in place.", bundle: .module)
        case .text?: String(localized: "Text. Drag over text to copy it.", bundle: .module)
        case .translate?: String(localized: "Translate. Drag over text to translate it.", bundle: .module)
        case .selfTimer?: String(localized: "Self-Timer. Choose an area or window to capture after the countdown.", bundle: .module)
        case .scroll?: String(localized: "Scrolling capture. Drag over the part that scrolls.", bundle: .module)
        case .record?: String(localized: "Record. Drag over an area to record it.", bundle: .module)
        case .screenshot?, .color?, nil: String(localized: "Capture. Click a window or drag over an area, then choose what to do with it.", bundle: .module)
        }
    }

    func overlayViewDidRequestMeasure(_ view: OverlayView) {
        guard isAllInOne, drag == nil else { return }
        turnToMeasure()
    }

    func overlayViewDidRequestColor(_ view: OverlayView) {
        guard isAllInOne, drag == nil else { return }
        turnToColor()
    }

    /// All-In-One's Pick Color (pre-selection I or post-selection C): switches the session in place into the color
    /// picker over the frozen screen, keeping any captured display frames and restoring all displays if called from
    /// a framed area.
    func turnToColor() {
        setup?.removeFromSuperview()
        setup = nil
        purpose = .color
        options.allInOne = nil
        currentSelfTimerDelay = nil
        cancelHoverSnapshot()
        cancelStartupSnapshots()
        clearSelectionSnapshots()
        clearAllInOneSetupSnapshots()
        pointerHitTester?.close()
        pointerHitTester = nil
        pointerSelectionWasCycled = false
        snapshotStore?.close()
        snapshotStore = nil
        cursorSnapshotStore?.close()
        cursorSnapshotStore = nil
        loadSnapshotChoices = nil
        refreshSnapshotCatalog = nil
        allInOneMode = nil
        selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
        dragDisplay = nil
        hoverWindows = []
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        selectedWindows = []
        framed = nil
        cancelTextDetections()
        snapsToText = false
        let point = pointer ?? NSEvent.mouseLocation
        for entry in entries.values {
            entry.panel.level = OverlayPanel.selectionLevel
            entry.panel.configureInput(acceptingInput: true, suppressingInputUntilComparison: false)
            entry.view.turnToColor(pointer: point, colorFormat: colorFormat)
            if presentsPanels, !entry.panel.isVisible {
                entry.panel.orderFrontRegardless()
            }
        }
        giveKeyboard(to: currentLayout.display(at: point))
        updateCursorVisibility(at: point)
        Log.capture.notice("All-In-One turned to Pick Color")
        if let display = currentLayout.display(at: point), let view = entries[display.id]?.view {
            VoiceOver.announce(announcement, from: view)
        }
        let missing = currentLayout.displays.filter { entries[$0.id]?.view.frame() == nil }
        if !missing.isEmpty {
            let session = self.session
            Task { [weak self] in
                await self?.loadFrames(for: missing, session: session, probe: LatencyProbe("overlay.color"), cancelsOnFirstFailure: false) {}
            }
        }
    }

    /// All-In-One's Measure: the session measures from here on, in place, so no second session takes the keyboard back
    /// and the screen stays as it was frozen (a live one holds still as the magnifier showed it, since the ruler reads
    /// that frame). Whatever the next area was for is let go, with the bar, the highlighted window, and any text found
    /// to snap to; Escape, Return, and C end the session as they end Measure's.
    private func turnToMeasure() {
        onWillMeasure?()
        purpose = .measure
        options.allInOne = nil
        cancelHoverSnapshot()
        cancelStartupSnapshots()
        clearSelectionSnapshots()
        pointerHitTester?.close()
        pointerHitTester = nil
        pointerSelectionWasCycled = false
        snapshotStore?.close()
        snapshotStore = nil
        cursorSnapshotStore?.close()
        cursorSnapshotStore = nil
        loadSnapshotChoices = nil
        refreshSnapshotCatalog = nil
        allInOneMode = nil
        selection = SelectionModel(bounds: .zero, pixelsPerPoint: 1)
        dragDisplay = nil
        hoverWindows = []
        hovered = nil
        pressedWindow = nil
        allInOneSelectedWindows = []
        allInOneCaptureWindows = []
        selectedWindows = []
        framed = nil
        cancelTextDetections()
        snapsToText = false
        let point = pointer ?? NSEvent.mouseLocation
        for entry in entries.values {
            entry.view.turnToMeasure(
                pointer: point, colorFormat: colorFormat, unit: measureUnit, tolerance: measureTolerance, snapsToContent: measureSnapsToContent
            )
        }
        giveKeyboard(to: currentLayout.display(at: point))
        updateCursorVisibility(at: point)
        Log.capture.notice("All-In-One turned to Measure")
        if let display = currentLayout.display(at: point), let view = entries[display.id]?.view {
            VoiceOver.announce(announcement, from: view)
        }
    }

    func overlayViewDidRequestWindowPicker(_ view: OverlayView) {
        guard isActive, windowPicker == nil, drag == nil, !isAnnotating,
              purpose == .screenshot || purpose == .record else { return }
        if allInOneMode == .text || allInOneMode == .translate || allInOneMode == .scroll || allInOneMode == .markUp {
            overlayView(view, didSwitchTo: .window)
            return
        }
        noteCaptureMethod(.window)
        showWindowPicker(on: view.display, returningTo: view.mode == .area ? .area : .window)
    }

    /// Tells how Capture Area was left, for it to open that way next time: only a session begun to remember it, which
    /// is a plain Capture Area's (never All-In-One's, whose Auto already points at windows and areas both).
    private func noteCaptureMethod(_ method: CaptureMethod) {
        guard options.remembersMethod, !isAllInOne, purpose == .screenshot else { return }
        onCaptureMethodChange?(method)
    }

    func showWindowPicker(on display: DisplayInfo, returningTo mode: Mode? = nil) {
        let records = purpose == .record || allInOneMode == .record
        if records {
            if isAllInOne { onWillSetUpRecording?() }
            didSetUpRecording = true
        }
        let layout = currentLayout
        let store = records ? nil : snapshotStore
        let snapshotChoices = records ? nil : loadSnapshotChoices
        let cursorStore = records ? nil : cursorSnapshotStore
        cancelHoverSnapshot()
        cancelStartupSnapshots()
        clearSelectionSnapshots()
        let picker = WindowPickerController(
            layout: layout, recording: records ? recordingChoices : nil,
            preferredProcessID: previousApp?.processIdentifier, offersBack: mode != nil,
            load: { [capturer] in
                if let snapshotChoices { return try await snapshotChoices(false) }
                return try await capturer.availableWindows(in: layout)
            },
            preview: { [capturer] target in try await capturer.windowPreview(target) }
        )
        if let store {
            configureSnapshotPreview(picker, store: store, cursorStore: cursorStore, loadChoices: snapshotChoices)
        }
        picker.onCancel = { [weak self] in self?.cancel() }
        configurePickerReturn(picker, mode: mode)
        picker.onRecordingChange = { [weak self] target, choices in
            guard let self, let display = target.display(in: currentLayout) else { return }
            recordingChoices = choices
            onRecordingSetupChange?(.window(target), display, choices)
        }
        picker.onCameraCommand = { [weak self] command in self?.onRecordingCameraCommand?(command) }
        picker.cameraFills = { [weak self] in self?.recordingCameraFills() ?? false }
        picker.onChoose = { [weak self, weak picker] target, choices, modifiers in
            self?.confirmPickedWindow(target, choices: choices, modifiers: modifiers, snapshot: picker?.confirmedSnapshot)
        }
        windowPicker = picker
        // Choosing an off-Space window needs no screen-sized overlay and no frame over the wrong app.
        cursorVisibility.end()
        if presentsPanels { NSCursor.arrow.set() }
        for entry in entries.values {
            entry.panel.orderOut(nil)
            entry.view.clear()
        }
        frameLeases.removeAll()
        cancelTextDetections()
        if presentsPanels { picker.show(on: display) }
    }

    private func configurePickerReturn(_ picker: WindowPickerController, mode: Mode?) {
        guard let completion else { return }
        let purpose = purpose, options = options, chosenMode = allInOneMode, areaOnly = allInOneAreaOnly
        let restart: (Mode) -> Void = { [weak self] mode in
            guard let self else { return }
            let handoff = windowCaptureScene?.targets.compactMap { target -> WindowSnapshot? in
                guard target.isFocusSensitive else { return nil }
                return pregrabbedWindow(for: target) ?? frozenWindowSnapshot(for: target)
            } ?? []
            self.completion = nil
            end(.cancelled)
            pickerHandoff = handoff
            beginSession(
                mode: mode, purpose: purpose, options: options, choosing: nil,
                includingOwnWindowID: nil, transientCaptureWantsHDR: false,
                restoringAllInOneMode: chosenMode, restoringAllInOneAreaOnly: areaOnly,
                completion: completion
            )
            for entry in entries.values { entry.view.markPurpose(chosenMode.flatMap(AllInOneBar.Choice.init(purpose:))) }
            updateHover(at: pointer ?? NSEvent.mouseLocation)
        }
        picker.onSelectOnScreen = { restart(.window) }
        if let mode { picker.onBack = { restart(mode) } }
    }

    private func confirmPickedWindow(
        _ target: WindowTarget, choices: RecordingChoices?, modifiers: NSEvent.ModifierFlags, snapshot: WindowSnapshot?
    ) {
        guard isActive else { return }
        if let choices {
            confirmRecordingWindow(target, choices: choices)
            return
        }
        guard snapshotStore != nil else {
            end(.window(target, modifiers: modifiers))
            return
        }
        confirmSnapshotWindow(target, snapshot: snapshot, modifiers: modifiers)
    }

    private func confirmRecordingWindow(_ target: WindowTarget, choices: RecordingChoices) {
        guard !target.isOnScreenPopup else {
            end(.cancelled)
            return
        }
        guard let display = target.display(in: currentLayout) else {
            end(.cancelled)
            return
        }
        end(.record(.window(target), display: display, choices: choices))
    }

    private func confirmSnapshotWindow(
        _ target: WindowTarget, snapshot: WindowSnapshot?, modifiers: NSEvent.ModifierFlags
    ) {
        guard let snapshot else { return }
        if isAllInOne {
            end(.allInOneWindowSnapshots(
                [snapshot], action: nil, area: nil, display: nil, attribution: target, modifiers: modifiers
            ))
            return
        }
        confirmedPickerSnapshot = snapshot
        end(.window(target, modifiers: modifiers))
    }

    private func configureSnapshotPreview(
        _ picker: WindowPickerController, store: WindowSnapshotStore, cursorStore: WindowSnapshotStore?,
        loadChoices: ((Bool) async throws -> [WindowCatalog.Choice])?
    ) {
        let refreshPixels = !holdsStill
        picker.onPreviewReset = {
            store.retainPins(for: [])
            if refreshPixels { store.discardUnpinned() }
            cursorStore?.retainPins(for: [])
            cursorStore?.discardUnpinned()
        }
        picker.refreshWindowList = {
            store.discardUnpinned()
            return try await loadChoices?(true) ?? []
        }
        picker.previewSnapshot = { target in
            try await Self.previewSnapshot(for: target, store: store, cursorStore: cursorStore)
        }
    }

    func overlayView(_ view: OverlayView, didSwitchTo mode: OverlayView.Mode) {
        pointerSelectionWasCycled = false
        // Once an area is chosen for annotation, even while its frame is still on the way, it stays chosen.
        guard pendingAnnotation == nil, !isAnnotating else { return }
        noteCaptureMethod(mode == .window ? .window : .area)
        selection.reset()
        selectedWindows = []
        drag = nil
        allInOneSelectedWindows = []
        clearSelectionSnapshots()
        showHover()
        if mode == .window {
            windows = windowSelectionTargets(in: currentLayout)
        }
        for entry in entries.values {
            entry.view.switchMode(to: mode, windows: windows)
            if !holdsStill, windowCaptureScene?.targets.contains(where: \.isFocusSensitive) == true {
                showPreservedTransientWindows(on: entry.view)
            }
        }
        let point = pointer ?? NSEvent.mouseLocation
        if presentsPanels {
            if mode == .window { NSCursor.arrow.set() }
            cursorVisibility.begin(drawsPointer: purpose != .text && mode == .area, overControls: wantsSystemCursor(at: point))
        }
        loadHoverWindows()
        updateHover(at: point)
    }

    func overlayViewDidToggleKeys(_ view: OverlayView) {
        guard !overlayViewDidPutKeysAway(view) else { return }
        let mouse = NSEvent.mouseLocation
        let target = entries.values.first { $0.view.display.frame.contains(mouse) }?.view ?? view
        target.showKeys(view.keyHelp)
    }

    func overlayViewDidPutKeysAway(_ view: OverlayView) -> Bool {
        entries.values.map { $0.view.putKeysAway() }.contains(true)
    }

    func overlayViewDidCancel(_ view: OverlayView) {
        Log.capture.notice("Overlay cancelled with Escape\(self.drag == nil ? "" : " during a drag", privacy: .public)")
        end(.cancelled)
    }

}
