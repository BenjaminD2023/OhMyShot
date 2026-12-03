import AppKit
import CoreServices
import Foundation
import OMSAnnotate
import OMSCore
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var root: CompositionRoot?
    private let updates = UpdateController()
    private var pendingURLs: [(url: URL, caller: AutomationCaller?)] = []
    private var pendingFiles: [URL] = []
    private var receivedLaunchInput = false
    private var decidingQuit = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make(settingsTarget: self, updates: updates)
        // Registered before launch finishes, so a URL that launched the app is not lost.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // After a relaunch the previous copy may still be quitting; let it release its shortcuts and
        // menu bar icon first. URLs that arrive meanwhile wait in `pendingURLs`.
        Relauncher.afterOtherInstancesExit { [weak self] in
            self?.start()
        }
    }

    private func start() {
        let root = CompositionRoot(updates: updates)
        self.root = root
        updates.start()
        root.start()
        self.root = root
        ShortcutsBridge.started(root.shortcuts)
        for pending in pendingURLs {
            root.handle(url: pending.url, caller: pending.caller)
        }
        pendingURLs.removeAll()
        root.open(pendingFiles)
        pendingFiles.removeAll()
        // LaunchServices may deliver the opening URL or file just after didFinishLaunching. Give queued
        // opening events a turn to arrive before deciding whether this was an ordinary launch.
        DispatchQueue.main.async { [weak self, weak root] in
            guard let self, let root, self.root === root, !receivedLaunchInput else { return }
            root.presentLaunchWindows()
        }
    }

    /// Files opened with the app from Finder: projects, and pictures to mark up.
    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty { receivedLaunchInput = true }
        if let root {
            root.open(files)
        } else {
            pendingFiles.append(contentsOf: files)
        }
    }

    /// After a permission changes, System Settings offers Quit & Reopen, but it only quits a menu bar
    /// app. When the quit comes from System Settings, start the new copy here before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !decidingQuit else { return .terminateLater }
        decidingQuit = true
        let requester = Self.quitRequester()
        if let requester { Log.app.notice("Quit requested by \(requester, privacy: .public)") }
        let reopens = Relauncher.isRelaunchRequested
            || (requester.map { $0.hasPrefix("com.apple.systempreferences") || $0.hasPrefix("com.apple.settings.") } ?? false)
        let quit = { [self] (mayQuit: Bool) in
            guard mayQuit else {
                Relauncher.isRelaunchRequested = false
                decidingQuit = false
                return sender.reply(toApplicationShouldTerminate: false)
            }
            guard reopens else { return sender.reply(toApplicationShouldTerminate: true) }
            Relauncher.startNewCopy { started in
                Relauncher.isRelaunchRequested = false
                guard !started else { return sender.reply(toApplicationShouldTerminate: true) }
                self.decidingQuit = false
                sender.reply(toApplicationShouldTerminate: false)
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn’t reopen OhMyShot")
                alert.informativeText = String(localized: "OhMyShot is still running. Quit and reopen it manually to apply the change.")
                sender.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
        if let root {
            let closeEditors: (() async -> Bool)?
            if root.annotations.isEditing {
                closeEditors = { await root.annotations.closeBeforeQuitting() }
            } else {
                closeEditors = nil
            }
            let deferred = EditorQuitGate.deferQuit(
                closeEditors: closeEditors, finishWork: { root.finishRecordingBeforeQuitting($0) }, reply: quit
            )
            if deferred { return .terminateLater }
        }
        if reopens {
            Task { quit(true) }
            return .terminateLater
        }
        return .terminateNow
    }

    /// The bundle identifier of the app that sent the Quit Apple event being handled, if any.
    private static func quitRequester() -> String? {
        guard
            let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == AEEventClass(kCoreEventClass),
            event.eventID == AEEventID(kAEQuitApplication),
            let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(pid))?.bundleIdentifier ?? "pid \(pid)"
    }

    func applicationWillTerminate(_ notification: Notification) {
        root?.prepareForTermination()
    }

    /// About OhMyShot from the app menu.
    /// Whether deleting a capture erases it rather than moving it to the Trash, for the File menu's name for ⌘⌫.
    var deletesCapturesImmediately: Bool { root?.settings.deletesCapturesImmediately ?? false }

    @objc func showAbout(_ sender: Any?) {
        root?.showSettings(.about)
    }

    /// ⌘, while one of the app's windows is in front.
    @objc func showSettings(_ sender: Any?) {
        root?.showSettings()
    }

    /// Opening the app again (from Finder, Spotlight, or the Dock) shows Settings. The menu bar icon
    /// may be hidden by the user or pushed into the menu bar's overflow, so this is the way back in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if root?.presentOnboardingIfNeeded() != true { root?.showSettings() }
        return false
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard
            let string = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
            let url = URL(string: string)
        else { return }
        receivedLaunchInput = true
        let senderPID = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr)).map { pid_t($0.int32Value) }
        let auditToken = event.attributeDescriptor(forKeyword: AEKeyword(keySenderAuditTokenAttr))?.data
        let caller = auditToken.flatMap { AutomationController.caller(pid: senderPID, auditToken: $0) }
        if let root {
            root.handle(url: url, caller: caller)
        } else {
            pendingURLs.append((url, caller))
        }
    }
}
