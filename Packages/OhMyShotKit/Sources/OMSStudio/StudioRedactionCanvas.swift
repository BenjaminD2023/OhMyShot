import SwiftUI

struct StudioRedactionCanvas: View {
    enum Handle: CaseIterable, Hashable {
        case body, topLeft, topRight, bottomLeft, bottomRight

        var label: String {
            switch self {
            case .body: String(localized: "Move redaction mask", bundle: .module)
            case .topLeft: String(localized: "Resize top-left corner", bundle: .module)
            case .topRight: String(localized: "Resize top-right corner", bundle: .module)
            case .bottomLeft: String(localized: "Resize bottom-left corner", bundle: .module)
            case .bottomRight: String(localized: "Resize bottom-right corner", bundle: .module)
            }
        }

        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
    }

    let document: StudioDocument
    let model: StudioWindowModel
    @FocusState private var focus: Handle?
    @State private var drag: (mask: StudioProject.RedactionMask, size: CGSize)?

    static func edited(_ rect: CGRect, handle: Handle, dx: Double, dy: Double) -> CGRect {
        if handle == .body {
            return rect.offsetBy(dx: min(max(dx, -rect.minX), 1 - rect.maxX), dy: min(max(dy, -rect.minY), 1 - rect.maxY))
        }
        let w = min(0.01, rect.width), h = min(0.01, rect.height)
        let x = handle.left ? min(max(rect.minX + dx, 0), rect.maxX - w) : rect.minX
        let y = handle.top ? min(max(rect.minY + dy, 0), rect.maxY - h) : rect.minY
        let maxX = handle.left ? rect.maxX : min(max(rect.maxX + dx, x + w), 1)
        let maxY = handle.top ? rect.maxY : min(max(rect.maxY + dy, y + h), 1)
        return CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
    }

    var body: some View {
        if let id = document.selectedRedaction, let mask = document.project.redactions.first(where: { $0.id == id }),
           let renderer = document.composition?.renderer, !document.isPlaying, mask.isActive(at: document.shownTime),
           renderer.showsRecording(atMovie: CGPoint(x: renderer.layout.frame.midX, y: renderer.layout.frame.midY), at: document.shownTime) {
            GeometryReader { proxy in
                let canvas = renderer.layout.canvas
                let movie = StudioZoomAim.movieRect(canvas: canvas, in: proxy.size)
                let frame = StudioZoomAim.viewRect(renderer.layout.frame, canvas: canvas, movie: movie)
                let view = renderer.view(at: document.shownTime)
                let a = StudioZoomAim.viewPoint(renderer.moviePoint(of: .init(x: mask.rect.minX, y: mask.rect.minY), in: view), canvas: canvas, movie: movie)
                let b = StudioZoomAim.viewPoint(renderer.moviePoint(of: .init(x: mask.rect.maxX, y: mask.rect.maxY), in: view), canvas: canvas, movie: movie)
                let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                let size = CGSize(width: rect.width / mask.rect.width, height: rect.height / mask.rect.height)
                let visible = rect.intersection(frame)
                if !visible.isEmpty {
                    ZStack(alignment: .topLeading) {
                        Rectangle().path(in: rect).stroke(.white, lineWidth: 3)
                            .overlay { Rectangle().path(in: rect).stroke(Color.accentColor, lineWidth: 1.5) }
                            .clipShape(Rectangle().path(in: frame))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        control(.body, mask: mask, size: size, center: CGPoint(x: visible.midX, y: visible.midY), target: visible.size)
                        ForEach(Handle.allCases.filter { $0 != .body }, id: \.self) { corner in
                            let center = CGPoint(x: corner.left ? rect.minX : rect.maxX, y: corner.top ? rect.minY : rect.maxY)
                            if frame.insetBy(dx: -0.5, dy: -0.5).contains(center) {
                                control(corner, mask: mask, size: size, center: center, target: CGSize(width: 22, height: 22))
                            }
                        }
                    }
                }
            }
            .onChange(of: focus) { _, value in model.redactionCanvasFocused = value != nil }
            .onDisappear { endDrag(); model.redactionCanvasFocused = false }
        }
    }

    private func control(
        _ handle: Handle, mask: StudioProject.RedactionMask, size: CGSize, center: CGPoint, target: CGSize
    ) -> some View {
        Color.clear
            .overlay {
                if handle != .body {
                    RoundedRectangle(cornerRadius: 2).fill(.white)
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(Color.accentColor, lineWidth: 2) }
                        .frame(width: 9, height: 9)
                }
            }
            .frame(width: target.width, height: target.height)
            .contentShape(Rectangle())
            .focusable()
            .focused($focus, equals: handle)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if drag == nil {
                        guard size.width > 0, size.height > 0 else { return }
                        focus = handle
                        drag = (mask, size)
                        document.beginContinuousChange()
                    }
                    if let drag {
                        change(drag.mask, handle, dx: value.translation.width / drag.size.width, dy: value.translation.height / drag.size.height)
                    }
                }
                .onEnded { _ in endDrag() })
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
                let step = press.modifiers.contains(.shift) ? 0.05 : 0.005
                change(mask, handle, dx: press.key == .leftArrow ? -step : press.key == .rightArrow ? step : 0,
                       dy: press.key == .upArrow ? -step : press.key == .downArrow ? step : 0)
                return .handled
            }
            .onDeleteCommand { if focus == handle { document.deleteRedaction(mask.id) } }
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: handle.label))
            .accessibilityHint(Text("Drag or use the arrow keys. Hold Shift for larger steps.", bundle: .module))
            .accessibilityAction(named: Text("Move Left", bundle: .module)) { change(mask, handle, dx: -0.01, dy: 0) }
            .accessibilityAction(named: Text("Move Right", bundle: .module)) { change(mask, handle, dx: 0.01, dy: 0) }
            .accessibilityAction(named: Text("Move Up", bundle: .module)) { change(mask, handle, dx: 0, dy: -0.01) }
            .accessibilityAction(named: Text("Move Down", bundle: .module)) { change(mask, handle, dx: 0, dy: 0.01) }
            .position(center)
    }

    private func change(_ mask: StudioProject.RedactionMask, _ handle: Handle, dx: Double, dy: Double) {
        var changed = mask
        changed.rect = Self.edited(mask.rect, handle: handle, dx: dx, dy: dy)
        document.updateRedaction(changed)
    }

    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        document.endContinuousChange()
    }
}
