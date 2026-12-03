import CoreGraphics
import Foundation

/// A user-created capture shortcut with its own capture mode and per-shortcut overrides.
///
/// Any optional override left as `nil` inherits the corresponding global preference in `SettingsStore`, so global
/// settings act as defaults while each custom shortcut can diverge for a specific workflow (such as capturing an
/// area with the pointer shown, locking an aspect ratio or fixed pixel size, or exporting as JPEG).
public struct CustomCaptureShortcut: Identifiable, Codable, Equatable, Hashable, Sendable {
    public static let shortcutNamePrefix = "customCapture_"

    public enum Mode: String, Codable, CaseIterable, Hashable, Sendable {
        case area
        case fullscreen
        case window
        case previousArea
        case scrolling
        case allInOne
        case selfTimer

        public var title: String {
            switch self {
            case .area: String(localized: "Capture Area", bundle: .module)
            case .fullscreen: String(localized: "Capture Fullscreen", bundle: .module)
            case .window: String(localized: "Capture Window", bundle: .module)
            case .previousArea: String(localized: "Capture Previous Area", bundle: .module)
            case .scrolling: String(localized: "Scrolling Capture", bundle: .module)
            case .allInOne: String(localized: "All-In-One", bundle: .module)
            case .selfTimer: String(localized: "Self-Timer", bundle: .module)
            }
        }

        public var symbolName: String {
            switch self {
            case .area: "rectangle.dashed"
            case .fullscreen: "display"
            case .window: "macwindow"
            case .previousArea: "rectangle.dashed.badge.record"
            case .scrolling: "arrow.up.and.down.text.horizontal"
            case .allInOne: "camera.viewfinder"
            case .selfTimer: "timer"
            }
        }

        public var supportsSelection: Bool {
            switch self {
            case .area, .allInOne, .scrolling, .selfTimer: true
            case .fullscreen, .window, .previousArea: false
            }
        }

        public var supportsFreeze: Bool {
            switch self {
            case .area, .allInOne, .selfTimer: true
            case .fullscreen, .window, .previousArea, .scrolling: false
            }
        }

        public var supportsPointer: Bool {
            self != .scrolling
        }

        public var supportsLoupe: Bool {
            switch self {
            case .area, .allInOne, .selfTimer: true
            case .fullscreen, .window, .previousArea, .scrolling: false
            }
        }

        public var supportsTextSnap: Bool {
            switch self {
            case .area, .allInOne, .selfTimer: true
            case .fullscreen, .window, .previousArea, .scrolling: false
            }
        }

        public var supportsDesktopIconHide: Bool {
            switch self {
            case .area, .fullscreen, .previousArea, .allInOne, .selfTimer: true
            case .window, .scrolling: false
            }
        }

        public var supportsWindowOptions: Bool {
            switch self {
            case .window, .area, .allInOne, .selfTimer: true
            case .fullscreen, .previousArea, .scrolling: false
            }
        }

        public var supportsInPlaceAnnotation: Bool {
            self == .area
        }

        public var supportsBackground: Bool {
            self != .scrolling
        }

        public var opensOverlay: Bool {
            switch self {
            case .area, .window, .scrolling, .allInOne, .selfTimer: true
            case .fullscreen, .previousArea: false
            }
        }

        public func keepsLauncherOpen(annotate: AnnotateMode) -> Bool {
            self == .area && annotate != .inPlace
        }
    }

    public enum AnnotateMode: String, Codable, CaseIterable, Hashable, Sendable {
        case none
        case editor
        case inPlace

        public var title: String {
            switch self {
            case .none: String(localized: "Off", bundle: .module)
            case .editor: String(localized: "Open in Editor", bundle: .module)
            case .inPlace: String(localized: "Mark Up in Place", bundle: .module)
            }
        }
    }

    public enum SelectionStyle: Codable, Equatable, Hashable, Sendable {
        case free
        case aspectRatio(width: Double, height: Double)
        case fixedSize(width: Int, height: Int)

        public static let fixedSizeRange = 16...16384
        public static let aspectRatioRange: ClosedRange<Double> = 0.01...100

        public var aspectRatio: AspectRatio? {
            guard case .aspectRatio(let width, let height) = self,
                  Self.aspectRatioRange.contains(width),
                  Self.aspectRatioRange.contains(height)
            else { return nil }
            return AspectRatio(width: width, height: height)
        }

        public var fixedPixelSize: CGSize? {
            guard case .fixedSize(let width, let height) = self else { return nil }
            let clampedWidth = min(max(width, Self.fixedSizeRange.lowerBound), Self.fixedSizeRange.upperBound)
            let clampedHeight = min(max(height, Self.fixedSizeRange.lowerBound), Self.fixedSizeRange.upperBound)
            return CGSize(width: clampedWidth, height: clampedHeight)
        }

        public var summaryLabel: String? {
            switch self {
            case .free:
                nil
            case .aspectRatio:
                aspectRatio?.label
            case .fixedSize(let width, let height):
                "\(min(max(width, Self.fixedSizeRange.lowerBound), Self.fixedSizeRange.upperBound)) × \(min(max(height, Self.fixedSizeRange.lowerBound), Self.fixedSizeRange.upperBound)) px"
            }
        }
    }

    public enum BackgroundOverride: Codable, Equatable, Hashable, Sendable {
        case none
        case preset(UUID)
    }

    /// Independent after-capture action overrides. `nil` inherits the global default.
    public struct AfterCaptureOverrides: Codable, Equatable, Hashable, Sendable {
        public var copy: Bool?
        public var save: Bool?
        public var showQuickAccess: Bool?
        public var upload: Bool?
        public var pin: Bool = false
        public var annotate: AnnotateMode = .none

        public init() {}

        public var hasOverrides: Bool {
            copy != nil || save != nil || showQuickAccess != nil || upload != nil || pin || annotate != .none
        }

        public var suppressesStandardDefaults: Bool {
            pin || annotate != .none
        }
    }

    /// Capture-time behavior overrides. `nil` inherits the global default.
    public struct CaptureOverrides: Codable, Equatable, Hashable, Sendable {
        public var freezeScreen: Bool?
        public var showsPointer: Bool?
        public var selection: SelectionStyle = .free
        public var loupeStyle: CaptureLoupeStyle?
        public var loupeSize: CaptureLoupeSize?
        public var snapSelectionToText: Bool?
        public var hidesDesktopIcons: Bool?
        public var selfTimerDelay: Int?
        public var windowShadow: Bool?
        public var windowBackground: WindowBackground?

        public init() {}

        public var hasOverrides: Bool {
            freezeScreen != nil || showsPointer != nil || selection != .free || loupeStyle != nil
                || loupeSize != nil || snapSelectionToText != nil || hidesDesktopIcons != nil
                || selfTimerDelay != nil || windowShadow != nil || windowBackground != nil
        }
    }

    /// Export and formatting overrides. `nil` inherits the global default.
    public struct OutputOverrides: Codable, Equatable, Hashable, Sendable {
        public var format: ImageExporter.Format?
        public var quality: Double?
        public var retinaAtOneX: Bool?
        public var convertsToSRGB: Bool?
        public var addsBorder: Bool?
        public var addsWatermark: Bool?
        public var background: BackgroundOverride?
        public var clipboardFormat: ClipboardFormat?

        public init() {}

        public var hasOverrides: Bool {
            format != nil || quality != nil || retinaAtOneX != nil || convertsToSRGB != nil
                || addsBorder != nil || addsWatermark != nil || background != nil || clipboardFormat != nil
        }
    }

    public var id: UUID
    public var name: String
    public var mode: Mode
    public var afterCapture: AfterCaptureOverrides
    public var capture: CaptureOverrides
    public var output: OutputOverrides

    public init(id: UUID = UUID(), name: String = "", mode: Mode = .area) {
        self.id = id
        self.name = name
        self.mode = mode
        self.afterCapture = AfterCaptureOverrides()
        self.capture = CaptureOverrides()
        self.output = OutputOverrides()
    }

    /// Raw value used with `KeyboardShortcuts.Name`. Contains no dots.
    public var shortcutNameRawValue: String {
        Self.shortcutNameRawValue(for: id)
    }

    public static func shortcutNameRawValue(for id: UUID) -> String {
        "\(shortcutNamePrefix)\(id.uuidString)"
    }

    public static func customID(fromShortcutName rawValue: String) -> UUID? {
        guard rawValue.hasPrefix(shortcutNamePrefix) else { return nil }
        return UUID(uuidString: String(rawValue.dropFirst(shortcutNamePrefix.count)))
    }

    /// User-entered name, falling back to a generated title when blank.
    public var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? suggestedTitle : trimmed
    }

    /// Suggested title derived from the capture mode and its primary override.
    public var suggestedTitle: String {
        let overrides = overrideTags(limit: 2)
        // Through the catalog, so each language has its own brackets and comma.
        switch overrides.count {
        case 0: return mode.title
        case 1: return String(localized: "\(mode.title) (\(overrides[0]))", bundle: .module)
        default: return String(localized: "\(mode.title) (\(overrides[0]), \(overrides[1]))", bundle: .module)
        }
    }

    public var hasOverrides: Bool {
        afterCapture.hasOverrides || capture.hasOverrides || output.hasOverrides
    }

    /// Resets all overrides while preserving identity, name, and capture mode.
    public mutating func resetOverrides() {
        afterCapture = AfterCaptureOverrides()
        capture = CaptureOverrides()
        output = OutputOverrides()
    }

    /// Strips overrides that do not apply to the current mode so saved shortcuts stay tidy.
    public mutating func pruneInapplicableOverrides() {
        pruneAfterCaptureOverrides()
        pruneCaptureOverrides()
        pruneOutputOverrides()
    }

    private mutating func pruneAfterCaptureOverrides() {
        if afterCapture.annotate == .inPlace {
            afterCapture = AfterCaptureOverrides()
            afterCapture.annotate = mode.supportsInPlaceAnnotation ? .inPlace : .editor
        }
    }

    private mutating func pruneCaptureOverrides() {
        pruneOverlayOverrides()
        pruneEnvironmentOverrides()
    }

    private mutating func pruneOverlayOverrides() {
        if !mode.supportsSelection { capture.selection = .free }
        if !mode.supportsFreeze || afterCapture.annotate == .inPlace { capture.freezeScreen = nil }
        if !mode.supportsPointer { capture.showsPointer = nil }
        pruneLoupeOverrides()
    }

    private mutating func pruneEnvironmentOverrides() {
        if !mode.supportsTextSnap { capture.snapSelectionToText = nil }
        if !mode.supportsDesktopIconHide { capture.hidesDesktopIcons = nil }
        if mode != .selfTimer { capture.selfTimerDelay = nil }
        if !mode.supportsWindowOptions {
            capture.windowShadow = nil
            capture.windowBackground = nil
        }
    }

    private mutating func pruneLoupeOverrides() {
        if !mode.supportsLoupe {
            capture.loupeStyle = nil
            capture.loupeSize = nil
        } else if capture.loupeStyle == .magnified {
            capture.loupeSize = nil
        }
    }

    private mutating func pruneOutputOverrides() {
        if !mode.supportsBackground { output.background = nil }
        if output.format == .png { output.quality = nil }
        if let quality = output.quality {
            output.quality = min(max(quality, ScreenshotOutput.qualities.lowerBound), ScreenshotOutput.qualities.upperBound)
        }
    }

    /// Concise localized summary parts shown under the shortcut's name in Settings.
    public func summaryItems(backgroundName: (UUID) -> String? = { _ in nil }) -> [String] {
        var items = [mode.title]
        items.append(contentsOf: overrideTags(backgroundName: backgroundName))
        return items
    }

    private func overrideTags(limit: Int? = nil, backgroundName: (UUID) -> String? = { _ in nil }) -> [String] {
        var tags: [String] = []
        appendAfterCaptureTags(to: &tags)
        appendCaptureBehaviorTags(to: &tags)
        appendOutputTags(to: &tags, backgroundName: backgroundName)
        if let limit, tags.count > limit {
            return Array(tags.prefix(limit))
        }
        return tags
    }

    private func appendAfterCaptureTags(to tags: inout [String]) {
        appendAnnotateTag(to: &tags)
        guard afterCapture.annotate != .inPlace else { return }
        if afterCapture.pin { tags.append(String(localized: "Pin", bundle: .module)) }
        Self.appendBoolTag(afterCapture.copy, on: String(localized: "Copy", bundle: .module), off: String(localized: "No Copy", bundle: .module), to: &tags)
        Self.appendBoolTag(afterCapture.save, on: String(localized: "Save", bundle: .module), off: String(localized: "No Save", bundle: .module), to: &tags)
        Self.appendBoolTag(afterCapture.showQuickAccess, on: String(localized: "Quick Access", bundle: .module), off: String(localized: "No Quick Access", bundle: .module), to: &tags)
        Self.appendBoolTag(afterCapture.upload, on: String(localized: "Upload", bundle: .module), off: String(localized: "No Upload", bundle: .module), to: &tags)
    }

    private func appendAnnotateTag(to tags: inout [String]) {
        switch afterCapture.annotate {
        case .none: break
        case .editor: tags.append(String(localized: "Annotate", bundle: .module))
        case .inPlace: tags.append(String(localized: "Annotate in Place", bundle: .module))
        }
    }

    private func appendCaptureBehaviorTags(to tags: inout [String]) {
        if mode.supportsPointer {
            Self.appendBoolTag(capture.showsPointer, on: String(localized: "Show Pointer", bundle: .module), off: String(localized: "Hide Pointer", bundle: .module), to: &tags)
        }
        if mode.supportsFreeze, afterCapture.annotate != .inPlace {
            Self.appendBoolTag(capture.freezeScreen, on: String(localized: "Freeze", bundle: .module), off: String(localized: "Live Screen", bundle: .module), to: &tags)
        }
        if mode.supportsSelection, let selectionLabel = capture.selection.summaryLabel {
            tags.append(selectionLabel)
        }
        if mode.supportsLoupe, let loupe = capture.loupeStyle {
            tags.append(loupe.title)
        }
        if mode == .selfTimer, let delay = capture.selfTimerDelay {
            tags.append(String(localized: "\(delay)s", bundle: .module))
        }
        if mode.supportsWindowOptions {
            Self.appendBoolTag(capture.windowShadow, on: String(localized: "Window Shadow", bundle: .module), off: String(localized: "No Shadow", bundle: .module), to: &tags)
        }
    }

    private func appendOutputTags(to tags: inout [String], backgroundName: (UUID) -> String?) {
        if let format = output.format { tags.append(format.title) }
        Self.appendBoolTag(output.retinaAtOneX, on: String(localized: "1×", bundle: .module), off: String(localized: "Retina", bundle: .module), to: &tags)
        if output.convertsToSRGB == true { tags.append(String(localized: "sRGB", bundle: .module)) }
        if output.addsBorder == true { tags.append(String(localized: "1 px Border", bundle: .module)) }
        Self.appendBoolTag(output.addsWatermark, on: String(localized: "Watermark", bundle: .module), off: String(localized: "No Watermark", bundle: .module), to: &tags)
        appendBackgroundTag(to: &tags, backgroundName: backgroundName)
    }

    private func appendBackgroundTag(to tags: inout [String], backgroundName: (UUID) -> String?) {
        guard mode.supportsBackground, let background = output.background else { return }
        switch background {
        case .none: tags.append(String(localized: "No Background", bundle: .module))
        case .preset(let id):
            tags.append(backgroundName(id) ?? String(localized: "Background Preset", bundle: .module))
        }
    }

    private static func appendBoolTag(_ value: Bool?, on: String, off: String, to tags: inout [String]) {
        guard let value else { return }
        tags.append(value ? on : off)
    }
}
