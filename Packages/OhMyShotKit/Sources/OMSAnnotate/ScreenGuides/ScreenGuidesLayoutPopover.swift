import AppKit
import Observation
import OMSCore
import SwiftUI

/// Observable bridge between `ScreenGuidesController` and the Layout Options SwiftUI popover.
@MainActor
@Observable
final class LayoutPopoverModel {
    var config: LayoutOverlayConfig
    var onChange: ((LayoutOverlayConfig, Bool) -> Void)?
    var onApplyPreset: ((LayoutPreset) -> Void)?
    /// The unit the guides read in and the display's pixels per point, so the popover's lengths read as the guides'
    /// labels do: "16 pt", or "32 px" once U or the Sets menu has switched to pixels.
    var unit: MeasureUnit = .points
    var backingScale: CGFloat = 2

    init(config: LayoutOverlayConfig) {
        self.config = config
    }

    func reading(_ points: CGFloat) -> String {
        ScreenGuidesGeometry.format(points, unit: unit, backingScale: backingScale)
    }

    func update(_ mutation: (inout LayoutOverlayConfig) -> Void, recordUndo: Bool = true) {
        var next = config
        mutation(&next)
        next = next.clamped
        guard next != config else { return }
        config = next
        onChange?(next, recordUndo)
    }

    /// A slider's drag is one undo step: its first change records it and the rest of the drag does not. A change made
    /// outside a drag (the arrow keys on the slider) is a step of its own.
    @ObservationIgnored private var isSliding = false
    @ObservationIgnored private var slideRecorded = false

    func sliding(_ editing: Bool) {
        isSliding = editing
        slideRecorded = false
    }

    func slide(_ mutation: (inout LayoutOverlayConfig) -> Void) {
        let before = config
        update(mutation, recordUndo: !(isSliding && slideRecorded))
        if isSliding, config != before { slideRecorded = true }
    }

    func apply(_ preset: LayoutPreset) {
        let next = preset.apply(preservingColor: config.color, opacity: config.opacity)
        config = next
        onApplyPreset?(preset)
    }

    var majorLineStepperIndex: Int {
        config.gridSubdivisions <= 1 ? 0 : config.gridSubdivisions - 1
    }

    func setMajorLineStepperIndex(_ index: Int) {
        update {
            $0.gridSubdivisions = index == 0 ? 0 : index + 1
            $0.isEnabled = true
        }
    }
}

/// Native macOS popover for configuring the live Layout & Grid overlay (presets, grid/column/row parameters,
/// responsive container breakpoints, color, and opacity).
struct ScreenGuidesLayoutPopoverView: View {
    @Bindable var model: LayoutPopoverModel

    private static let containerPresets: [(label: String, width: CGFloat?)] = [
        ("Full", nil),
        ("1440", 1440),
        ("1280", 1280),
        ("1024", 1024),
        ("768", 768),
        ("390", 390),
    ]

    private static let gridSpacingPresets: [CGFloat] = [4, 8, 12, 16, 24, 32, 64]

    private static let layoutColors = ScreenGuidesController.colors

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            presetChips
            Divider()
            modePicker
            parameterControls
            Divider()
            appearanceControls
        }
        .padding(14)
        .frame(width: 316)
    }

    private var headerRow: some View {
        HStack {
            Text("Layout Overlay", bundle: .module)
                .font(.headline)
            Spacer()
            Toggle(isOn: Binding(
                get: { model.config.isEnabled },
                set: { enabled in model.update { $0.isEnabled = enabled } }
            )) {
                Text("Show Layout Overlay", bundle: .module)
            }
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel(Text("Show Layout Overlay", bundle: .module))
        }
    }

    private var presetChips: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presets", bundle: .module)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(LayoutPreset.allCases, id: \.self) { preset in
                    Button {
                        model.apply(preset)
                    } label: {
                        Text(preset.title)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    private var modePicker: some View {
        Picker(selection: Binding(
            get: { model.config.kind },
            set: { kind in
                model.update {
                    $0.kind = kind
                    $0.isEnabled = true
                }
            }
        )) {
            Text("Columns", bundle: .module).tag(LayoutOverlayConfig.Kind.columns)
            Text("Grid", bundle: .module).tag(LayoutOverlayConfig.Kind.grid)
            Text("Both", bundle: .module).tag(LayoutOverlayConfig.Kind.columnsAndGrid)
            Text("Baseline", bundle: .module).tag(LayoutOverlayConfig.Kind.baseline)
        } label: {
            Text("Type", bundle: .module)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    @ViewBuilder
    private var parameterControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.config.kind == .columns || model.config.kind == .columnsAndGrid {
                stepperRow(
                    title: String(localized: "Columns", bundle: .module),
                    valueText: "\(model.config.columnCount)",
                    value: Binding(
                        get: { model.config.columnCount },
                        set: { value in model.update { $0.columnCount = value; $0.isEnabled = true } }
                    ),
                    in: 1...24
                )
                stepperRow(
                    title: String(localized: "Gutter", bundle: .module),
                    valueText: model.reading(model.config.columnGutter),
                    value: Binding(
                        get: { Int(model.config.columnGutter) },
                        set: { value in model.update { $0.columnGutter = CGFloat(value); $0.isEnabled = true } }
                    ),
                    in: 0...128,
                    step: 4
                )
                stepperRow(
                    title: String(localized: "Margin", bundle: .module),
                    valueText: model.reading(model.config.columnMargin),
                    value: Binding(
                        get: { Int(model.config.columnMargin) },
                        set: { value in model.update { $0.columnMargin = CGFloat(value); $0.isEnabled = true } }
                    ),
                    in: 0...400,
                    step: 8
                )
                stepperRow(
                    title: String(localized: "Rows", bundle: .module),
                    valueText: model.config.rowCount == 0
                        ? String(localized: "Off", bundle: .module)
                        : "\(model.config.rowCount)",
                    value: Binding(
                        get: { model.config.rowCount },
                        set: { value in model.update { $0.rowCount = value; $0.isEnabled = true } }
                    ),
                    in: 0...24
                )
                containerWidthRow
            }

            if model.config.kind == .grid || model.config.kind == .columnsAndGrid || model.config.kind == .baseline {
                gridSpacingRow
                stepperRow(
                    title: String(localized: "Major line", bundle: .module),
                    valueText: model.config.gridSubdivisions <= 1
                        ? String(localized: "Off", bundle: .module)
                        : String(localized: "Every \(model.config.gridSubdivisions)", bundle: .module),
                    value: Binding(
                        get: { model.majorLineStepperIndex },
                        set: { model.setMajorLineStepperIndex($0) }
                    ),
                    in: 0...15
                )
            }

            Toggle(isOn: Binding(
                get: { model.config.respectsSafeArea },
                set: { value in model.update { $0.respectsSafeArea = value } }
            )) {
                Text("Fit below menu bar and Dock", bundle: .module)
                    .font(.callout)
            }
            .controlSize(.small)
        }
    }

    private var containerWidthRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Max width", bundle: .module)
                    .font(.callout)
                Spacer()
                Text(model.config.maxContainerWidth.map(model.reading) ?? String(localized: "Full", bundle: .module))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(Self.containerPresets, id: \.label) { option in
                    let isSelected = model.config.maxContainerWidth == option.width
                    Button {
                        model.update {
                            $0.maxContainerWidth = option.width
                            $0.isEnabled = true
                        }
                    } label: {
                        Text(option.width == nil ? String(localized: "Full", bundle: .module) : option.label)
                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : nil)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var gridSpacingRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            stepperRow(
                title: String(localized: "Spacing", bundle: .module),
                valueText: model.reading(model.config.gridSpacing),
                value: Binding(
                    get: { Int(model.config.gridSpacing) },
                    set: { value in model.update { $0.gridSpacing = CGFloat(value); $0.isEnabled = true } }
                ),
                in: 4...256,
                step: 4
            )
            HStack(spacing: 4) {
                ForEach(Self.gridSpacingPresets, id: \.self) { step in
                    let isSelected = Int(model.config.gridSpacing) == Int(step)
                    Button {
                        model.update {
                            $0.gridSpacing = step
                            $0.isEnabled = true
                        }
                    } label: {
                        Text("\(Int(step))")
                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : nil)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Color", bundle: .module)
                    .font(.callout)
                Spacer()
                ForEach(Self.layoutColors, id: \.self) { swatch in
                    let selected = model.config.color == swatch
                    Button {
                        model.update { $0.color = swatch; $0.isEnabled = true }
                    } label: {
                        Circle()
                            .fill(Color(cgColor: swatch.cgColor))
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(selected ? 0.85 : 0.22), lineWidth: selected ? 2 : 0.5)
                                    .padding(selected ? -2 : 0)
                            )
                    }
                    .buttonStyle(.plain)
                    .frame(width: 20, height: 20)
                    .accessibilityLabel(Text(verbatim: StyleCapsule.colorName(swatch)))
                }
            }

            HStack(spacing: 8) {
                Text("Opacity", bundle: .module)
                    .font(.callout)
                Slider(
                    value: Binding(
                        get: { Double(model.config.opacity) },
                        set: { value in model.slide { $0.opacity = CGFloat(value) } }
                    ),
                    in: 0.05...0.80,
                    label: { Text("Opacity", bundle: .module) },
                    onEditingChanged: { model.sliding($0) }
                )
                .labelsHidden()
                .controlSize(.small)
                Text("\(Int((model.config.opacity * 100).rounded()))%")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 38, alignment: .trailing)
            }
        }
    }

    private func stepperRow(
        title: String,
        valueText: String,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int = 1
    ) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: title)
                .font(.callout)
            Spacer()
            Text(verbatim: valueText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Stepper(value: value, in: range, step: step) {
                Text(verbatim: title)
            }
            .labelsHidden()
            .controlSize(.small)
        }
    }
}

extension LayoutPreset {
    var title: String {
        switch self {
        case .grid8pt: String(localized: "8 pt Grid", bundle: .module)
        case .columns12Web1280: String(localized: "12-Col (1280)", bundle: .module)
        case .columns12Full: String(localized: "12-Col Full", bundle: .module)
        case .columns4Mobile390: String(localized: "4-Col (390)", bundle: .module)
        case .ruleOfThirds: String(localized: "Rule of Thirds", bundle: .module)
        case .baseline8pt: String(localized: "8 pt Baseline", bundle: .module)
        }
    }
}
