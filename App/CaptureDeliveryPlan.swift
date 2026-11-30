import Foundation
import OMSCore

/// Resolved after-capture delivery flags and output profile for a single capture.
struct CaptureDeliveryPlan {
    struct Request {
        let followUp: CaptureFollowUp
        let copiesToClipboard: Bool
        let copy: CaptureCoordinator.Copy
        let savesCopy: Bool
        let showsCard: Bool
    }

    let copies: Bool
    let saves: Bool
    let uploads: Bool
    let opensEditor: Bool
    let pins: Bool
    let carded: Bool
    let showsQuickAccessOverride: Bool?
    let profile: ScreenshotFiles.OutputProfile
    let hasCustomProfile: Bool

    static func resolve(
        _ request: Request,
        settings: SettingsStore,
        defaultProfile: ScreenshotFiles.OutputProfile
    ) -> CaptureDeliveryPlan {
        if let options = request.followUp.options, request.followUp.action == nil, options.annotate != .inPlace {
            return resolveCustom(request, options: options)
        }
        return resolveStandard(request, settings: settings, defaultProfile: defaultProfile)
    }

    private static func resolveCustom(_ request: Request, options: ResolvedCaptureOptions) -> CaptureDeliveryPlan {
        let profile = ScreenshotFiles.OutputProfile(output: options.output, clipboardFormat: options.clipboardFormat)
        let copies = request.copiesToClipboard && (request.copy == .always || (request.copy == .asSet && options.copies))
        return CaptureDeliveryPlan(
            copies: copies,
            saves: request.savesCopy || options.saves,
            uploads: options.uploads,
            opensEditor: options.annotate == .editor,
            pins: options.pins,
            carded: request.showsCard && options.showsQuickAccess,
            showsQuickAccessOverride: options.showsQuickAccess,
            profile: profile,
            hasCustomProfile: true
        )
    }

    private static func resolveStandard(
        _ request: Request,
        settings: SettingsStore,
        defaultProfile: ScreenshotFiles.OutputProfile
    ) -> CaptureDeliveryPlan {
        let action = request.followUp.action
        let profile = request.followUp.options.map {
            ScreenshotFiles.OutputProfile(output: $0.output, clipboardFormat: $0.clipboardFormat)
        } ?? defaultProfile
        let carded = request.showsCard && action != .annotate && action != .pin
        let copying = effectiveCopyMode(action: action, requested: request.copy, copyLinkAfterUpload: settings.copyLinkAfterUpload)
        return CaptureDeliveryPlan(
            copies: resolvesCopy(copying, allowed: request.copiesToClipboard, defaultCopy: settings.copyAfterCapture),
            saves: request.savesCopy || action == .save || (settings.saveAfterCapture && carded),
            uploads: action == .upload || (settings.uploadAfterCapture && carded),
            opensEditor: action == .annotate,
            pins: action == .pin,
            carded: carded,
            showsQuickAccessOverride: nil,
            profile: profile,
            hasCustomProfile: request.followUp.options != nil
        )
    }

    private static func effectiveCopyMode(
        action: CaptureAction?,
        requested: CaptureCoordinator.Copy,
        copyLinkAfterUpload: Bool
    ) -> CaptureCoordinator.Copy {
        switch action {
        case .copy: .always
        case .annotate, .pin: .never
        case .upload: copyLinkAfterUpload ? .never : requested
        case .save, nil: requested
        }
    }

    private static func resolvesCopy(_ mode: CaptureCoordinator.Copy, allowed: Bool, defaultCopy: Bool) -> Bool {
        switch mode {
        case .asSet: allowed && defaultCopy
        case .always: allowed
        case .never: false
        }
    }
}
