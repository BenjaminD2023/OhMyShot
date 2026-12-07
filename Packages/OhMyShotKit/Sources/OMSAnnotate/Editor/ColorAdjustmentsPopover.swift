import AppKit
import CoreGraphics
import OMSCore
import OMSDesign
import Observation
import SwiftUI

/// Drives the Color Adjustments & Image Filters popover in the annotation editor, coalescing slider drags into
/// single undo steps and syncing with Undo/Redo.
@MainActor
@Observable
final class ColorAdjustmentsModel {
    private(set) var adjustments: MediaColorAdjustments
    private(set) var thumbnails: [MediaImageFilter: CGImage] = [:]
    @ObservationIgnored private let session: AnnotationSession
    @ObservationIgnored private var dragging: String?
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?

    init(session: AnnotationSession) {
        self.session = session
        self.adjustments = session.document.adjustments ?? .identity
    }

    func refresh() {
        let current = session.document.adjustments ?? .identity
        if current != adjustments {
            adjustments = current
        }
    }

    func loadThumbnailsIfNeeded() {
        guard thumbnails.isEmpty, thumbnailTask == nil else { return }
        let base = session.base
        thumbnailTask = Task { [weak self] in
            let generated = await Task.detached(priority: .userInitiated) {
                MediaColorAdjustments.filterThumbnails(from: base, maxSide: 120)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.thumbnails = generated
            self.thumbnailTask = nil
        }
    }

    func set(_ name: String, _ change: (inout MediaColorAdjustments) -> Void) {
        var next = adjustments
        change(&next)
        adjustments = next
        session.changeAdjustments(name) { current in
            current = next
        }
    }

    func dragChanged(_ name: String, editing: Bool) {
        if editing {
            if let active = dragging {
                guard active != name else { return }
                dragging = nil
                session.endLiveChange(actionName: active)
            }
            dragging = name
            session.beginLiveChange()
        } else {
            guard let active = dragging, name.isEmpty || active == name else { return }
            dragging = nil
            session.endLiveChange(actionName: active)
        }
    }

    func reset() {
        finish()
        adjustments = .identity
        session.changeAdjustments(String(localized: "Restore Defaults", bundle: .module)) { current in
            current.reset()
        }
    }

    func finish() {
        dragChanged(dragging ?? "", editing: false)
    }

    func cancelTasks() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
    }
}

/// Wallpaper Machine-style Color Adjustments & Image Filters popover for the annotation editor.
struct ColorAdjustmentsPopoverView: View {
    @Bindable var model: ColorAdjustmentsModel
    @Environment(\.colorSchemeContrast) private var contrast

    private static let width: CGFloat = 320
    private static let swatchEdge = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.35) : NSColor(white: 0, alpha: 0.16)
    })
    private static let swatchEdgeStrong = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark ? NSColor(white: 1, alpha: 0.6) : NSColor(white: 0, alpha: 0.4)
    })

    var body: some View {
        ScrollView {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { model.adjustments.isColorEnabled },
                        set: { enabled in
                            model.set(String(localized: "Color Adjustments", bundle: .module)) {
                                $0.isColorEnabled = enabled
                            }
                        }
                    )) {
                        Text("Color Adjustments", bundle: .module)
                    }

                    colorSlider(String(localized: "Brightness", bundle: .module), keyPath: \.brightness)
                    colorSlider(String(localized: "Contrast", bundle: .module), keyPath: \.contrast)
                    colorSlider(String(localized: "Saturation", bundle: .module), keyPath: \.saturation)
                    colorSlider(String(localized: "Hue Shift", bundle: .module), keyPath: \.hueShift)
                } header: {
                    Text("Color", bundle: .module)
                }

                Section {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                        spacing: 10
                    ) {
                        ForEach(MediaImageFilter.allCases) { filter in
                            filterTile(filter)
                        }
                    }
                    .padding(.vertical, 2)

                    LabeledContent {
                        HStack(spacing: 8) {
                            Slider(
                                value: Binding(
                                    get: { model.adjustments.filterStrength },
                                    set: { value in
                                        model.set(String(localized: "Filter Strength", bundle: .module)) {
                                            $0.filterStrength = value
                                        }
                                    }
                                ),
                                in: MediaColorAdjustments.strengthRange
                            ) { editing in
                                model.dragChanged(String(localized: "Filter Strength", bundle: .module), editing: editing)
                            }
                            .labelsHidden()
                            .disabled(model.adjustments.filter == .none)
                            .accessibilityLabel(Text("Filter Strength", bundle: .module))
                            .accessibilityValue(Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%"))

                            Text(verbatim: "\(Int(model.adjustments.filterStrength.rounded()))%")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                                .accessibilityHidden(true)
                        }
                    } label: {
                        Text("Strength", bundle: .module)
                    }
                    .disabled(model.adjustments.filter == .none)
                } header: {
                    Text("Image Filter", bundle: .module)
                }

                Section {
                    Button {
                        model.reset()
                    } label: {
                        HStack {
                            Spacer()
                            Text("Restore Defaults", bundle: .module)
                            Spacer()
                        }
                    }
                    .disabled(model.adjustments.isIdentity && !model.adjustments.isColorEnabled)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .frame(width: Self.width)
        .frame(maxHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.refresh()
            model.loadThumbnailsIfNeeded()
        }
        .onDisappear {
            model.finish()
        }
    }

    private func colorSlider(_ title: String, keyPath: WritableKeyPath<MediaColorAdjustments, Double>) -> some View {
        let value = model.adjustments[keyPath: keyPath]
        return LabeledContent {
            HStack(spacing: 8) {
                Slider(
                    value: Binding(
                        get: { model.adjustments[keyPath: keyPath] },
                        set: { newValue in
                            model.set(title) {
                                $0.isColorEnabled = true
                                $0[keyPath: keyPath] = newValue
                            }
                        }
                    ),
                    in: MediaColorAdjustments.sliderRange
                ) { editing in
                    model.dragChanged(title, editing: editing)
                }
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(Text(verbatim: "\(Int(value.rounded()))"))

                Text(verbatim: "\(Int(value.rounded()))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        } label: {
            Text(verbatim: title)
        }
    }

    private func filterTile(_ filter: MediaImageFilter) -> some View {
        let selected = model.adjustments.filter == filter
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Button {
            model.set(String(localized: "Image Filter", bundle: .module)) {
                $0.filter = filter
            }
        } label: {
            VStack(spacing: 4) {
                Group {
                    if let thumbnail = model.thumbnails[filter] {
                        Image(decorative: thumbnail, scale: 2)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Color(nsColor: .quaternaryLabelColor)
                    }
                }
                .frame(height: 44)
                .frame(maxWidth: .infinity)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(
                        selected ? Color.accentColor : (contrast == .increased ? Self.swatchEdgeStrong : Self.swatchEdge),
                        lineWidth: selected ? 2 : 1
                    )
                )

                Text(verbatim: filter.displayName)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: filter.displayName))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
