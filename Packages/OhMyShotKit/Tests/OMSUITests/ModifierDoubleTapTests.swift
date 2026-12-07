import AppKit
import Carbon.HIToolbox
import Foundation
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

@Suite(.serialized)
@MainActor
struct ModifierDoubleTapTests {
    // MARK: - Detector State Machine

    @Test func everySupportedModifierDoubleTapTriggersOnSecondRelease() {
        let cases: [(ModifierDoubleTap, NSEvent.ModifierFlags, UInt16)] = [
            (.command, .command, 55),
            (.command, .command, 54),
            (.option, .option, 58),
            (.control, .control, 59),
            (.shift, .shift, 56),
        ]
        for (expected, flag, keyCode) in cases {
            var detector = ModifierDoubleTapDetector()
            let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

            #expect(detector.handleFlagsChanged(flags: flag, keyCode: keyCode, timestamp: 10.00, activity: activity) == .none)
            #expect(detector.handleFlagsChanged(flags: [], keyCode: keyCode, timestamp: 10.08, activity: activity) == .pending(expected))
            #expect(detector.handleFlagsChanged(flags: flag, keyCode: keyCode, timestamp: 10.18, activity: activity) == .none)
            #expect(detector.handleFlagsChanged(flags: [], keyCode: keyCode, timestamp: 10.26, activity: activity) == .triggered(expected))
        }
    }

    @Test func rapidCommandCThenCommandVDoesNotTriggerDoubleTap() {
        var detector = ModifierDoubleTapDetector()
        var activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        // ⌘ down, C down/up, ⌘ up
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        activity.keyDown += 1
        activity.keyUp += 1
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.08, activity: activity) == .none)

        // ⌘ down, V down/up, ⌘ up right after
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.15, activity: activity) == .none)
        activity.keyDown += 1
        activity.keyUp += 1
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.23, activity: activity) == .none)
    }

    @Test func tapCommandThenImmediatelyPressCommandCDoesNotTrigger() {
        var detector = ModifierDoubleTapDetector()
        var activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        // Tap 1: isolated ⌘ tap
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.06, activity: activity) == .pending(.command))

        // Tap 2 becomes ⌘C before release
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.18, activity: activity) == .none)
        activity.keyDown += 1
        activity.keyUp += 1
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.28, activity: activity) == .cancelled)
    }

    @Test func rapidCommandClicksDoNotTriggerDoubleTap() {
        var detector = ModifierDoubleTapDetector()
        var activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        activity.leftMouseDown += 1
        activity.leftMouseUp += 1
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.09, activity: activity) == .none)

        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.16, activity: activity) == .none)
        activity.leftMouseDown += 1
        activity.leftMouseUp += 1
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.25, activity: activity) == .none)
    }

    @Test func staggeredMultiModifierChordReleaseStaysSuppressedThenAllowsNextDoubleTap() {
        var detector = ModifierDoubleTapDetector()
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        // Hold ⇧, add ⌘, release ⇧ first (leaving ⌘), then release ⌘.
        #expect(detector.handleFlagsChanged(flags: .shift, keyCode: 56, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [.shift, .command], keyCode: 55, timestamp: 10.02, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 56, timestamp: 10.08, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.12, activity: activity) == .none)

        // Immediately tapping ⌘ once after chord release must only be pending, never triggered.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.18, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.24, activity: activity) == .pending(.command))
        // Second tap completes cleanly.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.32, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.38, activity: activity) == .triggered(.command))
    }

    @Test func longHoldAndSlowGapDoNotTriggerAndSlowTapStartsFreshSequence() {
        var detector = ModifierDoubleTapDetector(maxTapDuration: 0.35, maxDoubleTapInterval: 0.40)
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        // Long hold (> 0.35s) does not become pending.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.50, activity: activity) == .none)

        // Tap 1 ok, wait 0.55s (> 0.40s): next press cancels stale pending and starts a fresh first tap.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 11.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 11.08, activity: activity) == .pending(.command))
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 11.63, activity: activity) == .cancelled)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 11.70, activity: activity) == .pending(.command))
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 11.82, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 11.89, activity: activity) == .triggered(.command))
    }

    @Test func capsLockActiveDoesNotInterfereWithDoubleTap() {
        var detector = ModifierDoubleTapDetector()
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        #expect(detector.handleFlagsChanged(flags: [.command, .capsLock], keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [.capsLock], keyCode: 55, timestamp: 10.07, activity: activity) == .pending(.command))
        #expect(detector.handleFlagsChanged(flags: [.command, .capsLock], keyCode: 55, timestamp: 10.16, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [.capsLock], keyCode: 55, timestamp: 10.22, activity: activity) == .triggered(.command))
    }

    @Test func tripleTapFiresOnlyOnceAndStartsFreshPendingTap() {
        var detector = ModifierDoubleTapDetector()
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        // Taps 1 & 2 fire once.
        _ = detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity)
        _ = detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.05, activity: activity)
        _ = detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.12, activity: activity)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.18, activity: activity) == .triggered(.command))

        // Tap 3 right away must NOT trigger a second time; it starts a new pending tap.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.24, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.30, activity: activity) == .pending(.command))
    }

    @Test func leftThenRightSameModifierDoesNotFireButStartsFreshSequence() {
        var detector = ModifierDoubleTapDetector()
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 55, timestamp: 10.06, activity: activity) == .pending(.command))
        // Right Command (54) does not complete Left Command (55).
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 54, timestamp: 10.14, activity: activity) == .cancelled)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 54, timestamp: 10.20, activity: activity) == .pending(.command))
        // A second Right Command completes cleanly.
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 54, timestamp: 10.28, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 54, timestamp: 10.34, activity: activity) == .triggered(.command))
    }

    @Test func simultaneousLeftAndRightSameModifierSuppressesUntilBothRelease() {
        var detector = ModifierDoubleTapDetector()
        let activity = ModifierDoubleTapDetector.ActivitySnapshot.zero

        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.00, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 54, timestamp: 10.03, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: .command, keyCode: 55, timestamp: 10.06, activity: activity) == .none)
        #expect(detector.handleFlagsChanged(flags: [], keyCode: 54, timestamp: 10.09, activity: activity) == .none)
    }

    // MARK: - HotkeyCenter Storage, Conflict Resolution & Dispatch

    @Test func regularAndDoubleTapAssignmentsAreMutuallyExclusive() throws {
        let suite = "OMSUITests-DoubleTap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let name = KeyboardShortcuts.Name("OMSUITests-Exclusivity-\(UUID().uuidString)")
        defer {
            HotkeyCenter.setAssignedShortcut(nil, for: name, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        let combo = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .shift])
        HotkeyCenter.setAssignedShortcut(.keys(combo), for: name, in: defaults)
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .keys(combo))
        #expect(HotkeyCenter.doubleTap(for: name, in: defaults) == nil)
        #expect(HotkeyCenter.displayKeys(for: name, in: defaults) == combo.description)

        HotkeyCenter.setAssignedShortcut(.doubleTap(.command), for: name, in: defaults)
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .doubleTap(.command))
        #expect(KeyboardShortcuts.getShortcut(for: name) == nil)
        #expect(HotkeyCenter.doubleTap(for: name, in: defaults) == .command)
        #expect(HotkeyCenter.displayKeys(for: name, in: defaults) == "⌘⌘")
        #expect(HotkeyCenter.hasShortcut(for: name, in: defaults))

        HotkeyCenter.setAssignedShortcut(.keys(combo), for: name, in: defaults)
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .keys(combo))
        #expect(HotkeyCenter.doubleTap(for: name, in: defaults) == nil)

        HotkeyCenter.setAssignedShortcut(nil, for: name, in: defaults)
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == nil)
        #expect(!HotkeyCenter.hasShortcut(for: name, in: defaults))
    }

    @Test func doubleTapConflictResolutionClearsBuiltInAndOtherCustomActions() throws {
        let suite = "OMSUITests-DoubleTapConflict-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let customA = CustomCaptureShortcut(name: "Quick Area", mode: .area)
        let customB = CustomCaptureShortcut(name: "Quick Window", mode: .window)
        let builtInName = CaptureShortcut.captureArea.name
        let unrelatedName = CaptureShortcut.captureWindow.name
        defer {
            HotkeyCenter.setDoubleTap(nil, for: builtInName, in: defaults)
            HotkeyCenter.setDoubleTap(nil, for: unrelatedName, in: defaults)
            HotkeyCenter.removeCustomShortcutKeys(for: customA.id, in: defaults)
            HotkeyCenter.removeCustomShortcutKeys(for: customB.id, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        HotkeyCenter.setDoubleTap(.command, for: builtInName, in: defaults)
        HotkeyCenter.setDoubleTap(.command, for: customA.keyboardShortcutName, in: defaults)
        HotkeyCenter.setDoubleTap(.command, for: customB.keyboardShortcutName, in: defaults)
        HotkeyCenter.setDoubleTap(.option, for: unrelatedName, in: defaults)

        let allNames = HotkeyCenter.allShortcutNames(customShortcuts: [customA, customB])
        let cleared = HotkeyCenter.clearOtherAssignments(
            of: .doubleTap(.command),
            keeping: customB.keyboardShortcutName,
            among: allNames,
            in: defaults
        )

        #expect(Set(cleared) == [builtInName, customA.keyboardShortcutName])
        #expect(HotkeyCenter.doubleTap(for: builtInName, in: defaults) == nil)
        #expect(HotkeyCenter.doubleTap(for: customA.keyboardShortcutName, in: defaults) == nil)
        #expect(HotkeyCenter.doubleTap(for: customB.keyboardShortcutName, in: defaults) == .command)
        #expect(HotkeyCenter.doubleTap(for: unrelatedName, in: defaults) == .option)
    }

    @Test func resetToDefaultsClearsBuiltInDoubleTapsWhileKeepingCustomDoubleTaps() throws {
        let suite = "OMSUITests-DoubleTapReset-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let custom = CustomCaptureShortcut(name: "Double Cmd Area", mode: .area)
        let snapshot = CaptureShortcut.allCases.map { ($0.name, KeyboardShortcuts.getShortcut(for: $0.name)) }
        defer {
            for (name, keys) in snapshot { KeyboardShortcuts.setShortcut(keys, for: name) }
            HotkeyCenter.removeCustomShortcutKeys(for: custom.id, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        let center = HotkeyCenter(profile: .development, defaults: defaults)
        HotkeyCenter.setAssignedShortcut(.doubleTap(.command), for: CaptureShortcut.captureArea.name, in: defaults)
        HotkeyCenter.setAssignedShortcut(.doubleTap(.option), for: custom.keyboardShortcutName, in: defaults)
        #expect(center.keys(for: .captureArea) == "⌘⌘")
        #expect(center.keys(forCustomShortcut: custom.id) == "⌥⌥")

        center.resetToDefaults(clearingConflictsOn: [custom])

        #expect(HotkeyCenter.doubleTap(for: CaptureShortcut.captureArea.name, in: defaults) == nil)
        #expect(KeyboardShortcuts.getShortcut(for: CaptureShortcut.captureArea.name) == center.defaultShortcut(for: .captureArea))
        #expect(HotkeyCenter.doubleTap(for: custom.keyboardShortcutName, in: defaults) == .option)
    }

    @Test func hotkeyCenterDispatchesDoubleTapsAndRunsMonitorOnlyWhenNeeded() throws {
        let suite = "OMSUITests-DoubleTapDispatch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let customID = UUID()
        let savedEnabled = KeyboardShortcuts.isEnabled
        defer {
            KeyboardShortcuts.isEnabled = savedEnabled
            HotkeyCenter.removeCustomShortcutKeys(for: customID, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        let center = HotkeyCenter(profile: .development, defaults: defaults)
        var firedBuiltIn: [CaptureShortcut] = []
        var firedCustom: [UUID] = []

        center.activate { firedBuiltIn.append($0) }
        center.syncCustomShortcuts([customID]) { firedCustom.append($0) }
        #expect(!center.isDoubleTapMonitorRunning)

        // Assigning a double-tap to a built-in shortcut activates monitoring & dispatches it.
        HotkeyCenter.setDoubleTap(.command, for: CaptureShortcut.captureArea.name, in: defaults)
        center.handleDoubleTap(.command)
        #expect(firedBuiltIn == [.captureArea])

        // Respects KeyboardShortcuts.isEnabled == false.
        KeyboardShortcuts.isEnabled = false
        center.handleDoubleTap(.command)
        #expect(firedBuiltIn == [.captureArea])
        KeyboardShortcuts.isEnabled = true

        // Assigning a double-tap to a custom shortcut dispatches it.
        HotkeyCenter.setDoubleTap(.option, for: CustomCaptureShortcut.keyboardShortcutName(for: customID), in: defaults)
        center.handleDoubleTap(.option)
        #expect(firedCustom == [customID])

        // Re-syncing confirms monitor stays active while custom double-tap exists, then stops once all are cleared.
        center.syncCustomShortcuts([customID])
        #expect(center.isDoubleTapMonitorRunning)

        HotkeyCenter.setDoubleTap(nil, for: CaptureShortcut.captureArea.name, in: defaults)
        HotkeyCenter.setDoubleTap(nil, for: CustomCaptureShortcut.keyboardShortcutName(for: customID), in: defaults)
        center.syncCustomShortcuts([customID])
        #expect(!center.isDoubleTapMonitorRunning)
    }

    // MARK: - ShortcutRecorderField UI Integration

    @Test func recorderCapturesDoubleTapRegularComboDeleteAndEscape() throws {
        let suite = "OMSUITests-Recorder-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let name = KeyboardShortcuts.Name("OMSUITests-Recorder-\(UUID().uuidString)")
        let savedEnabled = KeyboardShortcuts.isEnabled
        defer {
            KeyboardShortcuts.isEnabled = savedEnabled
            ModifierDoubleTapMonitor.isPausedForRecording = false
            HotkeyCenter.setAssignedShortcut(nil, for: name, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        var recordedChanges: [AssignedShortcut?] = []
        let recorder = ShortcutRecorderField(for: name, defaults: defaults) { recordedChanges.append($0) }
        recorder.locale = Locale(identifier: "en")
        recorder.activityProvider = { .zero }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(recorder)
        #expect(window.makeFirstResponder(recorder))
        #expect(!KeyboardShortcuts.isEnabled)
        #expect(ModifierDoubleTapMonitor.isPausedForRecording)

        // Tap 1 of ⌘: shows pending "⌘…" hint without committing yet.
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: .command, keyCode: 55, timestamp: 20.00))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: [], keyCode: 55, timestamp: 20.06))
        #expect(recorder.placeholderString == "⌘…")
        #expect(recorder.stringValue.isEmpty)
        #expect(recordedChanges.isEmpty)

        // Tap 2 of ⌘: commits ⌘⌘, updates display, restores global hotkey pause flags.
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: .command, keyCode: 55, timestamp: 20.14))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: [], keyCode: 55, timestamp: 20.20))
        #expect(recorder.stringValue == "⌘⌘")
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .doubleTap(.command))
        #expect(recordedChanges == [.doubleTap(.command)])
        #expect(recorder.accessibilityValue() == "Double-tap Command")
        #expect(KeyboardShortcuts.isEnabled == savedEnabled)
        #expect(!ModifierDoubleTapMonitor.isPausedForRecording)

        // Re-focus and press Escape: keeps ⌘⌘ unchanged and restores global flags.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try makeKeyDownEvent(keyCode: UInt16(kVK_Escape), characters: "\u{1B}", modifiers: []))
        #expect(recorder.stringValue == "⌘⌘")
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .doubleTap(.command))
        #expect(KeyboardShortcuts.isEnabled == savedEnabled)
        #expect(!ModifierDoubleTapMonitor.isPausedForRecording)

        // Re-focus and record a regular combo (⌃⌥⌘K): replaces ⌘⌘ cleanly.
        #expect(window.makeFirstResponder(recorder))
        let comboEvent = try makeKeyDownEvent(keyCode: UInt16(kVK_ANSI_K), characters: "k", modifiers: [.control, .option, .command])
        _ = recorder.processRecordingEvent(comboEvent)
        let expectedCombo = KeyboardShortcuts.Shortcut(.k, modifiers: [.control, .option, .command])
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == .keys(expectedCombo))
        #expect(HotkeyCenter.doubleTap(for: name, in: defaults) == nil)
        #expect(recorder.stringValue == expectedCombo.description)
        #expect(recordedChanges.last == .keys(expectedCombo))

        // Re-focus and press Delete: clears shortcut completely.
        #expect(window.makeFirstResponder(recorder))
        _ = recorder.processRecordingEvent(try makeKeyDownEvent(keyCode: UInt16(kVK_Delete), characters: "\u{7F}", modifiers: []))
        #expect(HotkeyCenter.assignedShortcut(for: name, in: defaults) == nil)
        #expect(recorder.stringValue.isEmpty)
        #expect(recordedChanges.last == .some(nil))
        recorder.endRecording()
    }

    @Test func bindingModeRecorderRecordsDoubleTapWithoutTouchingDefaults() throws {
        let suite = "OMSUITests-BindingRecorder-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            ModifierDoubleTapMonitor.isPausedForRecording = false
            defaults.removePersistentDomain(forName: suite)
        }

        var latest: AssignedShortcut?
        let recorder = ShortcutRecorderField(shortcut: nil, defaults: defaults) { latest = $0 }
        recorder.activityProvider = { .zero }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(recorder)
        #expect(window.makeFirstResponder(recorder))

        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: .option, keyCode: 58, timestamp: 30.00))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: [], keyCode: 58, timestamp: 30.05))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: .option, keyCode: 58, timestamp: 30.12))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: [], keyCode: 58, timestamp: 30.17))

        #expect(latest == .doubleTap(.option))
        #expect(recorder.shortcut == .doubleTap(.option))
        #expect(recorder.stringValue == "⌥⌥")
        #expect(defaults.dictionary(forKey: "modifierDoubleTapShortcuts") == nil)
    }

    @Test func recorderSyncsExternalChangesAndLocalizesChinesePlaceholders() async throws {
        let suite = "OMSUITests-LocaleSync-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let name = KeyboardShortcuts.Name("OMSUITests-LocaleSync-\(UUID().uuidString)")
        defer {
            HotkeyCenter.setAssignedShortcut(nil, for: name, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        let recorder = ShortcutRecorderField(for: name, defaults: defaults)
        recorder.locale = Locale(identifier: "zh-Hans")
        #expect(recorder.placeholderString == "设置快捷键")

        HotkeyCenter.setAssignedShortcut(.doubleTap(.command), for: name, in: defaults)
        // Wait a turn for the NotificationCenter MainActor task to deliver.
        try await Task.sleep(for: .milliseconds(20))
        #expect(recorder.stringValue == "⌘⌘")
        #expect(recorder.accessibilityValue() == "双击 Command")
    }

    @Test func pendingDoubleTapHintRevertsOnInterveningKeyOrTimeout() async throws {
        let suite = "OMSUITests-Pending-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let name = KeyboardShortcuts.Name("OMSUITests-Pending-\(UUID().uuidString)")
        defer {
            ModifierDoubleTapMonitor.isPausedForRecording = false
            HotkeyCenter.setAssignedShortcut(nil, for: name, in: defaults)
            defaults.removePersistentDomain(forName: suite)
        }

        HotkeyCenter.setAssignedShortcut(.doubleTap(.shift), for: name, in: defaults)
        let recorder = ShortcutRecorderField(for: name, defaults: defaults)
        recorder.locale = Locale(identifier: "en")
        recorder.activityProvider = { .zero }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(recorder)
        #expect(window.makeFirstResponder(recorder))

        // First tap of ⌘ temporarily shows "⌘…" pending hint.
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: .command, keyCode: 55, timestamp: 50.00))
        _ = recorder.processRecordingEvent(try makeFlagsEvent(flags: [], keyCode: 55, timestamp: 50.05))
        #expect(recorder.placeholderString == "⌘…")
        #expect(recorder.stringValue.isEmpty)

        // Wait past maxDoubleTapInterval (0.40s): reverts cleanly to the previous "⇧⇧" assignment.
        try await Task.sleep(for: .milliseconds(500))
        #expect(recorder.stringValue == "⇧⇧")
        #expect(recorder.placeholderString == "Press Shortcut")
        recorder.endRecording()
    }

    // MARK: - Synthetic NSEvent Helpers

    private func makeFlagsEvent(
        flags: NSEvent.ModifierFlags,
        keyCode: UInt16,
        timestamp: TimeInterval
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: flags,
            timestamp: timestamp,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode
        ))
    }

    private func makeKeyDownEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 40.0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
