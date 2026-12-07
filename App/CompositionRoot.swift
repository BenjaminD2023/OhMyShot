import AppKit
import Foundation
import ImageIO
import Observation
import OMSAnnotate
import OMSCapture
import OMSCore
import OMSOCR
import OMSRecording
import OMSUI
import OSLog
import UniformTypeIdentifiers

/// Builds the app's services once and wires them together. Feature modules never import each other;
/// they meet here, through closures.
final class CompositionRoot {
    // Read legacy installation markers before start() installs this launch's default shortcuts.
    private let onboardingProgress = OnboardingProgress()
    let settings = SettingsStore()
    let customShortcuts = CustomCaptureShortcutStore()
    /// Resolved overrides belong to the capture, not the card showing it.
    var captureOutputProfiles: [UUID: ScreenshotFiles.OutputProfile] = [:]
    var originatingPins: [UUID: UUID] = [:]
    var openingShareBatches: Set<UUID> = []
    private(set) lazy var usageTelemetry = UsageTelemetry.production(settings: settings)
    let permissions = PermissionCenter()
    let displays = DisplayTopology()
    let history = HistoryStore.standard()
    private let shareableContent = ShareableContentCache()
    lazy var capturer = ScreenCapturer(content: shareableContent)
    lazy var overlay = OverlayController(topology: displays, capturer: capturer)
    /// Saves, copies, and hands over captures in the format Settings choose.
    lazy var files = ScreenshotFiles(settings: settings, history: history, captureProfile: { [weak self] in self?.outputProfile(for: $0) })
    /// Says by the pointer why a copy could not be saved, where no card can say it.
    let failureNotice = CopiedHUD(minimumHold: .milliseconds(2500))
    lazy var captures = CaptureCoordinator(settings: settings, displays: displays, capturer: capturer, overlay: overlay, history: history, files: files)
    lazy var quickAccess = QuickAccessController(actions: makeQuickAccessActions(), history: history)
    /// Uploads to the user's own storage; idle unless one is in flight.
    lazy var uploads: UploadCoordinator = {
        let uploads = UploadCoordinator(settings: settings, quickAccess: quickAccess)
        uploads.restoreCard = { [weak self] id in
            guard let self, let entry = history.item(id: id) else { return false }
            quickAccess.restore(entry, on: displays.layout.pointerDisplay?.id ?? 0)
            return quickAccess.hasVisibleCard(for: id)
        }
        uploads.ended = { [weak self] id, outcome in self?.uploadEnded(id, outcome) }
        // An upload of no capture in the history (a project's, from its editor) has no card to come back to: a failure is
        // told by the pointer.
        uploads.showsCard = { [weak self] id in
            guard let self else { return true }
            return history.item(id: id) != nil && showsQuickAccess(forCaptureWith: id)
        }
        return uploads
    }()
    lazy var textCapture: TextCaptureCoordinator = {
        let coordinator = TextCaptureCoordinator(settings: settings, displays: displays, capturer: capturer, overlay: overlay)
        coordinator.onTextRecognized = { [weak self] in self?.usageTelemetry?.record(.textRecognition) }
        coordinator.cardsInTheWay = { [weak self] in self?.quickAccess.cardsFrame }
        coordinator.readers = { [weak self] in self?.readerPacks.installed }
        coordinator.cloud = { [weak self] in self?.panelCloud() }
        coordinator.captureTextCloud = { [weak self] in self?.captureTextCloud() }
        coordinator.onPinImage = { [weak self] image, scale in
            self?.pins.pin(image, scale: scale, origin: .clipboard)
        }
        return coordinator
    }()
    /// The cloud model the OCR panel's Read with, and Capture Text while Settings says so, send a picture to (L4,
    /// Docs/ocr.md › Cloud models). Its key is read from the Keychain only when a picture is sent or Settings shows it.
    private lazy var cloudModels = CloudModelStore(secrets: KeychainSecretStore(service: "OhMyShot Cloud Models (\(AppIdentity.bundleIdentifier))"))
    #if DEBUG
    /// Scripted checks' models, in memory, in place of the person's while set.
    var demoCloudModels: CloudModelStore?
    private var shownCloudModels: CloudModelStore { demoCloudModels ?? cloudModels }
    #else
    private var shownCloudModels: CloudModelStore { cloudModels }
    #endif

    /// How the OCR panel reads with a cloud model: a reader over the models' keys, made for each panel window.
    private func panelCloud() -> TextRecognitionWindowController.Cloud {
        let store = shownCloudModels
        let reader = CloudReader(secrets: store.secrets)
        return .init(store: store) { image, model, progress in
            #if DEBUG
            if let stub = DebugCloudDemo.stub(for: model) { return try await stub(progress) }
            #endif
            return try await reader.read(image, with: model, progress: progress)
        }
    }

    /// The cloud model Capture Text reads with, while Settings says so, and how.
    private func captureTextCloud() -> (model: CloudModel, read: @Sendable (CGImage, Bool) async throws -> CloudReading)? {
        let store = shownCloudModels
        guard let model = store.captureTextModel else { return nil }
        let reader = CloudReader(secrets: store.secrets)
        return (model, { image, joinsLines in
            #if DEBUG
            if let stub = DebugCloudDemo.stub(for: model) { return try await stub { _ in } }
            #endif
            return try await reader.read(image, with: model, joinsLines: joinsLines)
        })
    }
    lazy var annotations = AnnotationCoordinator(history: history)
    /// Turns, flips, and scales pictures from their Quick Access cards.
    lazy var pictureChanges = PictureChangeCoordinator(
        history: history,
        isBeingEdited: { [weak self] in self?.annotations.openCaptureIDs.contains($0) ?? false },
        displayScale: { [weak self] item in Double(self?.displays.layout.display(id: item.displayID)?.pixelsPerPoint ?? 1) },
        changed: { [weak self] entry, data in self?.pictureChanged(entry, data: data, savedCopyIsStale: true) }
    )
    /// The cards' and History's showing of changed pictures, in the order the pictures changed.
    var pictureUpdates: Task<Void, Never>?
    /// Reads the text in the history's screenshots for its search, in the text reader beside the app.
    lazy var textReader: HistoryTextReader = {
        let reader = HistoryTextReader(
            store: history,
            helper: readerPacks.helper,
            pack: { [weak self] in self?.readerPacks.secondReading },
            languages: { [weak self] in self?.settings.ocrLanguages ?? [] }
        )
        reader.onRead = { [weak self] id in self?.historyWindow?.textRead(id) }
        reader.onInvalidPack = { [weak self] folder in self?.readerPacks.invalidateInstalledPack(at: folder) }
        return reader
    }()
    lazy var pins = PinController(settings: settings, actions: makePinActions())
    /// Says by the pointer that a file opened with the app couldn't be.
    lazy var openingNotice = CopiedHUD()
    /// Draw on Screen: its canvases are in captures and recordings, as pins are.
    private var canvasInputRouter = ScreenCanvasInputRouter()
    private var sketchStorage: ScreenSketchController?
    lazy var sketch: ScreenSketchController = {
        let sketch = ScreenSketchController()
        sketch.onToolSelected = { [weak self] in
            self?.synchronizeCanvasInput(selecting: .drawing)
        }
        sketch.onChange = { [weak self] in
            guard let self else { return }
            self.recordings.setDrawing(self.sketch.isActive)
            self.synchronizeCanvasInput()
        }
        sketch.onCanvasesShown = { [weak self] in
            guard let self else { return }
            // A recording under way takes the canvases in, as it took in what was on screen when it began.
            Task { await self.recordings.includeWindowsShownSince() }
        }
        sketch.onCapture = { [weak self] in
            guard let self else { return }
            self.permissions.refresh([.screenRecording])
            guard self.permissions.status(of: .screenRecording) == .granted else {
                self.usageTelemetry?.record(.permissionBlocked)
                self.showOnboarding()
                return
            }
            // Let clicks pass through after capturing so Quick Access cards and editors aren't trapped beneath SketchPanel.
            self.captures.captureFullscreen()
            self.sketch.setClicksThrough(true)
        }
        self.sketchStorage = sketch
        return sketch
    }()
    /// Backing storage for `guides` so launch, observations, and captures never instantiate it before first use.
    private var guidesStorage: ScreenGuidesController?
    /// Guides & Layout: live alignment guide lines and layout/grid overlays over every display.
    var guides: ScreenGuidesController {
        if let guidesStorage { return guidesStorage }
        let guides = ScreenGuidesController()
        guides.unit = settings.measureUnit
        guides.onUnitChange = { [weak self] unit in
            self?.settings.measureUnit = unit
        }
        guides.onChange = { [weak self] in
            self?.synchronizeCanvasInput()
        }
        guides.onToolSelected = { [weak self] in
            self?.synchronizeCanvasInput(selecting: .guides)
        }
        guides.onCapture = { [weak self] in
            guard let self else { return }
            self.permissions.refresh([.screenRecording])
            guard self.permissions.status(of: .screenRecording) == .granted else {
                self.usageTelemetry?.record(.permissionBlocked)
                self.showOnboarding()
                return
            }
            self.captures.captureFullscreen(includedWindowIDs: self.guides.canvasWindowIDs)
            self.guides.setClicksThrough(true)
        }
        guidesStorage = guides
        return guides
    }

    var isGuidesActive: Bool { guidesStorage?.isActive == true }

    func synchronizeCanvasInput(selecting tool: ScreenCanvasInputRouter.Tool? = nil) {
        let guidesActive = isGuidesActive
        let drawingActive = sketchStorage?.isActive == true
        let route = canvasInputRouter.route(guidesActive: guidesActive, drawingActive: drawingActive, selecting: tool)

        sketchStorage?.setCoexistingWithGuides(route.isCoexisting)
        let guidesInputMode: ScreenGuidesController.CanvasInputMode
        if !guidesActive || route.guidesCanReceiveInput {
            guidesInputMode = tool == .guides ? .enabledTakingKeyboard : .enabled
        } else {
            guidesInputMode = .suspended
        }
        guidesStorage?.setCanvasInputMode(guidesInputMode)
        sketchStorage?.setCanvasInputEnabled(!drawingActive || route.drawingCanReceiveInput, takingKeyboard: tool == .drawing)
    }

    func avoidCanvasToolbarOverlap(forNewlyOpened tool: ScreenCanvasInputRouter.Tool) {
        switch tool {
        case .drawing:
            guard sketchStorage?.isActive == true,
                  let guidesToolbarFrame = guidesStorage?.toolbarCapsuleFrame else { return }
            sketchStorage?.avoidToolbarOverlap(with: guidesToolbarFrame)
        case .guides:
            guard guidesStorage?.isActive == true,
                  let sketchToolbarFrame = sketchStorage?.toolbarCapsuleFrame else { return }
            guidesStorage?.avoidToolbarOverlap(with: sketchToolbarFrame)
        }
    }

    /// The model packs the text reader reads with beside Vision, and the text reader itself.
    lazy var readerPacks: TextReaderPacks = {
        let packs = TextReaderPacks()
        packs.isPackEnabled = { [weak self] id in self?.settings.isModelPackEnabled(id) ?? true }
        packs.secondReadingWarmed = { [weak self] in
            guard let self, settings.historyRetention != .never else { return }
            textReader.readSoon()
        }
        return packs
    }()
    lazy var colorPicker = ColorPickerCoordinator(settings: settings, overlay: overlay)
    lazy var measurer = MeasureCoordinator(settings: settings, overlay: overlay, colorPicker: colorPicker, captures: captures)
    lazy var recordings = RecordingCoordinator(
        settings: settings, displays: displays, capturer: capturer, overlay: overlay, history: history, permissions: permissions, files: files
    )
    lazy var scrolling = ScrollingCaptureCoordinator(
        displays: displays, capturer: capturer, overlay: overlay, permissions: permissions, captures: captures, settings: settings
    )
    /// Hide Desktop Icons: nothing exists unless the icons are hidden.
    lazy var desktopIcons: DesktopCover = {
        let cover = DesktopCover(topology: displays, capturer: capturer)
        cover.onChange = { [weak self] in self?.shareableContent.refresh() }
        cover.canReadScreen = { [weak self] in self?.permissions.status(of: .screenRecording) == .granted }
        return cover
    }()
    /// The replay (macOS 27), kept as any object: a stored property can't be of a type this macOS may lack.
    private(set) var replayStorage: AnyObject?
    let hotkeys: HotkeyCenter
    let urlScheme: String
    private(set) var statusItem: StatusItemController?
    /// The fork updater, shared with the app delegate and settings.
    var updates: UpdateController
    private(set) var packUpdates: ModelPackUpdateReminder?
    private var suppressingUpdateReminder = false
    private var automation: AutomationController?
    private(set) var settingsWindow: SettingsWindowController?
    private var onboardingWindow: OnboardingWindowController?
    private var onboardingCapture: UUID?
    private var onboardingCancelledByUser = false
    private var onboardingEscapeMonitor: Any?
    private var onboardingApplication: NSRunningApplication?
    /// The invitation to star OhMyShot on GitHub or join MMFoundation's Discord: counted as captures are kept, shown
    /// once, at a later launch.
    private let communityInvite = CommunityInvite()
    private var communityInviteWindow: CommunityInviteWindowController?
    /// The invitation to support OhMyShot on Open Collective after sustained use, shown when idle.
    private let donationInvite = DonationInvite()
    private var donationInviteWindow: DonationInviteWindowController?
    var historyWindow: HistoryWindowController?
    /// Combine into Collage's window, while it is open.
    var collageWindow: CollageWindowController?
    var collageRequestID: UUID?
    var observations: [Task<Void, Never>] = []
    /// Vision's text models, compiled again in the background once a cleaner or a macOS update takes them.
    private var textModelWarmup: TextModelWarmup?
    /// How long captures stay: as Keep Captures says, and with history off, as long as something holds them.
    lazy var retention = CaptureRetention(
        settings: settings, history: history,
        cards: { [weak self] retention in self?.quickAccess.heldCaptureIDs(for: retention) ?? [] },
        editors: { [weak self] in self?.annotations.openCaptureIDs ?? [] },
        recordingWindows: { [weak self] in self?.recordings.openCaptureIDs ?? [] },
        uploads: { [weak self] in self?.uploads.uploadingIDs ?? [] },
        retainedPictureNames: { [weak self] in
            guard let self else { return [] }
            return annotations.retainedPictureNames.union(captures.inPlaceView?.session.retainedPictureNames ?? [])
        },
        historyChanged: { [weak self] removed in
            guard let self else { return }
            for id in removed {
                captureOutputProfiles[id] = nil
                quickAccess.remove(id)
            }
            historyWindow?.reload()
        }
    )
    /// Copy Text on a Quick Access card or in Capture History: the picture read on this Mac, with Settings' line breaks.
    lazy var textCopier = TextCopier { [weak self] url in
        guard let self else { return nil }
        return try? await textCapture.text(ofPictureAt: url, joinLines: !settings.textRecognitionKeepsLineBreaks)
    }
    /// What the Shortcuts actions run.
    private(set) lazy var shortcuts = ShortcutActions(
        permissions: permissions, uploads: uploads, captures: captures, textCapture: textCapture, files: files, packs: readerPacks,
        pins: pins, displays: displays, holds: retention.shortcutHolds,
        showOnboarding: { [weak self] in
            self?.usageTelemetry?.record(.permissionBlocked)
            self?.showOnboarding()
        },
        used: { [weak self] feature in self?.usageTelemetry?.recordFeature(feature, from: .automation) },
        run: { [weak self] command, kept, done in
            guard let self else { done?(nil); return }
            perform(command, kept: kept, done: done)
        },
        openInEditor: { [weak self] loaded, name in await self?.annotate(loaded, name: name) },
        customShortcuts: customShortcuts,
        runPreset: { [weak self] id in self?.handleCustomShortcut(id: id, from: .automation) },
        runCapture: { [weak self] command, id, kept, done in
            guard let self else { done?(nil); return }
            perform(command, kept: kept, done: done, requestID: id)
        }
    )

    init(updates: UpdateController) {
        self.updates = updates
        #if DEBUG
        hotkeys = HotkeyCenter(profile: .development)
        #else
        hotkeys = HotkeyCenter(profile: .release)
        #endif
        urlScheme = Bundle.main.object(forInfoDictionaryKey: "OMSURLScheme") as? String ?? "ohmyshot"
        updates.isCapturing = { [weak self] in
            guard let self else { return false }
            return overlay.isActive || recordings.isRecording || recordings.isCountingDown || scrolling.isCapturing
        }
    }

    func start() {
        configureLaunchEnvironment()
        configureCaptureOverlay()
        configureReplay()
        let statusItem = makeStatusItem()
        statusItem.tileLayout = { [weak self] in self?.settings.launcherTiles ?? LauncherTileLayout() }
        self.statusItem = statusItem
        automation = makeAutomationController()
        automation?.runPreset = { [weak self] in self?.runAutomationPreset($0) }

        startHotkeys()

        let settings = settings
        observeOverlaySettings(settings)
        observeInterfaceSettings(settings, statusItem: statusItem)
        startHistoryMaintenance(settings)
        startTextModelWarmup()
        observePinAndGuideSettings(settings)
        wireCaptureDelivery()
        wireRecordingLifecycle()
        wireRecordingActions()
        wireCaptureTools()
        wirePins(settings)
        wireAnnotationLifecycle()
        wireAnnotationActions()
        observeDisplayChanges()

        logStartup()
        communityInvite.launched()
        donationInvite.launched()
        // What a crash or a forced quit left of a recording is finished and kept.
        recordings.recoverLeftovers()
        permissions.refresh([.screenRecording])
        // After the permission is known: without it the cover draws the wallpaper's file, never asking for the screen.
        if settings.hidesDesktopIcons { desktopIcons.setShown(true) }
        if permissions.status(of: .screenRecording) == .granted {
            textCapture.prepareCaptureText()
            // Built and fetched once now so the first capture does not pay for them. The panels come
            // first: the app is listed in the shareable content only once it has windows.
            overlay.prepare()
            shareableContent.refresh()
        }
    }

    private func configureLaunchEnvironment() {
        settings.onUsageDataChange = { [weak usageTelemetry] enabled in
            usageTelemetry?.setEnabled(enabled)
        }
        usageTelemetry?.setEnabled(settings.sendsUsageData)
        // As Finder draws it, at the largest size anything of the app shows it (About, alerts): AppKit keeps a
        // snapshot of it at this size.
        let icon = AppActivation.appIcon
        icon.size = NSSize(width: 128, height: 128)
        NSApp.applicationIconImage = icon
        // The Share extension can write only inside this folder, so it has to be there for the extension.
        ShareInbox.standard().prepare()
        ShareInbox.standard().removeStaleBatches()
    }

    private func configureCaptureOverlay() {
        // A capture's text, read on this Mac for the annotation tools.
        AnnotationSession.readText = { AnnotationReadings.reading(of: $0) }
        // Where the blocks of text on a frozen screen lie, found quickly and never read, for a selection's edges
        // to snap to when Settings say so.
        overlay.textBlocks = TextBlockFinder(isOn: { [settings = self.settings] in settings.snapSelectionToText }, find: { await TextBlocks.find(in: $0) })
        overlay.colorCopyGesture = settings.colorCopyGesture
        // The QR codes and barcodes in a selection that stays on a frozen screen, for chips over them.
        overlay.codes = CodeFinder(isOn: { [settings = self.settings] in settings.showsCodesInSelection }, find: { picture in
            let codes = (try? await VisionPipeline.selectionCodes(in: picture)) ?? []
            return codes.map { FoundCode(payload: $0.payload, isMatrix: $0.kind.isMatrix, box: $0.box) }
        })
        overlay.captureLoupeSize = settings.captureLoupeSize
        overlay.captureLoupeMagnification = settings.captureLoupeMagnification
        overlay.onDidEnd = { [weak self] in self?.clearActiveOverlayShortcut() }
        // What a key in the overlay could not do, said by the pointer.
        overlay.onNotice = { [weak self] text in self?.failureNotice.show(text, near: NSEvent.mouseLocation) }
    }

    private func configureReplay() {
        if #available(macOS 27, *) {
            let coordinator = ReplayCoordinator(settings: settings, displays: displays, capturer: capturer, permissions: permissions, recordings: recordings)
            coordinator.onStateChange = { [weak self] active in
                self?.statusItem?.setReplayActive(active)
            }
            replayStorage = coordinator
        }
    }

    private func observeOverlaySettings(_ settings: SettingsStore) {
        observations.append(Task {
            for await languages in observeValues({ settings.ocrLanguages }) {
                TextRecognition.setDefaultLanguages(languages)
            }
        })
        observations.append(Task {
            var initial = true
            for await _ in observeValues({ settings.disabledModelPacks }) {
                if initial {
                    initial = false
                    continue
                }
                TextReaderTool.evictIdleProcesses()
            }
        })
        observations.append(Task { [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.willSleepNotification) {
                TextReaderTool.evictIdleProcesses()
                self?.textCapture.releaseIdleModels()
            }
        })
        observations.append(Task { [weak self] in
            for await format in observeValues({ settings.colorFormat }) {
                // Every overlay's magnifier reads in it, not only Pick Color's: C copies it while capturing.
                self?.overlay.colorFormat = format
            }
        })
        observations.append(Task { [weak self] in
            for await gesture in observeValues({ settings.colorCopyGesture }) {
                self?.overlay.colorCopyGesture = gesture
            }
        })
        observations.append(Task { [weak self] in
            for await size in observeValues({ settings.captureLoupeSize }) {
                self?.overlay.captureLoupeSize = size
            }
        })
        observations.append(Task { [weak self] in
            for await magnification in observeValues({ settings.captureLoupeMagnification }) {
                self?.overlay.captureLoupeMagnification = magnification
            }
        })
        observations.append(Task { [weak self] in
            for await style in observeValues({ settings.captureLoupeStyle }) {
                self?.overlay.captureLoupeStyle = style
            }
        })
        observations.append(Task { [weak self] in
            for await shows in observeValues({ settings.screenshotShowsCursor }) {
                self?.overlay.showsPointer = shows
            }
        })
        observations.append(Task { [weak self] in
            for await shape in observeValues({ settings.areaShape }) {
                self?.overlay.keptShape = AspectRatio(label: shape)
            }
        })
        // A shape chosen on Capture Area's size control is the one Shift keeps from now on; a square is the empty one.
        overlay.onKeptShapeChange = { shape in settings.areaShape = shape == .square ? "" : shape.label }
        overlay.onColorFormatChange = { settings.colorFormat = $0 }
    }

    private func observeInterfaceSettings(_ settings: SettingsStore, statusItem: StatusItemController) {
        observations.append(Task { [weak self] in
            for await _ in observeValues({ settings.quickAccessPreferences }) {
                self?.quickAccess.preferencesChanged()
            }
        })
        observations.append(Task { [weak statusItem] in
            for await visible in observeValues({ settings.showMenuBarIcon }) {
                statusItem?.setVisible(visible)
            }
        })
        connectUpdates(updates)
        startModelPackUpdateReminder()
    }

    private func startHistoryMaintenance(_ settings: SettingsStore) {
        // Also runs once now, which is the launch-time cleanup.
        observations.append(Task { [weak self] in
            var previous: HistoryRetention?
            for await retention in observeValues({ settings.historyRetention }) {
                if retention == .never { self?.textReader.cancelPendingAndIncrementGeneration() }
                self?.retention.removeExpired()
                if previous == .never, retention != .never {
                    self?.textReader.readSoon(rescanning: true)
                }
                previous = retention
            }
        })
        // The converted copies made for dragging out and uploading, from days ago.
        let launch = Date.now
        let cleanCollages = !Relauncher.otherInstancesAreRunning
        Task.detached(priority: .background) {
            ExportedFiles.removeOld()
            if cleanCollages { ProjectPicture.removeLeftovers(before: launch, in: Self.collageFolder) }
        }
    }

    private func startTextModelWarmup() {
        if let models = CompiledTextModels.current() {
            let warmup = TextModelWarmup(models: models) { [weak self] in await self?.textCapture.warmModelsAgain() ?? false }
            warmup.start()
            textModelWarmup = warmup
        }
    }

    private func observePinAndGuideSettings(_ settings: SettingsStore) {
        observations.append(Task { [weak self] in
            for await _ in observeValues({ "\(settings.pinCornerRadius) \(settings.pinShadow) \(settings.pinBorder)" }) {
                self?.pins.appearanceChanged()
            }
        })
        observations.append(Task { [weak self] in
            for await unit in observeValues({ settings.measureUnit }) {
                self?.guidesStorage?.unit = unit
            }
        })
    }

    private func wireCaptureDelivery() {
        captures.onCaptured = { [weak self] item, forceQuickAccess in
            self?.runWithoutUpdateReminder { self?.didCapture(item, forceQuickAccess: forceQuickAccess) }
        }
        recordings.onRecorded = { [weak self] item in
            self?.runWithoutUpdateReminder { self?.didCapture(item) }
        }
        recordings.onRecordingSaveRecovery = { [weak self] item in
            self?.runWithoutUpdateReminder { self?.didCapture(item, forceQuickAccess: true) }
        }
        captures.acquireDeliveryLease = { [weak self] id in
            guard let self else { return {} }
            let release = retention.acquireDeliveryLease(id)
            return { [weak self] in
                release()
                if let self, captureOutputProfiles[id] != nil, history.item(id: id) == nil { captureOutputProfiles[id] = nil }
            }
        }
        recordings.acquireDeliveryLease = { [weak self] id in self?.retention.acquireDeliveryLease(id) ?? {} }
        // Card or not, a screenshot or a recording kept counts toward the community invitation.
        captures.onKept = { [weak self] entry in
            self?.historyWindow?.reload()
            self?.readTextSoon(entry)
            self?.retention.removeExpired()
            self?.usageTelemetry?.record(.screenshot)
            self?.communityInvite.captureKept()
            self?.donationInvite.captureKept()
        }
    }

    private func wireRecordingLifecycle() {
        recordings.onRecordingCompleted = { [weak self] in self?.usageTelemetry?.record(.recording) }
        recordings.onKept = { [weak self] _ in
            self?.historyWindow?.reload()
            self?.retention.removeExpired()
            self?.communityInvite.captureKept()
            self?.donationInvite.captureKept()
        }
        recordings.copiedToClipboard = { [weak self] id in self?.retention.recordingCopied(id) }
        // A recording copied from its card, History, or its window goes to the clipboard as a reference to its file too.
        files.recordingCopied = { [weak self] id in self?.retention.recordingCopied(id) }
        files.copyFailed = { [weak self] in
            self?.failureNotice.show(String(localized: "Couldn’t copy the picture. The clipboard is unchanged."), near: NSEvent.mouseLocation)
        }
        // A recording's window holds the recording while it is open, and lets go of it when it closes.
        recordings.windowOpened = { [weak self] id in self?.quickAccess.setEditing(true, for: id) }
        recordings.windowClosed = { [weak self] id in
            self?.quickAccess.setEditing(false, for: id)
            self?.retention.releaseIfUnheld(id)
            self?.retryUpdateReminderAfterActivity()
        }
        recordings.onStudioDiscarded = { [weak self] id in
            guard let self else { return }
            uploads.cancel(captureID: id)
            captureOutputProfiles[id] = nil
            quickAccess.remove(id)
            historyWindow?.reload()
        }
    }

    private func wireRecordingActions() {
        captures.uploadKept = { [weak self] entry, output in self?.uploadKept(entry, output: output) }
        recordings.uploadKept = { [weak self] entry in self?.uploadKept(entry) }
        captures.saveFailed = { [weak self] failure, id in self?.showSaveFailure(failure, onCardOf: id) }
        recordings.saveFailed = { [weak self] failure, id in self?.showSaveFailure(failure, onCardOf: id) }
        recordings.onDrawOnScreen = { [weak self] in self?.handle(.drawOnScreen, from: .menu) }
        recordings.onStatus = { [weak self] status in
            guard let self else { return }
            switch status {
            case .recording(let time, let paused):
                self.statusItem?.showRecording(
                    elapsed: time,
                    paused: paused,
                    actions: .init(
                        togglePause: { [weak self] in self?.recordings.togglePause() },
                        toggleMicrophone: self.recordings.recordsMicrophone ? { [weak self] in self?.recordings.toggleMicrophoneMute() } : nil,
                        microphoneMuted: self.recordings.isMicrophoneMuted,
                        drawOnScreen: (self.sketch.isActive || self.recordings.canDrawOnScreen)
                            ? { [weak self] in self?.handle(.drawOnScreen, from: .menu) } : nil,
                        isDrawing: self.sketch.isActive,
                        toggleCameraFill: self.recordings.camera.isShowing
                            ? { [weak self] in self?.recordings.camera.perform(.toggleFill) } : nil,
                        cameraFills: self.recordings.camera.isFilling,
                        stop: { [weak self] in self?.recordings.stop() },
                        delete: { [weak self] in self?.recordings.confirmAndDelete() }
                    )
                )
            case .makingGIF(let progress):
                self.statusItem?.showProgress(.makingGIF(progress))
            case .exportingStudio(let progress):
                self.statusItem?.showProgress(.exportingStudio(progress))
            case .idle:
                self.statusItem?.endRecording()
                self.retryUpdateReminderAfterActivity()
            }
        }
        recordings.onChanged = { [weak self] entry in
            self?.recordingChanged(entry)
        }
        recordings.onSaved = { [weak self] id, destination, isCurrent in
            self?.quickAccess.markSaved(id, at: destination, byCard: false, isCurrent: isCurrent)
        }
        recordings.shortcutKeys = { [weak self] in
            self?.hotkeys.keys(for: .recordScreen)
        }
    }

    private func wireCaptureTools() {
        captures.openInEditor = { [weak self] entry, scale in
            self?.annotations.annotate(entry, scale: scale)
        }
        captures.openNotKeptInEditor = { [weak self] image, document, scale, name, record, add in
            self?.annotations.annotate(notKept: image, document: document, scale: scale, title: name, record: record, add: add)
        }
        // All-In-One hands on what it does not do itself.
        captures.allInOneTextWithPolicy = { [weak self] area, frozen, windows, copiesToClipboard, allowsCloud in
            guard let self else { return }
            let joinLines = !self.settings.textRecognitionKeepsLineBreaks
            Task {
                await self.textCapture.recognize(
                    region: area, frozen: frozen, windows: windows, joinLines: joinLines,
                    copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud
                )
            }
        }
        captures.onCaptureWindowsTextWithPolicy = { [weak self] windows, copiesToClipboard, allowsCloud in
            Task { await self?.textCapture.recognize(windows: windows, copiesToClipboard: copiesToClipboard, allowsCloud: allowsCloud) }
        }
        captures.allInOneTranslateWithPolicy = { [weak self] area, frozen, _, allowsCloud in
            Task { await self?.textCapture.translate(region: area, frozen: frozen, allowsCloud: allowsCloud) }
        }
        captures.onTranslateWindowsWithPolicy = { [weak self] windows, allowsCloud in
            Task { await self?.textCapture.translate(windows: windows, allowsCloud: allowsCloud) }
        }
        captures.allInOneScrollWithOptions = { [weak self] area, windowID, options, copiesToClipboard in
            self?.scrolling.begin(area: area, starts: true, windowID: windowID, options: options, copiesToClipboard: copiesToClipboard)
        }
        captures.onRecord = { [weak self] target, display, choices, app in
            self?.recordings.record(target, on: display, choices: choices, appName: app)
        }
        captures.recordingSetupCancelled = { [weak self] in self?.recordings.recordingSetupCancelled() }
        captures.canUpload = { [weak self] in self?.uploads.canUpload ?? false }
        captures.onColor = { [weak self] color, point, modifiers, keyboard in
            self?.colorPicker.deliver(color, at: point, modifiers: modifiers, keyboard: keyboard)
        }
        overlay.onCopyColor = { [weak self] color, point in
            // The gesture's modifiers choose this action; Option must not open the color card here.
            self?.colorPicker.deliver(color, at: point, modifiers: [])
        }
        captures.allInOneWillMeasureWithOptions = { [weak self] copiesToClipboard, options in
            self?.measurer.configureOverlay(copiesToClipboard: copiesToClipboard, options: options)
        }
        colorPicker.pin = { [weak self] color in
            guard let pinned = PinColor(color.cgColor) else { return NSSound.beep() }
            self?.pins.pin(color: pinned)
        }
        scrolling.doneKeys = { [weak self] in
            self?.hotkeys.keys(for: .scrollingCapture)
        }
        captures.selfTimerKeys = { [weak self] in
            self?.hotkeys.keys(for: .selfTimer)
        }
    }

    private func wirePins(_ settings: SettingsStore) {
        captures.onPin = { [weak self] frame, entry, onBackground in
            guard let self else { return }
            // The capture's scale as the history keeps it: a selection across displays is taken at the largest of theirs,
            // and a window captured with its shadow is larger than its frame. Without a record, its display's.
            let scale = entry?.pixelsPerPoint.map { CGFloat($0) }
                ?? displays.layout.display(id: frame.displayID)?.pixelsPerPoint ?? frame.pixelsPerPoint
            let profile = entry.flatMap { outputProfile(for: $0) }
            pins.pin(frame.image, scale: scale, origin: entry.map { .capture($0.id) } ?? .clipboard, over: frame.frame,
                     onBackground: onBackground, output: profile?.output, clipboardFormat: profile?.clipboardFormat)
        }
        // Pins are in new captures as they are on screen (Settings can leave them out); a pin just opened
        // is fetched into the capturable content at once, so the next capture has it.
        captures.desktopIcons = desktopIcons
        recordings.desktopIcons = desktopIcons
        capturer.includedWindowIDs = { [weak self] in
            guard let self else { return Self.standardWindowIDs() }
            // The cover over the desktop icons too: a capture shows the desktop as it looks.
            let covers = desktopIcons.isShown ? desktopIcons.windowIDs : []
            let guideWindows: Set<CGWindowID> = settings.guidesAppearInCaptures ? (guidesStorage?.canvasWindowIDs ?? []) : []
            return pins.capturedWindowIDs.union(Self.standardWindowIDs()).union(covers).union(sketch.canvasWindowIDs).union(guideWindows)
        }
        pins.onChange = { [weak self] in self?.shareableContent.refresh() }
        // The pins open when the app last quit, once captures can take them in.
        pins.restore()
        observations.append(Task { [weak self] in
            for await _ in observeValues({ settings.pinsComeBack }) {
                self?.pins.keepingChanged()
            }
        })
    }

    private func wireAnnotationLifecycle() {
        annotations.onChange = { [weak self] entry, data in
            self?.pictureChanged(entry, data: data, savedCopyIsStale: true)
        }
        annotations.onAdded = { [weak self] in self?.readTextSoon($0) }
        // A card is not closed by itself under the editor that has its capture open.
        annotations.onEditing = { [weak self] id, editing in
            guard let self else { return }
            quickAccess.setEditing(editing, for: id)
            if !editing {
                originatingPins[id] = nil
                retention.releaseIfUnheld(id)
                retention.sweepWallpaperPictures()
            }
        }
        annotations.onOpen = { [weak self] id in self?.quickAccess.dismiss(id) }
    }

    private func wireAnnotationActions() {
        // The editor's window has no card to say why a copy could not be saved: the reading by the pointer does.
        annotations.saveCopy = { [weak self] entry, file in
            guard let self, let saved = savedOrSaidWhy(await files.saveScreenshot(fileAt: file, entry: entry, asks: true)) else { return nil }
            quickAccess.markSaved(entry.id, at: saved)
            return saved
        }
        annotations.saveAs = { [weak self] file, entry, scale in
            guard let self, let saved = savedOrSaidWhy(await files.saveScreenshotAs(fileAt: file, entry: entry, scale: scale)) else { return nil }
            if let entry { quickAccess.markSaved(entry.id, at: saved) }
            return saved
        }
        annotations.saveFile = { [weak self] file, scale in
            guard let self else { return nil }
            return savedOrSaidWhy(await files.saveScreenshot(fileAt: file, scale: scale, asks: true))
        }
        annotations.fileToHandOver = { [weak self] file, scale in
            guard let self else { return nil }
            return handedOverOrSaidWhy(files.fileToHandOver(file, scale: scale))
        }
        annotations.copyCapturePicture = { [weak self] id, image, png, name, scale in
            guard let self else { return false }
            return await files.copy(.init(image), png: png, name: name, scale: scale,
                                    profile: id.flatMap { outputProfile(forID: $0) })
        }
        // As a card pins, uploads, and lists its destinations.
        annotations.pinPicture = { [weak self] image, scale, entry in
            guard let self else { return }
            let profile = entry.flatMap { outputProfile(for: $0) }
            pins.pin(image, scale: scale, origin: entry.map { .capture($0.id) } ?? .clipboard,
                     output: profile?.output, clipboardFormat: profile?.clipboardFormat)
        }
        annotations.uploadMenu = { [weak self] in self?.uploads.destinations.menu ?? .hidden }
        annotations.uploadFile = { [weak self] id, file, destination, scale in
            self?.upload(captureID: id, fileURL: file, to: destination, scale: scale)
        }
        annotations.isUploading = { [weak self] id in self?.uploads.isUploading(id) ?? false }
        annotations.recognizeText = { [weak self] image, scale, title in
            self?.textCapture.openPanel(image: image, scale: scale, source: title)
        }
        // An editor's action that could not be done says why by the pointer, where it only beeped.
        annotations.tell = { [weak self] sentence in
            self?.failureNotice.show(sentence, near: NSEvent.mouseLocation)
        }
    }

    private func observeDisplayChanges() {
        displays.onChange = { [weak self] layout in
            guard let self else { return }
            shareableContent.refresh()
            captures.displaysChanged(to: layout)
            captures.cancelSelfTimer()
            overlay.prepare()
            quickAccess.displaysChanged()
            pins.displaysChanged()
            if desktopIcons.isShown { desktopIcons.refresh() }
        }
    }

    func prepareForTermination() {
        usageTelemetry?.stop()
        clearOnboardingEscapeMonitor()
        onboardingWindow?.preserveProgress()
        quickAccess.dismissFirstCaptureHint()
        // A card waiting under Undo goes to the Trash as it would have a moment later.
        quickAccess.finishTrashingNow()
        pins.finishKeeping()
        if guidesStorage?.isActive == true { guidesStorage?.stop() }
        textReader.stop()
        textCapture.stop()
        textCapture.releaseIdleModels(force: true)
        TextReaderTool.terminateAllActiveProcesses()
    }

    /// Stops a recording and keeps it before the app quits, and the replay's buffers once the clips being
    /// saved are kept; `done` runs once all of it is. False when nothing needed waiting for.
    func finishRecordingBeforeQuitting(_ done: @escaping (Bool) -> Void) -> Bool {
        var waiting = 1
        var mayQuit = true
        let finished = {
            waiting -= 1
            if waiting == 0 { done(mayQuit) }
        }
        if recordings.finishBeforeQuitting({ saved in
            mayQuit = mayQuit && saved
            finished()
        }) { waiting += 1 }
        // An upload still going is cancelled, and quitting waits until its transfer has stopped and cleaned up.
        if uploads.cancelAll(then: finished) { waiting += 1 }
        if #available(macOS 27, *), replay?.finishBeforeQuitting(finished) == true { waiting += 1 }
        // The count's own share: what still waits calls `done` when it ends.
        waiting -= 1
        return waiting > 0
    }

    @available(macOS 27, *)
    var replay: ReplayCoordinator? {
        replayStorage as? ReplayCoordinator
    }

    func handle(url: URL, senderPID: pid_t?) {
        automation?.handle(url, senderPID: senderPID)
    }

    func handle(url: URL, caller: AutomationCaller?) {
        automation?.handle(url, caller: caller)
    }

    func showSettings(_ tab: SettingsTab = .general, landingOn row: String? = nil) {
        let controller = settingsWindow ?? makeSettingsWindow()
        settingsWindow = controller
        controller.show(tab, landingOn: row)
    }

    func showHistory() {
        let controller = historyWindow ?? makeHistoryWindow()
        historyWindow = controller
        controller.show()
        // Its search waits on captures not read yet, Low Power Mode or not; with history off they leave with
        // their cards.
        // A capture the reader failed on is sent once more.
        if settings.historyRetention != .never { textReader.readNow(retryingFailed: true) }
    }

    /// Shows at most one ordinary-launch window: Getting Started on a fresh install (recording the build without
    /// stacking What's New), What's New after updating from an older build, or the one-time community invitation.
    func presentLaunchWindows() {
        let showedOnboarding = presentOnboardingIfNeeded()
        updates.showReleaseNotesAfterUpdate(onboardingPending: showedOnboarding || onboardingProgress.shouldPresentAutomatically)
        offerCommunityInvite()
        offerDonationInvite()
    }

    /// Ordinary launches and Finder reopens can resume a guide. URL/file launches call neither: their operation
    /// comes first, and a later ordinary open is the next opportunity. No permissions prompt is repeated at launch.
    @discardableResult
    func presentOnboardingIfNeeded() -> Bool {
        guard onboardingProgress.shouldPresentAutomatically else { return false }
        guard onboardingCapture == nil else { return true }
        showGuide(at: onboardingProgress.step, autoAdvanceGrantedPermission: true)
        return true
    }

    func replayOnboarding() {
        guard onboardingCapture == nil else { return }
        if let onboardingWindow, onboardingWindow.isTour { return onboardingWindow.show() }
        onboardingWindow?.preserveProgress()
        onboardingWindow?.close()
        onboardingWindow = nil
        onboardingProgress.replay()
        showGuide(at: .welcome)
    }

    private func rememberOnboardingApplication() {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            onboardingApplication = front
        }
    }

    private func showGuide(at step: OnboardingProgress.Step, message: String? = nil, autoAdvanceGrantedPermission: Bool = false) {
        if let onboardingWindow { return onboardingWindow.show() }
        rememberOnboardingApplication()
        let controller = OnboardingWindowController(
            permissions: permissions, startingAt: step, mode: .tour,
            autoAdvanceGrantedPermission: autoAdvanceGrantedPermission,
            captureMessage: message,
            cardCorner: settings.quickAccessCorner,
            stepChanged: { [weak self] in self?.onboardingProgress.move(to: $0) },
            openShortcuts: { [weak self] in self?.showSettings(.shortcuts) },
            capture: { [weak self] in self?.beginOnboardingCapture() },
            relaunch: { Relauncher.relaunch() }
        )
        controller.onDismiss = { [weak self] in
            self?.onboardingProgress.skip()
            self?.onboardingApplication = nil
        }
        keepOnboarding(controller)
    }

    private func clearOnboardingEscapeMonitor() {
        if let monitor = onboardingEscapeMonitor {
            NSEvent.removeMonitor(monitor)
            onboardingEscapeMonitor = nil
        }
    }

    /// The guide's button and Capture Area's real shortcut share this path, including cancellation and retry.
    @discardableResult
    func beginOnboardingCaptureIfReady() -> Bool {
        if onboardingCapture != nil {
            if overlay.isActive {
                onboardingCancelledByUser = true
                overlay.cancel()
            }
            return true
        }
        guard onboardingWindow?.isTour == true, onboardingWindow?.currentStep == .capture else { return false }
        beginOnboardingCapture()
        return true
    }

    private func beginOnboardingCapture() {
        guard onboardingCapture == nil else { return }
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else {
            onboardingProgress.move(to: .permission)
            onboardingWindow?.closeForCapture()
            onboardingWindow = nil
            showGuide(at: .permission)
            return
        }
        // Don't let another active operation turn an unrelated capture into the guide's result.
        guard !overlay.isActive, !recordings.isRecording, !recordings.isCountingDown, !scrolling.isCapturing else { return NSSound.beep() }
        let attempt = UUID()
        onboardingCapture = attempt
        onboardingCancelledByUser = false
        clearOnboardingEscapeMonitor()
        onboardingEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { self?.onboardingCancelledByUser = true }
            }
            return event
        }
        onboardingProgress.move(to: .capture)
        onboardingWindow?.closeForCapture()
        onboardingWindow = nil
        settingsWindow?.close()
        quickAccess.dismissFirstCaptureHint()
        if let application = onboardingApplication, !application.isTerminated { application.activate() }
        // Let WindowServer remove the guide and restore the previous app before freezing the screen.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, onboardingCapture == attempt else { return }
            captures.captureArea(followUp: CaptureFollowUp(deliverCard: { [weak self] item, isCopied in
                guard let self else { return }
                runWithoutUpdateReminder { didCapture(item, forceQuickAccess: true) }
                guard onboardingCapture == attempt else { return }
                quickAccess.showFirstCaptureHint(for: item.id, isCopied: isCopied)
            }, done: { [weak self] entry in
                guard let self, onboardingCapture == attempt else { return }
                onboardingCapture = nil
                clearOnboardingEscapeMonitor()
                let cancelled = onboardingCancelledByUser
                onboardingCancelledByUser = false
                if entry != nil {
                    onboardingProgress.complete()
                    onboardingApplication = nil
                } else if cancelled {
                    // User intentionally pressed Esc to cancel the practice capture: return cleanly without an error box.
                    showGuide(at: .capture)
                } else {
                    showGuide(at: .capture, message: String(localized: "No capture was completed. Try again, or skip the guide. If access just changed, relaunch OhMyShot."))
                }
            }))
        }
    }

    /// An operation without screen access opens the permission page. Active tours keep their progress and
    /// continue from there; returning users see just the repair. Debug checks can substitute the shortcut data.
    func showOnboarding(
        at step: OnboardingWindowController.Step = .permission,
        keys: (hotKeys: () -> [String: Any]?, bindings: @MainActor () -> [SystemScreenshotKeys.Binding])? = nil
    ) {
        if keys != nil, let open = onboardingWindow {
            open.preserveProgress()
            open.close()
            onboardingWindow = nil
        }
        if keys == nil, onboardingProgress.shouldPresentAutomatically {
            onboardingProgress.move(to: .permission)
            if let open = onboardingWindow {
                open.closeForCapture()
                onboardingWindow = nil
            }
            return showGuide(at: .permission)
        }
        let controller = onboardingWindow ?? OnboardingWindowController(
            permissions: permissions,
            startingAt: step,
            readHotKeys: keys?.hotKeys ?? SystemScreenshotKeys.readHotKeys,
            bindings: keys?.bindings ?? SystemScreenshotKeys.currentBindings,
            relaunch: { Relauncher.relaunch() }
        )
        keepOnboarding(controller)
    }

    private func keepOnboarding(_ controller: OnboardingWindowController) {
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            if self?.onboardingWindow === controller { self?.onboardingWindow = nil }
        }
        onboardingWindow = controller
        controller.show()
    }

    /// At launch, the community invitation (GitHub and Discord), once, when `CommunityInvite` says it may appear.
    /// Never as a capture is kept, though that is when it becomes due: the capture is on the clipboard on its way
    /// somewhere, and a window coming forward would take the keys it is pasted with.
    private func offerCommunityInvite() {
        guard communityInvite.mayAppear(busy: isBusyForCommunityInvite) else { return }
        communityInvite.shown()
        Log.app.notice("Showing the community invitation")
        let controller = CommunityInviteWindowController()
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            if self?.communityInviteWindow === controller { self?.communityInviteWindow = nil }
        }
        communityInviteWindow = controller
        controller.show()
    }

    /// Offers a gentle Open Collective donation prompt after sustained usage, never stacking with onboarding,
    /// What's New, the community invitation, or any active capture/editor work.
    private func offerDonationInvite() {
        guard donationInvite.mayAppear(busy: isBusyForCommunityInvite) else { return }
        Log.app.notice("Showing the donation invitation")
        let controller = DonationInviteWindowController()
        controller.onDonate = { [weak self] in
            self?.donationInvite.dismiss()
        }
        controller.onDismissPermanently = { [weak self] in
            self?.donationInvite.dismiss()
        }
        controller.onSnooze = { [weak self] in
            self?.donationInvite.snooze()
        }
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            if self?.donationInviteWindow === controller { self?.donationInviteWindow = nil }
        }
        donationInviteWindow = controller
        controller.show()
    }

    func openDonationPage() {
        NSWorkspace.shared.open(DonationInvite.openCollective)
        donationInvite.dismiss()
    }

    #if DEBUG
    func showDonationInvitePreview() {
        donationInviteWindow?.close()
        let controller = DonationInviteWindowController()
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self, weak controller] in
            if self?.donationInviteWindow === controller { self?.donationInviteWindow = nil }
        }
        donationInviteWindow = controller
        controller.show()
    }
    #endif

    /// Whatever the invitation must not come in front of: a capture's overlay or countdown, a recording, a scrolling
    /// capture, an editor (a recording's or Studio's too), onboarding, a window asking for an answer, or a window of the
    /// app's in use.
    private var isBusyForCommunityInvite: Bool {
        overlay.isActive || captures.isSelfTimerRunning || recordings.isRecording || recordings.isCountingDown
            || scrolling.isCapturing || annotations.isEditing || !recordings.openRecordingIDs.isEmpty
            || onboardingWindow != nil || communityInviteWindow != nil || donationInviteWindow != nil
            || updates.isShowingReleaseNotes == true
            || NSApp.modalWindow != nil || NSApp.windows.contains { $0.isVisible && $0.attachedSheet != nil }
            || NSApp.keyWindow != nil
    }

    private func runWithoutUpdateReminder(_ work: () -> Void) {
        let previous = suppressingUpdateReminder
        suppressingUpdateReminder = true
        defer { suppressingUpdateReminder = previous }
        work()
    }

    /// Capture callbacks can arrive just before their coordinator clears its busy flag.
    func retryUpdateReminderAfterActivity() {
        guard !suppressingUpdateReminder else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            self?.updates.presentReminderIfNeeded()
            self?.packUpdates?.presentIfNeeded()
            self?.offerDonationInvite()
        }
    }

    private var isBusyForUpdateReminder: Bool {
        overlay.isActive || captures.isSelfTimerRunning || recordings.isRecording || recordings.isCountingDown
            || scrolling.isCapturing || annotations.isEditing || !recordings.openRecordingIDs.isEmpty
            || onboardingWindow != nil || communityInviteWindow != nil || donationInviteWindow != nil
            || updates.isShowingReleaseNotes == true
            || NSApp.modalWindow != nil || NSApp.windows.contains { $0.isVisible && $0.attachedSheet != nil }
    }

    func connectUpdates(_ updates: UpdateController) {
        updates.isCapturing = { [weak self] in
            guard let self else { return false }
            return self.overlay.isActive || self.captures.isSelfTimerRunning
                || self.recordings.isRecording || self.recordings.isCountingDown || self.scrolling.isCapturing
        }
        updates.canPresentReminder = { [weak self] in
            guard let self else { return false }
            return !self.isBusyForUpdateReminder
        }
        observations.append(Task { [weak self, weak updates] in
            for await version in observeValues({ updates?.status.waiting }) {
                self?.statusItem?.setUpdateVersion(version)
            }
        })
        observations.append(Task { [weak updates] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                updates?.presentReminderIfNeeded()
            }
        })
    }

    /// A while after launch, looks for an update of a model pack on this Mac (reading, never changing, what is there) and
    /// asks about it as the app's own update is asked about: only while nothing is going on, and never while that waits.
    private func startModelPackUpdateReminder() {
        let center = readerPacks.center
        guard !center.isEmpty else { return }
        let reminder = ModelPackUpdateReminder(center: center)
        reminder.isEnabled = { [weak self] id in self?.settings.isModelPackEnabled(id) ?? true }
        reminder.canPresent = { [weak self] in
            guard let self else { return false }
            return !isBusyForUpdateReminder && updates.status.waiting == nil
        }
        reminder.showPacks = { [weak self] in self?.showSettings(.text, landingOn: SettingsWindowController.modelPacksRow) }
        reminder.download = { [weak self, weak center] pack in
            let mirror = self?.settings.modelPackMirrorURL ?? ""
            center?.download(pack, customMirror: mirror.isEmpty ? nil : mirror)
        }
        packUpdates = reminder
        observations.append(Task { [weak reminder] in
            // After launch's own work, and after What's New, which an update of the app opens first.
            try? await Task.sleep(for: .seconds(15))
            await reminder?.look()
        })
        observations.append(Task { [weak reminder] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                reminder?.presentIfNeeded()
            }
        })
    }

    // MARK: - Wiring

    func makeSettingsWindow() -> SettingsWindowController {
        let controller = SettingsWindowController(dependencies: SettingsDependencies(
            settings: settings,
            customShortcuts: customShortcuts,
            permissions: permissions,
            urlScheme: urlScheme,
            relaunch: { Relauncher.relaunch() },
            openHistory: { [weak self] in self?.showHistory() },
            showOnboarding: { [weak self] in self?.replayOnboarding() },
            retentionPreview: { [weak self] in await self?.retention.preview(for: $0) },
            destinations: uploads.destinations,
            uploadRecords: uploads.records,
            recordActions: SettingsDependencies.UploadRecordActions(
                copyLink: { [weak self] in self?.uploads.copyLink(of: $0) },
                open: { [weak self] in self?.uploads.open($0) },
                forget: { [weak self] in self?.uploads.forget($0) },
                forgetAll: { [weak self] in self?.uploads.forgetAllRecords() },
                canDelete: { [weak self] in self?.uploads.canDelete($0) ?? false },
                delete: { [weak self] in self?.uploads.deleteFromStorage($0) }
            ),
            backgrounds: SettingsDependencies.Backgrounds(
                presets: {
                    BackdropPresets.shared.choices.map { preset in
                        let name = preset.id == BackdropPresets.roundedShadow.id ? String(localized: "Rounded corners and shadow") : preset.name
                        return SettingsDependencies.Backgrounds.Choice(id: preset.id, name: name)
                    }
                },
                automatic: { BackdropPresets.shared.automatic?.id },
                setAutomatic: { BackdropPresets.shared.setAutomatic($0) }
            ),
            modelPacks: readerPacks.center,
            cloudModels: shownCloudModels,
            updates: SettingsDependencies.Updates(
                canCheck: { [updates] in updates.canCheckForUpdates },
                check: { [updates] in updates.checkForUpdates() },
                automaticallyChecks: { [updates] in updates.automaticallyChecksForUpdates },
                setAutomaticallyChecks: { [updates] in updates.setAutomaticallyChecksForUpdates($0) },
                automaticallyDownloads: { [updates] in updates.automaticallyDownloadsUpdates },
                setAutomaticallyDownloads: { [updates] in updates.setAutomaticallyDownloadsUpdates($0) },
                status: updates.status
            ),
            acknowledgments: Bundle.main.url(forResource: "Acknowledgments", withExtension: "md"),
            launcherTiles: { [weak self] in self?.statusItem?.launcherTileChoices() ?? .none }
        ))
        controller.onClose = MemoryRelief.releasingOnNextTurn { [weak self] in self?.settingsWindow = nil }
        return controller
    }

    private func logStartup() {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        Log.app.notice("Started \(Log.subsystem, privacy: .public) \(version, privacy: .public) (\(build, privacy: .public)), \(self.displays.layout.displays.count, privacy: .public) display(s), URL scheme \(self.urlScheme, privacy: .public)")
    }
}
