import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore

public extension CustomCaptureShortcut {
    var keyboardShortcutName: KeyboardShortcuts.Name {
        KeyboardShortcuts.Name(shortcutNameRawValue)
    }

    static func keyboardShortcutName(for id: UUID) -> KeyboardShortcuts.Name {
        KeyboardShortcuts.Name(shortcutNameRawValue(for: id))
    }
}

/// The global shortcuts that start a capture.
public enum CaptureShortcut: String, CaseIterable, Sendable {
    case captureArea
    /// Choose an area and mark it up in place, on the frozen screen.
    case annotateArea
    /// Choose an area and pin it where it is.
    case pinArea
    /// Choose an area and copy it, whatever Settings say about copying.
    case captureAreaAndCopy
    /// Choose an area and save a copy of it to the export folder, whatever Settings say about saving.
    case captureAreaAndSave
    /// Choose an area and open it in the annotation editor, unlike Annotate Area, which marks it up in place.
    case captureAreaAndAnnotate
    /// Choose an area and upload it to the default destination. Does nothing but say so when there is none.
    case captureAreaAndUpload
    case captureFullscreen
    /// Capture the display and upload it to the default destination.
    case captureFullscreenAndUpload
    case captureWindow
    case capturePreviousArea
    case allInOne
    case selfTimer
    /// Choose the part that scrolls and capture all of it as one long picture; pressed again while capturing,
    /// finishes.
    case scrollingCapture
    case captureText
    /// Capture Text with the lines of each paragraph joined.
    case captureTextJoined
    /// Choose a formula and copy it as LaTeX, read by the formula pack.
    case captureFormula
    /// Drag over text and its translation covers it, in place.
    case translateArea
    /// Take a color off the frozen screen.
    case pickColor
    /// Measure the frozen screen.
    case measure
    /// Draw over the live screen, or stop drawing.
    case drawOnScreen
    /// Show or hide alignment guides and layout grids over the live screen.
    case screenGuides
    /// Pins what the clipboard holds: a picture, a color, or text.
    case pinFromClipboard
    /// Hides every pin, or shows them again where they were.
    case togglePins
    /// Hides or shows desktop icons.
    case toggleDesktopIcons
    /// Choose an area, a window, or a display, and record it; pressed again while recording, stops.
    case recordScreen
    /// Pauses or resumes the recording currently in progress.
    case pauseRecording
    /// Mutes or unmutes the microphone during an active recording.
    case toggleRecordingMicrophone
    /// Saves the last 15 seconds of each display the replay keeps (macOS 27).
    case saveReplay
    case openHistory
    /// Copies the newest Quick Access card's capture, so it can be reached without the pointer.
    case copyLatestCapture
    /// Opens the newest screenshot in the annotation editor, card or no card.
    case annotateLatestCapture
    /// Opens the clipboard's picture in the annotation editor.
    case openFromClipboard
    /// Opens the Recognized Text window on the clipboard's picture.
    case recognizeClipboard
    /// Gives the newest Quick Access card the keyboard, without bringing the app forward: Copy, Save, Annotate,
    /// Quick Look, and the rest are then a key away (Escape gives the keyboard back).
    case controlQuickAccess
    /// Brings back the capture whose Quick Access card closed last.
    case restoreRecentlyClosed

    public var name: KeyboardShortcuts.Name {
        KeyboardShortcuts.Name(rawValue)
    }

    /// Whether this Mac has what the shortcut does: the replay needs macOS 27.
    public var isAvailable: Bool {
        guard self == .saveReplay else { return true }
        if #available(macOS 27, *) { return true }
        return false
    }

    /// Whether the shortcut sends its capture to the default destination, so it has no use before one is set up.
    public var needsUploadDestination: Bool {
        self == .captureAreaAndUpload || self == .captureFullscreenAndUpload
    }

    /// Whether the shortcut reads with the formula pack, so it has no use before the pack is installed.
    public var needsFormulaPack: Bool {
        self == .captureFormula
    }

    public var title: String {
        switch self {
        case .captureArea: String(localized: "Capture Area", bundle: .module)
        case .annotateArea: String(localized: "Annotate Area", bundle: .module)
        case .pinArea: String(localized: "Capture Area and Pin", bundle: .module)
        case .captureAreaAndCopy: String(localized: "Capture Area and Copy", bundle: .module)
        case .captureAreaAndSave: String(localized: "Capture Area and Save", bundle: .module)
        case .captureAreaAndAnnotate: String(localized: "Capture Area and Annotate", bundle: .module)
        case .captureAreaAndUpload: String(localized: "Capture Area and Upload", bundle: .module)
        case .captureFullscreen: String(localized: "Capture Fullscreen", bundle: .module)
        case .captureFullscreenAndUpload: String(localized: "Capture Fullscreen and Upload", bundle: .module)
        case .captureWindow: String(localized: "Capture Window", bundle: .module)
        case .capturePreviousArea: String(localized: "Capture Previous Area", bundle: .module)
        case .allInOne: String(localized: "All-In-One", bundle: .module)
        case .selfTimer: String(localized: "Self-Timer", bundle: .module)
        case .scrollingCapture: String(localized: "Scrolling Capture", bundle: .module)
        case .captureText: String(localized: "Capture Text", bundle: .module)
        case .captureTextJoined: String(localized: "Capture Text, Joining Lines", bundle: .module)
        case .captureFormula: String(localized: "Capture Formula", bundle: .module)
        case .translateArea: String(localized: "Translate Area", bundle: .module)
        case .pickColor: String(localized: "Pick Color", bundle: .module)
        case .measure: String(localized: "Measure", bundle: .module)
        case .drawOnScreen: String(localized: "Draw on Screen", bundle: .module)
        case .screenGuides: String(localized: "Guides & Layout", bundle: .module)
        case .pinFromClipboard: String(localized: "Pin from Clipboard", bundle: .module)
        case .togglePins: String(localized: "Hide or Show Pins", bundle: .module)
        case .toggleDesktopIcons: String(localized: "Hide or Show Desktop Icons", bundle: .module)
        case .recordScreen: String(localized: "Record Screen", bundle: .module)
        case .pauseRecording: String(localized: "Pause or Resume Recording", bundle: .module)
        case .toggleRecordingMicrophone: String(localized: "Mute or Unmute Microphone", bundle: .module)
        case .saveReplay: String(localized: "Save Last 15 Seconds", bundle: .module)
        case .openHistory: String(localized: "Open Capture History", bundle: .module)
        case .copyLatestCapture: String(localized: "Copy Latest Capture", bundle: .module)
        case .annotateLatestCapture: String(localized: "Annotate Latest Capture", bundle: .module)
        case .openFromClipboard: String(localized: "Annotate from Clipboard", bundle: .module)
        case .recognizeClipboard: String(localized: "Recognize Text from Clipboard", bundle: .module)
        case .controlQuickAccess: String(localized: "Control Quick Access", bundle: .module)
        case .restoreRecentlyClosed: String(localized: "Restore Recently Closed", bundle: .module)
        }
    }
}

/// Registers global shortcuts as Carbon hot keys (through KeyboardShortcuts) and, when any action is bound to a
/// modifier double-tap (⌘⌘, ⌥⌥, ⌃⌃, ⇧⇧), listens for modifier taps without needing Accessibility permission.
public final class HotkeyCenter {
    /// Debug builds default to ⌃⌥⌘ shortcuts so they never collide with a release build.
    public enum Profile: Sendable {
        case development
        case release
    }

    private static let doubleTapDefaultsKey = "modifierDoubleTapShortcuts"

    private let profile: Profile
    private let defaults: UserDefaults
    private var builtInHandler: ((CaptureShortcut) -> Void)?
    private var registeredCustomIDs: Set<UUID> = []
    private var customHandler: ((UUID) -> Void)?
    private var doubleTapMonitor: ModifierDoubleTapMonitor?
    private var doubleTapObserver: NSObjectProtocol?

    var isDoubleTapMonitorRunning: Bool {
        doubleTapMonitor?.isRunning ?? false
    }

    public init(profile: Profile, defaults: UserDefaults = .standard) {
        self.profile = profile
        self.defaults = defaults
    }

    isolated deinit {
        if let doubleTapObserver {
            NotificationCenter.default.removeObserver(doubleTapObserver)
        }
        doubleTapMonitor?.stop()
    }

    // MARK: - Double-Tap & Unified Shortcut Storage

    /// Reads any persisted modifier double-tap binding for `name`.
    public static func doubleTap(
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) -> ModifierDoubleTap? {
        guard let map = defaults.dictionary(forKey: doubleTapDefaultsKey) as? [String: String],
              let raw = map[name.rawValue] else {
            return nil
        }
        return ModifierDoubleTap(rawValue: raw)
    }

    /// Persists or clears a modifier double-tap binding for `name` without altering `KeyboardShortcuts`.
    public static func setDoubleTap(
        _ tap: ModifierDoubleTap?,
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) {
        writeDoubleTap(tap, for: name, in: defaults, notify: true)
    }

    @discardableResult
    private static func writeDoubleTap(
        _ tap: ModifierDoubleTap?,
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults,
        notify: Bool
    ) -> Bool {
        var map = (defaults.dictionary(forKey: doubleTapDefaultsKey) as? [String: String]) ?? [:]
        let next = tap?.rawValue
        guard map[name.rawValue] != next else { return false }
        if let next {
            map[name.rawValue] = next
        } else {
            map.removeValue(forKey: name.rawValue)
        }
        if map.isEmpty {
            defaults.removeObject(forKey: doubleTapDefaultsKey)
        } else {
            defaults.set(map, forKey: doubleTapDefaultsKey)
        }
        if notify {
            NotificationCenter.default.post(
                name: .modifierDoubleTapShortcutsDidChange,
                object: nil,
                userInfo: ["name": name]
            )
        }
        return true
    }

    /// Reads whichever shortcut (standard key combination or modifier double-tap) is assigned to `name`.
    public static func assignedShortcut(
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) -> AssignedShortcut? {
        if let regular = KeyboardShortcuts.getShortcut(for: name) {
            return .keys(regular)
        }
        if let tap = doubleTap(for: name, in: defaults) {
            return .doubleTap(tap)
        }
        return nil
    }

    /// Assigns a standard key combination, a modifier double-tap, or clears both, enforcing mutual exclusivity.
    public static func setAssignedShortcut(
        _ shortcut: AssignedShortcut?,
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) {
        switch shortcut {
        case .keys(let regular):
            let removedDoubleTap = writeDoubleTap(nil, for: name, in: defaults, notify: false)
            KeyboardShortcuts.setShortcut(regular, for: name)
            if removedDoubleTap {
                NotificationCenter.default.post(
                    name: .modifierDoubleTapShortcutsDidChange,
                    object: nil,
                    userInfo: ["name": name]
                )
            }
        case .doubleTap(let tap):
            KeyboardShortcuts.setShortcut(nil, for: name)
            writeDoubleTap(tap, for: name, in: defaults, notify: true)
        case nil:
            KeyboardShortcuts.setShortcut(nil, for: name)
            writeDoubleTap(nil, for: name, in: defaults, notify: true)
        }
    }

    /// Display text for any shortcut name (standard combo such as "⇧⌘4" or double-tap such as "⌘⌘").
    public static func displayKeys(
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) -> String? {
        assignedShortcut(for: name, in: defaults)?.displayString
    }

    /// Whether any shortcut (regular combo or double-tap) is currently assigned to `name`.
    public static func hasShortcut(
        for name: KeyboardShortcuts.Name,
        in defaults: UserDefaults = .standard
    ) -> Bool {
        assignedShortcut(for: name, in: defaults) != nil
    }

    /// Assigns each shortcut's default once, the first launch that knows the shortcut, so a shortcut the
    /// user cleared stays cleared and one added later still gets its default. A default already taken
    /// by another shortcut is left out.
    public func installDefaultShortcutsIfNeeded() {
        let key = "installedDefaultShortcuts"
        var installed = Set(defaults.stringArray(forKey: key) ?? [])
        if defaults.object(forKey: key) == nil, defaults.bool(forKey: "didInstallDefaultShortcuts") {
            // Installed before shortcuts were tracked one by one: every one that existed then.
            installed = Set(CaptureShortcut.allCases.filter { ![.translateArea, .annotateArea, .pinArea, .pickColor, .measure, .recordScreen].contains($0) }.map(\.rawValue))
        }
        for shortcut in CaptureShortcut.allCases where shortcut.isAvailable && !installed.contains(shortcut.rawValue) {
            let taken = CaptureShortcut.allCases.compactMap { KeyboardShortcuts.getShortcut(for: $0.name) }
            if !Self.hasShortcut(for: shortcut.name, in: defaults),
               let candidate = defaultShortcut(for: shortcut),
               !taken.contains(candidate) {
                KeyboardShortcuts.setShortcut(candidate, for: shortcut.name)
            }
            installed.insert(shortcut.rawValue)
        }
        defaults.set(installed.sorted(), forKey: key)
    }

    /// The keys a shortcut is set to, as the menu shows them (such as "⌃⌥⌘7" or "⌘⌘"); nil when it has none.
    public func keys(for shortcut: CaptureShortcut) -> String? {
        Self.displayKeys(for: shortcut.name, in: defaults)
    }

    /// The keys a custom capture shortcut is set to, or nil when unset.
    public func keys(forCustomShortcut id: UUID) -> String? {
        Self.displayKeys(for: CustomCaptureShortcut.keyboardShortcutName(for: id), in: defaults)
    }

    /// Restores every available built-in shortcut to its default keys (and clears shortcuts without defaults).
    public func resetToDefaults() {
        resetToDefaults(clearingConflictsOn: [])
    }

    /// Restores every available built-in shortcut to its default keys, and clears any colliding keys on custom
    /// capture shortcuts without deleting the custom presets themselves.
    public func resetToDefaults(clearingConflictsOn customShortcuts: [CustomCaptureShortcut]) {
        var restoredKeys: Set<KeyboardShortcuts.Shortcut> = []
        var clearedAnyDoubleTap = false
        for shortcut in CaptureShortcut.allCases where shortcut.isAvailable {
            if Self.writeDoubleTap(nil, for: shortcut.name, in: defaults, notify: false) {
                clearedAnyDoubleTap = true
            }
            let candidate = defaultShortcut(for: shortcut)
            KeyboardShortcuts.setShortcut(candidate, for: shortcut.name)
            if let candidate { restoredKeys.insert(candidate) }
        }
        clearCollidingCustomShortcuts(customShortcuts, against: restoredKeys)
        if clearedAnyDoubleTap {
            NotificationCenter.default.post(name: .modifierDoubleTapShortcutsDidChange, object: nil)
        }
        updateDoubleTapMonitorState()
        defaults.set(CaptureShortcut.allCases.filter(\.isAvailable).map(\.rawValue).sorted(), forKey: "installedDefaultShortcuts")
    }

    private func clearCollidingCustomShortcuts(
        _ customShortcuts: [CustomCaptureShortcut],
        against restoredKeys: Set<KeyboardShortcuts.Shortcut>
    ) {
        for custom in customShortcuts {
            let name = custom.keyboardShortcutName
            if let assigned = KeyboardShortcuts.getShortcut(for: name), restoredKeys.contains(assigned) {
                KeyboardShortcuts.setShortcut(nil, for: name)
            }
        }
    }

    /// Every built-in and custom shortcut name, used to guarantee single ownership of any recorded key combination.
    public static func allShortcutNames(customShortcuts: [CustomCaptureShortcut]) -> [KeyboardShortcuts.Name] {
        CaptureShortcut.allCases.map(\.name) + customShortcuts.map(\.keyboardShortcutName)
    }

    /// Unregisters and clears any persisted key or double-tap binding for a removed custom capture shortcut.
    public static func removeCustomShortcutKeys(
        for id: UUID,
        in defaults: UserDefaults = .standard
    ) {
        let name = CustomCaptureShortcut.keyboardShortcutName(for: id)
        KeyboardShortcuts.removeHandler(for: name)
        setAssignedShortcut(nil, for: name, in: defaults)
    }

    /// Synchronizes Carbon hot key handlers and double-tap monitoring for the active list of custom capture shortcuts.
    public func syncCustomShortcuts(_ ids: [UUID], handler: ((UUID) -> Void)? = nil) {
        if let handler { customHandler = handler }
        let next = Set(ids)
        for removed in registeredCustomIDs.subtracting(next) {
            KeyboardShortcuts.removeHandler(for: CustomCaptureShortcut.keyboardShortcutName(for: removed))
        }
        for added in next.subtracting(registeredCustomIDs) {
            KeyboardShortcuts.onKeyDown(for: CustomCaptureShortcut.keyboardShortcutName(for: added)) { [weak self] in
                self?.customHandler?(added)
            }
        }
        registeredCustomIDs = next
        observeDoubleTapChangesIfNeeded()
        updateDoubleTapMonitorState()
    }

    /// The recorder has already saved the new assignment. Give it sole ownership of the keys so one
    /// press cannot start two actions, including actions currently hidden from the Settings pane.
    /// Returns the names whose shortcuts were cleared.
    @discardableResult
    static func clearOtherAssignments(
        of shortcut: KeyboardShortcuts.Shortcut?,
        keeping name: KeyboardShortcuts.Name,
        among names: [KeyboardShortcuts.Name] = CaptureShortcut.allCases.map(\.name)
    ) -> [KeyboardShortcuts.Name] {
        clearOtherAssignments(of: shortcut.map { .keys($0) }, keeping: name, among: names)
    }

    /// Gives `name` sole ownership of `shortcut` (regular combo or double-tap), clearing any other action in `names`
    /// that currently holds the same shortcut. Returns the names whose shortcuts were cleared.
    @discardableResult
    static func clearOtherAssignments(
        of shortcut: AssignedShortcut?,
        keeping name: KeyboardShortcuts.Name,
        among names: [KeyboardShortcuts.Name] = CaptureShortcut.allCases.map(\.name),
        in defaults: UserDefaults = .standard
    ) -> [KeyboardShortcuts.Name] {
        guard let shortcut else { return [] }
        var cleared: [KeyboardShortcuts.Name] = []
        switch shortcut {
        case .keys(let regular):
            for other in names where other != name && KeyboardShortcuts.getShortcut(for: other) == regular {
                KeyboardShortcuts.setShortcut(nil, for: other)
                cleared.append(other)
            }
        case .doubleTap(let tap):
            for other in names where other != name && doubleTap(for: other, in: defaults) == tap {
                setDoubleTap(nil, for: other, in: defaults)
                cleared.append(other)
            }
        }
        return cleared
    }

    /// Starts listening. Carbon hot keys run on key down; modifier double-taps run on the second key release.
    public func activate(_ handler: @escaping (CaptureShortcut) -> Void) {
        builtInHandler = handler
        for shortcut in CaptureShortcut.allCases where shortcut.isAvailable {
            KeyboardShortcuts.onKeyDown(for: shortcut.name) {
                handler(shortcut)
            }
        }
        observeDoubleTapChangesIfNeeded()
        updateDoubleTapMonitorState()
    }

    /// Dispatches a recognized modifier double-tap to the matching built-in or custom action.
    func handleDoubleTap(_ tap: ModifierDoubleTap) {
        guard KeyboardShortcuts.isEnabled else { return }
        if let builtInHandler,
           let shortcut = CaptureShortcut.allCases.first(where: {
               $0.isAvailable && Self.doubleTap(for: $0.name, in: defaults) == tap
           }) {
            builtInHandler(shortcut)
            return
        }
        if let customHandler,
           let id = registeredCustomIDs.first(where: {
               Self.doubleTap(for: CustomCaptureShortcut.keyboardShortcutName(for: $0), in: defaults) == tap
           }) {
            customHandler(id)
        }
    }

    private func observeDoubleTapChangesIfNeeded() {
        guard doubleTapObserver == nil else { return }
        doubleTapObserver = NotificationCenter.default.addObserver(
            forName: .modifierDoubleTapShortcutsDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateDoubleTapMonitorState()
            }
        }
    }

    private func updateDoubleTapMonitorState() {
        let needsBuiltIn = builtInHandler != nil && CaptureShortcut.allCases.contains {
            $0.isAvailable && Self.doubleTap(for: $0.name, in: defaults) != nil
        }
        let needsCustom = customHandler != nil && registeredCustomIDs.contains {
            Self.doubleTap(for: CustomCaptureShortcut.keyboardShortcutName(for: $0), in: defaults) != nil
        }
        if needsBuiltIn || needsCustom {
            if doubleTapMonitor == nil {
                doubleTapMonitor = ModifierDoubleTapMonitor { [weak self] tap in
                    self?.handleDoubleTap(tap)
                }
            }
            doubleTapMonitor?.start()
        } else {
            doubleTapMonitor?.stop()
        }
    }

    func defaultShortcut(for shortcut: CaptureShortcut) -> KeyboardShortcuts.Shortcut? {
        let modifiers: NSEvent.ModifierFlags = switch profile {
        case .development: [.control, .option, .command]
        case .release: [.shift, .command]
        }
        return switch shortcut {
        case .translateArea: KeyboardShortcuts.Shortcut(.one, modifiers: modifiers)
        case .captureText: KeyboardShortcuts.Shortcut(.two, modifiers: modifiers)
        case .captureFullscreen: KeyboardShortcuts.Shortcut(.three, modifiers: modifiers)
        case .captureArea: KeyboardShortcuts.Shortcut(.four, modifiers: modifiers)
        case .allInOne: KeyboardShortcuts.Shortcut(.five, modifiers: modifiers)
        case .annotateArea: KeyboardShortcuts.Shortcut(.six, modifiers: modifiers)
        // ⇧⌘7 types a slash on German and other layouts, and ⇧⌘8 and ⇧⌘9 brackets: the release build leaves
        // them unset.
        case .pinArea: profile == .development ? KeyboardShortcuts.Shortcut(.seven, modifiers: modifiers) : nil
        case .pickColor: profile == .development ? KeyboardShortcuts.Shortcut(.eight, modifiers: modifiers) : nil
        case .measure: profile == .development ? KeyboardShortcuts.Shortcut(.nine, modifiers: modifiers) : nil
        // ⇧⌘0 is ⌘= on German and other layouts, which zooms in many apps: the release build leaves it unset.
        case .recordScreen: profile == .development ? KeyboardShortcuts.Shortcut(.zero, modifiers: modifiers) : nil
        // The digits are taken; the release build leaves it for the user to choose.
        case .saveReplay: profile == .development ? KeyboardShortcuts.Shortcut(.minus, modifiers: modifiers) : nil
        case .scrollingCapture: profile == .development ? KeyboardShortcuts.Shortcut(.equal, modifiers: modifiers) : nil
        case .captureWindow, .capturePreviousArea, .selfTimer, .captureAreaAndCopy, .captureAreaAndSave, .captureAreaAndAnnotate, .captureAreaAndUpload,
             .captureFullscreenAndUpload, .captureTextJoined, .captureFormula, .openHistory, .copyLatestCapture, .annotateLatestCapture,
             .openFromClipboard, .recognizeClipboard, .controlQuickAccess, .drawOnScreen, .screenGuides, .pinFromClipboard, .togglePins, .toggleDesktopIcons,
             .pauseRecording, .toggleRecordingMicrophone, .restoreRecentlyClosed: nil
        }
    }
}
