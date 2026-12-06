import AppKit
import OMSCore
import OMSDesign
import QuartzCore

extension OverlayView {
    static func roundedWindowPaths(_ rects: [CGRect]) -> [CGPath] {
        rects.filter { !$0.isNull && !$0.isEmpty }.map { CGPath.continuousRoundedRect($0, radius: 12) }
    }

    static func roundedWindowPath(_ rects: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        for windowPath in roundedWindowPaths(rects) { path.addPath(windowPath) }
        return path
    }

    private func hideLockedVisuals() {
        lockedOutline.path = nil
        lockedBorder.path = nil
        border.lineDashPattern = nil
        for badge in lockedBadges { badge.layer.isHidden = true }
    }

    func positionSizePill(under rect: CGRect) {
        let pillSize = sizePill.layer.bounds.size
        var origin = CGPoint(x: rect.midX - pillSize.width / 2, y: rect.minY - pillSize.height - 10)
        if origin.y < 6 { origin.y = rect.minY + 10 }
        origin.x = max(6, min(origin.x, max(6, bounds.maxX - pillSize.width - 6)))
        let obstacles = visibleOverlayControls
        for _ in 0..<obstacles.count {
            var shifted = false
            for obstacle in obstacles where CGRect(origin: origin, size: pillSize).intersects(obstacle.insetBy(dx: -8, dy: -8)) {
                origin.y = max(origin.y, obstacle.maxY + 10)
                shifted = true
            }
            if !shifted { break }
        }
        origin.y = min(max(origin.y, 6), max(6, bounds.maxY - pillSize.height - 6))
        sizePill.layer.frame.origin = origin
    }

    private struct WindowPreview {
        var windows: [WindowTarget] = []
        var rects: [CGRect] = []
        var highlight: OverlayController.HoveredWindow?
    }

    private var windowPreview: WindowPreview {
        guard mode == .area, selection.isTooSmall else { return WindowPreview() }
        var preview = WindowPreview(windows: selectedWindows, rects: selectedWindows.compactMap(visiblePart), highlight: highlightedWindow)
        if let highlightedWindow, !selectedWindows.contains(highlightedWindow.window) {
            preview.windows.append(highlightedWindow.window)
            preview.rects.append(highlightedWindow.area)
        }
        return preview
    }

    private func visiblePart(of window: WindowTarget) -> CGRect? {
        let part = window.frame.intersection(display.frame)
        return !part.isNull && !part.isEmpty ? part : nil
    }

    func updateSelectionLayers() {
        if mode == .window, !selectedWindows.isEmpty {
            updateMultiWindowSelectionLayers()
            return
        }
        hideLockedVisuals()
        let roomPath = CGMutablePath()
        roomPath.addRect(bounds)
        let element = mode == .window ? pickedElement : nil
        let preview = windowPreview
        let selectedBounds = preview.rects.dropFirst().reduce(preview.rects.first) { $0?.union($1) }
        let target = mode == .window
            ? (element?.frame ?? hoveredWindow?.frame)?.intersection(display.frame)
            : (selection.isTooSmall ? selectedBounds : selection.rect)
        guard let globalRect = target, !globalRect.isNull, !globalRect.isEmpty else {
            room.path = roomPath
            outline.path = nil
            border.path = nil
            showCoveredEdge(nil)
            snapEdges.path = nil
            sizePill.layer.isHidden = true
            setAccessibilityValue(isDraggingSelection && selection.usesKeyboard ? keyboardAreaReading : nil)
            return
        }
        let rect = local(globalRect)
        drawSelectionEdges(in: rect, windowPreview: preview, roomPath: roomPath)
        let text = selectionReading(globalRect, element: element, preview: preview)
        sizePill.text = text
        sizePill.layer.isHidden = purpose == .text || (mode == .area && !showsReading && preview.rects.isEmpty)
        // Text mode has no readings; a hovered window is named, without its size.
        if isDraggingSelection, selection.usesKeyboard {
            setAccessibilityValue(keyboardAreaReading)
        } else {
            setAccessibilityValue(purpose == .text ? (mode == .window ? hoveredWindow?.ownerName : nil) : text)
        }
        positionSizePill(under: rect)
    }

    private func drawSelectionEdges(in rect: CGRect, windowPreview: WindowPreview, roomPath: CGMutablePath) {
        let windowRects = windowPreview.rects.map(local)
        let windowPath = Self.roundedWindowPath(windowRects)
        let windowMaskPath = SelectionChromeView.unionPath(Self.roundedWindowPaths(windowRects))
        roomPath.addPath(windowMaskPath ?? (windowPath.isEmpty ? CGPath(rect: rect, transform: nil) : windowPath))
        room.path = roomPath
        var edge = windowPath.isEmpty ? CGPath(rect: rect, transform: nil) : windowPath
        showCoveredEdge(nil)
        if purpose != .text, let highlight = windowPreview.highlight,
           let covers = windowPreviewOcclusion[highlight.window.id], !covers.isEmpty {
            let split = Self.splitEdge(edge, of: local(highlight.area), coveredBy: covers.map(local))
            edge = split.visible
            showCoveredEdge(split.covered)
        }
        let inset = Self.textSelectionEdge(increasedContrast: increasedContrast) / 2
        let drawn = purpose == .text ? rect.integral.insetBy(dx: inset, dy: inset) : rect
        border.path = purpose == .text ? CGPath(rect: drawn, transform: nil) : edge
        outline.path = edge
        snapEdges.path = mode == .area && windowPreview.highlight == nil ? Self.path(of: selection.snappedEdges, in: drawn) : nil
    }

    /// Splits a window's edge where windows in front of it cover it: `visible` is drawn solid as ever, `covered` dashed.
    /// The rounded corners are kept. A cover reaching the window's side is carried past it, so the stroke along that
    /// side falls inside it rather than on its border.
    static func splitEdge(_ edge: CGPath, of window: CGRect, coveredBy covers: [CGRect]) -> (visible: CGPath, covered: CGPath?) {
        let past: CGFloat = 2
        let region = CGMutablePath()
        for cover in covers where !cover.isNull && !cover.isEmpty {
            let minX = cover.minX <= window.minX + 0.5 ? min(cover.minX, window.minX - past) : cover.minX
            let minY = cover.minY <= window.minY + 0.5 ? min(cover.minY, window.minY - past) : cover.minY
            let maxX = cover.maxX >= window.maxX - 0.5 ? max(cover.maxX, window.maxX + past) : cover.maxX
            let maxY = cover.maxY >= window.maxY - 0.5 ? max(cover.maxY, window.maxY + past) : cover.maxY
            region.addRect(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
        guard !region.isEmpty else { return (edge, nil) }
        let covered = edge.lineIntersection(region, using: .winding)
        return (edge.lineSubtracting(region, using: .winding), covered.isEmpty ? nil : covered)
    }

    private func selectionReading(_ globalRect: CGRect, element: WindowElement?, preview: WindowPreview) -> String {
        if mode == .window, let text = windowReading(for: element) { return text }
        if mode == .area, selection.isTooSmall, !preview.rects.isEmpty {
            return areaWindowReading(globalRect, areaWindows: preview.windows)
        }
        let size = selection.pixelSize
        return "\(size.width) × \(size.height)"
    }

    private func windowReading(for element: WindowElement?) -> String? {
        if let element {
            let scale = display.pixelsPerPoint
            let size = "\(Int((element.frame.width * scale).rounded())) × \(Int((element.frame.height * scale).rounded()))"
            return element.name.map { "\($0)  ·  \(size)" } ?? size
        }
        if showsElementHint {
            return String(localized: "Allow OhMyShot in Privacy & Security › Accessibility to pick parts of windows", bundle: .module)
        }
        guard let win = hoveredWindow else { return nil }
        let scale = display.pixelsPerPoint
        let width = Int((win.frame.width * scale).rounded())
        let height = Int((win.frame.height * scale).rounded())
        return win.ownerName.isEmpty ? "\(width) × \(height)" : "\(win.ownerName)  ·  \(width) × \(height)"
    }

    private func areaWindowReading(_ globalRect: CGRect, areaWindows: [WindowTarget]) -> String {
        let scale = display.pixelsPerPoint
        let width = Int((globalRect.width * scale).rounded())
        let height = Int((globalRect.height * scale).rounded())
        if areaWindows.count > 1 {
            return String(localized: "\(areaWindows.count) windows  ·  \(width) × \(height)", bundle: .module)
        }
        let size = AreaFrame.pixelReading(globalRect.size, pixelsPerPoint: scale)
        guard let win = areaWindows.first else { return size }
        return win.ownerName.isEmpty ? size : "\(win.ownerName)  ·  \(size)"
    }

    private struct LockedWindow {
        let index: Int
        let rect: CGRect
    }

    /// Draws locked windows in `selectedWindows` with distinct accent outlines and numbered order badges,
    /// keeping any separate unshifted hovered window in a dashed white outline so the user always sees what
    /// is locked versus merely hovered.
    private func updateMultiWindowSelectionLayers() {
        let lockedOnDisplay = selectedWindows.enumerated().compactMap { index, win in
            visiblePart(of: win).map { LockedWindow(index: index, rect: local($0)) }
        }
        let hoveredRect = hoveredWindow.flatMap { hovered -> CGRect? in
            guard !selectedWindows.contains(hovered) else { return nil }
            return visiblePart(of: hovered).map(local)
        }
        cutOutWindows(lockedOnDisplay, hoveredRect: hoveredRect)
        outlineLockedWindows(lockedOnDisplay)
        showOrderBadges(lockedOnDisplay)
        outlineCandidate(hoveredRect)
        showLockedWindowReading(lockedOnDisplay, hoveredRect: hoveredRect)
    }

    private func cutOutWindows(_ lockedOnDisplay: [LockedWindow], hoveredRect: CGRect?) {
        // Punch out every locked window and any hovered candidate without dark even-odd overlaps.
        var cutout: CGPath?
        for item in lockedOnDisplay {
            let piece = CGPath(rect: item.rect, transform: nil)
            cutout = cutout.map { $0.union(piece) } ?? piece
        }
        if let hoveredRect {
            let piece = CGPath(rect: hoveredRect, transform: nil)
            cutout = cutout.map { $0.union(piece) } ?? piece
        }
        let fullBounds = CGPath(rect: bounds, transform: nil)
        room.path = cutout.map { fullBounds.subtracting($0) } ?? fullBounds
    }

    private func outlineLockedWindows(_ lockedOnDisplay: [LockedWindow]) {
        // Locked window outlines (solid accent over white contrast stroke).
        if lockedOnDisplay.isEmpty {
            lockedOutline.path = nil
            lockedBorder.path = nil
        } else {
            let lockedPath = CGMutablePath()
            for item in lockedOnDisplay { lockedPath.addRect(item.rect) }
            lockedOutline.path = lockedPath
            lockedBorder.path = lockedPath
        }
    }

    private func showOrderBadges(_ lockedOnDisplay: [LockedWindow]) {
        // Order badges (1, 2, …) at the top-left of each locked window on this display.
        let isDark = effectiveAppearance.isDark
        while lockedBadges.count < lockedOnDisplay.count {
            let badge = ReadingCapsule()
            badge.setScale(display.backingScale)
            badge.applyAppearance(dark: isDark, contrast: increasedContrast)
            layer?.insertSublayer(badge.layer, above: lockedBorder)
            lockedBadges.append(badge)
        }
        for (slot, item) in lockedOnDisplay.enumerated() {
            let badge = lockedBadges[slot]
            badge.text = "\(item.index + 1)"
            let badgeSize = badge.layer.bounds.size
            let x = min(max(item.rect.minX + 8, 6), max(6, bounds.maxX - badgeSize.width - 6))
            let y = min(max(item.rect.maxY - badgeSize.height - 8, 6), max(6, bounds.maxY - badgeSize.height - 6))
            badge.layer.frame.origin = CGPoint(x: x, y: y)
            badge.layer.isHidden = false
        }
        for slot in lockedOnDisplay.count..<lockedBadges.count {
            lockedBadges[slot].layer.isHidden = true
        }
    }

    private func outlineCandidate(_ hoveredRect: CGRect?) {
        // Candidate hovered window (not in `selectedWindows`): distinct dashed white outline.
        if let hoveredRect {
            let hoverEdge = CGPath(rect: hoveredRect, transform: nil)
            let inset = Self.textSelectionEdge(increasedContrast: increasedContrast) / 2
            let drawn = purpose == .text ? hoveredRect.integral.insetBy(dx: inset, dy: inset) : hoveredRect
            outline.path = hoverEdge
            border.path = purpose == .text ? CGPath(rect: drawn, transform: nil) : hoverEdge
            border.lineDashPattern = [6, 4]
            showCoveredEdge(nil)
        } else {
            outline.path = nil
            border.path = nil
            border.lineDashPattern = nil
            showCoveredEdge(nil)
        }
        snapEdges.path = nil
    }

    private func showLockedWindowReading(_ lockedOnDisplay: [LockedWindow], hoveredRect: CGRect?) {
        // Size reading reflects only the locked windows that will actually be captured.
        let lockedUnion = selectedWindows.dropFirst().reduce(selectedWindows[0].frame) { $0.union($1.frame) }
        let scale = display.pixelsPerPoint
        let width = Int((lockedUnion.width * scale).rounded())
        let height = Int((lockedUnion.height * scale).rounded())
        let text: String
        if selectedWindows.count > 1 {
            text = String(localized: "\(selectedWindows.count) windows  ·  \(width) × \(height)", bundle: .module)
        } else {
            let win = selectedWindows[0]
            text = win.ownerName.isEmpty ? "\(width) × \(height)" : "\(win.ownerName)  ·  \(width) × \(height)"
        }
        sizePill.text = text
        setAccessibilityValue(purpose == .text ? selectedWindows.map(\.ownerName).joined(separator: ", ") : text)

        let anchorRect: CGRect? = if let firstLocked = lockedOnDisplay.first?.rect {
            lockedOnDisplay.dropFirst().reduce(firstLocked) { $0.union($1.rect) }
        } else {
            hoveredRect
        }
        if purpose == .text || currentPointer == nil {
            sizePill.layer.isHidden = true
        } else {
            sizePill.layer.isHidden = false
            positionSizePill(under: anchorRect ?? CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0))
        }
    }

    /// The sides of `rect` that snapped, as lines (the view's y is up, as the selection's is).
    private static func path(of edges: TextSnap.Edges, in rect: CGRect) -> CGPath? {
        guard !edges.isEmpty else { return nil }
        let path = CGMutablePath()
        if edges.contains(.left) { path.addLines(between: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.maxY)]) }
        if edges.contains(.right) { path.addLines(between: [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY)]) }
        if edges.contains(.bottom) { path.addLines(between: [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)]) }
        if edges.contains(.top) { path.addLines(between: [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]) }
        return path
    }
}
