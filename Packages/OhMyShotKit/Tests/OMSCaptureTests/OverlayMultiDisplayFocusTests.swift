import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayMultiDisplayFocusTests: OverlayControllerTestSupport {
    /// `F-02`: Moving the pointer across displays migrates keyboard focus so display-scoped keys operate
    /// on the pointer's display, while drags and hosted setup views keep focus locked.
    @Test func movingPointerAcrossDisplaysMigratesKeyboardFocusAndRoutesKeys() async throws {
        let controller = try makeController()
        defer { controller.cancel() }

        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init())) { outcomes.append($0) }

        // Wait briefly for injected frames to load onto both displays.
        for _ in 0..<50 where !controller.hasFrames {
            try await Task.sleep(for: .milliseconds(5))
        }

        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let viewB = try #require(controller.overlayView(for: Self.displayB.id))
        #expect(controller.keyDisplayID == Self.displayA.id)
        #expect(controller.firstResponder(on: Self.displayA.id) === viewA)

        // Move pointer onto Display B: focus migrates to Display B and Display A clears its stale pointer.
        let pointOnB = CGPoint(x: 101_100, y: 250)
        controller.overlayView(viewA, didMovePointerTo: pointOnB)
        #expect(controller.keyDisplayID == Self.displayB.id)
        #expect(controller.firstResponder(on: Self.displayB.id) === viewB)
        #expect(viewA.currentPointer == nil)
        #expect(viewB.currentPointer != nil)

        // While dragging on Display B, moving onto Display A does NOT steal key focus.
        controller.overlayView(viewB, didPressAt: pointOnB)
        controller.overlayView(viewB, didMovePointerTo: CGPoint(x: 100_300, y: 250))
        #expect(controller.keyDisplayID == Self.displayB.id)
        controller.overlayViewDidResetDrag(viewB)

        // Move back onto Display B and press F: captures Display B's whole screen, not Display A's.
        controller.overlayView(viewA, didMovePointerTo: pointOnB)
        #expect(controller.keyDisplayID == Self.displayB.id)
        let pressF = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))
        viewB.keyDown(with: pressF)

        if case .allInOne(.screenshot(nil), let rect, let display, _) = outcomes.first {
            #expect(display == Self.displayB)
            #expect(rect == Self.displayB.frame)
        } else {
            Issue.record("Expected fullscreen All-In-One capture on Display B, got \(String(describing: outcomes.first))")
        }
    }

    /// `F-02`: In window mode, moving the pointer onto another display clears stale `pointer` and non-spanning
    /// `hoveredWindow` on the old display, while keeping a spanning window highlighted without late-exit flicker.
    @Test func windowModeClearsNonSpanningHoverAndPreservesSpanningWindowAcrossDisplays() throws {
        let viewA = OverlayView(display: Self.displayA)
        let viewB = OverlayView(display: Self.displayB)
        let onlyOnA = WindowTarget(id: 10, frame: CGRect(x: 100_100, y: 100, width: 300, height: 250), ownerName: "AppA", title: "Left")
        let onlyOnB = WindowTarget(id: 20, frame: CGRect(x: 101_000, y: 100, width: 300, height: 250), ownerName: "AppB", title: "Right")
        let spanning = WindowTarget(id: 30, frame: CGRect(x: 100_650, y: 350, width: 300, height: 150), ownerName: "Span", title: "Across")
        let windows = [onlyOnA, onlyOnB, spanning]

        let pointOnA = CGPoint(x: 100_200, y: 200)
        viewA.reset(pointer: pointOnA, mode: .window, windows: windows, showsToolbar: false)
        viewB.reset(pointer: pointOnA, mode: .window, windows: windows, showsToolbar: false)
        #expect(viewA.hoveredWindow == onlyOnA && viewA.currentPointer != nil)
        #expect(viewB.hoveredWindow == nil && viewB.currentPointer == nil)

        // Move onto a window exclusively on Display B: Display A clears both pointer and hoveredWindow.
        let pointOnB = CGPoint(x: 101_100, y: 200)
        viewA.movePointer(to: pointOnB)
        viewB.movePointer(to: pointOnB)
        #expect(viewA.currentPointer == nil && viewA.hoveredWindow == nil)
        #expect(viewB.currentPointer != nil && viewB.hoveredWindow == onlyOnB)

        // Move onto the spanning window on Display B: Display A keeps the spanning highlight with nil pointer.
        let pointOnSpanInB = CGPoint(x: 100_850, y: 400)
        viewA.movePointer(to: pointOnSpanInB)
        viewB.movePointer(to: pointOnSpanInB)
        #expect(viewA.currentPointer == nil && viewA.hoveredWindow == spanning)
        #expect(viewB.currentPointer != nil && viewB.hoveredWindow == spanning)

        // A late mouseExited on Display A after the pointer already moved onto Display B must not wipe the spanning hover.
        let exitEvent = try #require(NSEvent.enterExitEvent(
            with: .mouseExited, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        viewA.mouseExited(with: exitEvent)
        #expect(viewA.hoveredWindow == spanning)
    }

    /// `F-02`: When a hosted setup view is open on Display A, pointer movement onto Display B does not steal focus.
    @Test func hostedSetupViewKeepsFocusWhenPointerMovesToAnotherDisplay() throws {
        let controller = try makeController()
        defer { controller.cancel() }

        let initialArea = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init()), choosing: initialArea) { _ in }

        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let setup = try #require(controller.allInOneSetup)
        #expect(controller.keyDisplayID == Self.displayA.id)
        #expect(controller.firstResponder(on: Self.displayA.id) === setup)

        controller.overlayView(viewA, didMovePointerTo: CGPoint(x: 101_100, y: 250))
        #expect(controller.keyDisplayID == Self.displayA.id)
        #expect(controller.firstResponder(on: Self.displayA.id) === setup)
    }

    /// `U-03`: Picking an Accessibility element of a window in All-In-One mode routes into All-In-One's
    /// area setup bar instead of skipping the bar and capturing immediately.
    @Test func pickedElementInAllInOneRoutesIntoAreaSetupBar() throws {
        let controller = try makeController()
        defer { controller.cancel() }

        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init())) { outcomes.append($0) }

        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let elementFrame = CGRect(x: 100_120, y: 140, width: 240, height: 180)
        controller.overlayView(viewA, didSelectElement: elementFrame, modifiers: [])

        #expect(controller.isActive && outcomes.isEmpty)
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.area == elementFrame)
    }

    /// `U-03`: Clicking "Select on Screen" in the modal Window Picker seamlessly transitions to direct
    /// on-screen window hover/click mode across all displays.
    @Test func windowPickerSelectOnScreenTransitionsToDirectWindowMode() throws {
        let controller = try makeController()
        defer { controller.cancel() }

        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(mode: .windowPicker, purpose: .screenshot) { outcomes.append($0) }

        let picker = try #require(controller.activeWindowPicker)
        let switchAction = try #require(picker.onSelectOnScreen)
        switchAction()

        #expect(controller.isActive && outcomes.isEmpty)
        #expect(controller.activeWindowPicker == nil)
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let viewB = try #require(controller.overlayView(for: Self.displayB.id))
        #expect(viewA.mode == .window && viewB.mode == .window)
    }

    /// `F-03`: Shift-clicking windows on Display A and Display B combines both in a shared multi-window
    /// selection with consistent order badges ("1" on Display A, "2" on Display B).
    @Test func shiftClickingWindowsAcrossDisplaysCombinesBoth() throws {
        let controller = try makeController()
        defer { controller.cancel() }

        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot) { outcomes.append($0) }

        let winA = WindowTarget(id: 11, frame: CGRect(x: 100_100, y: 100, width: 300, height: 240), ownerName: "AppA", title: "Left")
        let winB = WindowTarget(id: 22, frame: CGRect(x: 100_950, y: 120, width: 300, height: 240), ownerName: "AppB", title: "Right")
        controller.injectHoverWindows([winA, winB])
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let viewB = try #require(controller.overlayView(for: Self.displayB.id))
        viewA.switchMode(to: .window, windows: [winA, winB])
        viewB.switchMode(to: .window, windows: [winA, winB])

        // Hover and Shift-click Window A on Display A.
        controller.overlayView(viewA, didMovePointerTo: CGPoint(x: 100_200, y: 200))
        #expect(viewA.hoveredWindow == winA)
        let shiftClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: CGPoint(x: 200, y: 200), modifierFlags: .shift, timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        viewA.mouseUp(with: shiftClick)
        expectSelectedWindows(
            .init(windows: [winA], badgesOnA: ["1"], badgesOnB: []), viewA: viewA, viewB: viewB
        )

        // Move onto Display B and Shift-click Window B.
        controller.overlayView(viewA, didMovePointerTo: CGPoint(x: 101_050, y: 200))
        #expect(viewB.hoveredWindow == winB)
        viewB.mouseUp(with: shiftClick)
        expectSelectedWindows(
            .init(windows: [winA, winB], badgesOnA: ["1"], badgesOnB: ["2"]), viewA: viewA, viewB: viewB
        )

        controller.injectHoverWindows([winA, winB])
        #expect(controller.orderedForComposition([winA, winB]) == [winB, winA])

        // Confirm with an unshifted click on Display B -> ends with both windows.
        let confirmClick = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: CGPoint(x: 250, y: 200), modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        viewB.mouseUp(with: confirmClick)
        #expect(!controller.isActive)
        #expect(outcomes.count == 1)
        expectWindowOutcome(outcomes, targets: [winA, winB])
    }

    private struct ExpectedWindowSelection {
        let windows: [WindowTarget]
        let badgesOnA: [String]
        let badgesOnB: [String]
    }

    private func expectSelectedWindows(
        _ expected: ExpectedWindowSelection, viewA: OverlayView, viewB: OverlayView
    ) {
        #expect(viewA.selectedWindows == expected.windows)
        #expect(viewB.selectedWindows == expected.windows)
        #expect(viewA.debugSelectedWindowBadges == expected.badgesOnA)
        #expect(viewB.debugSelectedWindowBadges == expected.badgesOnB)
    }

    private func expectWindowOutcome(_ outcomes: [OverlayController.Outcome], targets: [WindowTarget]) {
        guard let outcome = outcomes.first, case .windows(let selected, _) = outcome else {
            Issue.record("Expected .windows(\(targets)), got \(String(describing: outcomes.first))")
            return
        }
        #expect(selected == targets)
    }

}
#endif
