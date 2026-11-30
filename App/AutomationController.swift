import AppKit
import Darwin
import Foundation
import OMSCore
import OMSUI
import OSLog

/// Receives URL-scheme commands, checks who sent them, and hands approved ones to the app.
final class AutomationController {
    /// Optional dedicated handlers for OhMyShot's extended commands (`annotate-area`, `translate-area`,
    /// `pick-color`, `measure`, `draw-on-screen`, `screen-guides`, `save-replay`). Any nil handler falls back to `perform`.
    struct ExtendedActions {
        var annotateArea: ((AutomationRegion) -> Void)?
        var translateArea: ((AutomationRegion) -> Void)?
        var pickColor: (() -> Void)?
        var measure: (() -> Void)?
        var drawOnScreen: (() -> Void)?
        var screenGuides: (() -> Void)?
        var saveReplay: (() -> Void)?

        init(
            annotateArea: ((AutomationRegion) -> Void)? = nil,
            translateArea: ((AutomationRegion) -> Void)? = nil,
            pickColor: (() -> Void)? = nil,
            measure: (() -> Void)? = nil,
            drawOnScreen: (() -> Void)? = nil,
            screenGuides: (() -> Void)? = nil,
            saveReplay: (() -> Void)? = nil
        ) {
            self.annotateArea = annotateArea
            self.translateArea = translateArea
            self.pickColor = pickColor
            self.measure = measure
            self.drawOnScreen = drawOnScreen
            self.screenGuides = screenGuides
            self.saveReplay = saveReplay
        }
    }

    var extendedActions: ExtendedActions
    var runPreset: ((AutomationURLParser.Preset) -> Void)?

    private let scheme: String
    private let settings: SettingsStore
    private let perform: (AutomationCommand) -> Void
    private let receiveShared: (ShareHandoff) -> Void
    private let debugHandler: (URL) -> Bool
    /// Callers refused during this session, so a script in a loop cannot spam the approval prompt.
    private var deniedCallers: Set<String> = []
    /// Guards against nested `NSAlert.runModal()` when another URL arrives while an approval prompt is open.
    private var isAskingApproval = false
    private let notice = CopiedHUD()

    init(
        scheme: String,
        settings: SettingsStore,
        extendedActions: ExtendedActions = .init(),
        perform: @escaping (AutomationCommand) -> Void,
        receiveShared: @escaping (ShareHandoff) -> Void,
        debugHandler: @escaping (URL) -> Bool
    ) {
        self.scheme = scheme
        self.settings = settings
        self.extendedActions = extendedActions
        self.perform = perform
        self.receiveShared = receiveShared
        self.debugHandler = debugHandler
        AutomationDeniedStore.shared.onRemove = { [weak self] identifier in
            self?.deniedCallers.remove(identifier)
        }
        AutomationDeniedStore.shared.onClear = { [weak self] in
            self?.deniedCallers.removeAll()
        }
    }

    func handle(_ url: URL, senderPID: pid_t?) {
        handle(url, caller: Self.caller(pid: senderPID))
    }

    func handle(_ url: URL, caller: AutomationCaller?) {
        if ShareHandoff.isHandoff(url, scheme: scheme) {
            // The Share extension: choosing OhMyShot in a Share menu is the approval, so the gate and its switch
            // do not apply. What it can reach is limited to the pictures in the app's own Share Inbox.
            switch ShareHandoff.parse(url, scheme: scheme) {
            case .success(let handoff): receiveShared(handoff)
            case .failure(let error): Log.automation.error("Rejected share hand-over: \(String(describing: error), privacy: .public)")
            }
            return
        }
        #if DEBUG
        if url.scheme?.lowercased() == scheme.lowercased(), url.host(percentEncoded: false)?.lowercased() == "debug" {
            authorize(caller, url: url) { _ = debugHandler(url) }
            return
        }
        #endif
        switch AutomationURLParser.parseAction(url, scheme: scheme) {
        case .success(let action):
            authorize(caller, url: url) { dispatch(action) }
        case .failure(let error):
            Log.automation.error("Rejected URL from \(caller?.identifier ?? "unknown", privacy: .public): \(Log.kind(of: error), privacy: .public), \(String(describing: error), privacy: .private)")
            NSSound.beep()
        }
    }

    private func authorize(_ caller: AutomationCaller?, url: URL, run: () -> Void) {
        let decision = AutomationGate.evaluate(
            caller: caller,
            isEnabled: settings.automationEnabled,
            approvedCallers: Set(settings.approvedAutomationCallers),
            deniedCallers: deniedCallers
        )
        switch decision {
        case .allow:
            run()
        case .askUser:
            requestApproval(from: caller, url: url, run: run)
        case .deny(let reason):
            Log.automation.notice("Denied URL command: \(reason, privacy: .public)")
            NSSound.beep()
            explainDenial(to: caller)
        }
    }

    private func requestApproval(from caller: AutomationCaller?, url: URL, run: () -> Void) {
        guard let caller else { return }
        guard !isAskingApproval else {
            Log.automation.notice("Ignored overlapping URL command while approval prompt is open")
            return
        }
        isAskingApproval = true
        let approved = askForApproval(caller, url: url)
        isAskingApproval = false
        guard approved else {
            deniedCallers.insert(caller.identifier)
            AutomationDeniedStore.shared.recordDenied(caller.identifier)
            Log.automation.notice("User refused \(caller.identifier, privacy: .public)")
            return
        }
        if !settings.approvedAutomationCallers.contains(caller.identifier) {
            settings.approvedAutomationCallers.append(caller.identifier)
        }
        deniedCallers.remove(caller.identifier)
        AutomationDeniedStore.shared.remove(caller.identifier)
        run()
    }

    private func explainDenial(to caller: AutomationCaller?) {
        if !settings.automationEnabled {
            notice.show(String(localized: "URL commands are turned off in Settings › Automation."), near: NSEvent.mouseLocation)
        } else if caller == nil {
            notice.show(String(localized: "OhMyShot couldn’t identify the app or tool that sent this URL."), near: NSEvent.mouseLocation)
        }
    }

    private func dispatch(_ action: AutomationURLParser.Action) {
        switch action {
        case .command(let command): dispatch(command)
        case .runPreset(let preset):
            guard let runPreset else { return NSSound.beep() }
            runPreset(preset)
        }
    }

    private func dispatch(_ command: AutomationCommand) {
        switch command {
        case .annotateArea(let region): if let handler = extendedActions.annotateArea { return handler(region) }
        case .translateArea(let region): if let handler = extendedActions.translateArea { return handler(region) }
        default: if let handler = toolAction(for: command) { return handler() }
        }
        perform(command)
    }

    private func toolAction(for command: AutomationCommand) -> (() -> Void)? {
        switch command {
        case .pickColor: extendedActions.pickColor
        case .measure: extendedActions.measure
        case .drawOnScreen: extendedActions.drawOnScreen
        case .screenGuides: extendedActions.screenGuides
        case .saveReplay: extendedActions.saveReplay
        default: nil
        }
    }

    /// A blocking alert is justified here: the user is deciding whether another app may use this
    /// app's Screen Recording permission.
    private func askForApproval(_ caller: AutomationCaller, url: URL) -> Bool {
        let preview = String(url.absoluteString.prefix(240))
        let alert = NSAlert()
        if caller == .commandLine {
            alert.messageText = String(localized: "A script wants to control OhMyShot")
            alert.informativeText = String(localized: "Command: \(preview)\n\nThis approves all command-line tools and scripts, not just this request. They can take screenshots, open files in OhMyShot, and upload captures to your configured storage. You can remove this access later in Settings › Automation.")
        } else {
            alert.messageText = String(localized: "“\(caller.displayName)” wants to control OhMyShot")
            alert.informativeText = String(localized: "Command: \(preview)\n\nIt will be able to take screenshots, open files in OhMyShot, and upload captures to your configured storage. You can remove its access later in Settings › Automation.")
        }
        alert.addButton(withTitle: String(localized: "Don’t Allow"))
        alert.addButton(withTitle: String(localized: "Allow"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func caller(pid: pid_t?, auditToken: Data? = nil) -> AutomationCaller? {
        guard let pid, pid > 0 else { return nil }
        let app = NSRunningApplication(processIdentifier: pid)
        guard let path = processPath(pid: pid, auditToken: auditToken) else { return nil }
        let executable = URL(filePath: path).resolvingSymlinksInPath()
        if path == "/usr/bin/open" || path == "/usr/bin/osascript" { return .commandLine }
        guard let app else { return commandLineCaller(for: executable) }
        guard app.executableURL?.resolvingSymlinksInPath().path(percentEncoded: false) == executable.path(percentEncoded: false)
        else { return nil }
        if let bundleID = app.bundleIdentifier {
            guard !bundleID.isEmpty, bundleID != AutomationCaller.commandLine.identifier else { return nil }
            return AutomationCaller(identifier: bundleID, displayName: app.localizedName ?? bundleID)
        }
        guard app.bundleURL == nil, app.activationPolicy == .prohibited else { return nil }
        return commandLineCaller(for: executable)
    }

    private static func processPath(pid: pid_t, auditToken: Data?) -> String? {
        var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length: Int32
        if let auditToken {
            guard auditToken.count == MemoryLayout<audit_token_t>.size else { return nil }
            var token = auditToken.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
            length = proc_pidpath_audittoken(&token, &bytes, UInt32(bytes.count))
        } else {
            length = proc_pidpath(pid, &bytes, UInt32(bytes.count))
        }
        guard length > 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func commandLineCaller(for executable: URL) -> AutomationCaller? {
        guard !executable.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") || $0.lowercased().hasSuffix(".appex") })
        else { return nil }
        return .commandLine
    }
}
