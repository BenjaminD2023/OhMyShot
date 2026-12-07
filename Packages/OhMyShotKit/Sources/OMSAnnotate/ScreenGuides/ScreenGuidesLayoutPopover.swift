import AppKit
import Observation
import OMSCore
import OMSDesign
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
    /// Optional height cap set when the popover opens in tight vertical space (e.g., toolbar dragged near mid-screen).
    var maxHeight: CGFloat?

    init(config: LayoutOverlayConfig) {
        self.config = config
    }

    func reading(_ points: CGFloat) -> String {
        ScreenGuidesGeometry.format(points, unit: unit, backingScale: backingScale)
    }

    /// The built-in preset whose layout geometry matches `config` while the overlay is shown, if any.
    var activePreset: LayoutPreset? {
        guard config.isEnabled else { return nil }
        return LayoutPreset.allCases.first {
            config == $0.apply(preservingColor: config.color, opacity: config.opacity)
        }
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    private static let width: CGFloat = 336

    private static let containerPresets: [(id: String, width: CGFloat?)] = [
        ("full", nil),
        ("1440", 1440),
        ("1280", 1280),
        ("1024", 1024),
        ("768", 768),
        ("390", 390),
    ]

    private static let gridSpacingPresets: [CGFloat] = [4, 8, 12, 16, 24, 32, 64]
    private static let layoutColors = ScreenGuidesController.colors

    private static let presetRows: [[LayoutPreset]] = [
        [.grid8pt, .columns12Web1280],
        [.columns12Full, .columns4Mobile390],
        [.ruleOfThirds, .baseline8pt],
    ]

    var body: some View {
        Group {
            if let maxHeight = model.maxHeight {
                ScrollView(.vertical) {
                    contentStack
                }
                .scrollIndicators(.automatic)
                .frame(width: Self.width, height: maxHeight)
            } else {
                contentStack
                    .frame(width: Self.width)
            }
        }
        // Opaque under the text: the popover's glass is its rim, never what the screen or live grid shows through.
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var contentStack: some View {
        VStack(alignment: .leading, spacing: 9) {
            headerRow
            presetGrid
            modePicker
            parameterSections
            appearanceSection
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Layout Overlay", bundle: .module)
                .font(.headline)
            Spacer(minLength: 8)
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
        .padding(.bottom, 1)
    }

    private var presetGrid: some View {
        let active = model.activePreset
        return VStack(alignment: .leading, spacing: 5) {
            Text("Presets", bundle: .module)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            // Eager pairs, not a lazy grid: the popover measures ideal height from fittingSize, which must be exact.
            VStack(spacing: 5) {
                ForEach(Array(Self.presetRows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        ForEach(row, id: \.self) { preset in
                            LayoutPresetChip(
                                preset: preset,
                                isSelected: active == preset
                            ) {
                                model.apply(preset)
                            }
                        }
                    }
                }
            }
        }
    }

    private var modePicker: some View {
        LayoutModeSegmentedControl(
            selection: Binding(
                get: { model.config.kind },
                set: { kind in
                    model.update {
                        $0.kind = kind
                        $0.isEnabled = true
                    }
                }
            ),
            labels: [
                (.columns, localized("Columns")),
                (.grid, localized("Grid")),
                (.columnsAndGrid, localized("Both")),
                (.baseline, localized("Baseline")),
            ],
            accessibilityLabel: localized("Type")
        )
        .frame(maxWidth: .infinity)
        .frame(height: 24)
        .padding(.top, 2)
    }

    @ViewBuilder
    private var parameterSections: some View {
        if model.config.kind == .columns || model.config.kind == .columnsAndGrid {
            GroupedPopoverCard {
                stepperRow(
                    title: Text("Columns", bundle: .module),
                    accessibilityTitle: localized("Columns"),
                    valueText: Text(verbatim: "\(model.config.columnCount)"),
                    value: Binding(
                        get: { model.config.columnCount },
                        set: { value in model.update { $0.columnCount = value; $0.isEnabled = true } }
                    ),
                    in: 1...24
                )
                rowDivider
                stepperRow(
                    title: Text("Gutter", bundle: .module),
                    accessibilityTitle: localized("Gutter"),
                    valueText: Text(verbatim: model.reading(model.config.columnGutter)),
                    value: Binding(
                        get: { Int(model.config.columnGutter) },
                        set: { value in model.update { $0.columnGutter = CGFloat(value); $0.isEnabled = true } }
                    ),
                    in: 0...128,
                    step: 4
                )
                rowDivider
                stepperRow(
                    title: Text("Margin", bundle: .module),
                    accessibilityTitle: localized("Margin"),
                    valueText: Text(verbatim: model.reading(model.config.columnMargin)),
                    value: Binding(
                        get: { Int(model.config.columnMargin) },
                        set: { value in model.update { $0.columnMargin = CGFloat(value); $0.isEnabled = true } }
                    ),
                    in: 0...400,
                    step: 8
                )
                rowDivider
                stepperRow(
                    title: Text("Rows", bundle: .module),
                    accessibilityTitle: localized("Rows"),
                    valueText: model.config.rowCount == 0
                        ? Text("Off", bundle: .module)
                        : Text(verbatim: "\(model.config.rowCount)"),
                    isMutedValue: model.config.rowCount == 0,
                    value: Binding(
                        get: { model.config.rowCount },
                        set: { value in model.update { $0.rowCount = value; $0.isEnabled = true } }
                    ),
                    in: 0...24
                )
                rowDivider
                containerWidthRow
            }
        }

        if model.config.kind == .grid || model.config.kind == .columnsAndGrid || model.config.kind == .baseline {
            GroupedPopoverCard {
                gridSpacingRow
                rowDivider
                stepperRow(
                    title: Text("Major line", bundle: .module),
                    accessibilityTitle: localized("Major line"),
                    valueText: model.config.gridSubdivisions <= 1
                        ? Text("Off", bundle: .module)
                        : Text("Every \(model.config.gridSubdivisions)", bundle: .module),
                    isMutedValue: model.config.gridSubdivisions <= 1,
                    value: Binding(
                        get: { model.majorLineStepperIndex },
                        set: { model.setMajorLineStepperIndex($0) }
                    ),
                    in: 0...15
                )
            }
        }
    }

    private var containerWidthRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Max width", bundle: .module)
                    .font(.callout)
                Spacer(minLength: 8)
                Group {
                    if let width = model.config.maxContainerWidth {
                        Text(verbatim: model.reading(width))
                    } else {
                        Text("Full", bundle: .module)
                    }
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            LayoutOptionStrip {
                ForEach(Self.containerPresets, id: \.id) { option in
                    let isSelected = model.config.maxContainerWidth == option.width
                    LayoutStripChoice(
                        isSelected: isSelected,
                        accessibilityLabel: option.width == nil ? localized("Full") : option.id
                    ) {
                        model.update {
                            $0.maxContainerWidth = option.width
                            $0.isEnabled = true
                        }
                    } label: {
                        if option.width == nil {
                            Text("Full", bundle: .module)
                        } else {
                            Text(verbatim: option.id)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var gridSpacingRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("Spacing", bundle: .module)
                    .font(.callout)
                Spacer(minLength: 8)
                Text(verbatim: model.reading(model.config.gridSpacing))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Stepper(
                    value: Binding(
                        get: { Int(model.config.gridSpacing) },
                        set: { value in model.update { $0.gridSpacing = CGFloat(value); $0.isEnabled = true } }
                    ),
                    in: 4...256,
                    step: 4
                ) {
                    Text("Spacing", bundle: .module)
                }
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel(Text("Spacing", bundle: .module))
            }
            LayoutOptionStrip {
                ForEach(Self.gridSpacingPresets, id: \.self) { step in
                    let isSelected = Int(model.config.gridSpacing) == Int(step)
                    LayoutStripChoice(
                        isSelected: isSelected,
                        accessibilityLabel: model.reading(step)
                    ) {
                        model.update {
                            $0.gridSpacing = step
                            $0.isEnabled = true
                        }
                    } label: {
                        Text(verbatim: "\(Int(step))")
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var appearanceSection: some View {
        let opacityPercent = Int((model.config.opacity * 100).rounded())
        let opacityReading = "\(opacityPercent)%"
        return GroupedPopoverCard {
            HStack(spacing: 8) {
                Text("Fit below menu bar and Dock", bundle: .module)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Toggle(isOn: Binding(
                    get: { model.config.respectsSafeArea },
                    set: { value in model.update { $0.respectsSafeArea = value } }
                )) {
                    Text("Fit below menu bar and Dock", bundle: .module)
                }
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(Text("Fit below menu bar and Dock", bundle: .module))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)

            rowDivider

            HStack(spacing: 8) {
                Text("Color", bundle: .module)
                    .font(.callout)
                Spacer(minLength: 8)
                HStack(spacing: 2) {
                    ForEach(Self.layoutColors, id: \.self) { swatch in
                        LayoutColorSwatch(
                            color: swatch,
                            isSelected: model.config.color == swatch
                        ) {
                            model.update { $0.color = swatch; $0.isEnabled = true }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            rowDivider

            HStack(spacing: 10) {
                Text("Opacity", bundle: .module)
                    .font(.callout)
                    .fixedSize()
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
                .accessibilityLabel(Text("Opacity", bundle: .module))
                .accessibilityValue(Text(verbatim: opacityReading))
                Text(verbatim: opacityReading)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private func stepperRow(
        title: Text,
        accessibilityTitle: String,
        valueText: Text,
        isMutedValue: Bool = false,
        value: Binding<Int>,
        in range: ClosedRange<Int>,
        step: Int = 1
    ) -> some View {
        HStack(spacing: 8) {
            title
                .font(.callout)
            Spacer(minLength: 8)
            valueText
                .font(.callout.monospacedDigit())
                .foregroundStyle(isMutedValue ? .tertiary : .secondary)
            Stepper(value: value, in: range, step: step) {
                title
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel(Text(verbatim: accessibilityTitle))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor).opacity(contrast == .increased ? 0.9 : 0.55))
            .frame(height: contrast == .increased ? 1 : 0.5)
            .padding(.leading, 12)
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        Self.localizedString(key, locale: locale)
    }

    fileprivate static func localizedString(_ key: String.LocalizationValue, locale: Locale) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }
}

/// Compact grouped section surface matching macOS grouped forms, without `Form`'s tall scroll container chrome.
private struct GroupedPopoverCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: Content

    var body: some View {
        let dark = colorScheme == .dark
        let fillOpacity: Double = dark ? 0.055 : 0.035
        let edgeOpacity: Double = contrast == .increased ? (dark ? 0.45 : 0.35) : (dark ? 0.11 : 0.08)
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .background(Color.primary.opacity(fillOpacity), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(edgeOpacity), lineWidth: contrast == .increased ? 1 : 0.5))
    }
}

/// Preset chip in the 2×3 preset grid: crisp neutral card surface with an unmistakable accent ring when active.
private struct LayoutPresetChip: View {
    let preset: LayoutPreset
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.locale) private var locale

    var body: some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let fill: Color = if isSelected {
            dark ? Color.white.opacity(increased ? 0.16 : 0.11) : Color(nsColor: .controlBackgroundColor)
        } else if isHovered {
            Color.primary.opacity(Theme.ChipFill.hover(dark: dark, contrast: increased))
        } else {
            Color.primary.opacity(dark ? 0.055 : 0.035)
        }
        let borderColor: Color = if isSelected {
            Color.accentColor.opacity(increased ? 1 : 0.85)
        } else {
            Color.primary.opacity(increased ? (dark ? 0.45 : 0.35) : (dark ? 0.11 : 0.09))
        }
        let localizedTitle = preset.title(locale: locale)
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: preset.symbolName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
                Text(preset.localizedKey, bundle: .module)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity)
            .frame(height: 27)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected ? 1.5 : (increased ? 1 : 0.5)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(verbatim: localizedTitle))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Recessed track holding compact selectable pills (container widths and grid spacings).
private struct LayoutOptionStrip<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ViewBuilder let content: Content

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        HStack(spacing: 2) {
            content
        }
        .padding(2)
        .background(Color.primary.opacity(dark ? 0.10 : 0.055), in: shape)
        .overlay(
            shape.strokeBorder(
                Color.primary.opacity(contrast == .increased ? (dark ? 0.35 : 0.28) : (dark ? 0.08 : 0.06)),
                lineWidth: contrast == .increased ? 1 : 0.5
            )
        )
    }
}

/// One pill inside `LayoutOptionStrip`: elevated surface + accent highlight when chosen, clearly readable even when inactive.
private struct LayoutStripChoice<Label: View>: View {
    let isSelected: Bool
    let accessibilityLabel: String
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let shape = RoundedRectangle(cornerRadius: 5.5, style: .continuous)
        let fill: Color = if isSelected {
            dark ? Color.white.opacity(increased ? 0.24 : 0.16) : Color(nsColor: .controlBackgroundColor)
        } else if isHovered {
            Color.primary.opacity(Theme.ChipFill.hover(dark: dark, contrast: increased))
        } else {
            .clear
        }
        let labelColor: Color = if isSelected {
            dark ? Color.primary : Color.accentColor
        } else {
            Color.primary.opacity(0.82)
        }
        Button(action: action) {
            label
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 2)
                .frame(maxWidth: .infinity)
                .frame(height: 22)
                .background(fill, in: shape)
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? Color.accentColor.opacity(increased ? 1 : (dark ? 0.85 : 0.60))
                            : Color.clear,
                        lineWidth: isSelected ? (increased ? 1.5 : 1) : 0
                    )
                )
                .shadow(color: isSelected && !dark ? Color.black.opacity(0.08) : .clear, radius: 1, x: 0, y: 0.5)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One color for the layout overlay: a 14 pt disc edged with the Capsule Swatch Edge (plus stronger contrast on dark inks
/// in Dark Mode) and ringed 2 pt outside by a 2 pt ring in label ink when chosen (DESIGN.md › Shapes).
private struct LayoutColorSwatch: View {
    let color: RGBA
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let isDarkInk = color.red < 0.18 && color.green < 0.18 && color.blue < 0.18
        let edgeColor: Color = if dark {
            Color.white.opacity(increased ? 0.65 : (isDarkInk ? 0.48 : 0.32))
        } else {
            Color.black.opacity(increased ? 0.42 : 0.18)
        }
        let edgeWidth: CGFloat = (increased || (dark && isDarkInk)) ? 1 : 0.5
        let name = StyleCapsule.colorName(color)
        Button(action: action) {
            ZStack {
                if isHovered && !isSelected {
                    Circle()
                        .fill(Color.primary.opacity(Theme.ChipFill.hover(dark: dark, contrast: increased)))
                        .frame(width: 24, height: 24)
                }
                Circle()
                    .fill(Color(cgColor: color.cgColor))
                    .frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(edgeColor, lineWidth: edgeWidth))
                    .overlay(
                        Circle()
                            .strokeBorder(Color(nsColor: .labelColor), lineWidth: 2)
                            .padding(-4)
                            .opacity(isSelected ? 1 : 0)
                    )
            }
            .frame(width: 24, height: 24)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(Text(verbatim: name))
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Full-width native `NSSegmentedControl` using `.fillProportionally` so short localized labels (e.g. Chinese) span
/// edge-to-edge without an empty trailing gap and longer localized labels (e.g. French/Spanish) do not clip.
private struct LayoutModeSegmentedControl: NSViewRepresentable {
    @Binding var selection: LayoutOverlayConfig.Kind
    let labels: [(LayoutOverlayConfig.Kind, String)]
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection, kinds: labels.map(\.0))
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: labels.map(\.1),
            trackingMode: .selectOne,
            target: context.coordinator,
            action: #selector(Coordinator.changed(_:))
        )
        control.segmentDistribution = .fillProportionally
        control.controlSize = .regular
        control.setAccessibilityLabel(accessibilityLabel)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        sync(control)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.kinds = labels.map(\.0)
        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
        }
        for (index, (_, title)) in labels.enumerated() where control.label(forSegment: index) != title {
            control.setLabel(title, forSegment: index)
        }
        control.setAccessibilityLabel(accessibilityLabel)
        sync(control)
    }

    private func sync(_ control: NSSegmentedControl) {
        if let index = labels.firstIndex(where: { $0.0 == selection }), control.selectedSegment != index {
            control.selectedSegment = index
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<LayoutOverlayConfig.Kind>
        var kinds: [LayoutOverlayConfig.Kind]

        init(selection: Binding<LayoutOverlayConfig.Kind>, kinds: [LayoutOverlayConfig.Kind]) {
            self.selection = selection
            self.kinds = kinds
        }

        @objc func changed(_ sender: NSSegmentedControl) {
            let index = sender.selectedSegment
            guard kinds.indices.contains(index) else { return }
            selection.wrappedValue = kinds[index]
        }
    }
}

extension LayoutPreset {
    var title: String {
        title(locale: .current)
    }

    var localizedKey: LocalizedStringKey {
        switch self {
        case .grid8pt: "8 pt Grid"
        case .columns12Web1280: "12-Col (1280)"
        case .columns12Full: "12-Col Full"
        case .columns4Mobile390: "4-Col (390)"
        case .ruleOfThirds: "Rule of Thirds"
        case .baseline8pt: "8 pt Baseline"
        }
    }

    func title(locale: Locale) -> String {
        switch self {
        case .grid8pt: ScreenGuidesLayoutPopoverView.localizedString("8 pt Grid", locale: locale)
        case .columns12Web1280: ScreenGuidesLayoutPopoverView.localizedString("12-Col (1280)", locale: locale)
        case .columns12Full: ScreenGuidesLayoutPopoverView.localizedString("12-Col Full", locale: locale)
        case .columns4Mobile390: ScreenGuidesLayoutPopoverView.localizedString("4-Col (390)", locale: locale)
        case .ruleOfThirds: ScreenGuidesLayoutPopoverView.localizedString("Rule of Thirds", locale: locale)
        case .baseline8pt: ScreenGuidesLayoutPopoverView.localizedString("8 pt Baseline", locale: locale)
        }
    }

    var symbolName: String {
        switch self {
        case .grid8pt: "grid"
        case .columns12Web1280: "rectangle.split.3x1"
        case .columns12Full: "display"
        case .columns4Mobile390: "iphone"
        case .ruleOfThirds: "squareshape.split.3x3"
        case .baseline8pt: "line.3.horizontal"
        }
    }
}
