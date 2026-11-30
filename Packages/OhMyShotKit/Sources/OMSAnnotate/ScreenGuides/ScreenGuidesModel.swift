import CoreGraphics
import Foundation
import OMSCore

/// A single alignment guide line on a display, measured in points from the display's top-left corner.
nonisolated public struct ScreenGuide: Identifiable, Codable, Sendable, Hashable {
    public enum Axis: String, CaseIterable, Codable, Sendable, Hashable {
        case horizontal
        case vertical

        public var toggled: Axis {
            self == .horizontal ? .vertical : .horizontal
        }
    }

    public var id: UUID
    public var axis: Axis
    /// Position in display-local points (from the top edge for `.horizontal`, or left edge for `.vertical`).
    public var position: CGFloat
    public var color: RGBA
    public var dashed: Bool
    public var isLocked: Bool

    public init(
        id: UUID = UUID(),
        axis: Axis,
        position: CGFloat,
        color: RGBA = .red,
        dashed: Bool = false,
        isLocked: Bool = false
    ) {
        self.id = id
        self.axis = axis
        self.position = position
        self.color = color
        self.dashed = dashed
        self.isLocked = isLocked
    }
}

/// Stroke thickness for screen guide lines.
nonisolated public enum GuideLineWidth: String, CaseIterable, Codable, Sendable, Hashable {
    /// One physical display pixel (0.5 pt on a 2x Retina display) for pixel-accurate alignment.
    case hairline
    /// One point (2 px on a 2x display).
    case thin
    /// Two points for high-visibility presentations or high-density displays.
    case medium

    /// Stroke width in points on a display with the given `backingScale`.
    public func points(backingScale: CGFloat) -> CGFloat {
        let scale = max(backingScale, 1)
        switch self {
        case .hairline: return 1 / scale
        case .thin: return 1
        case .medium: return 2
        }
    }

    public var dotDiameter: CGFloat {
        switch self {
        case .hairline: 5
        case .thin: 8
        case .medium: 12
        }
    }
}

/// Configuration for the live layout & grid overlay drawn over each display.
nonisolated public struct LayoutOverlayConfig: Codable, Sendable, Hashable {
    public enum Kind: String, CaseIterable, Codable, Sendable, Hashable {
        /// Square pixel/point grid with optional major subdivisions.
        case grid
        /// Responsive column (and optional row) bands with gutters, margins, and optional centered max width.
        case columns
        /// Columns combined with a square reference grid.
        case columnsAndGrid
        /// Horizontal baseline typography rhythm lines.
        case baseline
    }

    public var isEnabled: Bool
    public var kind: Kind
    /// Grid / baseline spacing in points (4...256).
    public var gridSpacing: CGFloat
    /// Every Nth grid line is emphasized as a major line; 0 disables major lines.
    public var gridSubdivisions: Int
    /// Number of layout columns (1...24).
    public var columnCount: Int
    /// Space between columns in points (0...128).
    public var columnGutter: CGFloat
    /// Left and right margin inside the layout container in points (0...400).
    public var columnMargin: CGFloat
    /// Optional centered max width in points (e.g., 1280 or 1440 for web, 390 for mobile). Nil fills the display.
    public var maxContainerWidth: CGFloat?
    /// Optional number of layout rows (0 disables rows, 1...24 draws row bands).
    public var rowCount: Int
    /// Space between rows in points (0...128).
    public var rowGutter: CGFloat
    /// Top and bottom margin inside the layout container in points (0...400).
    public var rowMargin: CGFloat
    /// Aligns layout container below the menu bar (and above the Dock) instead of edge-to-edge on the display.
    public var respectsSafeArea: Bool
    public var color: RGBA
    /// Overlay opacity (0.05...0.80).
    public var opacity: CGFloat

    public init(
        isEnabled: Bool = false,
        kind: Kind = .columns,
        gridSpacing: CGFloat = 8,
        gridSubdivisions: Int = 8,
        columnCount: Int = 12,
        columnGutter: CGFloat = 16,
        columnMargin: CGFloat = 24,
        maxContainerWidth: CGFloat? = 1280,
        rowCount: Int = 0,
        rowGutter: CGFloat = 16,
        rowMargin: CGFloat = 24,
        respectsSafeArea: Bool = true,
        color: RGBA = .red,
        opacity: CGFloat = 0.16
    ) {
        self.isEnabled = isEnabled
        self.kind = kind
        self.gridSpacing = gridSpacing
        self.gridSubdivisions = gridSubdivisions
        self.columnCount = columnCount
        self.columnGutter = columnGutter
        self.columnMargin = columnMargin
        self.maxContainerWidth = maxContainerWidth
        self.rowCount = rowCount
        self.rowGutter = rowGutter
        self.rowMargin = rowMargin
        self.respectsSafeArea = respectsSafeArea
        self.color = color
        self.opacity = opacity
    }

    /// Clamps numeric fields to safe ranges so rendering never divides by zero or produces excessive lines.
    public var clamped: LayoutOverlayConfig {
        var copy = self
        copy.gridSpacing = min(max(gridSpacing.rounded(), 4), 256)
        copy.gridSubdivisions = gridSubdivisions <= 1 ? 0 : min(gridSubdivisions, 16)
        copy.columnCount = min(max(columnCount, 1), 24)
        copy.columnGutter = min(max(columnGutter.rounded(), 0), 128)
        copy.columnMargin = min(max(columnMargin.rounded(), 0), 400)
        if let maxWidth = maxContainerWidth {
            copy.maxContainerWidth = min(max(maxWidth.rounded(), 200), 6144)
        }
        copy.rowCount = min(max(rowCount, 0), 24)
        copy.rowGutter = min(max(rowGutter.rounded(), 0), 128)
        copy.rowMargin = min(max(rowMargin.rounded(), 0), 400)
        copy.opacity = min(max(opacity, 0.05), 0.80)
        return copy
    }
}

/// Built-in layout presets for common UI/web/mobile workflows.
nonisolated public enum LayoutPreset: String, CaseIterable, Sendable {
    case grid8pt
    case columns12Web1280
    case columns12Full
    case columns4Mobile390
    case ruleOfThirds
    case baseline8pt

    public func apply(preservingColor color: RGBA, opacity: CGFloat) -> LayoutOverlayConfig {
        switch self {
        case .grid8pt:
            LayoutOverlayConfig(
                isEnabled: true, kind: .grid, gridSpacing: 8, gridSubdivisions: 8,
                color: color, opacity: opacity
            )
        case .columns12Web1280:
            LayoutOverlayConfig(
                isEnabled: true, kind: .columns, columnCount: 12, columnGutter: 24, columnMargin: 24,
                maxContainerWidth: 1280, rowCount: 0, color: color, opacity: opacity
            )
        case .columns12Full:
            LayoutOverlayConfig(
                isEnabled: true, kind: .columns, columnCount: 12, columnGutter: 16, columnMargin: 24,
                maxContainerWidth: nil, rowCount: 0, color: color, opacity: opacity
            )
        case .columns4Mobile390:
            LayoutOverlayConfig(
                isEnabled: true, kind: .columns, columnCount: 4, columnGutter: 16, columnMargin: 16,
                maxContainerWidth: 390, rowCount: 0, color: color, opacity: opacity
            )
        case .ruleOfThirds:
            LayoutOverlayConfig(
                isEnabled: true, kind: .columns, columnCount: 3, columnGutter: 0, columnMargin: 0,
                maxContainerWidth: nil, rowCount: 3, rowGutter: 0, rowMargin: 0,
                color: color, opacity: opacity
            )
        case .baseline8pt:
            LayoutOverlayConfig(
                isEnabled: true, kind: .baseline, gridSpacing: 8, gridSubdivisions: 4,
                color: color, opacity: opacity
            )
        }
    }
}

/// A saved set of alignment guides and layout configuration, reusable across sessions.
nonisolated public struct GuideSet: Identifiable, Codable, Sendable, Hashable {
    public var id: UUID
    public var name: String
    public var guides: [ScreenGuide]
    public var layout: LayoutOverlayConfig

    public init(id: UUID = UUID(), name: String, guides: [ScreenGuide], layout: LayoutOverlayConfig) {
        self.id = id
        self.name = name
        self.guides = guides
        self.layout = layout
    }
}

/// Pure geometry calculations for guides, snapping, spacing readouts, and layout grids.
/// All coordinates are in flipped display-local points (origin at top-left, y increasing downward).
nonisolated public enum ScreenGuidesGeometry {
    /// Distance between a guide and an adjacent parallel guide (or display edge).
    public struct Gap: Equatable, Sendable {
        public let axis: ScreenGuide.Axis
        public let start: CGFloat
        public let end: CGFloat
        /// Whether both ends are guides (rather than a display edge).
        public let isBetweenGuides: Bool

        public var length: CGFloat { max(0, end - start) }
        public var midpoint: CGFloat { (start + end) / 2 }

        public init(axis: ScreenGuide.Axis, start: CGFloat, end: CGFloat, isBetweenGuides: Bool) {
            self.axis = axis
            self.start = start
            self.end = end
            self.isBetweenGuides = isBetweenGuides
        }
    }

    /// Snaps `value` to whole device pixels on a display with `backingScale`.
    public static func deviceAligned(_ value: CGFloat, backingScale: CGFloat) -> CGFloat {
        let scale = max(backingScale, 1)
        return (value * scale).rounded() / scale
    }

    /// Snaps to the nearest grid line measured from `origin`, clamped inside `0...extent`.
    public static func snapped(_ value: CGFloat, step: CGFloat, within extent: CGFloat, origin: CGFloat = 0) -> CGFloat {
        guard step > 0 else { return clamp(value, within: extent) }
        let snapped = origin + ((value - origin) / step).rounded() * step
        return clamp(snapped, within: extent)
    }

    /// Clamps a coordinate inside `0...extent`.
    public static func clamp(_ value: CGFloat, within extent: CGFloat) -> CGFloat {
        min(max(value, 0), max(extent, 0))
    }

    /// Returns true when dragging a guide within `threshold` points of either edge of its axis (drag-to-delete).
    public static func isNearEdge(_ position: CGFloat, extent: CGFloat, threshold: CGFloat = 6) -> Bool {
        position <= threshold || position >= max(extent - threshold, 0)
    }

    /// Finds the nearest guide within `tolerance` points of `point`. Unlocked guides win ties over locked guides.
    public static func hitTest(
        at point: CGPoint,
        guides: [ScreenGuide],
        tolerance: CGFloat = 7
    ) -> ScreenGuide? {
        var best: (guide: ScreenGuide, distance: CGFloat)?
        for guide in guides {
            let distance = guide.axis == .horizontal ? abs(point.y - guide.position) : abs(point.x - guide.position)
            guard distance <= tolerance else { continue }
            if let current = best {
                let prefersNew = distance + 0.5 < current.distance
                    || (abs(distance - current.distance) <= 0.5 && !guide.isLocked && current.guide.isLocked)
                if prefersNew { best = (guide, distance) }
            } else {
                best = (guide, distance)
            }
        }
        return best?.guide
    }

    /// Computes the gaps immediately before and after `position` along `axis` among parallel guides
    /// (excluding `excludingID` if moving an existing guide). Falls back to display edges (`0` and `extent`).
    public static func adjacentGaps(
        around position: CGFloat,
        axis: ScreenGuide.Axis,
        guides: [ScreenGuide],
        excludingID: UUID? = nil,
        extent: CGFloat
    ) -> (before: Gap?, after: Gap?) {
        let parallel = guides
            .filter { $0.axis == axis && $0.id != excludingID }
            .map(\.position)
            .sorted()

        let previousGuide = parallel.last { $0 < position - 0.25 }
        let nextGuide = parallel.first { $0 > position + 0.25 }

        let beforeStart = previousGuide ?? 0
        let before: Gap? = position - beforeStart >= 1
            ? Gap(axis: axis, start: beforeStart, end: position, isBetweenGuides: previousGuide != nil)
            : nil

        let afterEnd = nextGuide ?? extent
        let after: Gap? = afterEnd - position >= 1
            ? Gap(axis: axis, start: position, end: afterEnd, isBetweenGuides: nextGuide != nil)
            : nil

        return (before, after)
    }

    /// Returns all pairwise gaps between consecutive sorted parallel guides along `axis`.
    public static func consecutiveGaps(axis: ScreenGuide.Axis, guides: [ScreenGuide]) -> [Gap] {
        let positions = guides.filter { $0.axis == axis }.map(\.position).sorted()
        guard positions.count >= 2 else { return [] }
        var result: [Gap] = []
        result.reserveCapacity(positions.count - 1)
        for index in 0..<(positions.count - 1) {
            let start = positions[index]
            let end = positions[index + 1]
            if end - start >= 1 {
                result.append(Gap(axis: axis, start: start, end: end, isBetweenGuides: true))
            }
        }
        return result
    }

    /// Computes the layout container rect inside `bounds` (flipped top-left origin) respecting `safeArea` and `maxContainerWidth`.
    public static func containerRect(in bounds: CGRect, safeArea: CGRect, config: LayoutOverlayConfig) -> CGRect {
        let clamped = config.clamped
        let base = clamped.respectsSafeArea ? safeArea : bounds
        guard let maxWidth = clamped.maxContainerWidth, maxWidth < base.width else {
            return base
        }
        let x = base.minX + (base.width - maxWidth) / 2
        return CGRect(x: x.rounded(), y: base.minY, width: maxWidth, height: base.height)
    }

    /// Computes vertical column band rectangles inside `container`.
    public static func columnRects(in container: CGRect, config: LayoutOverlayConfig) -> [CGRect] {
        let clamped = config.clamped
        guard clamped.kind == .columns || clamped.kind == .columnsAndGrid else { return [] }
        let count = clamped.columnCount
        let innerWidth = container.width - clamped.columnMargin * 2
        let totalGutter = clamped.columnGutter * CGFloat(max(count - 1, 0))
        let columnWidth = (innerWidth - totalGutter) / CGFloat(count)
        guard columnWidth >= 1 else { return [] }
        let top = container.minY + clamped.rowMargin
        let height = container.height - clamped.rowMargin * 2
        let bandY = clamped.rowCount > 0 && height >= 1 ? top : container.minY
        let bandHeight = clamped.rowCount > 0 && height >= 1 ? height : container.height
        return (0..<count).map { index in
            let x = container.minX + clamped.columnMargin + CGFloat(index) * (columnWidth + clamped.columnGutter)
            return CGRect(x: x, y: bandY, width: columnWidth, height: bandHeight)
        }
    }

    /// Computes horizontal row band rectangles inside `container`.
    public static func rowRects(in container: CGRect, config: LayoutOverlayConfig) -> [CGRect] {
        let clamped = config.clamped
        guard (clamped.kind == .columns || clamped.kind == .columnsAndGrid), clamped.rowCount > 0 else { return [] }
        let count = clamped.rowCount
        let innerHeight = container.height - clamped.rowMargin * 2
        let totalGutter = clamped.rowGutter * CGFloat(max(count - 1, 0))
        let rowHeight = (innerHeight - totalGutter) / CGFloat(count)
        guard rowHeight >= 1 else { return [] }
        return (0..<count).map { index in
            let y = container.minY + clamped.rowMargin + CGFloat(index) * (rowHeight + clamped.rowGutter)
            return CGRect(x: container.minX, y: y, width: container.width, height: rowHeight)
        }
    }

    /// Computes horizontal and vertical line positions (tagged as major/minor) for `.grid`, `.columnsAndGrid`, or `.baseline`.
    public static func gridLines(
        in container: CGRect,
        config: LayoutOverlayConfig
    ) -> (horizontal: [(position: CGFloat, major: Bool)], vertical: [(position: CGFloat, major: Bool)]) {
        let clamped = config.clamped
        guard clamped.kind == .grid || clamped.kind == .columnsAndGrid || clamped.kind == .baseline else {
            return ([], [])
        }
        let step = clamped.gridSpacing
        let sub = clamped.gridSubdivisions
        var horizontal: [(CGFloat, Bool)] = []
        var vertical: [(CGFloat, Bool)] = []

        var rowIndex = 0
        var y = container.minY
        while y <= container.maxY + 0.001 {
            let major = sub > 0 && rowIndex > 0 && rowIndex % sub == 0
            horizontal.append((y, major))
            rowIndex += 1
            y = container.minY + CGFloat(rowIndex) * step
        }

        if clamped.kind != .baseline {
            var colIndex = 0
            var x = container.minX
            while x <= container.maxX + 0.001 {
                let major = sub > 0 && colIndex > 0 && colIndex % sub == 0
                vertical.append((x, major))
                colIndex += 1
                x = container.minX + CGFloat(colIndex) * step
            }
        }
        return (horizontal, vertical)
    }

    /// Formats a point measurement in the chosen `MeasureUnit` using OhMyShot's consistent reading format.
    public static func format(_ points: CGFloat, unit: MeasureUnit, backingScale: CGFloat) -> String {
        let scale = max(backingScale, 1)
        let pixels = Int((points * scale).rounded())
        return unit.reading(pixels, pixelsPerPoint: scale)
    }

    /// Creates center horizontal + vertical guides for a display rectangle.
    public static func centerGuides(in rect: CGRect, color: RGBA, dashed: Bool, backingScale: CGFloat) -> [ScreenGuide] {
        [
            ScreenGuide(axis: .horizontal, position: deviceAligned(rect.midY, backingScale: backingScale), color: color, dashed: dashed),
            ScreenGuide(axis: .vertical, position: deviceAligned(rect.midX, backingScale: backingScale), color: color, dashed: dashed),
        ]
    }

    /// Creates rule-of-thirds guides (two horizontal, two vertical) for a display rectangle.
    public static func ruleOfThirdsGuides(in rect: CGRect, color: RGBA, dashed: Bool, backingScale: CGFloat) -> [ScreenGuide] {
        let h1 = deviceAligned(rect.minY + rect.height / 3, backingScale: backingScale)
        let h2 = deviceAligned(rect.minY + rect.height * 2 / 3, backingScale: backingScale)
        let v1 = deviceAligned(rect.minX + rect.width / 3, backingScale: backingScale)
        let v2 = deviceAligned(rect.minX + rect.width * 2 / 3, backingScale: backingScale)
        return [
            ScreenGuide(axis: .horizontal, position: h1, color: color, dashed: dashed),
            ScreenGuide(axis: .horizontal, position: h2, color: color, dashed: dashed),
            ScreenGuide(axis: .vertical, position: v1, color: color, dashed: dashed),
            ScreenGuide(axis: .vertical, position: v2, color: color, dashed: dashed),
        ]
    }
}

/// Persisted workspace and saved guide sets in `UserDefaults`.
nonisolated public struct ScreenGuidesPersistence: Codable, Sendable, Equatable {
    /// Guides keyed by display identifier string (from `CGDirectDisplayID`).
    public var guidesByDisplay: [String: [ScreenGuide]]
    public var layout: LayoutOverlayConfig
    public var sets: [GuideSet]
    public var showsLabels: Bool
    public var snapsToGrid: Bool
    public var dashed: Bool
    public var lineWidth: GuideLineWidth
    public var color: RGBA

    public init(
        guidesByDisplay: [String: [ScreenGuide]] = [:],
        layout: LayoutOverlayConfig = LayoutOverlayConfig(),
        sets: [GuideSet] = [],
        showsLabels: Bool = true,
        snapsToGrid: Bool = false,
        dashed: Bool = false,
        lineWidth: GuideLineWidth = .thin,
        color: RGBA = .red
    ) {
        self.guidesByDisplay = guidesByDisplay
        self.layout = layout
        self.sets = sets
        self.showsLabels = showsLabels
        self.snapsToGrid = snapsToGrid
        self.dashed = dashed
        self.lineWidth = lineWidth
        self.color = color
    }
}
