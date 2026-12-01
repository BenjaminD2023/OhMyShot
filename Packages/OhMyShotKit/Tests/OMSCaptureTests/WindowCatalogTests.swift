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
        #expect(WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: true,
            isRegularApplication: false,
            ownerName: "Independent Helper Surface",
            allowsVisibleHelperWindows: true
        ))
        #expect(!WindowCatalog.isSelectableWindow(
            layer: Int(CGWindowLevelForKey(.floatingWindow)),
            isOnScreen: false,
            isRegularApplication: false,
            ownerName: "Independent Helper Surface",
            fillsDisplay: true,
            allowsVisibleHelperWindows: true
        ))
    }

    @Test func popupAndAccessoryTargetsAreFocusSensitive() {
        #expect(WindowCatalog.isFocusSensitiveTarget(
            layer: Int(CGWindowLevelForKey(.popUpMenuWindow)), policy: .regular, isPopup: true
        ))
        #expect(WindowCatalog.isFocusSensitiveTarget(
            layer: Int(CGWindowLevelForKey(.floatingWindow)), policy: .accessory, isPopup: false
        ))
        #expect(!WindowCatalog.isFocusSensitiveTarget(layer: 0, policy: .regular, isPopup: false))
    }

    @Test func menusAndWindowsShareWindowServerOrder() {
        let display = DisplayInfo(
            id: 1, name: "Main", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [display])
        let frame = CGRect(x: 200, y: 24, width: 180, height: 70)
        let popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let status = Int(CGWindowLevelForKey(.statusWindow))
        let list = [
            windowInfo(id: 5, pid: 9, layer: popup, ownerName: "App", frame: frame),
            windowInfo(id: 4, pid: 7, layer: popup, ownerName: "OhMyShot", frame: frame),
            windowInfo(id: 3, pid: 9, layer: popup, ownerName: "App", frame: frame.offsetBy(dx: 80, dy: 20)),
            windowInfo(id: 2, pid: 9, layer: status, ownerName: "App", frame: frame),
            windowInfo(id: 1, pid: 9, layer: status, ownerName: "App", frame: CGRect(x: 200, y: 0, width: 30, height: 24)),
            windowInfo(id: 6, pid: 9, layer: 0, ownerName: "App", frame: frame),
        ]
        let scene = WindowCatalog.captureScene(in: list, layout: layout, ownPID: 7) { _ in .regular }
        #expect(scene.targets.map(\.id) == [5, 3, 2, 6])
        #expect(scene.targets.first?.frame == layout.flipped(frame))
        #expect(scene.targets.map(\.isPopupMenu) == [true, true, true, false])
        #expect(scene.targets.map(\.isFocusSensitive) == [true, true, true, false])
        #expect(scene.targets.map(\.hasPaddedPopupBounds) == [true, true, false, false])
        #expect(scene.unobscured.isEmpty)
        #expect(!WindowCatalog.isSelectableWindow(info: list[0], isRegularApplication: true, isOwnApplication: false))
    }

    @Test func frozenFallbackRequiresTheWholeWindowAndAnUnobscuredScene() {
        let left = DisplayInfo(
            id: 1, name: "Left", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 800, height: 600), backingScale: 1, maximumPotentialEDR: 1
        )
        let right = DisplayInfo(
            id: 2, name: "Right", frame: CGRect(x: 800, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let layout = DisplayLayout(displays: [left, right])
        let regular = CGRect(x: 50, y: 100, width: 200, height: 160)
        let accessory = CGRect(x: 1000, y: 100, width: 200, height: 160)
        let split = CGRect(x: 750, y: 350, width: 200, height: 160)
        let blocker = CGRect(x: 30, y: 100, width: 10, height: 10)
        let list = [
            windowInfo(id: 1, pid: 7, layer: Int(CGWindowLevelForKey(.helpWindow)), ownerName: "Tip", frame: blocker),
            windowInfo(id: 2, pid: 8, layer: 0, ownerName: "Regular", frame: regular),
            windowInfo(id: 3, pid: 9, layer: Int(CGWindowLevelForKey(.floatingWindow)), ownerName: "Accessory", frame: accessory),
            windowInfo(id: 4, pid: 8, layer: 0, ownerName: "Regular", frame: split),
        ]
        let scene = WindowCatalog.captureScene(in: list, layout: layout, ownPID: 7) { $0 == 9 ? .accessory : .regular }
        #expect(scene.targets.map(\.id) == [2, 3, 4])
        #expect(scene.targets.map(\.isFocusSensitive) == [false, true, false])
        #expect(scene.unobscured.map(\.id) == [3])
        let filtered = WindowCatalog.captureScene(in: list, layout: layout, ownPID: 7, excludingOccluders: [1]) {
            $0 == 9 ? .accessory : .regular
        }
        #expect(filtered.unobscured.map(\.id) == [2, 3])
    }

    @MainActor @Test func thePickerKeepsVisibleTransientWindowsMissingFromTheShareableList() {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        var popup = WindowTarget(id: 1, frame: frame, ownerName: "Menu", title: nil, pid: 10)
        popup.isFocusSensitive = true
        let ordinary = WindowTarget(id: 2, frame: frame, ownerName: "App", title: nil, pid: 11)
        let offSpace = WindowTarget(id: 3, frame: frame, ownerName: "Other", title: nil, pid: 12)
        let available: [WindowCatalog.Choice] = [
            .init(target: ordinary, processID: 11, isOnScreen: false),
            .init(target: offSpace, processID: 12, isOnScreen: false),
        ]
        let merged = WindowCatalog.mergingVisible([popup, ordinary], with: available)
        #expect(merged.map(\.target.id) == [1, 2, 3])
        #expect(merged.map(\.isOnScreen) == [true, false, false])
        #expect(WindowCatalog.mergingVisible([popup, ordinary], with: []).map(\.target.id) == [1])
    }

    @Test func screenSelectionRetainsTheDismissedMenuWhenReturningFromThePicker() {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 120)
        var menu = WindowTarget(id: 1, frame: frame, ownerName: "Menu", title: nil, pid: 10)
        menu.isFocusSensitive = true
        let app = WindowTarget(id: 2, frame: frame, ownerName: "App", title: nil, pid: 11)
        let scene = WindowCatalog.CaptureScene(targets: [app], unobscured: [app])
        #expect(scene.retainingTransientTargets([menu]).targets == [menu, app])
        let existing = WindowCatalog.CaptureScene(targets: [menu, app], unobscured: [app])
        #expect(existing.retainingTransientTargets([menu]).targets == [menu, app])
    }

    @Test func onScreenAccessoryPanelsAreEligibleOnlyAtSupportedLevels() {
        let frame = CGRect(x: 100, y: 120, width: 400, height: 200)
        let panel = windowInfo(
            id: 2, pid: 10, layer: Int(CGWindowLevelForKey(.floatingWindow)), ownerName: "Accessory", frame: frame
        )
        let tooltip = windowInfo(
            id: 3, pid: 10, layer: Int(CGWindowLevelForKey(.helpWindow)), ownerName: "Accessory", frame: frame
        )
        #expect(WindowCatalog.isAccessoryPanel(panel, isAccessory: true, isOwnApplication: false))
        #expect(!WindowCatalog.isAccessoryPanel(panel, isAccessory: true, isOwnApplication: true))
        #expect(!WindowCatalog.isAccessoryPanel(tooltip, isAccessory: true, isOwnApplication: false))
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
