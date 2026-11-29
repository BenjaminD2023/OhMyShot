import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

struct WindowCatalogTests {
    private func windowInfo(
        id: CGWindowID, pid: pid_t, layer: Int, ownerName: String, frame: CGRect
    ) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: CGFloat(1),
            kCGWindowBounds as String: [
                "X": frame.minX, "Y": frame.minY, "Width": frame.width, "Height": frame.height,
            ] as [String: CGFloat],
            kCGWindowOwnerName as String: ownerName,
        ]
    }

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

    @Test func pickerAllowsHighLayerFullscreenAppsWithoutBroadeningLiveHitTesting() {
        let screenSaverLevel = Int(CGWindowLevelForKey(.screenSaverWindow))

        #expect(!WindowCatalog.isSelectableWindow(
            layer: screenSaverLevel,
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            fillsDisplay: true
        ))
        #expect(WindowCatalog.isSelectableWindow(
            layer: screenSaverLevel,
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            fillsDisplay: true,
            pickerAllowsHighLayerFullscreenRegularApplication: true
        ))
        #expect(WindowCatalog.isSelectableWindow(
            layer: screenSaverLevel + 1,
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            fillsDisplay: true,
            pickerAllowsHighLayerFullscreenRegularApplication: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: screenSaverLevel,
            isOnScreen: false,
            isRegularApplication: true,
            ownerName: "Game",
            pickerAllowsHighLayerFullscreenRegularApplication: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: screenSaverLevel,
            isOnScreen: false,
            isRegularApplication: false,
            ownerName: "QuickLookUIService",
            fillsDisplay: true,
            pickerAllowsHighLayerFullscreenRegularApplication: true
        ))
    }

    @Test func cornerDetectionIgnoresUnmatchedElevatedPanelOverStandardWindow() {
        let display = DisplayInfo(
            id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [display])
        let panelFrame = CGRect(x: 260, y: 220, width: 280, height: 160)
        let windowFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let panel = windowInfo(
            id: 2, pid: 20, layer: Int(CGWindowLevelForKey(.floatingWindow)), ownerName: "QuickLookUIService", frame: panelFrame
        )
        let window = windowInfo(id: 1, pid: 10, layer: 0, ownerName: "App", frame: windowFrame)
        let area = layout.flipped(windowFrame)

        #expect(WindowCatalog.isSelectableWindow(info: panel, isRegularApplication: false, isOwnApplication: false))
        let targets = WindowCatalog.cornerDetectionTargets(
            from: [panel, window], layout: layout, area: area, displayBounds: display.frame
        )
        let point = layout.flipped(CGPoint(x: panelFrame.midX, y: panelFrame.midY))

        #expect(targets.map(\.id) == [1])
        #expect(WindowCatalog.target(at: point, in: targets)?.id == 1)
    }

    @Test func cornerDetectionIncludesElevatedWindowClippedToTargetDisplay() {
        let display = DisplayInfo(
            id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [display])
        let panelFrame = CGRect(x: 650, y: 220, width: 300, height: 160)
        let underlyingFrame = CGRect(x: 660, y: 180, width: 120, height: 240)
        let panel = windowInfo(
            id: 2, pid: 20, layer: Int(CGWindowLevelForKey(.floatingWindow)), ownerName: "QuickLookUIService", frame: panelFrame
        )
        let window = windowInfo(id: 1, pid: 10, layer: 0, ownerName: "App", frame: underlyingFrame)
        let area = layout.flipped(panelFrame).intersection(display.frame)

        let targets = WindowCatalog.cornerDetectionTargets(
            from: [panel, window], layout: layout, area: area, displayBounds: display.frame
        )

        #expect(targets.map(\.id) == [2, 1])
        #expect(WindowCatalog.cornerDetectionTarget(for: area, in: targets)?.id == 2)
    }

    @Test func cornerDetectionIncludesAreaMatchedAndExplicitElevatedWindows() {
        let display = DisplayInfo(
            id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [display])
        let panelFrame = CGRect(x: 260, y: 220, width: 280, height: 160)
        let windowFrame = CGRect(x: 100, y: 100, width: 600, height: 400)
        let panel = windowInfo(
            id: 2, pid: 20, layer: Int(CGWindowLevelForKey(.floatingWindow)), ownerName: "QuickLookUIService", frame: panelFrame
        )
        let window = windowInfo(id: 1, pid: 10, layer: 0, ownerName: "App", frame: windowFrame)
        let panelArea = layout.flipped(panelFrame)
        let windowArea = layout.flipped(windowFrame)

        let areaMatched = WindowCatalog.cornerDetectionTargets(
            from: [panel, window], layout: layout, area: panelArea, displayBounds: display.frame
        )
        #expect(WindowCatalog.cornerDetectionTarget(for: panelArea, in: areaMatched)?.id == 2)

        let explicitlySelected = WindowCatalog.cornerDetectionTargets(
            from: [window, panel], layout: layout, area: windowArea, displayBounds: display.frame, windowID: 2
        )
        #expect(WindowCatalog.cornerDetectionTarget(for: windowArea, in: explicitlySelected)?.id == 1)
        #expect(WindowCatalog.cornerDetectionTarget(for: windowArea, windowID: 2, in: explicitlySelected)?.id == 2)
        #expect(WindowCatalog.cornerDetectionTarget(for: windowArea, windowID: 3, in: explicitlySelected) == nil)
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
