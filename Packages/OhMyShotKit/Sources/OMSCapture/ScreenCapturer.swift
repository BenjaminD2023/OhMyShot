import CoreGraphics
import Foundation
import OMSCore
import ScreenCaptureKit

/// Takes screenshots through ScreenCaptureKit, always with a filter that leaves this app's own
/// windows out. The rect-only capture APIs take no filter and would capture the selection overlay.
public final class ScreenCapturer {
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
        guard let window = try await content.current().windows.first(where: { $0.windowID == target.id }) else {
            throw CaptureError.windowNotFound(target.id)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = CGFloat(filter.pointPixelScale)
        let size = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        let reduction = min(1, 1120 / max(1, size.width, size.height))
        let configuration = SCScreenshotConfiguration()
        configuration.width = max(1, Int((size.width * reduction).rounded()))
        configuration.height = max(1, Int((size.height * reduction).rounded()))
        configuration.showsCursor = false
        configuration.ignoreShadows = true
        configuration.dynamicRange = .sdr
        let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
        guard let image = output.sdrImage else { throw CaptureError.emptyResult }
        return image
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
        includedWindowIDs: Set<CGWindowID> = []
    ) async throws -> CapturedFrame {
        try await capture(
            display: display, region: nil, dynamicRange: dynamicRange, showsCursor: showsCursor,
            includingOwnWindows: includingOwnWindows, includingOwnWindowID: includingOwnWindowID,
            includedWindowIDs: resolvedIncludedWindowIDs(includedWindowIDs, includingOwnWindows: includingOwnWindows)
        )
    }

    /// Captures part of one display. `rect` is in AppKit's global space and must lie on `display`.
    public func captureRegion(
        _ rect: CGRect,
        on display: DisplayInfo,
        dynamicRange: DynamicRange = .sdr,
        showsCursor: Bool = false,
        includedWindowIDs: Set<CGWindowID> = []
    ) async throws -> CapturedFrame {
        try await capture(
            display: display, region: rect, dynamicRange: dynamicRange, showsCursor: showsCursor,
            includingOwnWindows: false, includingOwnWindowID: nil, includedWindowIDs: resolvedIncludedWindowIDs(includedWindowIDs)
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
        includedWindowIDs: Set<CGWindowID> = []
    ) async throws -> CapturedFrame {
        let displays = layout.displays.filter { !$0.frame.intersection(rect).isEmpty }
        guard let first = displays.first else { throw CaptureError.emptyResult }
        let included = resolvedIncludedWindowIDs(includedWindowIDs)
        var parts: [CapturedFrame] = []
        for display in displays {
            let frame = try await capture(
                display: display, region: rect,
                dynamicRange: displays.count == 1 ? Self.dynamicRange(wantsHDR: wantsHDR, on: display) : .sdr,
                showsCursor: showsCursor, includingOwnWindows: false, includingOwnWindowID: nil, includedWindowIDs: included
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
        guard let window = try await content.fresh().windows.first(where: { $0.windowID == target.id }) else {
            throw CaptureError.windowNotFound(target.id)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = SCScreenshotConfiguration()
        configuration.showsCursor = showsCursor
        configuration.dynamicRange = .sdr
        configuration.ignoreShadows = !shadow
        // No explicit size: the default is the window at its native scale plus, with a shadow, the
        // shadow's margin. Setting the window's own size would shrink a shadowed capture to fit.
        let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
        guard let image = output.sdrImage else { throw CaptureError.emptyResult }
        let liveFrame = Self.liveWindowFrame(scWindowFrame: window.frame, fallback: target.frame, layout: layout)
        let liveTarget = WindowTarget(id: target.id, frame: liveFrame, ownerName: target.ownerName, title: target.title, pid: target.pid)
        let displayID = liveTarget.display(in: layout)?.id ?? 0
        return CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: liveFrame)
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
        var parts: [(image: CGImage, windowFrame: CGRect, pixelsPerPoint: CGFloat)] = []
        var displayID: CGDirectDisplayID = layout.display(at: CGPoint(x: first.frame.midX, y: first.frame.midY))?.id ?? layout.primary?.id ?? 0
        var scale: CGFloat = 0
        for target in sorted {
            let captured = try await captureWindow(target, shadow: shadow, layout: layout, showsCursor: showsCursor)
            let pixelsPerPoint = layout.display(id: captured.displayID)?.pixelsPerPoint ?? layout.primary?.pixelsPerPoint ?? 2
            parts.append((captured.image, captured.frame, pixelsPerPoint))
            // The canvas takes the sharpest window's scale, and its display.
            if pixelsPerPoint >= scale {
                scale = pixelsPerPoint
                displayID = captured.displayID
            }
        }
        guard let composited = Self.compositeWindows(parts, scale: scale, displayID: displayID) else {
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
        guard let first = parts.first else { return nil }
        let placed = parts.map { part -> (image: CGImage, windowFrame: CGRect, pictureRect: CGRect) in
            let rect = WallpaperCrop.pictureFrame(of: part.image, window: part.windowFrame, pixelsPerPoint: max(part.pixelsPerPoint, 1))
            return (part.image, part.windowFrame, rect)
        }
        let totalPicture = placed.dropFirst().reduce(placed[0].pictureRect) { $0.union($1.pictureRect) }
        let totalWindow = placed.dropFirst().reduce(first.windowFrame) { $0.union($1.windowFrame) }
        let width = max(Int((totalPicture.width * scale).rounded()), 1)
        let height = max(Int((totalPicture.height * scale).rounded()), 1)
        let space = CapturedFrame.bitmapSpace(of: first.image)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        for item in placed {
            let drawRect = CGRect(
                x: (item.pictureRect.minX - totalPicture.minX) * scale,
                y: (item.pictureRect.minY - totalPicture.minY) * scale,
                width: item.pictureRect.width * scale,
                height: item.pictureRect.height * scale
            )
            context.draw(item.image, in: drawRect)
        }
        guard let image = context.makeImage() else { return nil }
        return CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: totalWindow)
    }

    /// The wallpaper of each of `displays` as it shows under the desktop icons: the windows below the icons' level
    /// and nothing above them, at the display's pixels. What Hide Desktop Icons lays over the icons. One fetch of the
    /// shareable content serves every display; a display whose wallpaper cannot be taken is left out.
    public func captureWallpapers(of displays: [DisplayInfo]) async throws -> [CGDirectDisplayID: CGImage] {
        // The wallpaper's windows change with the Space and the wallpaper, without the cache hearing of it.
        let current = try await content.fresh()
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        var pictures: [CGDirectDisplayID: CGImage] = [:]
        for display in displays {
            guard let scDisplay = current.displays.first(where: { $0.displayID == display.id }) else { continue }
            let below = current.windows.filter { $0.isOnScreen && $0.windowLayer < iconLevel && $0.frame.intersects(scDisplay.frame) }
            guard !below.isEmpty else { continue }
            let configuration = SCScreenshotConfiguration()
            configuration.showsCursor = false
            configuration.dynamicRange = .sdr
            configuration.width = Int(display.pixelSize.width)
            configuration.height = Int(display.pixelSize.height)
            let output = try? await SCScreenshotManager.captureScreenshot(
                contentFilter: SCContentFilter(display: scDisplay, including: below), configuration: configuration
            )
            if let image = output?.sdrImage { pictures[display.id] = image }
        }
        return pictures
    }

    /// What a recording streams: the content filter, the part of it, and the frame's size in pixels.
    public struct RecordingSource {
        public let filter: SCContentFilter
        /// The recorded part of the display, in points from its top-left corner; nil for all of it, and for
        /// a window, which is recorded whole.
        public let sourceRect: CGRect?
        /// The frame's size in pixels, both sides even: an area is trimmed by a pixel to make them so,
        /// never scaled, so every pixel is recorded as it is.
        public let pixelWidth: Int
        public let pixelHeight: Int
        /// Where the recorded part is, in AppKit's global space; a window's frame when recording began.
        public let frame: CGRect
        public let displayID: CGDirectDisplayID
    }

    /// The source for recording `target` on `display`. Areas and displays are recorded as the screen
    /// shows them, without this app's windows except the pins (as captures take them) and `including`
    /// (what a recording shows on purpose); a window is recorded on its own, without what covers it.
    public func recordingSource(
        for target: RecordingTarget, on display: DisplayInfo, including: Set<CGWindowID> = []
    ) async throws -> RecordingSource {
        switch target {
        case .window(let window):
            guard let found = try await content.fresh().windows.first(where: { $0.windowID == window.id }) else {
                throw CaptureError.windowNotFound(window.id)
            }
            let filter = SCContentFilter(desktopIndependentWindow: found)
            let scale = CGFloat(filter.pointPixelScale)
            let width = Int((filter.contentRect.width * scale).rounded()), height = Int((filter.contentRect.height * scale).rounded())
            return RecordingSource(
                filter: filter, sourceRect: nil, pixelWidth: max(2, width - width % 2), pixelHeight: max(2, height - height % 2),
                frame: window.frame, displayID: display.id
            )
        case .area, .display:
            let included = resolvedIncludedWindowIDs(including)
            let scDisplay = try await content.display(id: display.id)
            let excluded = try await content.ownApplication().map { [$0] } ?? []
            let excepted = included.isEmpty ? [] : try await content.windows(withIDs: included)
            let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: excepted)
            let scale = display.pixelsPerPoint
            var area = display.frame
            if case .area(let rect) = target { area = rect.intersection(display.frame) }
            guard !area.isNull, area.width > 0, area.height > 0 else { throw CaptureError.emptyResult }
            var width = Int((area.width * scale).rounded()), height = Int((area.height * scale).rounded())
            // Even sides, by leaving out the last column or row of pixels.
            if width % 2 == 1 { width -= 1; area.size.width = CGFloat(width) / scale }
            if height % 2 == 1 { height -= 1; area.origin.y += 1 / scale; area.size.height = CGFloat(height) / scale }
            let isWhole = area.size == display.frame.size
            return RecordingSource(
                filter: filter, sourceRect: isWhole ? nil : AreaFrame.local(area, on: display),
                pixelWidth: max(2, width), pixelHeight: max(2, height), frame: area, displayID: display.id
            )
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
        let configuration = SCScreenshotConfiguration()
        configuration.showsCursor = false
        configuration.dynamicRange = .sdr
        configuration.ignoreShadows = true
        guard let output = try? await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration),
              let image = output.sdrImage,
              let corners = ViewCorners(alphaOf: image, most: Int((64 * display.pixelsPerPoint).rounded()))?.only(shared), !corners.isEmpty
        else { return nil }
        return corners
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
        includedWindowIDs: Set<CGWindowID>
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
        let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: excepted)

        let captured = region.map { $0.intersection(display.frame) } ?? display.frame
        guard !captured.isEmpty else { throw CaptureError.emptyResult }

        let configuration = SCScreenshotConfiguration()
        configuration.showsCursor = showsCursor
        configuration.dynamicRange = dynamicRange == .sdr ? .sdr : .bothSDRAndHDR
        if region != nil {
            configuration.sourceRect = AreaFrame.local(captured, on: display)
        }
        // Ask for framebuffer pixels explicitly so scaled display modes come out 1:1.
        configuration.width = Int((captured.width * display.pixelsPerPoint).rounded())
        configuration.height = Int((captured.height * display.pixelsPerPoint).rounded())

        let output = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: configuration)
        guard let image = output.sdrImage else { throw CaptureError.emptyResult }
        return CapturedFrame(image: image, hdrImage: output.hdrImage, displayID: display.id, frame: captured)
    }
}
