import AppKit
import AVFoundation
import OMSCore
import OMSDesign
import QuartzCore

/// The camera's picture in a bubble over the screen, recorded with it: a circle or a rounded square in a
/// corner of what is recorded, ringed in white, which can be dragged anywhere on its display. Double-click
/// fills what is recorded with the camera; again brings the bubble back.
///
/// The camera runs only while the bubble shows, and the bubble shows from the moment the camera is chosen on
/// the recording bar, so it can be placed before recording. Its window floats above the overlay that chooses
/// what to record, the Dock, and other apps' menus, and the recording's filter takes it in.
public final class CameraBubble {
    /// Pure placement state for the bubble's corner, drag position, and pre-fill memory.
    struct Placement: Equatable {
        var area: CGRect = .zero
        var bubble: CGRect?
        var snappedCorner: CameraBubbleCommand.Corner? = .bottomLeft
        var wasMoved = false
        var fills = false
        var preFill: (frame: CGRect, corner: CameraBubbleCommand.Corner?, wasMoved: Bool)?

        static func == (lhs: Placement, rhs: Placement) -> Bool {
            lhs.area == rhs.area && lhs.bubble == rhs.bubble && lhs.snappedCorner == rhs.snappedCorner
                && lhs.wasMoved == rhs.wasMoved && lhs.fills == rhs.fills
                && lhs.preFill?.frame == rhs.preFill?.frame
                && lhs.preFill?.corner == rhs.preFill?.corner
                && lhs.preFill?.wasMoved == rhs.preFill?.wasMoved
        }

        mutating func update(area newArea: CGRect, side: CGFloat) {
            if area != newArea {
                area = newArea
                if !wasMoved {
                    fills = false
                    preFill = nil
                }
            }
            if let current = bubble, wasMoved, current.intersects(area) {
                if let corner = snappedCorner {
                    bubble = CameraBubble.corner(corner, of: area, side: side)
                } else {
                    bubble = CGRect(origin: current.origin, size: CGSize(width: side, height: side))
                }
            } else {
                bubble = CameraBubble.corner(.bottomLeft, of: area, side: side)
                snappedCorner = .bottomLeft
                wasMoved = false
            }
        }

        /// Moves the bubble to `corner`, exiting fill if active; returns whether it exited fill.
        @discardableResult
        mutating func move(to corner: CameraBubbleCommand.Corner, side: CGFloat) -> Bool {
            let exitedFill = fills
            fills = false
            preFill = nil
            bubble = CameraBubble.corner(corner, of: area, side: side)
            snappedCorner = corner
            wasMoved = true
            return exitedFill
        }

        mutating func drag(by delta: CGVector, in bounds: CGRect?) -> CGRect? {
            guard var moved = bubble, !fills else { return nil }
            moved = moved.offsetBy(dx: delta.dx, dy: delta.dy)
            if let bounds {
                moved.origin.x = min(max(moved.minX, bounds.minX), bounds.maxX - moved.width)
                moved.origin.y = min(max(moved.minY, bounds.minY), bounds.maxY - moved.height)
            }
            bubble = moved
            snappedCorner = nil
            wasMoved = true
            return moved
        }

        /// Toggles filling `area`, preserving the pre-fill corner or custom dragged frame when toggling back.
        @discardableResult
        mutating func toggleFill(side: CGFloat) -> Bool {
            if !fills {
                if let bubble {
                    preFill = (bubble, snappedCorner, wasMoved)
                }
                fills = true
            } else {
                fills = false
                if let saved = preFill {
                    if let corner = saved.corner {
                        bubble = CameraBubble.corner(corner, of: area, side: side)
                        snappedCorner = corner
                    } else {
                        var restored = CGRect(origin: saved.frame.origin, size: CGSize(width: side, height: side))
                        if area.width >= side, area.height >= side {
                            restored.origin.x = min(max(restored.minX, area.minX), area.maxX - side)
                            restored.origin.y = min(max(restored.minY, area.minY), area.maxY - side)
                        }
                        bubble = restored
                        snappedCorner = nil
                    }
                    wasMoved = saved.wasMoved
                    preFill = nil
                } else {
                    let corner = snappedCorner ?? .bottomLeft
                    bubble = CameraBubble.corner(corner, of: area, side: side)
                    snappedCorner = corner
                }
            }
            return fills
        }

        mutating func reset() {
            bubble = nil
            snappedCorner = .bottomLeft
            wasMoved = false
            fills = false
            preFill = nil
        }
    }

    private var panel: BubblePanel?
    private let view = BubbleView()
    private let camera = CameraSession()
    private var lease: ActiveResources.Lease?
    private var style = CameraStyle()
    private var deviceID: String?
    private var placement = Placement()
    private var isRecording = false

    /// Room around the bubble in its panel for the shadow: twice its blur and its drop.
    private static let room: CGFloat = 28

    public init() {
        view.onDrag = { [weak self] delta in self?.drag(by: delta) }
        view.onDoubleClick = { [weak self] in self?.toggleFill() }
        view.onCommand = { [weak self] command in self?.perform(command) }
    }

    /// Does what the camera's menu or a VoiceOver action asks: fills what is recorded or goes back to the bubble, or
    /// moves the bubble to a corner (back from filling, if it filled).
    public func perform(_ command: CameraBubbleCommand) {
        guard panel != nil else { return }
        switch command {
        case .toggleFill:
            toggleFill()
        case .move(let corner):
            if placement.move(to: corner, side: side) {
                onFillChange?(false)
            }
            layout()
            VoiceOver.announce(Self.name(of: corner), from: view)
        }
    }

    /// The window, for the recording's filter to take in; nil while hidden.
    public var windowID: CGWindowID? {
        panel.map { CGWindowID($0.windowNumber) }
    }

    public var isShowing: Bool {
        panel != nil
    }

    /// Hears each change between filling what is recorded (true) and the bubble (false).
    public var onFillChange: ((Bool) -> Void)?

    /// Whether the camera fills what is recorded rather than sitting in its bubble.
    public var isFilling: Bool {
        placement.fills
    }

    /// Where the bubble is, in global points; nil while hidden.
    public var bubbleFrame: CGRect? {
        panel == nil ? nil : placement.bubble
    }

    /// The camera's frames' size in pixels, once it runs.
    public var cameraDimensions: CMVideoDimensions? {
        camera.dimensions
    }

    /// The clock the camera's frames are stamped with.
    public var cameraClock: CMClock? {
        camera.session.synchronizationClock
    }

    /// Adds `output` to the camera's session, so its frames reach it as the bubble shows them; returns once
    /// the session takes it, false when it can't.
    public func attach(_ output: AVCaptureOutput) async -> Bool {
        await camera.attach(output)
    }

    /// Takes `output` off the camera's session again.
    public func detach(_ output: AVCaptureOutput) {
        camera.detach(output)
    }

    /// Shows camera `id` (empty for the system's default) in a bubble at the bottom-left of `area`, or moves
    /// it there and changes its camera and look. Access to the camera must be granted already.
    public func show(camera id: String, style: CameraStyle, in area: CGRect) {
        let changedCamera = id != deviceID
        self.style = style
        deviceID = id
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if changedCamera { startCamera(id) }
        placement.update(area: area, side: side(for: area))
        layout()
        panel.orderFrontRegardless()
    }

    /// Recording or not: filling what is recorded, the camera sits under the menu bar and the control bar,
    /// which stay within reach; while what to record is chosen it stays above the overlay.
    public func setRecording(_ recording: Bool) {
        isRecording = recording
        updateLevel()
    }

    public func hide() {
        guard let panel else { return }
        panel.orderOut(nil)
        self.panel = nil
        deviceID = nil
        placement.reset()
        isRecording = false
        view.preview.session = nil
        camera.stop()
        lease = nil
    }

    // MARK: Private

    /// The bubble's side, never more than half of what is recorded.
    private var side: CGFloat {
        side(for: placement.area)
    }

    private func side(for area: CGRect) -> CGFloat {
        min(style.size.points, max(min(area.width, area.height) / 2, 60))
    }

    /// 24 points in from `corner` of `area` (in global points, y up).
    static func corner(_ corner: CameraBubbleCommand.Corner, of area: CGRect, side: CGFloat) -> CGRect {
        let inset = min(24, max(min(area.width, area.height) - side, 0) / 2)
        let left = corner == .topLeft || corner == .bottomLeft
        let bottom = corner == .bottomLeft || corner == .bottomRight
        return CGRect(
            x: left ? area.minX + inset : area.maxX - inset - side, y: bottom ? area.minY + inset : area.maxY - inset - side,
            width: side, height: side
        )
    }

    /// A corner's name, as VoiceOver says where the bubble went.
    static func name(of corner: CameraBubbleCommand.Corner) -> String {
        switch corner {
        case .topLeft: String(localized: "Top left", bundle: .module)
        case .topRight: String(localized: "Top right", bundle: .module)
        case .bottomLeft: String(localized: "Bottom left", bundle: .module)
        case .bottomRight: String(localized: "Bottom right", bundle: .module)
        }
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let container = NSView()
        container.addSubview(view)
        panel.contentView = container
        lease = ActiveResources.shared.acquire(.window)
        return panel
    }

    /// The panel around the bubble with room for its shadow, or over all of what is recorded when it fills.
    private func layout() {
        guard let panel, let bubble = placement.bubble else { return }
        view.apply(style, fills: placement.fills)
        updateLevel()
        if placement.fills {
            panel.setFrame(placement.area, display: false)
            view.frame = CGRect(origin: .zero, size: placement.area.size)
        } else {
            panel.setFrame(bubble.insetBy(dx: -Self.room, dy: -Self.room), display: false)
            view.frame = CGRect(x: Self.room, y: Self.room, width: bubble.width, height: bubble.height)
        }
        panel.display()
    }

    private func updateLevel() {
        panel?.level = placement.fills && isRecording
            ? NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue - 1)
            : NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
    }

    private func startCamera(_ id: String) {
        view.preview.session = camera.session
        camera.run(id)
    }

    private func drag(by delta: CGVector) {
        guard let panel, let moved = placement.drag(by: delta, in: (panel.screen ?? NSScreen.main)?.frame) else { return }
        panel.setFrameOrigin(CGPoint(x: moved.minX - Self.room, y: moved.minY - Self.room))
    }

    /// Fills what is recorded, or goes back to a bubble in its remembered corner/position, through a quick fade.
    private func toggleFill() {
        guard let panel else { return }
        let fills = placement.toggleFill(side: side)
        onFillChange?(fills)
        VoiceOver.announce(fills ? String(localized: "Camera fills the recording", bundle: .module) : String(localized: "Camera in a bubble", bundle: .module), from: view)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return layout() }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.Motion.fade
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self, weak panel] in
            // Animation groups end on the main thread.
            MainActor.assumeIsolated {
                self?.layout()
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = Theme.Motion.fade
                    panel?.animator().alphaValue = 1
                }
            }
        }
    }
}

#if DEBUG
extension CameraBubble {
    /// The bubble without its camera (the capsule surface) behind the desktop picture, for rendering checks;
    /// returns its window.
    public static func debugHiddenWindow(style: CameraStyle) -> NSWindow {
        let view = BubbleView()
        view.apply(style, fills: false)
        let side = style.size.points
        let room: CGFloat = 24
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: side + room * 2, height: side + room * 2), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        if let screen = NSScreen.screens.first {
            window.setFrameOrigin(CGPoint(x: screen.frame.midX - window.frame.width / 2, y: screen.frame.midY - window.frame.height / 2))
        }
        let content = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        view.frame = CGRect(x: room, y: room, width: side, height: side)
        content.addSubview(view)
        window.contentView = content
        window.orderFront(nil)
        return window
    }
}
#endif

/// The capture session, configured, started, and stopped on a queue of its own, since those block; the
/// preview layer holds it too, as AVFoundation allows.
nonisolated private final class CameraSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "OhMyShot.camera")

    /// Runs camera `id`, or the system's default when it is empty or gone.
    func run(_ id: String) {
        queue.async { [self] in
            session.beginConfiguration()
            for input in session.inputs { session.removeInput(input) }
            session.sessionPreset = .high
            let device = (id.isEmpty ? nil : AVCaptureDevice(uniqueID: id)) ?? AVCaptureDevice.default(for: .video)
            if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            session.stopRunning()
            for input in session.inputs { session.removeInput(input) }
            for output in session.outputs { session.removeOutput(output) }
        }
    }

    /// The running camera's frames' size, read on the session's queue.
    var dimensions: CMVideoDimensions? {
        queue.sync {
            (session.inputs.first as? AVCaptureDeviceInput).map { $0.device.activeFormat.formatDescription.dimensions }
        }
    }

    func attach(_ output: AVCaptureOutput) async -> Bool {
        // Handed to the session's queue, which alone touches it from then on.
        nonisolated(unsafe) let output = output
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                session.beginConfiguration()
                let added = session.canAddOutput(output)
                if added { session.addOutput(output) }
                session.commitConfiguration()
                continuation.resume(returning: added)
            }
        }
    }

    func detach(_ output: AVCaptureOutput) {
        nonisolated(unsafe) let output = output
        queue.async { [self] in
            guard session.outputs.contains(output) else { return }
            session.beginConfiguration()
            session.removeOutput(output)
            session.commitConfiguration()
        }
    }
}

/// The bubble's window: above the recording overlay (pop-up menus + 1), so it can be seen and moved while
/// what to record is chosen, and above the Dock and menus while recording; never key.
private final class BubblePanel: NSPanel {
    override init(contentRect: NSRect, styleMask style: NSWindow.StyleMask, backing backingStoreType: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The camera's picture clipped to the bubble's shape, with a white ring and a soft shadow.
private final class BubbleView: NSView {
    let preview = AVCaptureVideoPreviewLayer()
    private let clip = CALayer()
    private let ring = CAShapeLayer()
    /// Under Increase Contrast, a dark hairline outside the white ring, so the bubble holds on white pages.
    private let edge = CAShapeLayer()
    var onDrag: ((CGVector) -> Void)?
    var onDoubleClick: (() -> Void)?
    /// A VoiceOver action: what the camera's menu does.
    var onCommand: ((CameraBubbleCommand) -> Void)?
    private var lastDrag: CGPoint?
    private var displayOptions: (any NSObjectProtocol)?
    private var style = CameraStyle()
    private var fills = false
    /// Where the hint stands while the camera fills: under the head of the picture, which has no outside to stand on
    /// and whose foot is the control bar's.
    private let hintAnchor = NSView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    private var hintTracking: NSTrackingArea?
    private var hintTimeout: Task<Void, Never>?

    /// How the camera is moved, filled, and brought back: the pointer's hint and VoiceOver's help.
    private var hint: String {
        fills
            ? String(localized: "Double-click to show the camera in a bubble.", bundle: .module)
            : String(localized: "Drag to move. Double-click to fill the recording.", bundle: .module)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = .black
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        clip.masksToBounds = true
        preview.videoGravity = .resizeAspectFill
        clip.addSublayer(preview)
        layer?.addSublayer(clip)
        ring.fillColor = nil
        ring.strokeColor = CGColor(gray: 1, alpha: 0.95)
        ring.lineWidth = 3
        layer?.addSublayer(ring)
        edge.fillColor = nil
        edge.lineWidth = 1
        layer?.addSublayer(edge)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "Camera", bundle: .module))
        addSubview(hintAnchor)
        setAccessibilityHelp(hint)
        updateActions()
    }

    /// Says the hint in the app's own tag, which stays out of recordings. Filling, the pointer never leaves the
    /// picture, so the tag goes on its own.
    private func showHint() {
        takeHintDown()
        HoverTag.shared.schedule(hint, for: fills ? hintAnchor : self, edge: .minY, gap: 8)
        guard fills else { return }
        hintTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.takeHintDown()
        }
    }

    private func takeHintDown() {
        hintTimeout?.cancel()
        hintTimeout = nil
        HoverTag.shared.withdraw(from: self)
        HoverTag.shared.withdraw(from: hintAnchor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hintTracking { removeTrackingArea(hintTracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hintTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        showHint()
    }

    override func mouseExited(with event: NSEvent) {
        takeHintDown()
    }

    /// The camera menu's commands for VoiceOver: fill or back to the bubble, and the four corners.
    private func updateActions() {
        let fill = NSAccessibilityCustomAction(
            name: fills ? String(localized: "Show in a Bubble", bundle: .module) : String(localized: "Fill the Recording", bundle: .module)
        ) { [weak self] in
            self?.onCommand?(.toggleFill)
            return true
        }
        let moves = CameraBubbleCommand.Corner.allCases.map { corner in
            let name = switch corner {
            case .topLeft: String(localized: "Move to Top Left", bundle: .module)
            case .topRight: String(localized: "Move to Top Right", bundle: .module)
            case .bottomLeft: String(localized: "Move to Bottom Left", bundle: .module)
            case .bottomRight: String(localized: "Move to Bottom Right", bundle: .module)
            }
            return NSAccessibilityCustomAction(name: name) { [weak self] in
                self?.onCommand?(.move(corner))
                return true
            }
        }
        setAccessibilityCustomActions([fill] + moves)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Increase Contrast switched while the bubble shows: its edge comes or goes at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
        displayOptions = nil
        guard window != nil else { return }
        displayOptions = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.apply(self.style, fills: self.fills)
            }
        }
    }

    isolated deinit {
        if let displayOptions { NSWorkspace.shared.notificationCenter.removeObserver(displayOptions) }
    }

    func apply(_ style: CameraStyle, fills: Bool) {
        self.style = style
        if self.fills != fills {
            self.fills = fills
            updateActions()
            setAccessibilityHelp(hint)
            // Filling, the way back is a double-click nothing else shows: say so as it fills.
            if fills, window?.isVisible == true { showHint() } else { takeHintDown() }
        }
        // Before the camera's first frame, the capsule surface: never a dark disc in a recording.
        let dark = NSApp.effectiveAppearance.isDark
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        clip.backgroundColor = Theme.Material.cardFill(dark: dark)
        // The contrast hairline: the edge shows only under Increase Contrast.
        edge.strokeColor = Theme.Material.edge(dark: dark, contrast: true)
        edge.isHidden = !contrast
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = style.mirrored
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius: CGFloat = fills ? 0 : style.shape == .circle ? bounds.width / 2 : bounds.width * 0.2
        clip.frame = bounds
        clip.cornerRadius = radius
        // A circle is a circle: continuous corners only round the square, as Studio draws the bubble.
        clip.cornerCurve = style.shape == .circle ? .circular : .continuous
        preview.frame = clip.bounds
        // The connection exists once the session has its camera: mirror it as chosen then.
        if let connection = preview.connection, connection.isVideoMirroringSupported, connection.isVideoMirrored != style.mirrored {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = style.mirrored
        }
        // The ring, the contrast edge, and the shadow follow the picture's own outline.
        ring.path = outline(bounds.insetBy(dx: 1.5, dy: 1.5), radius: max(radius - 1.5, 0))
        ring.isHidden = fills
        edge.path = outline(bounds.insetBy(dx: -0.5, dy: -0.5), radius: radius + 0.5)
        edge.isHidden = fills || !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.shadowPath = fills ? nil : outline(bounds, radius: radius)
        CATransaction.commit()
        hintAnchor.frame.origin = CGPoint(x: bounds.midX, y: bounds.maxY - 56)
    }

    /// The bubble's outline in `rect`: a circle, or a square with continuous corners of `radius`.
    private func outline(_ rect: CGRect, radius: CGFloat) -> CGPath {
        style.shape == .circle ? CGPath(ellipseIn: rect, transform: nil) : .continuousRoundedRect(rect, radius: radius)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        takeHintDown()
        if event.clickCount == 2 {
            lastDrag = nil
            onDoubleClick?()
            return
        }
        lastDrag = NSEvent.mouseLocation
    }

    override func mouseDragged(with event: NSEvent) {
        guard let last = lastDrag else { return }
        let now = NSEvent.mouseLocation
        onDrag?(CGVector(dx: now.x - last.x, dy: now.y - last.y))
        lastDrag = now
    }

    override func mouseUp(with event: NSEvent) {
        lastDrag = nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}
