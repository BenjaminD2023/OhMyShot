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

/// What the global shortcuts and the URL API's commands run.
extension CompositionRoot {
    func handle(_ shortcut: CaptureShortcut, from source: UsageTelemetry.Source) {
        let keepsLauncherOpen = StatusItemController.shouldKeepLauncherOpen(for: shortcut)
        let launcherWindowID = keepsLauncherOpen ? statusItem?.launcherWindowID : nil
        if !keepsLauncherOpen { statusItem?.dismissLauncher() }
        Log.signposter.emitEvent("hotkey")
        Log.hotkeys.notice("hotkey.\(shortcut.rawValue, privacy: .public)")
        recordUse(of: shortcut.rawValue, from: source)
        if shortcut == .captureArea, beginOnboardingCaptureIfReady() {
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        switch shortcut {
        case .openHistory:
            showHistory()
            return
        case .copyLatestCapture:
            quickAccess.copyLatest()
            return
        case .annotateLatestCapture:
            annotateLatestCapture()
            return
        case .openFromClipboard:
            annotateClipboard()
            return
        case .pinFromClipboard:
            pinClipboard()
            return
        case .recognizeClipboard:
            textCapture.openClipboardImage()
            return
        case .togglePins:
            // From their shortcuts, with nothing to act on, both say so by the pointer: a beep alone, often muted, read
            // as a shortcut that did nothing. Their menu items are dimmed instead.
            if pins.isEmpty {
                failureNotice.show(String(localized: "No pins to hide or show."), near: NSEvent.mouseLocation)
            } else {
                pins.setHidden(!pins.areHidden)
            }
            return
        case .restoreRecentlyClosed:
            if quickAccess.canRestoreRecentlyClosed {
                quickAccess.restoreRecentlyClosed()
            } else {
                failureNotice.show(String(localized: "No recently closed card to restore."), near: NSEvent.mouseLocation)
            }
            return
        case .toggleDesktopIcons:
            setDesktopIconsHidden(!settings.hidesDesktopIcons)
            return
        case .pauseRecording:
            recordings.togglePause()
            return
        case .toggleRecordingMicrophone:
            recordings.toggleMicrophoneMute()
            return
        case .controlQuickAccess:
            quickAccess.focusLatest()
            return
        case .drawOnScreen:
            // Drawn over the screen, not taken from it: no Screen Recording needed.
            toggleScreenDrawing()
            return
        case .screenGuides:
            // Drawn over the screen, not taken from it: no Screen Recording needed.
            toggleScreenGuides()
            return
        default:
            break
        }
        quickAccess.dismissFirstCaptureHint()
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else {
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            usageTelemetry?.record(.permissionBlocked)
            showOnboarding()
            return
        }
        // Pressing the active capture mode's shortcut again toggles the overlay off; pressing a different capture
        // shortcut switches straight to the new mode without requiring Escape first.
        if handleActiveOverlaySwitch(for: .builtIn(shortcut), opensOverlay: Self.opensOverlay(shortcut)) {
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        switch shortcut {
        case .captureArea:
            captures.captureArea(includingLauncherWindowID: launcherWindowID)
        case .allInOne:
            captures.allInOne()
        case .annotateArea:
            captures.annotateArea()
        case .pinArea:
            captures.pinArea(includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndCopy:
            captures.captureArea(followUp: CaptureFollowUp(action: .copy), includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndSave:
            captures.captureArea(followUp: CaptureFollowUp(action: .save), includingLauncherWindowID: launcherWindowID)
        case .captureAreaAndAnnotate:
            captures.captureArea(followUp: CaptureFollowUp(action: .annotate), includingLauncherWindowID: launcherWindowID)
        case .captureFullscreen:
            captures.captureFullscreen()
        case .captureAreaAndUpload:
            guard let followUp = followUp(for: .upload, asksForName: true) else {
                if keepsLauncherOpen { statusItem?.dismissLauncher() }
                return
            }
            captures.captureArea(followUp: followUp, includingLauncherWindowID: launcherWindowID)
        case .captureFullscreenAndUpload:
            guard let followUp = followUp(for: .upload, asksForName: true) else { return }
            captures.captureFullscreen(followUp: followUp)
        case .captureWindow:
            captures.captureWindow()
        case .selfTimer:
            captures.selfTimer()
        case .capturePreviousArea:
            captures.capturePreviousArea()
        case .captureText:
            captures.cancelSelfTimer()
            textCapture.captureText(joinLines: !settings.textRecognitionKeepsLineBreaks)
        case .captureTextJoined:
            captures.cancelSelfTimer()
            textCapture.captureText(joinLines: true)
        case .captureFormula:
            captures.cancelSelfTimer()
            textCapture.captureFormula()
        case .translateArea:
            captures.cancelSelfTimer()
            textCapture.translateArea()
        case .pickColor:
            captures.cancelSelfTimer()
            colorPicker.pickColor()
        case .measure:
            captures.cancelSelfTimer()
            measurer.measure()
        case .recordScreen:
            captures.cancelSelfTimer()
            recordings.recordScreen()
        case .saveReplay:
            if #available(macOS 27, *) { replay?.save() }
        case .scrollingCapture:
            scrolling.begin()
        default:
            Log.hotkeys.notice("Not available yet: \(shortcut.rawValue, privacy: .public)")
        }
    }

    func startHotkeys() {
        hotkeys.installDefaultShortcutsIfNeeded()
        hotkeys.activate { [weak self] shortcut in
            self?.handle(shortcut, from: .hotkey)
        }
        hotkeys.syncCustomShortcuts(customShortcuts.shortcuts.map(\.id)) { [weak self] id in
            self?.handleCustomShortcut(id: id, from: .hotkey)
        }
        captures.onDeliveryProfile = { [weak self] id, profile in
            guard let self, let entry = history.item(id: id) else { return }
            keepOutputProfile(profile, for: entry)
        }
        observations.append(Task { [weak self] in
            guard let self else { return }
            for await ids in observeValues({ self.customShortcuts.shortcuts.map(\.id) }) {
                self.hotkeys.syncCustomShortcuts(ids)
            }
        })
    }

    /// Runs a user-defined custom capture shortcut with its per-shortcut overrides applied over global settings.
    func handleCustomShortcut(id: UUID, from source: UsageTelemetry.Source) {
        guard let preset = customShortcuts.shortcut(id: id) else { return }
        let options = preset.resolved(with: settings, hasUploadDestination: uploads.canUpload)
        let keepsLauncherOpen = preset.mode.keepsLauncherOpen(annotate: options.annotate)
        let launcherWindowID = keepsLauncherOpen ? statusItem?.launcherWindowID : nil
        if !keepsLauncherOpen { statusItem?.dismissLauncher() }
        Log.signposter.emitEvent("hotkey")
        Log.hotkeys.notice("hotkey.custom.\(preset.mode.rawValue, privacy: .public)")
        recordCustomUse(mode: preset.mode, from: source)
        quickAccess.dismissFirstCaptureHint()
        guard canStartCustomShortcut(preset, options: options) else {
            if keepsLauncherOpen { statusItem?.dismissLauncher() }
            return
        }
        dispatchCustomShortcut(preset, options: options, launcherWindowID: launcherWindowID, allowsCloud: source != .automation)
    }

    func runAutomationPreset(_ selector: AutomationURLParser.Preset) {
        let matches: [CustomCaptureShortcut]
        switch selector {
        case .id(let id): matches = customShortcuts.shortcuts.filter { $0.id == id }
        case .name(let title): matches = customShortcuts.shortcuts.filter { $0.displayTitle == title }
        }
        guard matches.count == 1, let preset = matches.first else {
            NSSound.beep()
            let message = matches.isEmpty
                ? String(localized: "That custom capture shortcut wasn’t found.")
                : String(localized: "More than one custom capture shortcut has that name. Use its ID instead.")
            openingNotice.show(message, near: NSEvent.mouseLocation)
            return
        }
        handleCustomShortcut(id: preset.id, from: .automation)
    }

    private func canStartCustomShortcut(_ preset: CustomCaptureShortcut, options: ResolvedCaptureOptions) -> Bool {
        permissions.refresh([.screenRecording])
        guard permissions.status(of: .screenRecording) == .granted else {
            usageTelemetry?.record(.permissionBlocked)
            showOnboarding()
            return false
        }
        if handleActiveOverlaySwitch(for: .custom(preset.id), opensOverlay: preset.mode.opensOverlay) {
            return false
        }
        if options.explicitlyUploads, !uploads.canUpload {
            uploads.tellNoDestination()
            return false
        }
        return true
    }

    private func dispatchCustomShortcut(
        _ preset: CustomCaptureShortcut, options: ResolvedCaptureOptions, launcherWindowID: CGWindowID?, allowsCloud: Bool
    ) {
        let followUp = CaptureFollowUp(options: options)
        switch preset.mode {
        case .area:
            dispatchAreaCustomShortcut(options: options, followUp: followUp, launcherWindowID: launcherWindowID)
        case .fullscreen:
            captures.captureFullscreen(followUp: followUp)
        case .window:
            captures.captureWindow(followUp: followUp)
        case .previousArea:
            captures.capturePreviousArea(followUp: followUp)
        case .scrolling:
            scrolling.begin(options: options, doneKeys: hotkeys.keys(forCustomShortcut: preset.id))
        case .allInOne:
            captures.allInOne(options: options, allowsCloud: allowsCloud)
        case .selfTimer:
            captures.selfTimer(cancelKeys: hotkeys.keys(forCustomShortcut: preset.id), followUp: followUp)
        }
    }

    private func dispatchAreaCustomShortcut(
        options: ResolvedCaptureOptions, followUp: CaptureFollowUp, launcherWindowID: CGWindowID?
    ) {
        if options.annotate == .inPlace {
            captures.annotateArea(options: options)
        } else {
            captures.captureArea(followUp: followUp, includingLauncherWindowID: launcherWindowID)
        }
    }

    private func recordCustomUse(mode: CustomCaptureShortcut.Mode, from source: UsageTelemetry.Source) {
        let feature = switch mode {
        case .area: "captureArea"
        case .fullscreen: "captureFullscreen"
        case .window: "captureWindow"
        case .previousArea: "capturePreviousArea"
        case .scrolling: "scrollingCapture"
        case .allInOne: "allInOne"
        case .selfTimer: "selfTimer"
        }
        recordUse(of: feature, from: source)
    }

    /// Cancels an active overlay when another shortcut fires; returns true if pressing the same shortcut toggled it off.
    private func handleActiveOverlaySwitch(for trigger: OverlayShortcutTracker.Trigger, opensOverlay: Bool) -> Bool {
        let trackerKey = ObjectIdentifier(self)
        if overlay.isActive || captures.preparingRequestID != nil {
            let previous = OverlayShortcutTracker.active[trackerKey]
            // Preserve unsaved marks when another capture hotkey fires during in-place annotation.
            if overlay.annotationDisplay != nil {
                captures.inPlaceView?.openInEditorIfMarked()
            }
            if let id = captures.preparingRequestID { captures.cancelRequest(id) }
            if overlay.isActive { overlay.cancel() }
            OverlayShortcutTracker.active[trackerKey] = nil
            if previous == trigger {
                return true
            }
        }
        OverlayShortcutTracker.active[trackerKey] = opensOverlay ? trigger : nil
        return false
    }

    /// Counts a feature's use in usage data, unless running it now only stops what it started: a recording or its
    /// countdown, a Self-Timer countdown, or a scrolling capture.
    private func recordUse(of feature: String, from source: UsageTelemetry.Source) {
        let stops = switch feature {
        case "recordScreen": recordings.isRecording || recordings.isCountingDown
        case "selfTimer": captures.isSelfTimerRunning
        case "scrollingCapture": scrolling.isCapturing
        case "screenGuides": isGuidesActive
        default: false
        }
        if !stops { usageTelemetry?.recordFeature(feature, from: source) }
    }

    /// Runs a URL API command from an approved caller, as CleanShot X runs it under the same name and parameters, and a
    /// shortcut's. `done` is told the record of a capture command's capture once it is kept, or nil when none is: it was
    /// cancelled or failed, or never began (no Screen Recording, an area on no display, an upload with nowhere to go). Any
    /// other command keeps no capture, and tells it nil at once. `kept` is told the record as soon as the capture is
    /// kept, before anything can let it go.
    func perform(_ command: AutomationCommand, kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil,
                 requestID: UUID? = nil) {
        // Told once: by the capture's follow-up when one takes it on, else as this returns.
        var followUpTakesDone = false
        defer { if !followUpTakesDone { done?(nil) } }
        func followUp(doing action: CaptureAction?) -> CaptureFollowUp? {
            guard let followUp = self.followUp(for: action, kept: kept, done: done, requestID: requestID) else { return nil }
            followUpTakesDone = true
            return followUp
        }
        recordUse(of: command.usageName, from: .automation)
        guard canPerform(command) else { return }
        switch command {
        case .allInOne(let region):
            guard let area = area(of: region) else { return }
            captures.allInOne(choosing: area, allowsCloud: false)
        case .captureArea(let region, let action):
            guard let area = area(of: region), let followUp = followUp(doing: action) else { return }
            if let area { captures.captureArea(at: area, followUp: followUp) } else { captures.captureArea(followUp: followUp) }
        case .capturePreviousArea(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.capturePreviousArea(followUp: followUp)
        case .captureFullscreen(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.cancelSelfTimer()
            captures.captureFullscreen(followUp: followUp)
        case .captureWindow(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.captureWindow(followUp: followUp)
        case .selfTimer(let action):
            guard let followUp = followUp(doing: action) else { return }
            captures.selfTimer(followUp: followUp)
        case .scrollingCapture(let region, let start, let autoScrolls):
            guard let area = area(of: region) else { return }
            scrolling.begin(autoScrolls: autoScrolls, area: area, starts: start)
        case .pin(let file):
            if let file { pin(fileAt: file) } else { choosePicturesToPin() }
        case .recordScreen(let region):
            guard let area = area(of: region) else { return }
            captures.cancelSelfTimer()
            recordings.recordScreen(area: area)
        case .captureText(let file?, _, let lineBreaks):
            let joinLines = !(lineBreaks ?? settings.textRecognitionKeepsLineBreaks)
            Task { await textCapture.recognize(fileAt: file, joinLines: joinLines) }
        case .captureText(nil, let region, let lineBreaks):
            guard let area = area(of: region) else { return }
            captures.cancelSelfTimer()
            let joinLines = !(lineBreaks ?? settings.textRecognitionKeepsLineBreaks)
            if let area {
                Task { await textCapture.recognize(region: area, joinLines: joinLines) }
            } else {
                textCapture.captureText(joinLines: joinLines, allowsCloud: false)
            }
        case .captureFormula(let file?, _):
            Task { await textCapture.readFormula(fileAt: file) }
        case .captureFormula(nil, let region):
            guard let area = area(of: region) else { return }
            captures.cancelSelfTimer()
            if let area {
                Task { await textCapture.readFormula(region: area, allowsCloud: false) }
            } else {
                textCapture.captureFormula(allowsCloud: false)
            }
        case .annotateArea(let region):
            guard let area = area(of: region) else { return }
            captures.cancelSelfTimer()
            if let area {
                guard let followUp = followUp(doing: .annotate) else { return }
                captures.captureArea(at: area, followUp: followUp)
            } else {
                captures.annotateArea()
            }
        case .translateArea(let region):
            guard let area = area(of: region) else { return }
            captures.cancelSelfTimer()
            if let area {
                Task { await textCapture.translate(region: area, frozen: nil, inPanel: false, allowsCloud: false) }
            } else {
                textCapture.translateArea(allowsCloud: false)
            }
        case .pickColor:
            captures.cancelSelfTimer()
            colorPicker.pickColor()
        case .measure:
            captures.cancelSelfTimer()
            measurer.measure()
        case .drawOnScreen:
            toggleScreenDrawing()
        case .screenGuides:
            toggleScreenGuides()
        case .saveReplay:
            if #available(macOS 27, *) { replay?.save() }
        case .openAnnotate(let file):
            if let file { open([file]) } else { chooseFilesToAnnotate() }
        case .openFromClipboard:
            annotateClipboard()
        case .pinFromClipboard:
            pinClipboard()
        case .togglePins:
            pins.setHidden(!pins.areHidden)
        case .toggleDesktopIcons:
            setDesktopIconsHidden(!settings.hidesDesktopIcons)
        case .hideDesktopIcons:
            setDesktopIconsHidden(true)
        case .showDesktopIcons:
            setDesktopIconsHidden(false)
        case .addQuickAccessOverlay(let file):
            Task { await addToQuickAccess(file) }
        case .openHistory:
            showHistory()
        case .restoreRecentlyClosed:
            quickAccess.restoreRecentlyClosed()
        case .openSettings(let tab):
            showSettings(tab)
        }
    }

    private func canPerform(_ command: AutomationCommand) -> Bool {
        guard command.readsScreen else { return true }
        quickAccess.dismissFirstCaptureHint()
        permissions.refresh([.screenRecording])
        if permissions.status(of: .screenRecording) == .granted { return true }
        usageTelemetry?.record(.permissionBlocked)
        showOnboarding()
        return false
    }

    /// A URL command's area in global points: `.some(nil)` when the user is to choose it, nil (with a beep) when it
    /// lies on no display.
    private func area(of region: AutomationRegion) -> CGRect?? {
        do {
            return .some(try region.area(in: displays.layout, pointer: NSEvent.mouseLocation))
        } catch {
            Log.automation.error("URL command's area refused: \(String(describing: error), privacy: .public)")
            NSSound.beep()
            return nil
        }
    }

    /// The URL API's `action` (or an upload shortcut's) as a capture's follow-up, telling `done` the capture's record; nil
    /// when it cannot be done: an upload with no destination, which is said by the pointer. A URL command never asks for
    /// a file name, being nobody's to answer; an upload shortcut, pressed at the keyboard, does.
    private func followUp(
        for action: CaptureAction?, asksForName: Bool = false, kept: ((HistoryItem) -> Void)? = nil, done: ((HistoryItem?) -> Void)? = nil,
        requestID: UUID? = nil
    ) -> CaptureFollowUp? {
        if action == .upload, !uploads.canUpload {
            uploads.tellNoDestination()
            return nil
        }
        return CaptureFollowUp(action: action, asksForName: asksForName, kept: kept, done: done, requestID: requestID)
    }

    private func toggleScreenDrawing() {
        guard sketch.isActive || recordings.canDrawOnScreen else { return recordings.warnDrawingUnavailable() }
        sketch.toggle()
        avoidCanvasToolbarOverlap(forNewlyOpened: .drawing)
        synchronizeCanvasInput(selecting: sketch.isActive ? .drawing : nil)
    }

    private func toggleScreenGuides() {
        let controller = guides
        controller.toggle()
        avoidCanvasToolbarOverlap(forNewlyOpened: .guides)
        synchronizeCanvasInput(selecting: controller.isActive ? .guides : nil)
    }

    func setDesktopIconsHidden(_ hidden: Bool) {
        settings.hidesDesktopIcons = hidden
        desktopIcons.setShown(hidden)
    }

    /// Open from Clipboard, a shortcut and the URL API's `open-from-clipboard`: the clipboard's picture in the editor,
    /// added to the history first. Beeps when the clipboard holds none.
    private func annotateClipboard() {
        switch PasteboardImage.read(.general) {
        case .file(let url):
            open([url])
        case .data(let data):
            // As a file opened with Open With is: at the resolution it says, else one pixel per point. It is named as a
            // capture is, from the file name pattern.
            guard let loaded = ImageLoader.load(data: data) else { return NSSound.beep() }
            Task { await annotate(loaded, name: nil) }
        case nil:
            Log.automation.notice("Open from Clipboard: no picture on the clipboard")
            NSSound.beep()
        }
    }

    /// Annotate Latest Capture: the newest screenshot in the history, in the editor, whether its card is still up or not.
    /// Beeps when there is none.
    private func annotateLatestCapture() {
        guard let entry = history.latestScreenshot() else {
            Log.hotkeys.notice("Annotate Latest Capture: no screenshot in the history")
            return NSSound.beep()
        }
        annotate(entry, displayID: quickAccess.item(entry.id)?.displayID)
    }

    /// The URL API's `add-quick-access-overlay`: a copy of a picture or a recording joins the history and gets a card,
    /// whatever Settings says about cards: it is what was asked for. The file itself stays where it is.
    private func addToQuickAccess(_ url: URL) async {
        do {
            let entry = try await history.add(copyOf: url)
            let release = retention.acquireDeliveryLease(entry.id)
            defer { release() }
            historyWindow?.reload()
            if entry.kind == .screenshot { readTextSoon(entry) }
            guard let item = await quickAccessItem(for: entry) else {
                history.delete(entry)
                throw CocoaError(.fileReadCorruptFile)
            }
            files.prepareHandOver(item.fileURL, scale: entry.pixelsPerPoint, output: outputProfile(for: entry)?.output)
            quickAccess.add(item)
            retention.removeExpired()
        } catch {
            Log.automation.error("Could not add \(url.lastPathComponent, privacy: .private) to Quick Access: \(Log.kind(of: error), privacy: .public), \(error.localizedDescription, privacy: .private)")
            NSSound.beep()
        }
    }

    func clearActiveOverlayShortcut() {
        OverlayShortcutTracker.active[ObjectIdentifier(self)] = nil
    }

    private static func opensOverlay(_ shortcut: CaptureShortcut) -> Bool {
        switch shortcut {
        case .captureArea, .allInOne, .annotateArea, .pinArea, .captureAreaAndCopy, .captureAreaAndSave,
             .captureAreaAndAnnotate, .captureAreaAndUpload, .captureWindow, .selfTimer,
             .captureText, .captureTextJoined, .captureFormula, .translateArea,
             .pickColor, .measure, .recordScreen, .scrollingCapture:
            true
        default:
            false
        }
    }
}

/// Tracks which capture shortcut opened the currently active selection overlay so pressing the same shortcut
/// toggles it off while pressing another capture shortcut switches directly to the new mode.
@MainActor
private enum OverlayShortcutTracker {
    enum Trigger: Equatable {
        case builtIn(CaptureShortcut)
        case custom(UUID)
    }

    static var active: [ObjectIdentifier: Trigger] = [:]
}

extension AutomationCommand {
    /// Its feature's name in usage data: that of the keyboard shortcut doing the same, else the command's own.
    var usageName: String {
        switch self {
        case .allInOne: "allInOne"
        case .captureArea(_, let action):
            switch action {
            case nil: "captureArea"
            case .copy?: "captureAreaAndCopy"
            case .save?: "captureAreaAndSave"
            case .annotate?: "captureAreaAndAnnotate"
            case .upload?: "captureAreaAndUpload"
            case .pin?: "pinArea"
            }
        case .capturePreviousArea: "capturePreviousArea"
        case .captureFullscreen(let action): action == .upload ? "captureFullscreenAndUpload" : "captureFullscreen"
        case .captureWindow: "captureWindow"
        case .selfTimer: "selfTimer"
        case .scrollingCapture: "scrollingCapture"
        case .pin: "pinImage"
        case .recordScreen: "recordScreen"
        case .captureText(_, _, let lineBreaks): lineBreaks == false ? "captureTextJoined" : "captureText"
        case .captureFormula: "captureFormula"
        case .openAnnotate: "openAnnotate"
        case .openFromClipboard: "openFromClipboard"
        case .pinFromClipboard: "pinFromClipboard"
        case .togglePins: "togglePins"
        case .toggleDesktopIcons, .hideDesktopIcons, .showDesktopIcons: "toggleDesktopIcons"
        case .addQuickAccessOverlay: "addToQuickAccess"
        case .openHistory: "openHistory"
        case .restoreRecentlyClosed: "restoreRecentlyClosed"
        case .openSettings: "openSettings"
        case .annotateArea: "annotateArea"
        case .translateArea: "translateArea"
        case .pickColor: "pickColor"
        case .measure: "measure"
        case .drawOnScreen: "drawOnScreen"
        case .screenGuides: "screenGuides"
        case .saveReplay: "saveReplay"
        }
    }
}
