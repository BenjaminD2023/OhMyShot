import Foundation
import Testing
@testable import OMSCore

/// Deleting captures, Capture Area's remembered way, and the menu bar and Dock that captures leave out: off by default,
/// kept across launches, and put back by Reset.
@MainActor
struct IssueSettingsTests {
    private func store() throws -> (SettingsStore, UserDefaults, String) {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (SettingsStore(defaults: defaults), defaults, suite)
    }

    @Test func capturesGoToTheTrashUnlessAskedToBeDeleted() throws {
        let (settings, defaults, suite) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!settings.deletesCapturesImmediately)
        #expect(!settings.quickAccessPreferences.deletesImmediately)
        settings.deletesCapturesImmediately = true
        #expect(settings.quickAccessPreferences.deletesImmediately)
        #expect(SettingsStore(defaults: defaults).deletesCapturesImmediately)
        settings.resetToDefaults()
        #expect(!settings.deletesCapturesImmediately)
    }

    @Test func captureAreaOpensOnAnAreaUnlessItRemembers() throws {
        let (settings, defaults, suite) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!settings.remembersCaptureMethod)
        settings.lastCaptureMethod = .window
        // Kept, but not used while remembering is off.
        #expect(settings.captureAreaMethod == .area)
        settings.remembersCaptureMethod = true
        #expect(settings.captureAreaMethod == .window)
        let reread = SettingsStore(defaults: defaults)
        #expect(reread.remembersCaptureMethod && reread.lastCaptureMethod == .window)
        settings.resetToDefaults()
        #expect(!settings.remembersCaptureMethod && settings.lastCaptureMethod == .area && settings.captureAreaMethod == .area)
    }

    @Test func screenshotsAndRecordingsHideTheMenuBarAndDockApart() throws {
        let (settings, defaults, suite) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(settings.screenshotHiddenChrome == .none && settings.recordingHiddenChrome == .none)
        settings.screenshotsHideMenuBar = true
        settings.recordingsHideDock = true
        #expect(settings.screenshotHiddenChrome == HiddenChrome(menuBar: true, dock: false))
        #expect(settings.recordingHiddenChrome == HiddenChrome(menuBar: false, dock: true))
        let reread = SettingsStore(defaults: defaults)
        #expect(reread.screenshotHiddenChrome == HiddenChrome(menuBar: true) && reread.recordingHiddenChrome == HiddenChrome(dock: true))
        settings.resetToDefaults()
        #expect(settings.screenshotHiddenChrome.isEmpty && settings.recordingHiddenChrome.isEmpty)
    }
}
