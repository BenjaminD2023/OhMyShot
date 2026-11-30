import AppKit
import CoreGraphics
import OMSCore

extension OverlayController {
    /// Per-session appearance and selection overrides that apply without mutating the controller's global defaults.
    public struct SessionOverrides: Equatable, Sendable {
        public var showsPointer: Bool?
        public var captureLoupeStyle: CaptureLoupeStyle?
        public var captureLoupeSize: CaptureLoupeSize?
        public var snapsToText: Bool?
        /// Locks selection drags and setup framing to this aspect ratio without requiring Shift or modifying Settings.
        public var lockedAspectRatio: AspectRatio?
        /// Immediately frames a fixed pixel-size area centered on the pointer, ready to position and capture.
        public var fixedPixelSize: CGSize?

        public init() {}

        public init(resolved: ResolvedCaptureOptions) {
            showsPointer = resolved.showsPointer
            captureLoupeStyle = resolved.loupeStyle
            captureLoupeSize = resolved.loupeSize
            snapsToText = resolved.snapSelectionToText
            lockedAspectRatio = resolved.selection.aspectRatio
            fixedPixelSize = resolved.selection.fixedPixelSize
        }

        var isFixedSize: Bool { fixedPixelSize != nil }

        func minimumAreaSide(on display: DisplayInfo) -> CGFloat {
            guard let size = fixedPixelSize else { return AreaFrame.smallest }
            return min(CGFloat(CustomCaptureShortcut.SelectionStyle.fixedSizeRange.lowerBound), size.width, size.height) / display.pixelsPerPoint
        }

        func resolvesTextSnap(holdsStill: Bool, purpose: Purpose, finder: TextBlockFinder?) -> Bool {
            guard holdsStill, purpose.snapsToText, let finder else { return false }
            return snapsToText ?? finder.isOn()
        }
    }

    func initialChosenArea(mode: Mode, explicit area: CGRect?, pointer: CGPoint, on pointerDisplay: DisplayInfo?) -> CGRect? {
        guard mode == .area, purpose.framesWithBar || isAllInOne || options.overrides.isFixedSize else { return nil }
        if let area { return area }
        guard let fixedPixelSize = options.overrides.fixedPixelSize, let pointerDisplay else { return nil }
        return Self.fixedArea(pixelSize: fixedPixelSize, around: pointer, on: pointerDisplay)
    }

    func snapshotLiveTransientWindows(layout: DisplayLayout, mode: Mode, holdsStill: Bool) -> [TransientWindow] {
        guard presentsPanels, mode == .area, purpose == .screenshot, !holdsStill, !isAllInOne, !options.overrides.isFixedSize else {
            return []
        }
        return WindowCatalog.transientWindows(
            layout: layout, frontmostPID: previousApp?.processIdentifier, includingOwnWindowID: captureOwnWindowID
        )
    }

    func applyChosenAhead(_ chosen: (area: CGRect, display: DisplayInfo)) {
        if isAllInOne {
            startAllInOneSetup(on: chosen.display, area: chosen.area, restoring: true)
        } else if options.overrides.isFixedSize, !purpose.framesWithBar {
            startAllInOneSetup(on: chosen.display, area: chosen.area, sizing: true, ratio: nil)
        } else {
            select(chosen.area, startingOn: chosen.display, modifiers: [])
        }
    }

    func keepShapeIfUnlocked(_ shape: AspectRatio) {
        guard options.overrides.lockedAspectRatio == nil else { return }
        onKeptShapeChange?(shape)
    }

    func resolvedSizingStart(
        dragged: CGRect?, on display: DisplayInfo, around point: CGPoint, shiftHeld: Bool
    ) -> (area: CGRect, ratio: AspectRatio?) {
        if dragged == nil, let lockedRatio = options.overrides.lockedAspectRatio {
            return (AreaFrame.starting(around: point, on: display, keeping: lockedRatio), lockedRatio)
        }
        return Self.sizingStart(
            dragged: dragged, on: display, around: point,
            shapeLocked: options.overrides.lockedAspectRatio != nil || shiftHeld,
            kept: options.overrides.lockedAspectRatio ?? keptShape
        )
    }

    /// The global-point rectangle for a fixed pixel-size capture centered on `point` inside `display`,
    /// clamped to `display`'s bounds and snapped to framebuffer pixels.
    static func fixedArea(pixelSize: CGSize, around point: CGPoint, on display: DisplayInfo) -> CGRect? {
        let scale = display.pixelsPerPoint
        guard pixelSize.width.isFinite, pixelSize.height.isFinite, pixelSize.width >= 1, pixelSize.height >= 1,
              scale.isFinite, scale > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        let width = min(pixelSize.width.rounded() / scale, bounds.width)
        let height = min(pixelSize.height.rounded() / scale, bounds.height)
        let center = AreaFrame.local(CGRect(origin: point, size: .zero), on: display).origin
        let placed = AreaFrame.placed(
            CGRect(x: ((center.x - width / 2) * scale).rounded() / scale,
                   y: ((center.y - height / 2) * scale).rounded() / scale, width: width, height: height),
            in: bounds
        )
        return AreaFrame.global(placed, on: display)
    }
}
