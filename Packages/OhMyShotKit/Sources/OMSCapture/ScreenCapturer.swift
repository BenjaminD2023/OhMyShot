import CoreGraphics
import Foundation
import OMSCore
import ScreenCaptureKit

/// Takes screenshots through ScreenCaptureKit, always with a filter that leaves this app's own
/// windows out. The rect-only capture APIs take no filter and would capture the selection overlay.
public final class ScreenCapturer {
    @MainActor fileprivate struct WindowCaptureFilter {
        let filter: SCContentFilter
        let sourceRect: CGRect?
        let displayID: CGDirectDisplayID?
        let displayFrame: CGRect?

        static func independent(_ window: SCWindow) -> Self {
            Self(filter: SCContentFilter(desktopIndependentWindow: window), sourceRect: nil, displayID: nil,
                 displayFrame: nil)
        }

        func shot(shadow: Bool, showsCursor: Bool, size: CGSize? = nil) async throws -> CGImage {
            if #available(macOS 26, *) {
                let configuration = SCScreenshotConfiguration()
                configuration.dynamicRange = .sdr
                configuration.showsCursor = showsCursor
                ScreenCapturer.configureWindowScreenshotShadows(configuration, shadow: shadow, isDisplayBound: sourceRect != nil)
                if let sourceRect {
                    configuration.sourceRect = sourceRect
                    configuration.includeChildWindows = false
                }
                if let size {
                    configuration.width = Int(size.width)
                    configuration.height = Int(size.height)
                }
                let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
                guard let image = output.sdrImage else { throw CaptureError.emptyResult }
                return image
            }
            let configuration = SCStreamConfiguration()
            configuration.captureDynamicRange = .SDR
            configuration.showsCursor = showsCursor
            configuration.ignoreShadowsSingleWindow = !shadow
            if sourceRect != nil {
                configuration.ignoreGlobalClipSingleWindow = !shadow
                configuration.sourceRect = sourceRect!
                configuration.includeChildWindows = false
            }
            if let size {
                configuration.width = Int(size.width)
                configuration.height = Int(size.height)
            }
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
    }

    public enum DynamicRange: Sendable {
        case sdr
        /// SDR plus an extended-range copy, for saving HDR captures.
        case sdrAndHDR
    }

    private let content: ShareableContentCache

    /// This app's windows that captures take in anyway, as they are on screen: the pins, when Settings
    /// says so. A display, region or area request can include additional IDs for that request alone.
    public var includedWindowIDs: (() -> Set<CGWindowID>)?

    public init(content: ShareableContentCache) {
        self.content = content
    }

    /// Enumerates windows across every Space only when the user opens the list. Pointer hit-testing
    /// continues to use the visible catalog, so a hidden window never intercepts a click.
    func availableWindows(in layout: DisplayLayout) async throws -> [WindowCatalog.Choice] {
        WindowCatalog.choices(from: try await content.fresh().windows, layout: layout)
    }

    func windowSnapshotSource(sessionID: UUID, layout: DisplayLayout, shadow: Bool, showsCursor: Bool) -> WindowSnapshotSource {
        let content = content
        let source = WindowSnapshotSource(sessionID: sessionID, layout: layout, shadow: shadow, showsCursor: showsCursor)
        source.setWindowFilter { window in
            let current = try await content.current()
            return Self.windowCaptureFilter(for: window, in: current)
        }
        return source
    }

    /// Owns the shareable-window list for one All-In-One session. The chooser and native captures
    /// share a fetch, without invalidating or relying on the cache used by live capture.
    final class WindowSnapshotSource {
        // Task waiters share the fetch, but ScreenCaptureKit windows stay on the main actor.
        @MainActor
        private final class ShareableWindows {
            let windows: [SCWindow]

            init(_ windows: [SCWindow]) {
                self.windows = windows
            }
        }

        private let sessionID: UUID
        private let layout: DisplayLayout
        private let shadow: Bool
        private let showsCursor: Bool
        private let loadWindows: () async throws -> [SCWindow]
        private var windowFilter: (SCWindow) async throws -> WindowCaptureFilter = { .independent($0) }
        private var cachedWindows: ShareableWindows?
        private var fetchingWindows: Task<ShareableWindows, Error>?
        private var fetchingWindowsIsRefresh = false
        private var didRefreshOnMiss = false

        init(
            sessionID: UUID, layout: DisplayLayout, shadow: Bool, showsCursor: Bool,
            loadWindows: @escaping () async throws -> [SCWindow] = {
                let probe = LatencyProbe("capture.snapshot.content")
                defer { probe.end() }
                return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false).windows
            }
        ) {
            self.sessionID = sessionID
            self.layout = layout
            self.shadow = shadow
            self.showsCursor = showsCursor
            self.loadWindows = loadWindows
        }

        fileprivate func setWindowFilter(
            _ windowFilter: @escaping (SCWindow) async throws -> WindowCaptureFilter
        ) {
            self.windowFilter = windowFilter
        }

        private func windows(refreshing: Bool = false) async throws -> [SCWindow] {
            try Task.checkCancellation()
            if let fetchingWindows {
                let currentFetchIsRefresh = fetchingWindowsIsRefresh
                let result = await fetchingWindows.result
                // The producer belongs to every waiter. Check this caller before returning its result
                // or starting another enumeration for an explicit refresh.
                try Task.checkCancellation()
                if refreshing && !currentFetchIsRefresh { return try await windows(refreshing: true) }
                return try result.get().windows
            }
            if !refreshing, let cachedWindows { return cachedWindows.windows }

            let task = Task {
                defer {
                    fetchingWindows = nil
                    fetchingWindowsIsRefresh = false
                }
                let loaded = ShareableWindows(try await loadWindows())
                cachedWindows = loaded
                return loaded
            }
            fetchingWindows = task
            fetchingWindowsIsRefresh = refreshing
            let result = await task.result
            try Task.checkCancellation()
            return try result.get().windows
        }

        func refreshWindowCatalog() async throws {
            _ = try await refreshedWindows()
        }

        func availableWindows(refreshing: Bool = false) async throws -> [WindowCatalog.Choice] {
            let windows = try await (refreshing ? refreshedWindows() : windows())
            try Task.checkCancellation()
            return WindowCatalog.choices(from: windows, layout: layout)
        }

        private func refreshedWindows() async throws -> [SCWindow] {
            let fresh = try await windows(refreshing: true)
            // A following selection already has a fresh catalog, including when its window is still absent.
            didRefreshOnMiss = true
            return fresh
        }

        func capture(_ target: WindowTarget, refreshing: Bool = false) async throws -> WindowSnapshot {
            try await capture(target, showsCursor: showsCursor, refreshing: refreshing)
        }

        func capture(_ target: WindowTarget, showsCursor: Bool, refreshing: Bool = false) async throws -> WindowSnapshot {
            try await capture(target, showsCursor: showsCursor, refreshing: refreshing, geometryRetry: 0)
        }

        private func capture(
            _ target: WindowTarget, showsCursor: Bool, refreshing: Bool, geometryRetry: Int
        ) async throws -> WindowSnapshot {
            try Task.checkCancellation()
            let window = try await matchingWindow(for: target, refreshing: refreshing)
            try Task.checkCancellation()
            guard let window else { throw CaptureError.windowNotFound(target.id) }

            let probe = LatencyProbe("capture.snapshot.window")
            defer { probe.end() }
            let currentBounds = try Self.currentBounds(of: target, expectedPID: target.pid ?? window.owningApplication?.processID)
            let captureShadow = shadow && !target.hasPaddedPopupBounds
            let capture = try await windowFilter(window)
            let frame = try await ScreenCapturer.captureNativeWindow(
                window, target: target, capture: capture, shadow: captureShadow, layout: layout,
                showsCursor: showsCursor, currentBounds: currentBounds
            )
            let refreshed = try await matchingWindow(for: target, refreshing: true)
            let boundsAfterCapture = try Self.currentBounds(
                of: target, expectedPID: target.pid ?? window.owningApplication?.processID
            )
            guard let refreshed, Self.sameGeometry(window.frame, refreshed.frame),
                  currentBounds == boundsAfterCapture else {
                return try await retryAfterGeometryChange(
                    target, showsCursor: showsCursor, geometryRetry: geometryRetry
                )
            }
            let capturedAt = Date()
            try Task.checkCancellation()
            let scale = CGFloat(capture.filter.pointPixelScale)
            let pixelsPerPoint = scale.isFinite && scale > 0 ? scale : frame.pixelsPerPoint
            let pictureFrame = frame.windowPictureFrame
                ?? WallpaperCrop.pictureFrame(of: frame.image, window: frame.frame, pixelsPerPoint: pixelsPerPoint)
            return WindowSnapshot(
                sessionID: sessionID, target: target, frame: frame, pictureFrame: pictureFrame,
                pixelsPerPoint: pixelsPerPoint, capturedAt: capturedAt
            )
        }

        private func matchingWindow(for target: WindowTarget, refreshing: Bool) async throws -> SCWindow? {
            let matches: (SCWindow) -> Bool = {
                Self.matches(target, id: $0.windowID, pid: $0.owningApplication?.processID)
            }
            var window = try await windows(refreshing: refreshing).first(where: matches)
            try Task.checkCancellation()
            guard window == nil, !refreshing else { return window }
            // An automatic refresh is bounded for the session. Explicit chooser reloads have their own budget.
            let refresh = !didRefreshOnMiss
            window = try await windows(refreshing: refresh).first(where: matches)
            if refresh { didRefreshOnMiss = true }
            return window
        }

        private func retryAfterGeometryChange(
            _ target: WindowTarget, showsCursor: Bool, geometryRetry: Int
        ) async throws -> WindowSnapshot {
            guard geometryRetry == 0 else { throw CaptureError.emptyResult }
            return try await capture(
                target, showsCursor: showsCursor, refreshing: true, geometryRetry: geometryRetry + 1
            )
        }

        /// SCK's shareable catalog describes a window as of enumeration. Read its current bounds
        /// just before capture, including windows that can be described off screen.
        private static func currentBounds(of target: WindowTarget, expectedPID: pid_t?) throws -> CGRect? {
            let entries = CGWindowListCopyWindowInfo(.optionIncludingWindow, target.id) as? [[String: Any]]
            return try currentBounds(of: target, expectedPID: expectedPID, in: entries ?? [])
        }

        nonisolated static func currentBounds(
            of target: WindowTarget, expectedPID: pid_t?, in entries: [[String: Any]]
        ) throws -> CGRect? {
            guard let entry = entries.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == target.id }) else { return nil }
            guard let expectedPID else { return nil }
            guard (entry[kCGWindowOwnerPID as String] as? pid_t) == expectedPID else { throw CaptureError.windowNotFound(target.id) }
            guard let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"],
                  x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
            return CGRect(x: x, y: y, width: width, height: height)
        }

        nonisolated static func matches(_ target: WindowTarget, id: CGWindowID, pid: pid_t?) -> Bool {
            target.id == id && (target.pid == nil || target.pid == pid)
        }

        nonisolated static func sameGeometry(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
            abs(lhs.minX - rhs.minX) <= 0.25 && abs(lhs.minY - rhs.minY) <= 0.25
                && abs(lhs.maxX - rhs.maxX) <= 0.25 && abs(lhs.maxY - rhs.maxY) <= 0.25
        }
    }

    func hasOwnWindow(withID id: CGWindowID) async throws -> Bool {
        try await content.windows(withIDs: [id]).contains {
            Self.isScopedOwnWindow(
                requestedID: id, actualID: $0.windowID,
                ownerProcessID: $0.owningApplication?.processID, currentProcessID: getpid()
            )
        }
    }

    /// A bounded preview of just the selected window, never every window and never a new stream.
    /// The chooser has already refreshed the catalog; switching apps reuses it.
    func windowPreview(_ target: WindowTarget) async throws -> CGImage {
        let current = try await content.current()
        guard let window = current.windows.first(where: {
            WindowSnapshotSource.matches(target, id: $0.windowID, pid: $0.owningApplication?.processID)
        }) else {
            throw CaptureError.windowNotFound(target.id)
        }
        let capture = Self.windowCaptureFilter(for: window, in: current)
        let scale = CGFloat(capture.filter.pointPixelScale)
        let sourceRect = capture.sourceRect ?? capture.filter.contentRect
        let size = CGSize(width: sourceRect.width * scale, height: sourceRect.height * scale)
        let reduction = min(1, 1120 / max(1, size.width, size.height))
        let previewSize = CGSize(width: max(1, (size.width * reduction).rounded()), height: max(1, (size.height * reduction).rounded()))
        return try await Self.windowPicture(window, capture: capture, shadow: false, showsCursor: false, size: previewSize).image
    }

    /// Captures a whole display at its framebuffer resolution. `includingOwnWindows` is for rendering
    /// the overlay itself in scripted checks; real captures always leave this app out except for the exact,
    /// owner-verified `includingOwnWindowID` supplied by an area screenshot.
    public func captureDisplay(
        _ display: DisplayInfo,
        dynamicRange: DynamicRange = .sdr,
        showsCursor: Bool = false,
        includingOwnWindows: Bool = false,
        includingOwnWindowID: CGWindowID? = nil,
        includedWindowIDs: Set<CGWindowID> = [],
        hiding: HiddenChrome = .none
    ) async throws -> CapturedFrame {
        try await capture(
            display: display, region: nil, dynamicRange: dynamicRange, showsCursor: showsCursor,
            includingOwnWindows: includingOwnWindows, includingOwnWindowID: includingOwnWindowID,
            includedWindowIDs: resolvedIncludedWindowIDs(includedWindowIDs, includingOwnWindows: includingOwnWindows),
            hiding: hiding
        )
    }

    /// Captures part of one display. `rect` is in AppKit's global space and must lie on `display`.
    public func captureRegion(
        _ rect: CGRect,
        on display: DisplayInfo,
        dynamicRange: DynamicRange = .sdr,
        showsCursor: Bool = false,
        includedWindowIDs: Set<CGWindowID> = [],
        hiding: HiddenChrome = .none
    ) async throws -> CapturedFrame {
        try await capture(
            display: display, region: rect, dynamicRange: dynamicRange, showsCursor: showsCursor,
            includingOwnWindows: false, includingOwnWindowID: nil, includedWindowIDs: resolvedIncludedWindowIDs(includedWindowIDs),
            hiding: hiding
        )
    }

    /// The extended-range copy of a capture is asked for only when it is wanted and the display can show more than
    /// SDR: it costs the capture some time and memory.
    public static func dynamicRange(wantsHDR: Bool, on display: DisplayInfo) -> DynamicRange {
        wantsHDR && display.supportsHDR ? .sdrAndHDR : .sdr
    }

    /// Captures an area that may cross displays: each display's part, put together at the sharpest
    /// display's scale. An area on one display is a plain region capture, with its extended-range copy when
    /// `wantsHDR` and the display has one to give. With `showsCursor` the pointer is in the picture where it is, on
    /// whichever display's part it falls.
    public func captureArea(
        _ rect: CGRect, in layout: DisplayLayout, wantsHDR: Bool = false, showsCursor: Bool = false,
        includedWindowIDs: Set<CGWindowID> = [], hiding: HiddenChrome = .none
    ) async throws -> CapturedFrame {
        let displays = layout.displays.filter { !$0.frame.intersection(rect).isEmpty }
        guard let first = displays.first else { throw CaptureError.emptyResult }
        let included = resolvedIncludedWindowIDs(includedWindowIDs)
        var parts: [CapturedFrame] = []
        for display in displays {
            let frame = try await capture(
                display: display, region: rect,
                dynamicRange: displays.count == 1 ? Self.dynamicRange(wantsHDR: wantsHDR, on: display) : .sdr,
                showsCursor: showsCursor, includingOwnWindows: false, includingOwnWindowID: nil, includedWindowIDs: included,
                hiding: hiding
            )
            if displays.count == 1 { return frame }
            parts.append(frame)
        }
        let scale = displays.map(\.pixelsPerPoint).max() ?? first.pixelsPerPoint
        guard let stitched = CapturedFrame.stitched(parts, covering: rect, pixelsPerPoint: scale) else { throw CaptureError.emptyResult }
        return stitched
    }

    /// Captures one window on its own, with real transparency at its rounded corners, even when other
    /// windows cover it. With `shadow`, the image grows to hold the window's shadow. With `showsCursor` the pointer is
    /// in the picture when it is over the window.
    public func captureWindow(_ target: WindowTarget, shadow: Bool, layout: DisplayLayout, showsCursor: Bool = false) async throws -> CapturedFrame {
        // Windows come and go, so look this one up in fresh content.
        let current = try await content.fresh()
        guard let window = current.windows.first(where: {
            WindowSnapshotSource.matches(target, id: $0.windowID, pid: $0.owningApplication?.processID)
        }) else {
            throw CaptureError.windowNotFound(target.id)
        }
        let capture = Self.windowCaptureFilter(for: window, in: current)
        return try await Self.captureNativeWindow(
            window, target: target, capture: capture, shadow: shadow, layout: layout, showsCursor: showsCursor
        )
    }

    private static func captureNativeWindow(
        _ window: SCWindow, target: WindowTarget, capture: WindowCaptureFilter, shadow: Bool, layout: DisplayLayout, showsCursor: Bool,
        currentBounds: CGRect? = nil
    ) async throws -> CapturedFrame {
        let picture = try await windowPicture(window, capture: capture, shadow: shadow, showsCursor: showsCursor)
        let liveFrame = Self.liveWindowFrame(scWindowFrame: currentBounds ?? window.frame, fallback: target.frame, layout: layout)
        let liveTarget = WindowTarget(id: target.id, frame: liveFrame, ownerName: target.ownerName, title: target.title, pid: target.pid)
        let displayID = liveTarget.display(in: layout)?.id ?? 0
        return CapturedFrame(image: picture.image, hdrImage: nil, displayID: displayID, frame: liveFrame,
                             windowPictureFrame: picture.frame(around: liveFrame))
    }

    private static func windowPicture(
        _ window: SCWindow, capture: WindowCaptureFilter, shadow: Bool, showsCursor: Bool, size: CGSize? = nil
    ) async throws -> WindowPicture {
        guard capture.sourceRect != nil else {
            let image = try await capture.shot(shadow: shadow, showsCursor: showsCursor, size: size)
            return WindowPicture(image: image)
        }

        let isolated = WindowCaptureFilter.independent(window)
        async let base = isolated.shot(shadow: shadow, showsCursor: showsCursor, size: size)
        async let extraMatte = shadow ? try? await isolated.shot(shadow: false, showsCursor: showsCursor) : nil
        async let backdrop = try? capture.shot(shadow: false, showsCursor: showsCursor, size: size)
        let (native, extra, display) = try await (base, extraMatte, backdrop)
        try Task.checkCancellation()
        guard let display, let matte = shadow ? extra : native,
              let scene = WindowCaptureScene.read(windowID: window.windowID, expectedPID: window.owningApplication?.processID),
              scene.isOnScreen, scene.frame == window.frame
        else { return WindowPicture(image: native) }
        return await WindowPicture.render(base: native, matte: matte, backdrop: display, shadow: shadow)
    }

    @available(macOS 26, *)
    static func configureWindowScreenshotShadows(
        _ configuration: SCScreenshotConfiguration, shadow: Bool, isDisplayBound: Bool
    ) {
        configuration.ignoreShadows = !shadow
        if isDisplayBound { configuration.ignoreClipping = !shadow }
    }

    /// Resolves a live global frame from an `SCWindow` frame (CG top-left coordinates), falling back to `fallback` if empty.
    nonisolated static func liveWindowFrame(scWindowFrame: CGRect, fallback: CGRect, layout: DisplayLayout) -> CGRect {
        scWindowFrame.isEmpty ? fallback : layout.flipped(scWindowFrame)
    }

    nonisolated static func isScopedOwnWindow(
        requestedID: CGWindowID?, actualID: CGWindowID, ownerProcessID: pid_t?, currentProcessID: pid_t
    ) -> Bool {
        requestedID == actualID && ownerProcessID == currentProcessID
    }

    nonisolated static func scopedOwnWindows(
        _ windows: [SCWindow]?, requestedID: CGWindowID, currentProcessID: pid_t
    ) -> [SCWindow] {
        (windows ?? []).filter {
            isScopedOwnWindow(
                requestedID: requestedID, actualID: $0.windowID,
                ownerProcessID: $0.owningApplication?.processID, currentProcessID: currentProcessID
            )
        }
    }

    /// Captures several windows on their own and composites them in back-to-front order onto a transparent canvas
    /// covering their bounding box, preserving each window's rounded corners and shadow.
    public func captureWindows(
        _ targets: [WindowTarget], shadow: Bool, layout: DisplayLayout, showsCursor: Bool = false
    ) async throws -> CapturedFrame {
        guard let first = targets.first else { throw CaptureError.emptyResult }
        if targets.count == 1 {
            return try await captureWindow(first, shadow: shadow, layout: layout, showsCursor: showsCursor)
        }
        // Each window where it is now, which a Self-Timer's countdown may have moved it from, in on-screen z-order.
        let sorted = Self.backToFront(targets, in: WindowCatalog.snapshot(layout: layout))
        var parts: [(image: CGImage, windowFrame: CGRect, pictureRect: CGRect)] = []
        var displayID: CGDirectDisplayID = layout.display(at: CGPoint(x: first.frame.midX, y: first.frame.midY))?.id ?? layout.primary?.id ?? 0
        var scale: CGFloat = 0
        for target in sorted {
            let captured = try await captureWindow(target, shadow: shadow, layout: layout, showsCursor: showsCursor)
            let pixelsPerPoint = layout.display(id: captured.displayID)?.pixelsPerPoint ?? layout.primary?.pixelsPerPoint ?? 2
            let pictureRect = captured.windowPictureFrame
                ?? WallpaperCrop.pictureFrame(of: captured.image, window: captured.frame, pixelsPerPoint: pixelsPerPoint)
            parts.append((captured.image, captured.frame, pictureRect))
            // The canvas takes the sharpest window's scale, and its display.
            if pixelsPerPoint >= scale {
                scale = pixelsPerPoint
                displayID = captured.displayID
            }
        }
        guard let composited = Self.drawWindowPictures(parts, scale: scale, displayID: displayID, limitsCanvas: false) else {
            throw CaptureError.emptyResult
        }
        return composited
    }

    /// `targets` in drawing order, back to front, each at its frame in `current` (the catalog, which lists the windows on
    /// screen front to back); one not listed there, closed or off screen, keeps the frame it was chosen with and goes to
    /// the back.
    nonisolated static func backToFront(_ targets: [WindowTarget], in current: [WindowTarget]) -> [WindowTarget] {
        let order = current.map(\.id)
        return targets
            .map { target in current.first { $0.id == target.id } ?? target }
            .sorted { (order.firstIndex(of: $0.id) ?? Int.max) > (order.firstIndex(of: $1.id) ?? Int.max) }
    }

    /// Composites captured window images (in back-to-front order) onto a single transparent canvas at `scale` pixels per point.
    /// Each image is at its own display's `pixelsPerPoint` and is drawn at its size in points, so windows from displays of
    /// different scales keep their places and sizes.
    public static func compositeWindows(
        _ parts: [(image: CGImage, windowFrame: CGRect, pixelsPerPoint: CGFloat)], scale: CGFloat, displayID: CGDirectDisplayID
    ) -> CapturedFrame? {
        let placed = parts.map { part -> (image: CGImage, windowFrame: CGRect, pictureRect: CGRect) in
            let rect = WallpaperCrop.pictureFrame(of: part.image, window: part.windowFrame, pixelsPerPoint: max(part.pixelsPerPoint, 1))
            return (part.image, part.windowFrame, rect)
        }
        return drawWindowPictures(placed, scale: scale, displayID: displayID, limitsCanvas: false)
    }

    /// Places already captured window pictures in the supplied back-to-front order.
    public static func compositeWindowPictures(
        _ parts: [(image: CGImage, windowFrame: CGRect, pictureRect: CGRect)], scale: CGFloat, displayID: CGDirectDisplayID
    ) -> CapturedFrame? {
        drawWindowPictures(parts, scale: scale, displayID: displayID, limitsCanvas: true)
    }

    /// Calculates the same bitmap dimensions used by the compositor, without allocating the canvas.
    static func windowCanvasSize(_ bounds: CGRect, scale: CGFloat, limitsCanvas: Bool = true) -> CGSize? {
        guard !bounds.isEmpty, scale.isFinite, scale > 0,
              let width = Int(exactly: max((bounds.width * scale).rounded(), 1)),
              let height = Int(exactly: max((bounds.height * scale).rounded(), 1)) else { return nil }
        if limitsCanvas {
            // Gaps between windows consume output memory too.
            let maximumSide = 16_384
            let maximumBytes = 192 * 1_024 * 1_024
            guard width <= maximumSide, height <= maximumSide,
                  ((width * 4 + 63) / 64 * 64) * height <= maximumBytes else { return nil }
        }
        return CGSize(width: width, height: height)
    }

    private static func drawWindowPictures(
        _ parts: [(image: CGImage, windowFrame: CGRect, pictureRect: CGRect)],
        scale: CGFloat, displayID: CGDirectDisplayID, limitsCanvas: Bool
    ) -> CapturedFrame? {
        guard let first = parts.first, scale.isFinite, scale > 0 else { return nil }
        let totalPicture = parts.dropFirst().reduce(first.pictureRect) { $0.union($1.pictureRect) }
        let totalWindow = parts.dropFirst().reduce(first.windowFrame) { $0.union($1.windowFrame) }
        guard let size = windowCanvasSize(totalPicture, scale: scale, limitsCanvas: limitsCanvas) else { return nil }
        let width = Int(size.width), height = Int(size.height)
        let space = CapturedFrame.bitmapSpace(of: first.image)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        for item in parts {
            let drawRect = CGRect(
                x: (item.pictureRect.minX - totalPicture.minX) * scale,
                y: (item.pictureRect.minY - totalPicture.minY) * scale,
                width: item.pictureRect.width * scale,
                height: item.pictureRect.height * scale
            )
            context.draw(item.image, in: drawRect)
        }
        guard let image = context.makeImage() else { return nil }
        return CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: totalWindow, windowPictureFrame: totalPicture)
    }

    /// The wallpaper of each of `displays` as it shows under the desktop icons: the windows below the icons' level
    /// and nothing above them, at the display's pixels. What Hide Desktop Icons lays over the icons. One fetch of the
    /// shareable content serves every display; a display whose wallpaper cannot be taken is left out.
    public func captureWallpapers(of displays: [DisplayInfo]) async throws -> [CGDirectDisplayID: CGImage] {
        // The wallpaper's windows change with the Space and the wallpaper, without the cache hearing of it.
        let current = try await content.fresh()
        var pictures: [CGDirectDisplayID: CGImage] = [:]
        for display in displays {
            guard let scDisplay = current.displays.first(where: { $0.displayID == display.id }) else { continue }
            let below = Self.wallpaperWindows(in: current.windows, on: scDisplay)
            guard !below.isEmpty else { continue }
            let filter = SCContentFilter(display: scDisplay, including: below)
            if #available(macOS 26, *) {
                let configuration = SCScreenshotConfiguration()
                configuration.showsCursor = false
                configuration.dynamicRange = .sdr
                configuration.width = Int(display.pixelSize.width)
                configuration.height = Int(display.pixelSize.height)
                let output = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
                if let image = output?.sdrImage { pictures[display.id] = image }
            } else {
                let configuration = SCStreamConfiguration()
                configuration.showsCursor = false
                configuration.captureDynamicRange = .SDR
                configuration.width = Int(display.pixelSize.width)
                configuration.height = Int(display.pixelSize.height)
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) {
                    pictures[display.id] = image
                }
            }
        }
        return pictures
    }

    /// What a recording streams: the content filter, the part of it, and the frame's size in pixels.
    public struct RecordingSource {
        public let filter: SCContentFilter
        public let isolatedWindowFilter: SCContentFilter?
        /// The recorded part of the filter's content, in points from its top-left corner; nil for all of it.
        public let sourceRect: CGRect?
        /// The frame's size in pixels, both sides even: an area is trimmed by a pixel to make them so,
        /// never scaled, so every pixel is recorded as it is.
        public let pixelWidth: Int
        public let pixelHeight: Int
        /// The target's frame in AppKit's global space; for a window, its frame when recording began.
        public let frame: CGRect
        public let displayID: CGDirectDisplayID
        /// Whether the single-window filter is bound to its display for system-material rendering.
        public let usesDisplayBoundWindowFilter: Bool
        /// Quartz global desktop coordinates, independent of the encoded crop.
        public let windowDisplayFrame: CGRect?
        public let windowFrame: CGRect?
        public let windowOwnerPID: pid_t?
    }

    /// The source for recording `target` on `display`. Areas and displays are recorded as the screen
    /// shows them, without this app's windows except the pins (as captures take them) and `including`
    /// (what a recording shows on purpose), and without the menu bar or the Dock that `hiding` leaves out; a window is
    /// recorded on its own, without what covers it.
    public func recordingSource(
        for target: RecordingTarget, on display: DisplayInfo, including: Set<CGWindowID> = [], hiding: HiddenChrome = .none
    ) async throws -> RecordingSource {
        if case .window(let window) = target {
            return try await windowRecordingSource(for: window, on: display)
        }
        let included = resolvedIncludedWindowIDs(including)
        let scDisplay = try await content.display(id: display.id)
        let excluded = try await content.ownApplication().map { [$0] } ?? []
        let excepted = included.isEmpty ? [] : try await content.windows(withIDs: included)
        let filter = try await displayFilter(scDisplay, excluding: excluded, excepting: excepted, hiding: hiding)
        let area = if case .area(let rect) = target { rect.intersection(display.frame) } else { display.frame }
        return try Self.displayRecordingSource(filter: filter, area: area, on: display)
    }

    private static func displayRecordingSource(filter: SCContentFilter, area: CGRect, on display: DisplayInfo) throws -> RecordingSource {
        guard !area.isEmpty else { throw CaptureError.emptyResult }
        let scale = display.pixelsPerPoint
        var area = area
        var width = Int((area.width * scale).rounded()), height = Int((area.height * scale).rounded())
        // Even sides, by leaving out the last column or row of pixels.
        if width % 2 == 1 { width -= 1; area.size.width = CGFloat(width) / scale }
        if height % 2 == 1 { height -= 1; area.origin.y += 1 / scale; area.size.height = CGFloat(height) / scale }
        return RecordingSource(
            filter: filter, isolatedWindowFilter: nil, sourceRect: area.size == display.frame.size ? nil : AreaFrame.local(area, on: display),
            pixelWidth: max(2, width), pixelHeight: max(2, height), frame: area, displayID: display.id,
            usesDisplayBoundWindowFilter: false, windowDisplayFrame: nil, windowFrame: nil, windowOwnerPID: nil
        )
    }

    private func windowRecordingSource(for window: WindowTarget, on display: DisplayInfo) async throws -> RecordingSource {
        let current = try await content.fresh()
        guard !window.isOnScreenPopup,
              let found = current.windows.first(where: {
                  WindowSnapshotSource.matches(window, id: $0.windowID, pid: $0.owningApplication?.processID)
              }),
              !WindowCatalog.isMenuLevel(found.windowLayer, width: found.frame.width, height: found.frame.height) else {
            throw CaptureError.windowNotFound(window.id)
        }
        let capture = Self.windowCaptureFilter(for: found, in: current)
        let filter = capture.filter
        let scale = CGFloat(filter.pointPixelScale)
        let captureRect = capture.sourceRect ?? filter.contentRect
        let width = Int((captureRect.width * scale).rounded()), height = Int((captureRect.height * scale).rounded())
        let global = found.frame
        let appFrame = CGRect(x: global.minX, y: CGDisplayBounds(CGMainDisplayID()).height - global.maxY,
                              width: global.width, height: global.height)
        return RecordingSource(
            filter: filter, isolatedWindowFilter: capture.displayFrame == nil ? filter : SCContentFilter(desktopIndependentWindow: found),
            sourceRect: capture.sourceRect, pixelWidth: max(2, width - width % 2), pixelHeight: max(2, height - height % 2),
            frame: appFrame, displayID: capture.displayID ?? display.id,
            usesDisplayBoundWindowFilter: capture.displayFrame != nil,
            windowDisplayFrame: capture.displayFrame, windowFrame: global, windowOwnerPID: found.owningApplication?.processID
        )
    }

    nonisolated static func displayBoundWindowIndex(
        for windowFrame: CGRect, isOnScreen: Bool, displayFrames: [CGRect]
    ) -> Int? {
        guard isOnScreen, !windowFrame.isEmpty else { return nil }
        return displayFrames.firstIndex { $0.contains(windowFrame) }
    }

    nonisolated static func displayBoundWindowSourceRect(
        for windowFrame: CGRect, on displayFrame: CGRect
    ) -> CGRect? {
        guard !windowFrame.isEmpty, displayFrame.contains(windowFrame) else { return nil }
        return windowFrame.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
    }

    private static func windowCaptureFilter(
        for window: SCWindow, in content: SCShareableContent
    ) -> WindowCaptureFilter {
        let displays = content.displays
        guard let index = displayBoundWindowIndex(
            for: window.frame, isOnScreen: window.isOnScreen, displayFrames: displays.map(\.frame)
        ), let pid = window.owningApplication?.processID,
              let scene = WindowCaptureScene.read(windowID: window.windowID, expectedPID: pid),
              scene.isOnScreen, scene.frame == window.frame else { return .independent(window) }
        let display = displays[index]
        let wallpaper = wallpaperWindows(in: content.windows, on: display, excluding: window.windowID)
        guard !wallpaper.isEmpty else { return .independent(window) }
        let filter = SCContentFilter(display: display, including: [window] + wallpaper)
        filter.includeMenuBar = false
        return WindowCaptureFilter(
            filter: filter, sourceRect: displayBoundWindowSourceRect(for: window.frame, on: display.frame),
            displayID: display.displayID, displayFrame: display.frame
        )
    }

    static func isWallpaperWindow(layer: Int, isOnScreen: Bool, frame: CGRect, on displayFrame: CGRect) -> Bool {
        isOnScreen && layer < Int(CGWindowLevelForKey(.desktopIconWindow)) && frame.intersects(displayFrame)
    }

    private static func wallpaperWindows(
        in windows: [SCWindow], on display: SCDisplay, excluding windowID: CGWindowID = kCGNullWindowID
    ) -> [SCWindow] {
        windows.filter {
            $0.windowID != windowID
                && isWallpaperWindow(layer: $0.windowLayer, isOnScreen: $0.isOnScreen, frame: $0.frame, on: display.frame)
        }
    }

    /// What scrolling capture streams for `area` (global points) on `display`: the screen as it shows it,
    /// with none of this app's windows, pins included, which would stay put over what scrolls.
    public func scrollingSource(for area: CGRect, on display: DisplayInfo, windowID: CGWindowID? = nil) async throws -> ScrollingCapture.Source {
        let scDisplay = try await content.display(id: display.id)
        let excluded = try await content.ownApplication().map { [$0] } ?? []
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: [])
        let rect = area.intersection(display.frame)
        let scale = display.pixelsPerPoint
        let width = Int((rect.width * scale).rounded()), height = Int((rect.height * scale).rounded())
        guard !rect.isNull, width >= 8, height >= 8 else { throw CaptureError.emptyResult }
        return ScrollingCapture.Source(
            filter: filter, sourceRect: AreaFrame.local(rect, on: display), pixelWidth: width, pixelHeight: height,
            pixelsPerPoint: scale, frame: rect, displayID: display.id, windowID: windowID
        )
    }

    /// The rounded corners `area` (global points, on `display`) shares with the window under its middle (or `windowID`),
    /// as the window's own picture has them, its corners clear: a window chosen with Space is captured as its frame, its
    /// corners showing what is behind it. Nil when it shares none, or they cannot be told.
    public func windowCorners(for area: CGRect, on display: DisplayInfo, layout: DisplayLayout, windowID: CGWindowID? = nil) async -> ViewCorners? {
        let windows = WindowCatalog.cornerDetectionSnapshot(
            layout: layout, excludingPID: getpid(), area: area, displayBounds: display.frame, windowID: windowID
        )
        let found = WindowCatalog.cornerDetectionTarget(for: area, windowID: windowID, in: windows)
        guard let target = found else { return nil }
        let frame = target.frame
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1 }
        var shared: Set<ViewCorners.Corner> = []
        if near(area.minX, frame.minX), near(area.maxY, frame.maxY) { shared.insert(.topLeft) }
        if near(area.maxX, frame.maxX), near(area.maxY, frame.maxY) { shared.insert(.topRight) }
        if near(area.minX, frame.minX), near(area.minY, frame.minY) { shared.insert(.bottomLeft) }
        if near(area.maxX, frame.maxX), near(area.minY, frame.minY) { shared.insert(.bottomRight) }
        guard !shared.isEmpty else { return nil }
        content.refresh()
        guard let window = try? await content.current().windows.first(where: { $0.windowID == target.id }) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        // Its pixels are the stream's only at the display's scale.
        guard CGFloat(filter.pointPixelScale) == display.pixelsPerPoint else { return nil }
        let image: CGImage?
        if #available(macOS 26, *) {
            let configuration = SCScreenshotConfiguration()
            configuration.showsCursor = false
            configuration.dynamicRange = .sdr
            configuration.ignoreShadows = true
            image = (try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration))?.sdrImage
        } else {
            let configuration = SCStreamConfiguration()
            configuration.showsCursor = false
            configuration.captureDynamicRange = .SDR
            configuration.ignoreShadowsSingleWindow = true
            image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        }
        guard let image,
              let corners = ViewCorners(alphaOf: image, most: Int((64 * display.pixelsPerPoint).rounded()))?.only(shared), !corners.isEmpty
        else { return nil }
        return corners
    }

    /// A display's filter leaving out `excluded` apps but for `excepted` windows, and the menu bar and the Dock as
    /// `hiding` says: the wallpaper shows where they were. The menu bar goes by the filter's own switch; the Dock by
    /// leaving its app out, but for what it draws beneath the desktop's icons.
    private func displayFilter(
        _ display: SCDisplay, excluding excluded: [SCRunningApplication], excepting excepted: [SCWindow], hiding: HiddenChrome
    ) async throws -> SCContentFilter {
        var excluded = excluded, excepted = excepted
        if hiding.dock, let dock = try await content.dock() {
            excluded.append(dock.application)
            excepted += dock.kept
        }
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: excepted)
        if hiding.menuBar { filter.includeMenuBar = false }
        return filter
    }

    func resolvedIncludedWindowIDs(_ requested: Set<CGWindowID>, includingOwnWindows: Bool = false) -> Set<CGWindowID> {
        includingOwnWindows ? [] : (includedWindowIDs?() ?? []).union(requested)
    }

    private func capture(
        display: DisplayInfo,
        region: CGRect?,
        dynamicRange: DynamicRange,
        showsCursor: Bool,
        includingOwnWindows: Bool,
        includingOwnWindowID: CGWindowID?,
        includedWindowIDs: Set<CGWindowID>,
        hiding: HiddenChrome
    ) async throws -> CapturedFrame {
        let scDisplay = try await content.display(id: display.id)
        let excluded = includingOwnWindows ? [] : try await content.ownApplication().map { [$0] } ?? []
        let explicit: [SCWindow] = if !includingOwnWindows, let includingOwnWindowID {
            Self.scopedOwnWindows(
                try? await content.windows(withIDs: [includingOwnWindowID]),
                requestedID: includingOwnWindowID, currentProcessID: getpid()
            )
        } else {
            []
        }
        let exceptedIDs = includedWindowIDs.union(explicit.map(\.windowID))
        let excepted = exceptedIDs.isEmpty ? [] : try await content.windows(withIDs: exceptedIDs)
        let filter = try await displayFilter(scDisplay, excluding: excluded, excepting: excepted, hiding: hiding)

        let captured = region.map { $0.intersection(display.frame) } ?? display.frame
        guard !captured.isEmpty else { throw CaptureError.emptyResult }

        let width = Int((captured.width * display.pixelsPerPoint).rounded())
        let height = Int((captured.height * display.pixelsPerPoint).rounded())
        if #available(macOS 26, *) {
            let configuration = SCScreenshotConfiguration()
            configuration.showsCursor = showsCursor
            configuration.dynamicRange = dynamicRange == .sdr ? .sdr : .bothSDRAndHDR
            if region != nil {
                configuration.sourceRect = AreaFrame.local(captured, on: display)
            }
            // Ask for framebuffer pixels explicitly so scaled display modes come out 1:1.
            configuration.width = width
            configuration.height = height

            let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
            guard let image = output.sdrImage else { throw CaptureError.emptyResult }
            return CapturedFrame(image: image, hdrImage: output.hdrImage, displayID: display.id, frame: captured)
        } else {
            let configuration = SCStreamConfiguration()
            configuration.showsCursor = showsCursor
            configuration.captureDynamicRange = .SDR
            if region != nil {
                configuration.sourceRect = AreaFrame.local(captured, on: display)
            }
            configuration.width = width
            configuration.height = height
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            return CapturedFrame(image: image, hdrImage: nil, displayID: display.id, frame: captured)
        }
    }
}
