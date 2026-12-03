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

/// Registers global shortcuts as Carbon hot keys (through KeyboardShortcuts). They cost nothing until
/// pressed and need no permission, unlike event taps.
public final class HotkeyCenter {
    /// Debug builds default to ⌃⌥⌘ shortcuts so they never collide with a release build.
    public enum Profile: Sendable {
        case development
        case release
    }

    private let profile: Profile
    private let defaults: UserDefaults
    private var registeredCustomIDs: Set<UUID> = []
    private var customHandler: ((UUID) -> Void)?

    public init(profile: Profile, defaults: UserDefaults = .standard) {
        self.profile = profile
        self.defaults = defaults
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
            if let candidate = defaultShortcut(for: shortcut), !taken.contains(candidate) {
                KeyboardShortcuts.setShortcut(candidate, for: shortcut.name)
            }
            installed.insert(shortcut.rawValue)
        }
        defaults.set(installed.sorted(), forKey: key)
    }

    /// The keys a shortcut is set to, as the menu shows them (such as "⌃⌥⌘7"); nil when it has none.
    public func keys(for shortcut: CaptureShortcut) -> String? {
        KeyboardShortcuts.getShortcut(for: shortcut.name)?.description
    }

    /// The keys a custom capture shortcut is set to, or nil when unset.
    public func keys(forCustomShortcut id: UUID) -> String? {
        KeyboardShortcuts.getShortcut(for: CustomCaptureShortcut.keyboardShortcutName(for: id))?.description
    }

    /// Restores every available built-in shortcut to its default keys (and clears shortcuts without defaults).
    public func resetToDefaults() {
        resetToDefaults(clearingConflictsOn: [])
    }

    /// Restores every available built-in shortcut to its default keys, and clears any colliding keys on custom
    /// capture shortcuts without deleting the custom presets themselves.
    public func resetToDefaults(clearingConflictsOn customShortcuts: [CustomCaptureShortcut]) {
        var restoredKeys: Set<KeyboardShortcuts.Shortcut> = []
        for shortcut in CaptureShortcut.allCases where shortcut.isAvailable {
            let candidate = defaultShortcut(for: shortcut)
            KeyboardShortcuts.setShortcut(candidate, for: shortcut.name)
            if let candidate { restoredKeys.insert(candidate) }
        }
        clearCollidingCustomShortcuts(customShortcuts, against: restoredKeys)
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

    /// Unregisters and clears any persisted key binding for a removed custom capture shortcut.
    public static func removeCustomShortcutKeys(for id: UUID) {
        let name = CustomCaptureShortcut.keyboardShortcutName(for: id)
        KeyboardShortcuts.removeHandler(for: name)
        KeyboardShortcuts.setShortcut(nil, for: name)
    }

    /// Synchronizes Carbon hot key handlers for the active list of custom capture shortcuts.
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
        guard let shortcut else { return [] }
        var cleared: [KeyboardShortcuts.Name] = []
        for other in names where other != name && KeyboardShortcuts.getShortcut(for: other) == shortcut {
            KeyboardShortcuts.setShortcut(nil, for: other)
            cleared.append(other)
        }
        return cleared
    }

    /// Starts listening. The handler runs on key down, so the overlay can appear before the keys are
    /// released.
    public func activate(_ handler: @escaping (CaptureShortcut) -> Void) {
        for shortcut in CaptureShortcut.allCases where shortcut.isAvailable {
            KeyboardShortcuts.onKeyDown(for: shortcut.name) {
                handler(shortcut)
            }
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
