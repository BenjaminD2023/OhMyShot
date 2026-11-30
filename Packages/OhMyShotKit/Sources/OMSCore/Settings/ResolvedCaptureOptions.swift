import Foundation

/// Concrete capture and export behavior for a single capture run, resolved by applying a
/// `CustomCaptureShortcut`'s overrides over `SettingsStore`'s global defaults.
public struct ResolvedCaptureOptions: Equatable, Sendable {
    public var copies: Bool
    public var saves: Bool
    public var showsQuickAccess: Bool
    public var uploads: Bool
    /// Whether uploading was explicitly requested on the shortcut (so missing destinations warn the user).
    public var explicitlyUploads: Bool
    public var pins: Bool
    public var annotate: CustomCaptureShortcut.AnnotateMode

    public var freezesScreen: Bool
    public var showsPointer: Bool
    public var selection: CustomCaptureShortcut.SelectionStyle
    public var loupeStyle: CaptureLoupeStyle
    public var loupeSize: CaptureLoupeSize
    public var snapSelectionToText: Bool
    public var hidesDesktopIcons: Bool
    public var selfTimerDelay: Int
    public var windowShadow: Bool
    public var windowBackground: WindowBackground

    public var output: ScreenshotOutput
    /// `nil` inherits the global automatic background preset; `.none` disables it; `.preset(id)` selects one.
    public var background: CustomCaptureShortcut.BackgroundOverride?
    public var clipboardFormat: ClipboardFormat

    /// Whether a HEIC capture should request extended dynamic range from ScreenCaptureKit.
    public var wantsHDR: Bool {
        output.format == .heic && !output.convertsToSRGB
    }

    @MainActor
    public init(settings: SettingsStore) {
        copies = settings.copyAfterCapture
        saves = settings.saveAfterCapture
        showsQuickAccess = settings.showQuickAccess
        uploads = settings.uploadAfterCapture
        explicitlyUploads = false
        pins = false
        annotate = .none
        freezesScreen = settings.freezeScreen
        showsPointer = settings.screenshotShowsCursor
        selection = .free
        loupeStyle = settings.captureLoupeStyle
        loupeSize = settings.captureLoupeSize
        snapSelectionToText = settings.snapSelectionToText
        hidesDesktopIcons = settings.hidesDesktopIconsWhileCapturing
        selfTimerDelay = settings.selfTimerDelay
        windowShadow = settings.windowShadow
        windowBackground = settings.windowBackground
        output = settings.screenshotOutput
        background = nil
        clipboardFormat = settings.clipboardFormat
    }

    @MainActor
    public init(shortcut: CustomCaptureShortcut, settings: SettingsStore, hasUploadDestination: Bool = true) {
        var shortcut = shortcut
        shortcut.pruneInapplicableOverrides()
        let suppressesDefaults = shortcut.afterCapture.suppressesStandardDefaults
        let defaultSave = suppressesDefaults ? false : settings.saveAfterCapture
        let defaultQuickAccess = suppressesDefaults ? false : settings.showQuickAccess
        let defaultUpload = suppressesDefaults ? false : settings.uploadAfterCapture
        let defaultCopy = suppressesDefaults ? false : settings.copyAfterCapture

        let resolvedUploads = hasUploadDestination && (shortcut.afterCapture.upload ?? defaultUpload)
        let resolvedCopies: Bool = if let explicitCopy = shortcut.afterCapture.copy {
            explicitCopy
        } else if resolvedUploads, settings.copyLinkAfterUpload {
            false
        } else {
            defaultCopy
        }

        copies = resolvedCopies
        saves = shortcut.afterCapture.save ?? defaultSave
        showsQuickAccess = shortcut.afterCapture.showQuickAccess ?? defaultQuickAccess
        uploads = resolvedUploads
        explicitlyUploads = shortcut.afterCapture.upload == true
        pins = shortcut.afterCapture.pin
        annotate = shortcut.afterCapture.annotate

        freezesScreen = shortcut.mode.supportsFreeze
            ? (shortcut.capture.freezeScreen ?? settings.freezeScreen)
            : settings.freezeScreen
        showsPointer = shortcut.mode.supportsPointer
            ? (shortcut.capture.showsPointer ?? settings.screenshotShowsCursor)
            : false
        selection = shortcut.mode.supportsSelection ? shortcut.capture.selection : .free
        loupeStyle = shortcut.capture.loupeStyle ?? settings.captureLoupeStyle
        loupeSize = shortcut.capture.loupeSize ?? settings.captureLoupeSize
        snapSelectionToText = shortcut.capture.snapSelectionToText ?? settings.snapSelectionToText
        hidesDesktopIcons = shortcut.mode.supportsDesktopIconHide
            ? (shortcut.capture.hidesDesktopIcons ?? settings.hidesDesktopIconsWhileCapturing)
            : false
        let delay = shortcut.capture.selfTimerDelay ?? settings.selfTimerDelay
        selfTimerDelay = SettingsStore.selfTimerDelays.contains(delay) ? delay : settings.selfTimerDelay
        windowShadow = shortcut.capture.windowShadow ?? settings.windowShadow
        windowBackground = shortcut.capture.windowBackground ?? settings.windowBackground

        output = Self.resolveOutput(shortcut.output, settings: settings)
        background = shortcut.mode.supportsBackground
            ? shortcut.output.background
            : CustomCaptureShortcut.BackgroundOverride.none
        clipboardFormat = shortcut.output.clipboardFormat ?? settings.clipboardFormat
    }

    @MainActor
    public static func resolve(
        shortcut: CustomCaptureShortcut, settings: SettingsStore, hasUploadDestination: Bool = true
    ) -> Self {
        Self(shortcut: shortcut, settings: settings, hasUploadDestination: hasUploadDestination)
    }

    @MainActor
    private static func resolveOutput(
        _ overrides: CustomCaptureShortcut.OutputOverrides,
        settings: SettingsStore
    ) -> ScreenshotOutput {
        let format = overrides.format ?? settings.screenshotFormat
        let quality = overrides.quality ?? settings.screenshotQuality
        let retinaAtOneX = overrides.retinaAtOneX ?? settings.savesRetinaAtOneX
        let convertsToSRGB = overrides.convertsToSRGB ?? settings.convertsToSRGB
        let addsBorder = overrides.addsBorder ?? settings.addsBorder
        let wantsWatermark = overrides.addsWatermark ?? settings.addsWatermark
        let watermark: Watermark? = wantsWatermark
            ? Watermark(
                text: settings.watermarkText,
                tone: settings.watermarkTone,
                opacity: settings.watermarkOpacity,
                size: settings.watermarkSize
            )
            : nil
        return ScreenshotOutput(
            format: format,
            quality: quality,
            retinaAtOneX: retinaAtOneX,
            convertsToSRGB: convertsToSRGB,
            addsBorder: addsBorder,
            watermark: watermark
        )
    }
}

extension CustomCaptureShortcut {
    @MainActor
    public func resolved(with settings: SettingsStore, hasUploadDestination: Bool = true) -> ResolvedCaptureOptions {
        .resolve(shortcut: self, settings: settings, hasUploadDestination: hasUploadDestination)
    }
}
