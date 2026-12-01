import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayWindowSelectionTests: OverlayControllerTestSupport {
    @Test(arguments: ["o", "s"], [false, true])
    func textAndScrollingConfirmAnOnScreenWindow(character: String, clicksChip: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var result: OverlayController.Outcome?
        var windowID: CGWindowID?
        controller.begin(options: .init(allInOne: .init())) { result = $0; windowID = $1 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let isText = character == "o"
        view.keyDown(with: try key(character, code: isText ? 31 : 1))
        #expect(view.debugToolbarChoices.contains(isText ? .text : .scroll))
        if clicksChip {
            view.debugClickToolbar(.window)
        } else {
            view.keyDown(with: try key("w", code: 13))
        }
        #expect(controller.activeWindowPicker == nil)
        try #require(view.mode == .window)

        let frame = Self.displayA.frame.insetBy(dx: 100, dy: 100)
        let target = WindowTarget(id: 81, frame: frame, ownerName: "Example", title: nil)
        controller.injectHoverWindows([target])
        view.setHoveredWindow(target)
        view.keyDown(with: try key("\r", code: 36))
        expectWindowConfirmation(result, isText: isText, window: target, windowID: windowID)
    }

    private func expectWindowConfirmation(
        _ result: OverlayController.Outcome?, isText: Bool, window target: WindowTarget, windowID: CGWindowID?
    ) {
        let area: CGRect
        let display: DisplayInfo
        switch result {
        case let .some(.allInOneWindows(choice, windows, confirmedArea, confirmedDisplay, _)):
            #expect(isText)
            #expect(choice == .text)
            #expect(windows == [target])
            #expect(windowID == nil)
            area = confirmedArea
            display = confirmedDisplay
        case let .some(.allInOne(choice, confirmedArea, confirmedDisplay, _)):
            #expect(!isText)
            #expect(choice == .scroll)
            #expect(windowID == target.id)
            area = confirmedArea
            display = confirmedDisplay
        default:
            Issue.record("Expected a window-isolated Text or visible-region Scrolling outcome")
            return
        }
        #expect(area == target.frame)
        #expect(display.id == Self.displayA.id)
    }

    @Test func toolbarDoesNotBlockKeyboardWindowSelection() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let display = Self.displayA
        let view = try #require(controller.overlayView(for: display.id))
        let toolbar = view.debugToolbarFrame
        let point = CGPoint(x: display.frame.minX + toolbar.midX, y: display.frame.minY + toolbar.midY)
        try #require(view.wantsSystemCursor(at: point))
        let front = WindowTarget(id: 81, frame: display.frame, ownerName: "Front", title: nil)
        let back = WindowTarget(id: 82, frame: display.frame.insetBy(dx: 1, dy: 1), ownerName: "Back", title: nil)
        try #require(back.frame.contains(point))
        controller.injectHoverWindows([front, back])

        controller.overlayView(view, didMovePointerTo: point)
        #expect(view.highlightedWindow == nil)
        view.keyDown(with: try key("\t", code: 48))
        #expect(view.highlightedWindow?.window == front)
        view.keyDown(with: try key("\t", code: 48, modifiers: .shift))
        #expect(view.highlightedWindow?.window == back)
        view.keyDown(with: try key("\r", code: 36))
        #expect(controller.allInOneSetup?.area == back.frame)
    }

    @Test func clickingAtTheInitialPointerKeepsTheKeyboardHighlight() throws {
        let point = NSEvent.mouseLocation
        let origin = CGPoint(x: point.x - 400, y: point.y - 300)
        let display = DisplayInfo(
            id: Self.displayA.id, name: "Test", frame: CGRect(origin: origin, size: Self.displayA.frame.size),
            pixelSize: Self.displayA.pixelSize, backingScale: 2, maximumPotentialEDR: 1
        )
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: [display]) },
            capturer: ScreenCapturer(content: ShareableContentCache()), spaceNotifications: NotificationCenter()
        )
        defer { controller.cancel() }
        controller.presentsPanels = false
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: display.id))
        let front = WindowTarget(id: 81, frame: display.frame.insetBy(dx: 100, dy: 100), ownerName: "Front", title: nil)
        let back = WindowTarget(id: 82, frame: display.frame.insetBy(dx: 140, dy: 140), ownerName: "Back", title: nil)
        controller.injectHoverWindows([front, back])
        view.keyDown(with: try key("\t", code: 48))
        view.keyDown(with: try key("\t", code: 48))
        #expect(view.highlightedWindow?.window == back)

        let initialPointer = try #require(controller.debugPointer)
        controller.overlayView(view, didPressAt: initialPointer)
        controller.overlayView(view, didReleaseWith: [])
        #expect(controller.allInOneSetup?.area == back.frame)
    }

    @Test func autoAndAreaOnlyStayInSyncAcrossDisplays() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let left = try #require(controller.overlayView(for: Self.displayA.id))
        let right = try #require(controller.overlayView(for: Self.displayB.id))
        let point = CGPoint(x: 100_200, y: 300)
        let window = WindowTarget(id: 71, frame: CGRect(x: 100_150, y: 220, width: 250, height: 180), ownerName: "App", title: nil)
        controller.injectHoverWindows([window])

        controller.overlayView(left, didMovePointerTo: point)
        #expect(left.debugToolbarChoices == [.auto, .window])
        #expect(right.debugToolbarChoices == [.auto, .window])
        controller.overlayView(right, didMovePointerTo: CGPoint(x: 101_100, y: 450))
        #expect(left.debugToolbarChoices == [.auto])
        #expect(right.debugToolbarChoices == [.auto])
        controller.overlayView(left, didMovePointerTo: point)

        left.keyDown(with: try key(" ", code: 49))
        left.keyDown(with: try key(" ", code: 49, repeating: true))
        #expect(left.mode == .area)
        #expect(right.mode == .area)
        #expect(left.debugAreaOnly)
        #expect(right.debugAreaOnly)
        #expect(left.debugToolbarChoices == [.area])
        #expect(right.debugToolbarChoices == [.area])
        #expect(left.accessibilityHelp()?.contains("Press Space or click Auto") == true)
        controller.overlayView(left, didPressAt: point)
        controller.overlayView(left, didReleaseWith: [])
        #expect(controller.allInOneSetup == nil)

        left.keyDown(with: try key(" ", code: 49))
        #expect(!left.debugAreaOnly)
        #expect(!right.debugAreaOnly)
        #expect(left.debugToolbarChoices == [.auto, .window])
    }

    @Test func automaticWindowIntentLocksToAreaAndNeverReturnsWithinTheSameDrag() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let left = try #require(controller.overlayView(for: Self.displayA.id))
        let right = try #require(controller.overlayView(for: Self.displayB.id))
        let point = CGPoint(x: 100_200, y: 300)
        let window = WindowTarget(id: 71, frame: CGRect(x: 100_150, y: 220, width: 250, height: 180), ownerName: "App", title: nil)
        controller.injectHoverWindows([window])

        controller.overlayView(left, didMovePointerTo: point)
        controller.overlayView(left, didPressAt: point)
        controller.overlayView(left, didReleaseWith: [.shift])
        controller.overlayView(left, didPressAt: point)
        controller.overlayView(left, didDragTo: CGPoint(x: 100_320, y: 260), modifiers: [])
        #expect(left.debugToolbarChoices == [.auto] && right.debugToolbarChoices == [.auto])
        controller.overlayView(left, didDragTo: point, modifiers: [])
        #expect(left.selectedWindows.isEmpty && right.selectedWindows.isEmpty)
        #expect(left.debugToolbarChoices == [.auto] && right.debugToolbarChoices == [.auto])
        controller.overlayView(left, didReleaseWith: [])
        #expect(controller.allInOneSetup == nil)
        #expect(left.debugToolbarChoices == [.auto, .window])
    }

    @Test func areaShortcutClearsPurposeAndAutoButtonRestoresAutomaticSelection() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([])
        let a = try key("a", code: 0)
        view.keyDown(with: a)
        view.keyDown(with: try key("o", code: 31))
        #expect(view.debugToolbarChoices == [.area, .text])
        view.keyDown(with: a)
        view.keyDown(with: a)
        #expect(view.debugToolbarChoices == [.area])

        let o = try key("o", code: 31)
        view.keyDown(with: o)
        view.debugClickToolbar(.auto)
        #expect(view.debugToolbarChoices == [.auto, .text])
        view.keyDown(with: try key(" ", code: 49))
        #expect(view.debugToolbarChoices == [.area, .text])
        view.debugClickToolbar(.area)
        #expect(view.debugToolbarChoices == [.area])
    }

    @Test func spaceStillSwitchesBetweenAreaAndWindowOutsideAllInOne() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let space = try key(" ", code: 49)
        view.keyDown(with: space)
        #expect(view.mode == .window && view.debugToolbarChoices == [.window])
        view.keyDown(with: space)
        #expect(view.mode == .area && view.debugToolbarChoices == [.area])
    }

    @Test func holdingSpaceMovesAnAllInOneDragAndReleasingSpaceResumesResizing() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([])
        controller.overlayView(view, didPressAt: CGPoint(x: 100_200, y: 200))
        controller.overlayView(view, didDragTo: CGPoint(x: 100_300, y: 280), modifiers: [])
        view.keyDown(with: try key(" ", code: 49))
        controller.overlayView(view, didDragTo: CGPoint(x: 100_340, y: 300), modifiers: [])
        view.keyUp(with: try key(" ", code: 49, type: .keyUp))
        controller.overlayView(view, didDragTo: CGPoint(x: 100_360, y: 320), modifiers: [])
        controller.overlayView(view, didReleaseWith: [])
        #expect(!view.debugAreaOnly)
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.area == CGRect(x: 100_240, y: 220, width: 120, height: 100))
    }

    @Test(arguments: [false, true])
    func windowShortcutAndChipOpenTheRecordingChooser(clicksChip: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        view.keyDown(with: try key("r", code: 15))
        #expect(view.debugToolbarChoices.contains(.record))
        if clicksChip {
            view.debugClickToolbar(.window)
        } else {
            view.keyDown(with: try key("w", code: 13))
        }
        let picker = try #require(controller.activeWindowPicker)
        let back = try #require(picker.onBack)
        back()
        let restored = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(restored.debugToolbarChoices.contains(.record))
    }

    @Test(arguments: [false, true])
    func leavingWindowPickerRestoresTheLockedAreaPolicy(selectsOnScreen: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let left = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(left, didChooseMode: .screenshot(nil))
        controller.overlayViewDidRequestWindowPicker(left)
        let picker = try #require(controller.activeWindowPicker)
        if selectsOnScreen {
            let selectOnScreen = try #require(picker.onSelectOnScreen)
            selectOnScreen()
            let refreshed = try #require(controller.overlayView(for: Self.displayA.id))
            #expect(refreshed.mode == .window)
            controller.overlayView(refreshed, didPressSpace: false)
        } else {
            let back = try #require(picker.onBack)
            back()
        }
        #expect(controller.activeWindowPicker == nil)
        let restored = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(restored.mode == .area && restored.debugAreaOnly)
    }

    @Test func anOffPointerKeyboardHighlightCanBeConfirmedByReturnButNotAnEmptyClick() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let empty = CGPoint(x: 100_500, y: 450)
        let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        controller.injectHoverWindows([WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)])
        controller.overlayView(view, didMovePointerTo: empty)
        #expect(controller.overlayView(view, cycleAutomaticWindowBackward: false))
        controller.overlayView(view, didPressAt: empty)
        controller.overlayView(view, didReleaseWith: [])
        #expect(controller.allInOneSetup == nil)
        #expect(controller.overlayView(view, cycleAutomaticWindowBackward: false))
        let enter = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))
        view.keyDown(with: enter)
        #expect(controller.allInOneSetup?.area == frame)
    }

}
#endif
