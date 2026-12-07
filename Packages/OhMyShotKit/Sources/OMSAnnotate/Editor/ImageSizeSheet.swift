import AppKit
import OMSDesign
import SwiftUI

/// What the Image Size sheet shows and changes: the size asked for, measured against the canvas as it is now.
@MainActor
@Observable
final class ImageSizeModel {
    var sizing: ImageSizing
    /// Whether a picture can be this size; false past what can be drawn and kept.
    private(set) var allowed = true
    /// Whether the active text field currently holds a valid positive number.
    private(set) var hasValidInput = true
    var widthText: String
    var heightText: String
    var scaleText: String
    @ObservationIgnored private let document: AnnotationDocument

    init(document: AnnotationDocument) {
        self.document = document
        let initial = ImageSizing(current: document.canvas.standardized.size)
        sizing = initial
        widthText = "\(initial.width)"
        heightText = "\(initial.height)"
        scaleText = ImageSizing.formatPercent(initial.percent)
    }

    /// Whether the capture is Retina (2× or higher), where 50% scales down to 1×.
    var isRetina: Bool { document.scale >= 2 }

    /// The size can be asked for: it is a valid change, and a picture can have it.
    var canResize: Bool { sizing.changesSize && allowed && hasValidInput }

    func setWidth(_ value: Int) {
        sizing.setWidth(value)
        hasValidInput = true
        refresh()
        syncAllText()
    }

    func setHeight(_ value: Int) {
        sizing.setHeight(value)
        hasValidInput = true
        refresh()
        syncAllText()
    }

    func setPercent(_ value: Double) {
        sizing.setPercent(value)
        hasValidInput = true
        let factor = value / 100
        let rawWidth = (Double(sizing.current.width) * factor).rounded()
        let rawHeight = (Double(sizing.current.height) * factor).rounded()
        allowed = rawWidth.isFinite && rawHeight.isFinite
            && rawWidth <= Double(AnnotationDocument.maxPictureSide)
            && rawHeight <= Double(AnnotationDocument.maxPictureSide)
            && document.allowsCanvas(of: sizing.size)
        syncAllText()
    }

    func setKeepsProportions(_ value: Bool) {
        sizing.keepsProportions = value
        // Turned on, the height follows the width it is set against.
        if value {
            let rawHeight = (Double(sizing.width) * Double(sizing.current.height) / Double(sizing.current.width)).rounded()
            sizing.setWidth(sizing.width)
            hasValidInput = true
            allowed = rawHeight <= Double(AnnotationDocument.maxPictureSide) && document.allowsCanvas(of: sizing.size)
        } else {
            hasValidInput = true
            refresh()
        }
        syncAllText()
    }

    /// Parses Width as the user types, updating Height, Scale, and `canResize` live.
    func updateWidthText(_ text: String) {
        widthText = text
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), value > 0 else {
            hasValidInput = false
            allowed = true
            return
        }
        sizing.setWidth(value)
        hasValidInput = true
        let rawHeight = sizing.keepsProportions
            ? (Double(value) * Double(sizing.current.height) / Double(sizing.current.width)).rounded()
            : Double(sizing.height)
        allowed = value <= AnnotationDocument.maxPictureSide
            && rawHeight <= Double(AnnotationDocument.maxPictureSide)
            && document.allowsCanvas(of: sizing.size)
        heightText = "\(sizing.height)"
        scaleText = ImageSizing.formatPercent(sizing.percent)
    }

    /// Parses Height as the user types, updating Width, Scale, and `canResize` live.
    func updateHeightText(_ text: String) {
        heightText = text
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let value = Int(trimmed), value > 0 else {
            hasValidInput = false
            allowed = true
            return
        }
        sizing.setHeight(value)
        hasValidInput = true
        let rawWidth = sizing.keepsProportions
            ? (Double(value) * Double(sizing.current.width) / Double(sizing.current.height)).rounded()
            : Double(sizing.width)
        allowed = value <= AnnotationDocument.maxPictureSide
            && rawWidth <= Double(AnnotationDocument.maxPictureSide)
            && document.allowsCanvas(of: sizing.size)
        widthText = "\(sizing.width)"
        scaleText = ImageSizing.formatPercent(sizing.percent)
    }

    /// Parses Scale percentage as the user types, updating Width, Height, and `canResize` live.
    func updateScaleText(_ text: String) {
        scaleText = text
        guard let value = Self.parsePositiveDecimal(text) else {
            hasValidInput = false
            allowed = true
            return
        }
        sizing.setPercent(value)
        hasValidInput = true
        let factor = value / 100
        let rawWidth = (Double(sizing.current.width) * factor).rounded()
        let rawHeight = (Double(sizing.current.height) * factor).rounded()
        allowed = rawWidth.isFinite && rawHeight.isFinite
            && rawWidth <= Double(AnnotationDocument.maxPictureSide)
            && rawHeight <= Double(AnnotationDocument.maxPictureSide)
            && document.allowsCanvas(of: sizing.size)
        widthText = "\(sizing.width)"
        heightText = "\(sizing.height)"
    }

    private func syncAllText() {
        widthText = "\(sizing.width)"
        heightText = "\(sizing.height)"
        scaleText = ImageSizing.formatPercent(sizing.percent)
    }

    private func refresh() {
        allowed = document.allowsCanvas(of: sizing.size)
    }

    private static func parsePositiveDecimal(_ text: String) -> Double? {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("%") { trimmed.removeLast() }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let value = Double(trimmed), value.isFinite, value > 0 { return value }
        if let decimal = Locale.current.decimalSeparator, decimal != "." {
            let normalized = trimmed.replacingOccurrences(of: decimal, with: ".")
            if let value = Double(normalized), value.isFinite, value > 0 { return value }
        }
        return nil
    }
}

/// Image Size…: a sheet on the editor with quick scale presets, width and height in pixels, or a percent of the size now.
struct ImageSizeView: View {
    @Bindable var model: ImageSizeModel
    var resize: () -> Void
    var cancel: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent {
                        HStack(spacing: 6) {
                            presetChip(model.isRetina ? localized("50% (1×)") : "50%", percent: 50)
                            presetChip("75%", percent: 75)
                            presetChip("200%", percent: 200)
                        }
                    } label: {
                        Text("Presets", bundle: .module)
                    }
                    field(
                        Text("Width", bundle: .module),
                        unit: Text("px", bundle: .module),
                        text: Binding(get: { model.widthText }, set: { model.updateWidthText($0) })
                    )
                    field(
                        Text("Height", bundle: .module),
                        unit: Text("px", bundle: .module),
                        text: Binding(get: { model.heightText }, set: { model.updateHeightText($0) })
                    )
                    field(
                        Text("Scale", bundle: .module),
                        unit: Text("%", bundle: .module),
                        text: Binding(get: { model.scaleText }, set: { model.updateScaleText($0) })
                    )
                    Toggle(isOn: Binding(get: { model.sizing.keepsProportions }, set: { model.setKeepsProportions($0) })) {
                        Text("Keep proportions", bundle: .module)
                    }
                } footer: {
                    Group {
                        if !model.allowed {
                            Text("A picture can’t be this large.", bundle: .module)
                                .foregroundStyle(.red)
                        } else if !model.hasValidInput {
                            Text("Enter a positive number.", bundle: .module)
                        } else {
                            Text("Now \(Int(model.sizing.current.width)) × \(Int(model.sizing.current.height)) px. The marks scale with the picture.", bundle: .module)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .onSubmit { if model.canResize { resize() } }
            HStack {
                Spacer()
                Button(role: .cancel, action: cancel) {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
                Button(action: resize) {
                    Text("Resize", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canResize)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 368)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func presetChip(_ title: String, percent: Double) -> some View {
        let selected = model.hasValidInput && abs(model.sizing.percent - percent) < 0.01
        return ImageSizePresetChip(title: title, isSelected: selected) {
            model.setPercent(percent)
        }
    }

    private func field(_ name: Text, unit: Text, text: Binding<String>) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                TextField(text: text) {
                    name
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 90)
                unit
                    .foregroundStyle(.secondary)
                    .frame(width: 22, alignment: .leading)
            }
        } label: {
            name
        }
    }

    private func localized(_ key: String.LocalizationValue) -> String {
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }
}

/// Selectable scale preset pill for Image Size… with an unmistakable active ring in Light, Dark, and Increase Contrast.
private struct ImageSizePresetChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let increased = contrast == .increased
        let fill: Color = if isSelected {
            dark ? Color.white.opacity(increased ? 0.24 : 0.16) : Color(nsColor: .controlBackgroundColor)
        } else if isHovered {
            Color.primary.opacity(Theme.ChipFill.hover(dark: dark, contrast: increased))
        } else {
            Color.primary.opacity(dark ? 0.08 : 0.055)
        }
        let borderColor: Color = if isSelected {
            Color.accentColor.opacity(increased ? 1 : (dark ? 0.85 : 0.70))
        } else {
            Color.primary.opacity(increased ? (dark ? 0.45 : 0.35) : (dark ? 0.12 : 0.09))
        }
        let labelColor: Color = if isSelected {
            dark ? Color.primary : Color.accentColor
        } else {
            Color.primary
        }
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(labelColor)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(borderColor, lineWidth: isSelected ? 1.25 : (increased ? 1 : 0.5)))
                .shadow(color: isSelected && !dark ? Color.black.opacity(0.08) : .clear, radius: 1, x: 0, y: 0.5)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
