import CoreGraphics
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

    @Test func quickAccessKeepsADraggedSizeAndPlace() throws {
        let (settings, defaults, suite) = try store()
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(settings.quickAccessOffset == .zero && settings.quickAccessSize == .medium)
        settings.quickAccessSize = QuickAccessSize(width: 300)
        settings.quickAccessCorner = .topRight
        settings.quickAccessOffset = CGSize(width: 40, height: 120)
        #expect(settings.quickAccessPreferences.offset == CGSize(width: 40, height: 120))
        #expect(settings.quickAccessPreferences.size.cardWidth == 300)
        let reread = SettingsStore(defaults: defaults)
        #expect(reread.quickAccessSize.cardWidth == 300 && reread.quickAccessCorner == .topRight)
        #expect(reread.quickAccessOffset == CGSize(width: 40, height: 120))
        // A size kept by name before cards could be dragged still reads.
        defaults.set("large", forKey: "quickAccessSize")
        #expect(SettingsStore(defaults: defaults).quickAccessSize == .large)
        settings.resetToDefaults()
        #expect(settings.quickAccessOffset == .zero && settings.quickAccessSize == .medium && settings.quickAccessCorner == .bottomLeft)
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
