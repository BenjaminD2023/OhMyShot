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
        if let options = request.followUp.options {
            return resolveCustom(request, options: options)
        }
        return resolveStandard(request, settings: settings, defaultProfile: defaultProfile)
    }

    private static func resolveCustom(_ request: Request, options: ResolvedCaptureOptions) -> CaptureDeliveryPlan {
        let profile = ScreenshotFiles.OutputProfile(output: options.output, clipboardFormat: options.clipboardFormat)
        let action = request.followUp.action
        return CaptureDeliveryPlan(
            copies: resolvesCopy(action == .copy ? .always : request.copy, allowed: request.copiesToClipboard, defaultCopy: options.copies),
            saves: request.savesCopy || options.saves || action == .save,
            uploads: options.uploads || action == .upload,
            opensEditor: options.annotate == .editor || action == .annotate,
            pins: options.pins || action == .pin,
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
            profile: defaultProfile,
            hasCustomProfile: false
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
