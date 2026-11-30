import AppKit
import OMSCore

extension AnnotationCanvasView {
    var canInsertMark: Bool {
        !session.tool.isPictureMode && session.tool != .select && session.selection.isEmpty && !isEditingText &&
            !isDragging && !isPickingColor && !session.isInLiveChange
    }

    func placeText(at point: CGPoint, settings: ToolSettings) {
        session.beginLiveChange()
        let layout = TextLayout(TextBlock(origin: .zero, string: " ", fontSize: settings.fontSize, look: settings.textLook), scale: session.document.scale)
        let origin = CGPoint(x: point.x - layout.inset.width, y: point.y - layout.size.height / 2)
        let item = Annotation(shape: .text(TextBlock(origin: origin, string: "", fontSize: settings.fontSize, look: settings.textLook)), style: settings.style)
        var document = session.document
        document.items.append(item)
        session.updateLive(document, selecting: [item.id])
        beginEditing(item.id, isNew: true)
    }

    func placeCounter(at point: CGPoint, settings: ToolSettings, selecting: Bool) {
        let value = session.nextCounterValue(for: settings.numbering)
        let item = Annotation(shape: .counter(Counter(center: point, value: value, numbering: settings.numbering)), style: settings.style)
        var document = session.document
        document.items.append(item)
        session.commit(session.fitted(document, holding: [item.id]), selecting: selecting ? [item.id] : [], actionName: String(localized: "Add Counter", bundle: .module))
        session.didPlaceCounter(value: value, numbering: settings.numbering)
    }

    func insertMark() -> Bool {
        guard canInsertMark else { return false }
        let point = keyboardPlacement ?? defaultPlacement
        keyboardPlacement = nil
        let tool = session.tool
        let settings = session.settings(for: tool)
        var document = session.document
        let room = document.canvas.standardized
        let dx = min(32 * document.scale, room.width / 4)
        let dy = min(20 * document.scale, room.height / 4)
        let start = CGPoint(x: max(room.minX, point.x - dx), y: max(room.minY, point.y - dy))
        let end = CGPoint(x: min(room.maxX, point.x + dx), y: min(room.maxY, point.y + dy))
        let item: Annotation
        switch tool {
        case .text:
            placeText(at: point, settings: settings)
            return true
        case .counter:
            placeCounter(at: point, settings: settings, selecting: true)
            return true
        case .pen, .highlighter:
            let stroke = Stroke(points: [CGPoint(x: start.x, y: point.y), CGPoint(x: end.x, y: point.y)])
            item = Annotation(shape: tool == .pen ? .pen(stroke) : .highlighter(stroke), style: settings.style)
        default:
            let centered = tool == .magnifier
            guard let mark = tool.mark(from: centered ? point : start, to: centered ? point : end, constrained: false,
                                       settings: settings, scale: document.scale, room: lensRoom) else { return false }
            item = mark
        }
        document.items.append(item)
        session.commit(session.fitted(document, holding: [item.id]), selecting: [item.id], actionName: tool.addName)
        session.putToolDown()
        return true
    }

    func nudge(by delta: CGSize) {
        guard let point = keyboardPlacement else { return session.nudgeSelection(by: delta) }
        let canvas = session.document.canvas.standardized, scale = session.document.scale
        keyboardPlacement = CGPoint(x: min(max(point.x + delta.width * scale, canvas.minX), canvas.maxX),
                                    y: min(max(point.y + delta.height * scale, canvas.minY), canvas.maxY))
    }

    /// Tab and Shift-Tab: the next or previous mark in drawing order, picked up as a click picks it up (the tool put
    /// down first) and brought into view. Past the last, or before the first, nothing is left selected and false is
    /// returned, so the key goes on to the window and the keyboard moves on from the canvas rather than being held.
    func selectAdjacentMark(backward: Bool) -> Bool {
        let items = session.document.items
        guard !items.isEmpty, !session.tool.isPictureMode else { return false }
        let current = session.selection.last.flatMap { session.document.index(of: $0) }
        let next: Int? = switch current {
        case nil: backward ? items.count - 1 : 0
        case let index?: backward ? (index > 0 ? index - 1 : nil) : (index + 1 < items.count ? index + 1 : nil)
        }
        guard let next else {
            session.select([])
            return false
        }
        cancelColorPicker()
        session.putToolDownToSelect()
        session.select([items[next].id])
        reveal(items[next])
        return true
    }

    /// The colors 1 to 9 choose for the selected marks or the tool in hand, as the style capsule numbers them;
    /// none with neither, or for a kind that takes no color.
    var keyedColors: [RGBA] {
        guard !session.selection.isEmpty || session.tool != .select else { return [] }
        if session.hasMixedSelection {
            guard session.selectionSupportsColor else { return [] }
            return StyleCapsule.keyedColors(for: .arrow, settings: session.currentSettings, saved: SavedColors.shared.colors)
        }
        return StyleCapsule.keyedColors(for: session.currentKind, settings: session.currentSettings, saved: SavedColors.shared.colors)
    }

    /// 1 to 9: the capsule's color of that number, as its chip would choose it. False when there is none.
    func chooseColor(at index: Int) -> Bool {
        let colors = keyedColors
        guard colors.indices.contains(index) else { return false }
        let color = colors[index]
        session.changeSettings(String(localized: "Color", bundle: .module)) { $0.color = color }
        refreshEditingStyle()
        return true
    }

    /// [ and ]: the capsule's next size down or up for the selected marks or the tool in hand, a width or for text
    /// a type size, stepping from the chip the capsule shows chosen; at either end nothing changes. False where no
    /// size applies.
    func stepSize(by step: Int) -> Bool {
        guard !session.selection.isEmpty || session.tool != .select, session.sizeApplies else { return false }
        let mixed = session.hasMixedSelection
        if mixed, !session.selectionSupportsLineWidth { return false }
        let kind: AnnotationTool = mixed ? .arrow : session.currentKind
        let sizes = StyleCapsule.sizes(for: kind)
        guard !sizes.isEmpty else { return false }
        let isText = !mixed && kind == .text
        let current = isText ? session.currentSettings.fontSize : session.currentSettings.lineWidth
        let index = sizes.firstIndex(of: StyleCapsule.nearest(current, in: sizes)) ?? 0
        let next = min(max(index + step, 0), sizes.count - 1)
        // At either end the size stays as it is, even one between the capsule's steps.
        guard next != index else { return true }
        let size = sizes[next]
        if isText {
            session.changeSettings(String(localized: "Text Size", bundle: .module)) { $0.fontSize = size }
        } else {
            session.changeSettings(String(localized: "Size", bundle: .module)) { $0.lineWidth = size }
        }
        refreshEditingStyle()
        return true
    }

}
