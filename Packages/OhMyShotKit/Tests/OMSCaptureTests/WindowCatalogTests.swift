import AppKit
import CoreGraphics
import Testing
@testable import OMSCapture

struct WindowCatalogTests {
    @Test func acceptsVisibleHelperDialogsAndApplicationPanels() {
        #expect(WindowCatalog.isSelectableWindow(
            layer: 0, isOnScreen: true, isRegularApplication: false, ownerName: "Open and Save Panel Service"
        ))
        #expect(WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: true,
            isRegularApplication: true,
            ownerName: "Finder"
        ))
        #expect(WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: true,
            isRegularApplication: false,
            ownerName: "QuickLookUIService"
        ))
    }

    @Test func rejectsSystemChromeAndOffscreenHelperPlaceholders() {
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.statusWindow)),
            isOnScreen: true,
            isRegularApplication: false,
            ownerName: "Control Center"
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: 0, isOnScreen: false, isRegularApplication: false, ownerName: "AutoFill (Finder)"
        ))
    }

    @Test func fullscreenExceptionStillRejectsSystemAndTransientWindows() {
        #expect(WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            fillsDisplay: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.statusWindow)),
            isOnScreen: false,
            isRegularApplication: false,
            ownerName: "Control Center",
            fillsDisplay: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.screenSaverWindow)),
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            fillsDisplay: true
        ))
    }

    @Test func excludesOwnElevatedPanelsAndHelpLevelWindows() {
        #expect(WindowCatalog.isSelectableWindow(
            layer: 0,
            isOnScreen: true,
            isRegularApplication: true,
            ownerName: "OhMyShot",
            isOwnApplication: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: true,
            isRegularApplication: true,
            ownerName: "OhMyShot",
            isOwnApplication: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.helpWindow)),
            isOnScreen: true,
            isRegularApplication: true,
            ownerName: "Finder"
        ))
    }
}
