import AppKit
import Foundation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSDesign
import OMSUI
import OSLog

private final class CaptureDeliveryProgress {
    // The picture still to be put on the clipboard, with the file beside it, once the file is there.
    var waiting: (picture: ScreenshotFiles.Picture, png: Data, scale: Double)?
    var copiedAt: Int?
    // What there is of the capture should keeping it fail: its PNG, the document drawn on it, and its record once
    // History has it without them.
    var png: Data?
    var document: Data?
    var added: HistoryItem?
    var releaseDelivery: (() -> Void)?
}

private typealias CaptureHistoryAdd = (Data, ((UUID) -> Void)?) throws -> HistoryItem

extension CaptureCoordinator {
    /// Whether a delivered capture goes to the clipboard: as the settings say, always (copying is what
    /// finishing in-place annotation means), or never (it carries on in the editor).
    enum Copy {
        case asSet
        case always
        case never
    }

    /// Keeps a scrolling capture's picture as a screenshot is kept: History, the clipboard as the settings say,
    /// a card, the shutter. `area` is where the capture began (global points), `pixelsPerPoint` its display's.
    @discardableResult
    func deliverScrollingCapture(
        _ image: CGImage, area: CGRect, pixelsPerPoint: CGFloat, displayID: CGDirectDisplayID, appName: String?,
        copiesToClipboard: Bool = true, options: ResolvedCaptureOptions? = nil
    ) async -> HistoryItem? {
        let size = CGSize(width: CGFloat(image.width) / pixelsPerPoint, height: CGFloat(image.height) / pixelsPerPoint)
        let frame = CapturedFrame(
            image: image, hdrImage: nil, displayID: displayID,
            frame: CGRect(x: area.minX, y: area.maxY - size.height, width: size.width, height: size.height)
        )
        // Kept as captured: the background chosen for every screenshot pads by the picture's size and grows it to its
        // shape, which for a picture tens of thousands of pixels long is gigabytes; the editor still adds one.
        return await deliver(frame, appName: appName, copiesToClipboard: copiesToClipboard, background: .none, followUp: CaptureFollowUp(options: options))
    }

    /// Keeps the display Measure measured on, as its frozen frame shows it, with the measurement drawn on it as marks the
    /// editor can change: History, the clipboard and a card as the settings say, the shutter, as any capture is kept.
    func deliverMeasured(
        _ frame: CapturedFrame, marks: AnnotationDocument, appName: String?, windowTitle: String?, copiesToClipboard: Bool,
        options: ResolvedCaptureOptions? = nil
    ) async {
        await deliver(
            frame, appName: appName, windowTitle: windowTitle, copiesToClipboard: copiesToClipboard,
            marks: marks, followUp: CaptureFollowUp(options: options)
        )
    }

    #if DEBUG
    /// Delivers a drawn picture as if it were a capture (history and a card), never touching the
    /// clipboard: for scripted checks that must not read the screen.
    @discardableResult
    func deliverDemo(
        _ image: CGImage, displayID: CGDirectDisplayID, area: CGRect? = nil, followUp: CaptureFollowUp = .none
    ) async -> HistoryItem? {
        let frame = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
        return await deliver(frame, appName: "Demo", copiesToClipboard: false, area: area, followUp: followUp)
    }
    #endif

    private func pinDelivered(frame: CapturedFrame, entry: HistoryItem, marks: AnnotationDocument?, document: Data?, shownPNG: Data) async {
        // The background is the capture's alone: the pin lies over the area without it, and keeps the capture as the
        // history keeps it, on that background, to hand over in place of the capture's file.
        let decorated = document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) }?.backdrop != nil
        let onBackground = decorated ? shownPNG : nil
        // Marks drawn in place are on the pin too, or a redaction made there would show the original.
        if let marks, !marks.items.isEmpty {
            if let pinned = await CaptureRendition.pinned(marks, on: frame.image) {
                onPin?(CapturedFrame(image: pinned, hdrImage: nil, displayID: frame.displayID, frame: frame.frame), entry, onBackground)
            } else {
                NSSound.beep()
            }
        } else {
            onPin?(frame, entry, onBackground)
        }
    }

    /// Keeps a capture in the history, copies it, saves it, and gives it a Quick Access card, as the
    /// settings say. `marks` are drawn on it first (in-place annotation); the background chosen for
    /// every screenshot is set under them. Returns its record.
    /// `followUp`'s action comes on top of the settings: copy copies whatever they say, save saves; annotate and
    /// pin keep the capture as the editor and Capture Area and Pin do, off the clipboard, unsaved, and without a card;
    /// upload skips copying the image when Settings copy the uploaded link instead. A capture
    /// for the editor that can't be kept opens there all the same, outside History until History takes it, so what was
    /// drawn on it is not lost.
    /// `pixelsPerPoint` is the capture's scale where its frame does not give it (a window's, larger by its shadow).
    /// `area` is the area of the screen a capture of an area took, which its record keeps for Restore (`HistoryItem.area`).
    @discardableResult
    func deliver(
        _ frame: CapturedFrame, appName: String?, windowTitle: String? = nil, copiesToClipboard: Bool = true,
        marks: AnnotationDocument? = nil, copy: Copy = .asSet, savesCopy: Bool = false, showsCard: Bool = true, playsSound: Bool = true,
        background: CaptureBackground = .automatic, pixelsPerPoint: CGFloat? = nil, area: CGRect? = nil, followUp: CaptureFollowUp = .none
    ) async -> HistoryItem? {
        guard !Task.isCancelled else { followUp.finish(nil); return nil }
        let plan = CaptureDeliveryPlan.resolve(
            .init(followUp: followUp, copiesToClipboard: copiesToClipboard, copy: copy, savesCopy: savesCopy, showsCard: showsCard),
            settings: settings,
            defaultProfile: files.defaultProfile
        )
        let effectiveBackground = resolvedBackground(background, options: followUp.options)
        if settings.playSounds, playsSound { shutter?.play() }
        let probe = LatencyProbe("capture.deliver")
        let progress = CaptureDeliveryProgress()
        let scale = pixelsPerPoint ?? (frame.frame.width > 0 ? CGFloat(frame.image.width) / frame.frame.width : 1)
        // One moment for the name and the record, which a copy saved later is named from again.
        let takenAt = Date.now
        let name = settings.nextFileName(date: takenAt, appName: appName, windowTitle: windowTitle)
        let rememberedArea = Self.rememberedArea(area, of: frame, in: displays.layout)
        // The capture as it was taken, kept in the history under that name.
        let add = { [history, onDeliveryProfile] (png: Data, hold: ((UUID) -> Void)?) in
            let entry = try history.add(
                data: png, name: name, fileExtension: ImageExporter.Format.png.fileExtension, kind: .screenshot,
                pixelWidth: frame.image.width, pixelHeight: frame.image.height, appName: appName, pixelsPerPoint: Double(scale),
                windowTitle: windowTitle, isTemplateNamed: true, area: rememberedArea, date: takenAt
            )
            hold?(entry.id)
            guard plan.hasCustomProfile else { return entry }
            onDeliveryProfile?(entry.id, plan.profile)
            return entry.withOutputProfile(plan.profile.output, clipboardFormat: plan.profile.clipboardFormat)
        }
        defer { progress.releaseDelivery?() }
        do {
            let encoded = try await ImageExporter.encode(frame.image, as: .png, pixelsPerPoint: Double(scale))
            try Task.checkCancellation()
            progress.png = encoded
            let shown = try await renderForDelivery(frame, png: encoded, scale: scale, marks: marks, background: effectiveBackground, progress: progress)
            try Task.checkCancellation()
            // The extended-range copy goes only with the picture as it was captured: marks or a background change it.
            let picture = ScreenshotFiles.Picture(shown.image, hdr: progress.document == nil ? frame.hdrImage : nil)
            await copyBeforeKeeping(picture, png: shown.png, scale: scale, name: name, plan: plan, progress: progress)
            try Task.checkCancellation()
            var entry = try add(encoded) { [self] in progress.releaseDelivery = acquireDeliveryLease?($0) }
            progress.added = entry
            if let document = progress.document {
                entry = try history.keepAnnotatedImage(
                    of: entry, with: shown.png, pixelWidth: shown.image.width, pixelHeight: shown.image.height, annotations: document
                )
            }
            // Before a card, or its absence, can let it go.
            followUp.kept?(entry)
            try Task.checkCancellation()
            await copyAfterKeeping(entry, plan: plan, progress: progress)
            var item = QuickAccessItem(
                entry, fileURL: history.fileURL(for: entry),
                thumbnail: await HistoryStore.cardThumbnail(of: shown.image, maxPixels: QuickAccessItem.thumbnailPixels) ?? shown.image,
                displayID: frame.displayID
            )
            try Task.checkCancellation()
            let saveFailure = await saveDeliveryIfNeeded(&item, entry: entry, picture: picture, scale: scale, plan: plan, followUp: followUp)
            try Task.checkCancellation()
            probe.end()
            await finishDelivery(frame, entry: entry, marks: marks, shownPNG: shown.png, scale: scale, plan: plan, followUp: followUp,
                                 item: item, saveFailure: saveFailure, progress: progress)
            return entry
        } catch {
            await recoverDelivery(error, frame: frame, marks: marks, scale: scale, name: name, plan: plan, followUp: followUp,
                                  progress: progress, add: add)
            return nil
        }
    }

    /// An area taken, kept with the display under its middle (the frame's when it is between displays), so it is
    /// recalled only while that display is where it was.
    static func rememberedArea(_ area: CGRect?, of frame: CapturedFrame, in layout: DisplayLayout) -> RememberedArea? {
        guard let area, area.width >= 1, area.height >= 1 else { return nil }
        guard let display = layout.display(at: CGPoint(x: area.midX, y: area.midY)) ?? layout.display(id: frame.displayID) else { return nil }
        return RememberedArea(area: area, on: display)
    }

    private func renderForDelivery(
        _ frame: CapturedFrame, png: Data, scale: CGFloat, marks: AnnotationDocument?, background: CaptureBackground, progress: CaptureDeliveryProgress
    ) async throws -> (image: CGImage, png: Data) {
        // Marks drawn in place, and the background chosen for every screenshot, are drawn in first. The
        // capture's file then shows them while the capture and the document stay beside it, as edits
        // do, so the editor can change or remove them.
        guard let composed = try await composed(frame.image, scale: scale, marks: marks, background: background) else { return (frame.image, png) }
        let renderedPNG = try await ImageExporter.encode(composed.image, as: .png, pixelsPerPoint: Double(scale))
        progress.document = composed.document
        return (composed.image, renderedPNG)
    }

    private func copyBeforeKeeping(
        _ picture: ScreenshotFiles.Picture, png: Data, scale: CGFloat, name: String, plan: CaptureDeliveryPlan, progress: CaptureDeliveryProgress
    ) async {
        // On the clipboard before anything is written, so the picture is not lost if keeping it fails; with the
        // file beside it, once the file is there.
        guard plan.copies else { return }
        if plan.profile.clipboardFormat == .fileAndPicture {
            progress.waiting = (picture, png, Double(scale))
        } else if await files.copy(picture, png: png, name: name, scale: Double(scale), profile: plan.profile) {
            progress.copiedAt = NSPasteboard.general.changeCount
        }
    }

    private func copyAfterKeeping(_ entry: HistoryItem, plan: CaptureDeliveryPlan, progress: CaptureDeliveryProgress) async {
        guard let pending = progress.waiting else { return }
        progress.waiting = nil
        if await files.copy(
            pending.picture, png: pending.png, name: (entry.fileName as NSString).deletingPathExtension,
            scale: pending.scale, historyFile: history.fileURL(for: entry), profile: plan.profile
        ) {
            progress.copiedAt = NSPasteboard.general.changeCount
        }
    }

    private func saveDeliveryIfNeeded(
        _ item: inout QuickAccessItem, entry: HistoryItem, picture: ScreenshotFiles.Picture, scale: CGFloat,
        plan: CaptureDeliveryPlan, followUp: CaptureFollowUp
    ) async -> ExportFailure? {
        guard plan.saves else { return nil }
        // Asking for the name is for someone at the keyboard: All-In-One's Save is asked, a save the URL API or a
        // shortcut asked for is not.
        let saved = await files.saveScreenshot(
            fileAt: item.fileURL, entry: entry, scale: Double(scale), picture: picture,
            asks: followUp.asksForName, output: plan.profile.output
        )
        item.savedURL = saved.url
        item.ownSavedURL = saved.url
        return saved.failure
    }

    private func finishDelivery(
        _ frame: CapturedFrame, entry: HistoryItem, marks: AnnotationDocument?, shownPNG: Data, scale: CGFloat, plan: CaptureDeliveryPlan,
        followUp: CaptureFollowUp, item: QuickAccessItem, saveFailure: ExportFailure?, progress: CaptureDeliveryProgress
    ) async {
        let recoveryCard = saveFailure != nil && settings.historyRetention == .never
        // A card can be dragged out from now on: the converted copy it hands over is made meanwhile.
        if plan.carded || recoveryCard { files.prepareHandOver(item.fileURL, scale: Double(scale), output: plan.profile.output) }
        Log.capture.notice("Captured \(frame.image.width, privacy: .public)x\(frame.image.height, privacy: .public) into history as \(entry.fileName, privacy: .private)\(marks.map { " with \($0.items.count) mark(s)" } ?? "", privacy: .public)")
        // Before the card, so a follow-up that holds the capture (an upload) is in place when the card
        // decides whether anything else still needs the file.
        if plan.uploads { uploadKept?(entry, plan.hasCustomProfile ? plan.profile.output : nil) }
        if plan.opensEditor { openInEditor?(entry, scale) }
        if plan.pins {
            await pinDelivered(frame: frame, entry: entry, marks: marks, document: progress.document, shownPNG: shownPNG)
        }
        presentDeliveryCard(item, plan: plan, followUp: followUp, recoveryCard: recoveryCard, copiedAt: progress.copiedAt)
        if let saveFailure { saveFailed?(saveFailure, entry.id) }
        onKept?(entry)
        followUp.finish(entry)
    }

    private func presentDeliveryCard(_ item: QuickAccessItem, plan: CaptureDeliveryPlan, followUp: CaptureFollowUp, recoveryCard: Bool, copiedAt: Int?) {
        if plan.carded || recoveryCard {
            if let deliverCard = followUp.deliverCard {
                deliverCard(item, copiedAt == NSPasteboard.general.changeCount)
            } else {
                onCaptured?(item, recoveryCard ? true : plan.showsQuickAccessOverride)
            }
        } else if plan.showsQuickAccessOverride == false {
            onCaptured?(item, false)
        }
    }

    private func recoverDelivery(
        _ error: any Error, frame: CapturedFrame, marks: AnnotationDocument?, scale: CGFloat, name: String, plan: CaptureDeliveryPlan,
        followUp: CaptureFollowUp, progress: CaptureDeliveryProgress, add: @escaping CaptureHistoryAdd
    ) async {
        if Task.isCancelled {
            if let added = progress.added, progress.copiedAt == nil { history.delete(added) }
            followUp.finish(nil)
            return
        }
        Log.capture.error("Keeping the capture failed: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
        // The picture is still copied, without a file.
        if let pending = progress.waiting {
            await files.copy(pending.picture, png: pending.png, name: "OhMyShot", scale: pending.scale, withFile: false, profile: plan.profile)
        }
        NSSound.beep()
        if plan.opensEditor, let openNotKeptInEditor {
            // The editor holds it, with its marks, and tries History again as it keeps them: on the record History
            // already has of it, which the editor holds from now on, or adding the capture as taken first.
            let marked = progress.document.flatMap { try? JSONDecoder().decode(AnnotationDocument.self, from: $0) } ?? marks
            openNotKeptInEditor(frame.image, marked, scale, name, progress.added) { [png = progress.png] in
                try add(png ?? ImageExporter.encoded(frame.image, as: .png, pixelsPerPoint: Double(scale)), nil)
            }
            notice.show(String(localized: "The capture couldn’t be added to History. It’s open in the editor."), near: NSEvent.mouseLocation)
        } else {
            // Said out loud too: the overlay is gone, and nothing else would show that the capture was not kept.
            VoiceOver.announce(String(localized: "The capture couldn’t be kept."))
        }
        followUp.finish(nil)
    }

    private func resolvedBackground(_ requested: CaptureBackground, options: ResolvedCaptureOptions?) -> CaptureBackground {
        guard case .automatic = requested, let override = options?.background else { return requested }
        switch override {
        case .none: return .none
        case .preset(let id):
            return BackdropPresets.shared.choices.first(where: { $0.id == id }).map { .backdrop($0.backdrop) } ?? .none
        }
    }

    /// The capture as it is kept: with marks drawn in place and the background chosen for every new
    /// screenshot set under them, and the document that recreates it; nil when it is kept as captured.
    /// What a window screenshot is put on: Settings' choice for windows, flipped by Option as it was clicked. Rounded
    /// Corners and Shadow is not put on a window, which keeps its own corners and shadow. The desktop picture is taken
    /// around the window as the display shows it now and kept with the pictures backgrounds use, so the capture can be
    /// marked up and kept the same later.
    func windowBackground(
        for frame: CapturedFrame, optionHeld: Bool, pixelsPerPoint: CGFloat? = nil,
        pictureFrame: CGRect? = nil, options: ResolvedCaptureOptions? = nil
    ) async -> CaptureBackground {
        let effective = effectiveOptions(options)
        let automaticPreset = windowPresetBackdrop(for: options)
        let resolved = effective.windowBackground.resolved(automaticPreset: automaticPreset != nil, optionHeld: optionHeld)
        switch resolved {
        case .none: return .none
        case .preset: return automaticPreset.map(CaptureBackground.backdrop) ?? .none
        case .wallpaper:
            guard let backdrop = await wallpaperBackdrop(
                around: frame, pixelsPerPoint: pixelsPerPoint, pictureFrame: pictureFrame, windowShadow: effective.windowShadow
            ) else {
                Log.capture.notice("Window screenshot without the desktop picture: it could not be taken")
                return .none
            }
            return .backdrop(backdrop)
        }
    }

    private func windowPresetBackdrop(for options: ResolvedCaptureOptions?) -> Backdrop? {
        guard let override = options?.background else {
            return BackdropPresets.shared.automaticForWindows?.backdrop
        }
        switch override {
        case .none: return nil
        case .preset(let id):
            guard id != BackdropPresets.roundedShadow.id else { return nil }
            return BackdropPresets.shared.choices.first(where: { $0.id == id })?.backdrop
        }
    }

    #if DEBUG
    /// A drawn window (`image`, at `frame` in global points) put on the desktop picture as a window screenshot would
    /// be, rendered and returned; nothing is kept. For scripted checks.
    func debugWindowOnWallpaper(_ image: CGImage, frame: CGRect, displayID: CGDirectDisplayID) async -> CGImage? {
        let captured = CapturedFrame(image: image, hdrImage: nil, displayID: displayID, frame: frame)
        guard let backdrop = await wallpaperBackdrop(around: captured) else { return nil }
        let scale = displays.layout.display(id: displayID)?.pixelsPerPoint ?? 2
        guard let composed = try? await composed(image, scale: scale, marks: nil, background: .backdrop(backdrop)),
              let document = try? JSONDecoder().decode(AnnotationDocument.self, from: composed.document) else { return nil }
        Log.capture.notice("debug window-on-wallpaper: background \(String(describing: document.backdrop?.fill), privacy: .public), \(composed.image.width, privacy: .public)x\(composed.image.height, privacy: .public)")
        // The piece of the wallpaper it stored is in no capture's marks: the next sweep takes it.
        return composed.image
    }
    #endif

    /// The desktop picture around a window capture as a background: as much of it as the finished picture covers.
    private func wallpaperBackdrop(
        around frame: CapturedFrame, pixelsPerPoint: CGFloat? = nil, pictureFrame: CGRect? = nil, windowShadow: Bool? = nil
    ) async -> Backdrop? {
        let layout = displays.layout
        guard let display = layout.display(id: frame.displayID) ?? layout.display(at: CGPoint(x: frame.frame.midX, y: frame.frame.midY)),
              let wallpaper = try? await capturer.captureWallpapers(of: [display])[display.id] else { return nil }
        let padding = CaptureBackground.wallpaperPadding
        let imageScale = pixelsPerPoint ?? display.pixelsPerPoint
        let picture = pictureFrame ?? frame.windowPictureFrame
            ?? WallpaperCrop.pictureFrame(of: frame.image, window: frame.frame, pixelsPerPoint: imageScale)
        guard let region = WallpaperCrop.region(
            around: picture, picturePixels: CGSize(width: frame.image.width, height: frame.image.height),
            pixelsPerPoint: imageScale, padding: padding, on: display
        ), let crop = wallpaper.cropping(to: region) else { return nil }
        // A background is soft: a JPEG of it, no larger than a background is ever read, keeps the pictures folder
        // small. The same picture is kept once.
        guard let data = try? await ImageExporter.encode(Self.shrunk(crop, toAtMost: PictureStore.backgroundLimit), as: .jpeg),
              let name = try? PictureStore.shared.add(data, fileExtension: "jpg", prefix: CaptureBackground.wallpaperPrefix)
        else {
            return nil
        }
        var backdrop = Backdrop(fill: .picture(name), padding: padding)
        // Without the window's shadow, none is drawn under a window with square corners either.
        if !(windowShadow ?? settings.windowShadow) { backdrop.shadow = 0 }
        return backdrop
    }

    /// `image` with its longer side at most `limit` pixels, its shape kept.
    private nonisolated static func shrunk(_ image: CGImage, toAtMost limit: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > limit else { return image }
        let factor = CGFloat(limit) / CGFloat(longest)
        let width = max(Int((CGFloat(image.width) * factor).rounded()), 1), height = max(Int((CGFloat(image.height) * factor).rounded()), 1)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private func composed(_ image: CGImage, scale: CGFloat, marks: AnnotationDocument?, background: CaptureBackground) async throws -> (image: CGImage, document: Data)? {
        let document = marks ?? AnnotationDocument(pixelSize: CGSize(width: image.width, height: image.height), scale: scale)
        let backdrop: Backdrop? = switch background {
        case .automatic: BackdropPresets.shared.automatic?.backdrop
        case .none: nil
        case .backdrop(let backdrop): backdrop
        }
        return try await CaptureRendition.render(marks: document, adding: backdrop, to: image)
    }
}

/// What else happens to a capture once it is kept, beyond what Settings says: the URL API's `action`, and a
/// shortcut's action waiting for the capture.
struct CaptureFollowUp {
    let requestID: UUID
    var action: CaptureAction?
    /// A request's own card delivery, before retention cleanup. The first-use practice shows one card even when
    /// the user's usual setting hides them; every other capture uses the coordinator's normal delivery.
    var deliverCard: ((QuickAccessItem, _ isCopied: Bool) -> Void)?
    /// Told the capture's record as soon as it is kept, before a card or its absence can let it go: a shortcut holds it
    /// with this until it has read the file.
    var kept: ((HistoryItem) -> Void)?
    /// Told the capture's record once it is kept, or nil when none is: it was cancelled, or failed.
    var done: ((HistoryItem?) -> Void)?
    /// Whether saving the capture asks for the file's name first, when Settings say to. Someone at the keyboard is
    /// asked (All-In-One's Save too); a save the URL API or a shortcut asked for is nobody's to answer, so it is not.
    var asksForName: Bool
    /// Per-shortcut capture and delivery overrides; nil inherits `SettingsStore` directly.
    var options: ResolvedCaptureOptions?

    static var none: CaptureFollowUp { CaptureFollowUp() }

    init(
        action: CaptureAction? = nil, asksForName: Bool = true, deliverCard: ((QuickAccessItem, Bool) -> Void)? = nil,
        kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil, options: ResolvedCaptureOptions? = nil,
        requestID: UUID? = nil
    ) {
        self.requestID = requestID ?? UUID()
        self.action = action
        self.deliverCard = deliverCard
        self.asksForName = asksForName
        self.kept = kept
        self.done = done.map { callback in
            var pending: ((HistoryItem?) -> Void)? = callback
            return { entry in
                let notify = pending
                pending = nil
                notify?(entry)
            }
        }
        self.options = options
    }

    func finish(_ entry: HistoryItem?) {
        done?(entry)
    }
}

/// What a kept capture is put on: the background chosen for every new screenshot, none, or one of its own (a window
/// screenshot on the desktop picture).
enum CaptureBackground {
    case automatic
    case none
    case backdrop(Backdrop)

    /// The room around a window on the desktop picture, as a fraction of its measure.
    static let wallpaperPadding: CGFloat = 0.08
    /// What the desktop pictures' pieces kept for window screenshots are named with, so they can go again once
    /// nothing uses them.
    nonisolated static let wallpaperPrefix = "wallpaper-"
}
