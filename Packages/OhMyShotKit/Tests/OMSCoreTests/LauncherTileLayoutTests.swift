import Foundation
import Testing
@testable import OMSCore

/// Which tiles the menu bar launcher shows, and in what order (Settings › General › Menu bar › Customize Tiles…).
struct LauncherTileLayoutTests {
    private let tiles = ["captureArea", "captureWindow", "captureFullscreen", "recordScreen"]

    @Test func leftAsItIsEveryTileShowsInItsOwnOrder() {
        let layout = LauncherTileLayout()
        #expect(layout.isDefault)
        #expect(layout.arranged(tiles) { $0 } == tiles)
    }

    @Test func theChosenOrderComesFirstAndATileNotListedKeepsItsOwnPlaceAfter() {
        let layout = LauncherTileLayout(order: ["recordScreen", "captureArea"])
        #expect(layout.arranged(tiles) { $0 } == ["recordScreen", "captureArea", "captureWindow", "captureFullscreen"])
        // A name listed twice, or one that has no tile, changes nothing else.
        let odd = LauncherTileLayout(order: ["gone", "captureFullscreen", "captureFullscreen", "captureArea"])
        #expect(odd.arranged(tiles) { $0 } == ["captureFullscreen", "captureArea", "captureWindow", "recordScreen"])
    }

    @Test func aTileLeftOutIsDroppedUnlessAskedFor() {
        let layout = LauncherTileLayout(order: ["recordScreen"], hidden: ["captureWindow"])
        #expect(!layout.isDefault)
        #expect(layout.arranged(tiles) { $0 } == ["recordScreen", "captureArea", "captureFullscreen"])
        #expect(layout.arranged(tiles, includingHidden: true) { $0 } == ["recordScreen", "captureArea", "captureWindow", "captureFullscreen"])
    }

    @MainActor
    @Test func settingsKeepTheLayoutAndResetPutsItBack() throws {
        let suite = "OMSCoreTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.launcherTiles.isDefault)
        settings.launcherTiles = LauncherTileLayout(order: ["recordScreen", "captureArea"], hidden: ["captureWindow", "allInOne"])
        let reread = SettingsStore(defaults: defaults)
        #expect(reread.launcherTiles == LauncherTileLayout(order: ["recordScreen", "captureArea"], hidden: ["captureWindow", "allInOne"]))
        settings.resetToDefaults()
        #expect(settings.launcherTiles.isDefault)
        #expect(SettingsStore(defaults: defaults).launcherTiles.isDefault)
    }
}
