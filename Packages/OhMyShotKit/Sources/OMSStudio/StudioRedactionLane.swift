import SwiftUI

struct StudioRedactionLane: View {
    typealias Mask = StudioProject.RedactionMask
    enum Edit { case move, start, end }

    let document: StudioDocument
    let model: StudioWindowModel
    let viewport: StudioTimelineViewport
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var focus: UUID?
    @State private var drag: (mask: Mask, edit: Edit)?

    static let rowHeight = 26.0

    static func rows(_ masks: [Mask]) -> [UUID: Int] {
        var ends: [Double] = []
        var rows: [UUID: Int] = [:]
        for mask in masks.sorted(by: { $0.start < $1.start || ($0.start == $1.start && $0.id.uuidString < $1.id.uuidString) }) {
            let row = ends.firstIndex(where: { $0 <= mask.start }) ?? ends.count
            if row == ends.count { ends.append(mask.end) } else { ends[row] = mask.end }
            rows[mask.id] = row
        }
        return rows
    }

    static func height(for masks: [Mask]) -> Double {
        guard !masks.isEmpty else { return 0 }
        return rowHeight * Double(min(3, 1 + (rows(masks).values.max() ?? 0)))
    }

    static func edited(_ mask: Mask, edge: Edit, shift: Double, duration: Double) -> Mask {
        var result = mask
        let minimum = min(StudioProject.minimumKeptDuration, mask.end - mask.start)
        switch edge {
        case .start: result.start = min(max(mask.start + shift, 0), mask.end - minimum)
        case .end: result.end = max(min(mask.end + shift, duration), mask.start + minimum)
        case .move:
            let delta = min(max(shift, -mask.start), duration - mask.end)
            result.start += delta
            result.end += delta
        }
        return result
    }

    var body: some View {
        let masks = document.project.redactions
        let rows = Self.rows(masks)
        let count = 1 + (rows.values.max() ?? 0)
        GeometryReader { geometry in
            let span = max(1, geometry.size.width)
            ScrollView(.vertical) {
                ZStack(alignment: .topLeading) {
                    ForEach(masks.filter { viewport.contains($0.start, $0.end) }) { mask in
                        chip(mask, span: span)
                            .offset(x: viewport.position(of: mask.start, width: span), y: Double(rows[mask.id] ?? 0) * Self.rowHeight)
                    }
                    Rectangle().fill(Color.accentColor)
                        .frame(width: 2)
                        .offset(x: viewport.position(of: document.time, width: span) - 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .frame(width: span, height: Self.rowHeight * Double(count), alignment: .topLeading)
                .coordinateSpace(name: "mask-lane")
            }
            .scrollDisabled(count <= 3)
        }
        .onChange(of: focus) { _, id in
            model.redactionSegmentFocused = id != nil
            if let mask = masks.first(where: { $0.id == id }) { select(mask) }
        }
        // The keys follow what is chosen: once Escape, Option-arrow, or a click elsewhere lets a redaction go, its chip
        // gives the arrows back to the playhead rather than moving a redaction that no longer shows as chosen.
        .onChange(of: document.selectedRedaction) { _, id in
            if id != focus { focus = nil }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard !press.modifiers.contains(.option), !press.modifiers.contains(.command),
                  let mask = masks.first(where: { $0.id == focus }) else { return .ignored }
            edit(mask, press.modifiers.contains(.control) ? .start : press.modifiers.contains(.shift) ? .end : .move,
                 by: (press.key == .leftArrow ? -1.0 : 1.0) / Double(document.project.resolvedFramesPerSecond))
            return .handled
        }
        .onDeleteCommand { if let focus { document.deleteRedaction(focus) } }
        .onDisappear { endDrag(); model.redactionSegmentFocused = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Redaction timeline", bundle: .module))
        .help(Text("Drag a redaction to move it or drag an edge to resize it. Arrow keys move it by one frame; with Command they move its start, with Shift its end.", bundle: .module))
    }

    private func chip(_ mask: Mask, span: Double) -> some View {
        let left = viewport.position(of: mask.start, width: span)
        let right = viewport.position(of: mask.end, width: span)
        let chosen = document.selectedRedaction == mask.id
        return chipShape(width: right - left, chosen: chosen)
            .focusable()
            .focused($focus, equals: mask.id)
            .gesture(dragGesture(mask: mask, left: left, right: right, span: span))
            .contextMenu {
                Button { document.deleteRedaction(mask.id) } label: { Text("Remove Redaction", bundle: .module) }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Redaction", bundle: .module))
            .accessibilityValue(Text("\(StudioTimeInput.format(mask.start)) to \(StudioTimeInput.format(mask.end))", bundle: .module))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .accessibilityAction { focus = mask.id; select(mask) }
            .accessibilityAction(named: Text("Move Earlier", bundle: .module)) { edit(mask, .move, by: -0.25) }
            .accessibilityAction(named: Text("Move Later", bundle: .module)) { edit(mask, .move, by: 0.25) }
            .accessibilityAction(named: Text("Start Earlier", bundle: .module)) { edit(mask, .start, by: -0.25) }
            .accessibilityAction(named: Text("Start Later", bundle: .module)) { edit(mask, .start, by: 0.25) }
            .accessibilityAction(named: Text("End Earlier", bundle: .module)) { edit(mask, .end, by: -0.25) }
            .accessibilityAction(named: Text("End Later", bundle: .module)) { edit(mask, .end, by: 0.25) }
            .accessibilityAction(named: Text("Remove Redaction", bundle: .module)) { document.deleteRedaction(mask.id) }
    }

    private func chipShape(width: Double, chosen: Bool) -> some View {
        let shape = Capsule()
        let edge = contrast == .increased ? StudioTimeline.contrastHairline : Color(nsColor: .separatorColor)
        return shape
            .fill(contrast == .increased ? StudioTimeline.chipFillStrong : StudioTimeline.chipFill)
            .overlay {
                shape.strokeBorder(chosen ? Color.accentColor : edge, lineWidth: chosen ? 2 : contrast == .increased ? 1 : 0.5)
            }
            .overlay {
                if width > 20 {
                    HStack(spacing: 4) {
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                        Spacer(minLength: 0)
                        Image(systemName: "eye.slash")
                        if width > 82 { Text("Redaction", bundle: .module) }
                        Spacer(minLength: 0)
                        if chosen { Capsule().fill(Color.accentColor).frame(width: 3, height: 12) }
                    }
                    .font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .padding(.horizontal, 5)
                }
            }
            .frame(width: max(6, width), height: Self.rowHeight - 3)
            .contentShape(Rectangle())
    }

    private func dragGesture(mask: Mask, left: Double, right: Double, span: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("mask-lane"))
            .onChanged { value in
                if drag == nil {
                    focus = mask.id
                    select(mask)
                    let grip = min(7.0, max(1.0, (right - left) / 3))
                    let startX = Double(value.startLocation.x)
                    let edge: Edit
                    if abs(startX - left) <= grip { edge = .start }
                    else if abs(startX - right) <= grip { edge = .end }
                    else { edge = .move }
                    drag = (mask, edge)
                    document.beginContinuousChange()
                }
                guard let drag, drag.mask.id == mask.id, abs(value.translation.width) > 2 else { return }
                let shift = Double(value.translation.width) * viewport.span / span
                edit(drag.mask, drag.edit, by: shift)
            }
            .onEnded { _ in endDrag() }
    }

    private func select(_ mask: Mask) {
        document.selection = .redaction(mask.id)
        if !mask.isActive(at: document.shownTime) { model.controller?.seek(toRecordingTime: mask.start) }
    }

    private func edit(_ mask: Mask, _ edge: Edit, by shift: Double) {
        let edited = Self.edited(mask, edge: edge, shift: shift, duration: document.duration)
        document.updateRedaction(edited)
        select(edited)
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        document.endContinuousChange()
    }
}
