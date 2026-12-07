import AppKit
import CoreGraphics
import Foundation
import KeyboardShortcuts

/// A global shortcut triggered by tapping a single modifier key twice in quick succession (such as ⌘⌘).
public enum ModifierDoubleTap: String, CaseIterable, Codable, Hashable, Sendable {
    case command
    case option
    case control
    case shift

    /// Single modifier glyph shown while waiting for the second tap.
    public var singleSymbol: String {
        switch self {
        case .command: "⌘"
        case .option: "⌥"
        case .control: "⌃"
        case .shift: "⇧"
        }
    }

    /// Doubled modifier glyph shown in recorders, launcher chips, and hints.
    public var symbol: String {
        singleSymbol + singleSymbol
    }

    /// The AppKit modifier flag corresponding to this modifier key.
    public var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .command: .command
        case .option: .option
        case .control: .control
        case .shift: .shift
        }
    }

    /// Human-readable description for VoiceOver.
    public var accessibilityDescription: String {
        accessibilityDescription(locale: .current)
    }

    func accessibilityDescription(locale: Locale) -> String {
        let key: String.LocalizationValue = switch self {
        case .command: "Double-tap Command"
        case .option: "Double-tap Option"
        case .control: "Double-tap Control"
        case .shift: "Double-tap Shift"
        }
        var resource = LocalizedStringResource(key, bundle: .atURL(Bundle.module.bundleURL))
        resource.locale = locale
        return String(localized: resource)
    }

    /// Modifiers eligible for double-tap shortcuts. Caps Lock, Numeric Pad, and Function flags are ignored
    /// so Caps Lock being enabled never interferes with ⌘⌘ / ⌥⌥ / ⌃⌃ / ⇧⇧.
    public static let relevantModifierFlags: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    /// Returns the modifier when exactly one relevant modifier flag is active, or nil when none or several are active.
    public static func singleModifier(from flags: NSEvent.ModifierFlags) -> Self? {
        let relevant = flags.intersection(relevantModifierFlags)
        if relevant == .command { return .command }
        if relevant == .option { return .option }
        if relevant == .control { return .control }
        if relevant == .shift { return .shift }
        return nil
    }
}

/// Any shortcut that can be assigned to an OhMyShot action: either a standard key combination or a
/// double-tapped modifier key.
public enum AssignedShortcut: Equatable, Hashable, Sendable {
    case keys(KeyboardShortcuts.Shortcut)
    case doubleTap(ModifierDoubleTap)

    /// Display text as shown in recorders, launcher badges, and hints (e.g. "⇧⌘4" or "⌘⌘").
    public var displayString: String {
        switch self {
        case .keys(let shortcut): shortcut.description
        case .doubleTap(let tap): tap.symbol
        }
    }

    /// The regular `KeyboardShortcuts.Shortcut` when this is a key combination, or nil for a double-tap.
    public var regularShortcut: KeyboardShortcuts.Shortcut? {
        if case .keys(let shortcut) = self { return shortcut }
        return nil
    }

    /// The `ModifierDoubleTap` when this is a double-tap gesture, or nil for a regular key combination.
    public var doubleTap: ModifierDoubleTap? {
        if case .doubleTap(let tap) = self { return tap }
        return nil
    }
}

/// Pure state machine that recognizes quick, isolated double-taps of a single modifier key without firing on
/// normal combos (⌘C → ⌘V, ⌘+click, ⇧⌘4 chord releases, or long holds).
struct ModifierDoubleTapDetector: Sendable {
    /// Monotonic session event counters queried without requiring Accessibility or Input Monitoring access.
    /// Any change between modifier down and release proves an intervening keystroke or mouse click occurred.
    struct ActivitySnapshot: Equatable, Sendable {
        var keyDown: UInt32
        var keyUp: UInt32
        var leftMouseDown: UInt32
        var leftMouseUp: UInt32
        var rightMouseDown: UInt32
        var rightMouseUp: UInt32
        var otherMouseDown: UInt32

        static let zero = Self(
            keyDown: 0,
            keyUp: 0,
            leftMouseDown: 0,
            leftMouseUp: 0,
            rightMouseDown: 0,
            rightMouseUp: 0,
            otherMouseDown: 0
        )

        static func current() -> Self {
            Self(
                keyDown: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                keyUp: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp),
                leftMouseDown: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown),
                leftMouseUp: CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseUp),
                rightMouseDown: CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown),
                rightMouseUp: CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseUp),
                otherMouseDown: CGEventSource.counterForEventType(.combinedSessionState, eventType: .otherMouseDown)
            )
        }
    }

    enum Outcome: Equatable, Sendable {
        case none
        /// Tap 1 finished cleanly and Tap 2 is expected within `maxDoubleTapInterval`.
        case pending(ModifierDoubleTap)
        /// An in-progress or pending double-tap was aborted (expired, interrupted, or switched modifier).
        case cancelled
        /// Tap 2 finished cleanly on release; fire the assigned shortcut.
        case triggered(ModifierDoubleTap)
    }

    private enum State: Equatable, Sendable {
        case idle
        case firstDown(modifier: ModifierDoubleTap, keyCode: UInt16, downAt: TimeInterval, activity: ActivitySnapshot)
        case awaitingSecond(modifier: ModifierDoubleTap, keyCode: UInt16, firstUpAt: TimeInterval, activity: ActivitySnapshot)
        case secondDown(modifier: ModifierDoubleTap, keyCode: UInt16, secondDownAt: TimeInterval, activity: ActivitySnapshot)
        /// Multiple modifiers (or an interrupted modifier press) are currently held; ignore everything until all
        /// relevant modifiers are released so staggered chord releases (e.g. ⇧⌘4) never begin a fresh tap.
        case suppressed
    }

    let maxTapDuration: TimeInterval
    let maxDoubleTapInterval: TimeInterval

    private var state: State = .idle

    init(maxTapDuration: TimeInterval = 0.35, maxDoubleTapInterval: TimeInterval = 0.40) {
        self.maxTapDuration = maxTapDuration
        self.maxDoubleTapInterval = maxDoubleTapInterval
    }

    /// Processes one `.flagsChanged` event and returns any state-machine outcome.
    mutating func handleFlagsChanged(
        flags: NSEvent.ModifierFlags,
        keyCode: UInt16,
        timestamp: TimeInterval,
        activity: ActivitySnapshot
    ) -> Outcome {
        let relevant = flags.intersection(ModifierDoubleTap.relevantModifierFlags)
        let single = ModifierDoubleTap.singleModifier(from: relevant)

        // Two or more modifiers held simultaneously always suppress until everything is released.
        if !relevant.isEmpty, single == nil {
            let hadVisibleProgress = switch state {
            case .awaitingSecond, .secondDown: true
            default: false
            }
            state = .suppressed
            return hadVisibleProgress ? .cancelled : .none
        }

        switch state {
        case .suppressed:
            if relevant.isEmpty {
                state = .idle
            }
            return .none

        case .idle:
            guard let modifier = single else { return .none }
            state = .firstDown(modifier: modifier, keyCode: keyCode, downAt: timestamp, activity: activity)
            return .none

        case .firstDown(let modifier, let firstKeyCode, let downAt, let downActivity):
            if relevant.isEmpty {
                let duration = timestamp - downAt
                if duration >= 0, duration <= maxTapDuration, activity == downActivity {
                    state = .awaitingSecond(modifier: modifier, keyCode: firstKeyCode, firstUpAt: timestamp, activity: activity)
                    return .pending(modifier)
                }
                state = .idle
                return .none
            }
            guard let pressed = single else {
                state = .suppressed
                return .none
            }
            if pressed == modifier, Self.keyCodesCompatible(firstKeyCode, keyCode) {
                return .none
            }
            // Another physical modifier key (such as Left + Right ⌘ or Caps Lock toggled mid-hold) was pressed.
            state = .suppressed
            return .none

        case .awaitingSecond(let modifier, let firstKeyCode, let firstUpAt, let upActivity):
            if relevant.isEmpty {
                // Non-relevant flag toggled (e.g. Caps Lock) or stale event during the gap.
                if !Self.keyCodesCompatible(firstKeyCode, keyCode)
                    || timestamp < firstUpAt
                    || timestamp - firstUpAt > maxDoubleTapInterval
                    || activity != upActivity {
                    state = .idle
                    return .cancelled
                }
                return .none
            }
            guard let pressed = single else {
                state = .suppressed
                return .cancelled
            }
            let gap = timestamp - firstUpAt
            if pressed == modifier,
               Self.keyCodesCompatible(firstKeyCode, keyCode),
               gap >= 0,
               gap <= maxDoubleTapInterval,
               activity == upActivity {
                let effectiveKeyCode = firstKeyCode != 0 ? firstKeyCode : keyCode
                state = .secondDown(modifier: modifier, keyCode: effectiveKeyCode, secondDownAt: timestamp, activity: activity)
                return .none
            }
            // Expired, different modifier, different side, or interrupted: start a fresh first tap right away.
            state = .firstDown(modifier: pressed, keyCode: keyCode, downAt: timestamp, activity: activity)
            return .cancelled

        case .secondDown(let modifier, let firstKeyCode, let secondDownAt, let downActivity):
            if relevant.isEmpty {
                let duration = timestamp - secondDownAt
                state = .idle
                if duration >= 0, duration <= maxTapDuration, activity == downActivity {
                    return .triggered(modifier)
                }
                return .cancelled
            }
            guard let pressed = single else {
                state = .suppressed
                return .cancelled
            }
            if pressed == modifier, Self.keyCodesCompatible(firstKeyCode, keyCode) {
                return .none
            }
            state = .suppressed
            return .cancelled
        }
    }

    /// Aborts any active tap sequence when a non-modifier key or mouse click is observed directly.
    @discardableResult
    mutating func cancelForInterveningEvent() -> Outcome {
        switch state {
        case .idle, .suppressed:
            return .none
        case .firstDown:
            state = .suppressed
            return .none
        case .awaitingSecond:
            state = .idle
            return .cancelled
        case .secondDown:
            state = .suppressed
            return .cancelled
        }
    }

    /// Resets the state machine back to `.idle` (for example when pausing during shortcut recording).
    mutating func reset() {
        state = .idle
    }

    private static func keyCodesCompatible(_ first: UInt16, _ second: UInt16) -> Bool {
        first == 0 || second == 0 || first == second
    }
}

/// Listens for global and local modifier double-taps without requiring Accessibility or Input Monitoring permission.
/// Installed only while at least one OhMyShot action is bound to a double-tap shortcut.
final class ModifierDoubleTapMonitor {
    /// Set while a shortcut recorder is focused so recording a double-tap never fires an existing action.
    static var isPausedForRecording = false

    private let onTrigger: (ModifierDoubleTap) -> Void
    private var detector = ModifierDoubleTapDetector()
    private var globalMonitor: AnyObject?
    private var localMonitor: AnyObject?

    var isRunning: Bool {
        globalMonitor != nil || localMonitor != nil
    }

    init(onTrigger: @escaping (ModifierDoubleTap) -> Void) {
        self.onTrigger = onTrigger
    }

    isolated deinit {
        stop()
    }

    func start() {
        guard !isRunning else { return }
        detector.reset()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            self?.handleEvent(event)
        } as AnyObject?
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            self?.handleEvent(event)
            return event
        } as AnyObject?
    }

    func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        detector.reset()
    }

    private func handleEvent(_ event: NSEvent) {
        guard !Self.isPausedForRecording else {
            detector.reset()
            return
        }
        switch event.type {
        case .flagsChanged:
            let outcome = detector.handleFlagsChanged(
                flags: event.modifierFlags,
                keyCode: event.keyCode,
                timestamp: event.timestamp,
                activity: .current()
            )
            if case .triggered(let modifier) = outcome {
                onTrigger(modifier)
            }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            detector.cancelForInterveningEvent()
        default:
            break
        }
    }
}

extension Notification.Name {
    static let modifierDoubleTapShortcutsDidChange = Self("OMSModifierDoubleTapShortcutsDidChange")
}
