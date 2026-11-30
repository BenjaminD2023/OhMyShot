import AppKit
import Foundation
import KeyboardShortcuts
import OMSCore
import Testing
@testable import OMSUI

@Suite(.serialized)
@MainActor
struct CustomShortcutsUITests {
    @Test func conflictResolutionClearsBuiltInAndOtherCustomShortcuts() {
        let customA = CustomCaptureShortcut(name: "Area with Pointer", mode: .area)
        let customB = CustomCaptureShortcut(name: "16:9 JPEG", mode: .area)
        let builtInName = CaptureShortcut.pinFromClipboard.name
        let previousBuiltIn = KeyboardShortcuts.getShortcut(for: builtInName)
        defer {
            KeyboardShortcuts.setShortcut(previousBuiltIn, for: builtInName)
            cleanupCustomKeys([customA, customB])
        }

        let keys = KeyboardShortcuts.Shortcut(.p, modifiers: [.command, .option, .control])
        for name in [builtInName, customA.keyboardShortcutName, customB.keyboardShortcutName] {
            KeyboardShortcuts.setShortcut(keys, for: name)
        }

        let allNames = HotkeyCenter.allShortcutNames(customShortcuts: [customA, customB])
        let cleared = HotkeyCenter.clearOtherAssignments(of: keys, keeping: customB.keyboardShortcutName, among: allNames)

        #expect(Set(cleared) == [builtInName, customA.keyboardShortcutName])
        #expect(KeyboardShortcuts.getShortcut(for: builtInName) == nil)
        #expect(KeyboardShortcuts.getShortcut(for: customA.keyboardShortcutName) == nil)
        #expect(KeyboardShortcuts.getShortcut(for: customB.keyboardShortcutName) == keys)
    }

    @Test func clearedNoticeListsBuiltInAndCustomTitles() throws {
        let custom = CustomCaptureShortcut(name: "Area with Pointer", mode: .area)
        let cleared = [CaptureShortcut.pinFromClipboard.name, custom.keyboardShortcutName]

        let notice = try #require(ShortcutsSettingsView.clearedNoticeText(for: cleared, customShortcuts: [custom]))
        #expect(notice.contains(CaptureShortcut.pinFromClipboard.title))
        #expect(notice.contains("Area with Pointer"))
    }

    @Test func resetToDefaultsClearsOnlyCollidingCustomShortcutKeys() throws {
        let suite = "OMSUITests-CustomReset-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let colliding = CustomCaptureShortcut(name: "Colliding", mode: .area)
        let separate = CustomCaptureShortcut(name: "Separate", mode: .fullscreen)
        defer {
            cleanupCustomKeys([colliding, separate])
            defaults.removePersistentDomain(forName: suite)
        }

        try withRestoredBuiltInShortcuts {
            let center = HotkeyCenter(profile: .development, defaults: defaults)
            let areaDefault = try #require(center.defaultShortcut(for: .captureArea))
            let uniqueKey = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option, .control, .shift])

            KeyboardShortcuts.setShortcut(areaDefault, for: colliding.keyboardShortcutName)
            KeyboardShortcuts.setShortcut(uniqueKey, for: separate.keyboardShortcutName)
            center.resetToDefaults(clearingConflictsOn: [colliding, separate])

            #expect(KeyboardShortcuts.getShortcut(for: CaptureShortcut.captureArea.name) == areaDefault)
            #expect(KeyboardShortcuts.getShortcut(for: colliding.keyboardShortcutName) == nil)
            #expect(KeyboardShortcuts.getShortcut(for: separate.keyboardShortcutName) == uniqueKey)
        }
    }

    @Test func detectsEnabledMacOSScreenshotClashForCustomShortcut() {
        let shiftCmd4 = KeyboardShortcuts.Shortcut(.four, modifiers: [.shift, .command])
        let activeClash = SystemScreenshotKeys.clash(for: shiftCmd4, hotKeys: ["30": ["enabled": true]])
        #expect(activeClash?.takenByMacOS == true)
    }

    @Test func ignoresDisabledOrUnrelatedMacOSScreenshotHotKeys() {
        let shiftCmd4 = KeyboardShortcuts.Shortcut(.four, modifiers: [.shift, .command])
        let inactiveClash = SystemScreenshotKeys.clash(for: shiftCmd4, hotKeys: ["30": ["enabled": false]])
        #expect(inactiveClash?.takenByMacOS == false)

        let unrelated = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option, .control])
        #expect(SystemScreenshotKeys.clash(for: unrelated, hotKeys: ["30": ["enabled": true]]) == nil)
    }

    @Test func settingsSearchFindsCustomShortcutsWithoutRegressingHotkeySearch() {
        #expect(SettingsTab.shortcuts.row(matching: "custom capture") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.row(matching: "fixed size") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.row(matching: "New Capture Shortcut") == "Custom shortcuts")
        #expect(SettingsTab.shortcuts.matches("hotkey") == [])
    }

    private func cleanupCustomKeys(_ shortcuts: [CustomCaptureShortcut]) {
        for shortcut in shortcuts {
            HotkeyCenter.removeCustomShortcutKeys(for: shortcut.id)
        }
    }

    private func withRestoredBuiltInShortcuts(_ body: () throws -> Void) rethrows {
        let snapshot = CaptureShortcut.allCases.map { ($0.name, KeyboardShortcuts.getShortcut(for: $0.name)) }
        defer {
            for (name, keys) in snapshot {
                KeyboardShortcuts.setShortcut(keys, for: name)
            }
        }
        try body()
    }
}
