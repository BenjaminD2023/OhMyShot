import AppKit
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayKeyboardFramingTests {
    private func display(_ id: CGDirectDisplayID = 101, at x: CGFloat = 100_000) -> DisplayInfo {
        DisplayInfo(id: id, name: "Fixture", frame: CGRect(x: x, y: -100, width: 800, height: 600),
                    pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1)
    }

    private func controller(on displays: [DisplayInfo]) throws -> OverlayController {
        let controller = OverlayController(layoutProvider: { DisplayLayout(displays: displays) }, capturer: ScreenCapturer(content: ShareableContentCache()))
        controller.presentsPanels = false
        let context = try #require(CGContext(data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.94, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        context.setFillColor(CGColor(srgbRed: 0.36, green: 0.48, blue: 0.65, alpha: 1))
        context.fill(CGRect(x: 600, y: 450, width: 260, height: 140))
        let image = try #require(context.makeImage())
        controller.injectedFrames = Dictionary(uniqueKeysWithValues: displays.map { ($0.id, CapturedFrame(image: image, hdrImage: nil, displayID: $0.id, frame: $0.frame)) })
        return controller
    }

    private func key(_ code: UInt16, _ character: String = "", _ modifiers: NSEvent.ModifierFlags = [],
                     type: NSEvent.EventType = .keyDown, repeating: Bool = false) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                                      characters: character, charactersIgnoringModifiers: character, isARepeat: repeating, keyCode: code))
    }

    @Test(arguments: [OverlayController.Purpose.text, .scroll, .screenshot])
    func arrowsPlaceBothCornersAndReturnTakesTheRegion(purpose: OverlayController.Purpose) throws {
        let display = display()
        let controller = try controller(on: [display])
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        controller.begin(purpose: purpose, options: .init(allInOne: purpose == .screenshot ? .init() : nil)) { result = $0 }
        let view = try #require(controller.overlayView(for: display.id))
        let start = CGPoint(x: display.frame.midX, y: display.frame.midY)
        controller.overlayView(view, didMovePointerTo: start)
        try showFramingHelp(in: view, purpose: purpose)
        try anchorFirstCorner(in: view)
        try #require(view.isDraggingSelection && result == nil)
        view.flagsChanged(with: try key(56, "", .shift, type: .flagsChanged))
        view.keyDown(with: try key(123, "", .shift))
        view.keyDown(with: try key(125, "", .shift))
        if purpose != .text {
            view.keyDown(with: try key(36, "\r"))
            #expect(result == nil)
            expectMinimumSizeHint(in: view, controller: controller)
        }
        try shiftArrow(123, times: 4, in: view)
        try shiftArrow(125, times: 3, in: view)
        view.flagsChanged(with: try key(56, type: .flagsChanged))
        view.keyDown(with: try key(124))
        view.keyDown(with: try key(125))
        #expect(view.accessibilityValue() as? String == "49 by 41 pixels")
        view.keyDown(with: try key(76, "\u{3}", purpose == .text ? .option : []))
        let expected = CGRect(x: start.x + 5 - 24.5, y: start.y - 20.5, width: 24.5, height: 20.5)
        try expectConfirmedRegion(expected, on: display, for: purpose, controller: controller, result: { result })
    }

    private func expectConfirmedRegion(_ expected: CGRect, on display: DisplayInfo, for purpose: OverlayController.Purpose,
                                       controller: OverlayController, result: () -> OverlayController.Outcome?) throws {
        switch purpose {
        case .text:
            guard case .region(let rect, let target, let flags, _) = result() else { Issue.record("Expected OCR region"); return }
            #expect(rect == expected)
            #expect(target.id == display.id)
            #expect(flags == .option)
        case .scroll:
            let setup = try #require(controller.scrollingSetup)
            #expect(setup.area == expected && result() == nil)
            setup.keyDown(with: try key(36, "\r"))
            #expect(result()?.takenArea == expected)
        default:
            let setup = try #require(controller.allInOneSetup)
            #expect(setup.area == expected && result() == nil)
            setup.keyDown(with: try key(36, "\r"))
            #expect(result()?.takenArea == expected)
        }
    }

    private func showFramingHelp(in view: OverlayView, purpose: OverlayController.Purpose) throws {
        if purpose == .screenshot {
            #expect(!view.keyHelp.contains("Shift-Return"))
            view.keyDown(with: try key(0, "a"))
        }
        view.keyDown(with: try key(44, "?", .shift))
        #expect(view.showsKeys && view.debugKeys.contains("Shift-Return"))
        #expect(view.accessibilityHelp()?.contains("Return to confirm") == true)
        view.keyDown(with: try key(124, "", .shift))
        #expect(!view.showsKeys && (view.accessibilityValue() as? String)?.contains("810, 600") == true)
    }

    private func anchorFirstCorner(in view: OverlayView) throws {
        view.keyDown(with: try key(36, "\r", .shift))
        try #require(view.isDraggingSelection)
        view.keyDown(with: try key(36, "\r", .shift, repeating: true))
        view.keyDown(with: try key(36, "\r"))
    }

    private func expectMinimumSizeHint(in view: OverlayView, controller: OverlayController) {
        #expect(controller.scrollingSetup == nil)
        #expect(controller.allInOneSetup == nil)
        #expect(view.debugSizeReading.contains("at least 32 pixels"))
        #expect(view.accessibilityValue() as? String == view.debugSizeReading)
    }

    private func shiftArrow(_ code: UInt16, times: Int, in view: OverlayView) throws {
        for _ in 0..<times { view.keyDown(with: try key(code, "", .shift)) }
    }

    @Test func textCanExtendOntoAnotherDisplayAndResetWithoutCapturing() throws {
        let left = display(), right = display(102, at: left.frame.maxX)
        let controller = try controller(on: [left, right])
        defer { controller.cancel() }
        var result: OverlayController.Outcome?
        controller.begin(purpose: .text) { result = $0 }
        let view = try #require(controller.overlayView(for: left.id))
        let other = try #require(controller.overlayView(for: right.id))
        let anchor = CGPoint(x: left.frame.maxX - 1, y: left.frame.midY)
        controller.overlayView(view, didMovePointerTo: anchor)
        view.keyDown(with: try key(36, "\r", .shift))
        view.keyDown(with: try key(124, "", .shift))
        view.keyDown(with: try key(126))
        #expect(view.isDraggingSelection && other.isDraggingSelection)
        #expect(other.currentPointer == CGPoint(x: 4, y: 300.5))
        #expect(other.accessibilityValue() as? String == "10 by 1 pixels")
        view.keyDown(with: try key(51))
        #expect(!view.isDraggingSelection && !other.isDraggingSelection && result == nil)
        try #require(controller.keyDisplayID == right.id)
        other.keyDown(with: try key(36, "\r", .shift))
        other.keyDown(with: try key(123, "", .shift))
        other.keyDown(with: try key(125))
        other.keyDown(with: try key(36, "\r"))
        guard case .region(let rect, let main, _, _) = result else { Issue.record("Expected a region across the displays"); return }
        #expect(rect == CGRect(origin: anchor, size: CGSize(width: 5, height: 0.5)) && main.id == right.id)
    }

    @Test func measureConfirmsTheBoxBeforeCopyingItAndShowsItsKeys() async throws {
        let display = display()
        let controller = try controller(on: [display])
        defer { controller.cancel() }
        controller.measureUnit = .pixels
        var copies: [String] = []
        controller.onCopyMeasurement = { value, _, _ in copies.append(value) }
        controller.begin(purpose: .measure) { _ in }
        let view = try #require(controller.overlayView(for: display.id))
        for _ in 0..<200 where view.frame() == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(view.frame() != nil)
        controller.overlayView(view, didMovePointerTo: CGPoint(x: display.frame.minX + 285, y: display.frame.minY + 305))
        view.keyDown(with: try key(36, "\r", .shift))
        view.keyDown(with: try key(124, "", .shift))
        view.keyDown(with: try key(36, "\r"))
        #expect(view.isDraggingMeasureBox)
        #expect(copies.isEmpty)
        view.keyDown(with: try key(53))
        #expect(!view.isDraggingMeasureBox)
        #expect(controller.isActive)
        view.keyDown(with: try key(36, "\r", .shift))
        try shiftArrow(124, times: 30, in: view)
        try shiftArrow(125, times: 20, in: view)
        try expectMeasurementHelp(in: view)
        try snapshotIfRequested(view)
        view.keyDown(with: try key(36, "\r", .option))
        #expect(!view.isDraggingMeasureBox)
        #expect(copies.isEmpty)
        #expect(controller.isActive)
        view.keyDown(with: try key(36, "\r", repeating: true))
        #expect(copies.isEmpty)
        #expect(controller.isActive)
        view.keyDown(with: try key(36, "\r"))
        #expect(copies == ["300 × 200 px"])
        #expect(!controller.isActive)
    }

    private func expectMeasurementHelp(in view: OverlayView) throws {
        view.keyDown(with: try key(44, "?", .shift))
        #expect(view.showsKeys && view.debugKeys.contains("Shift-Return") && view.debugKeys.contains("Return again"))
        #expect((view.accessibilityValue() as? String)?.contains("300 × 200 px") == true)
    }

    private func snapshotIfRequested(_ view: OverlayView) throws {
        guard let path = ProcessInfo.processInfo.environment["OMS_KEYBOARD_FRAMING_SNAPSHOT"] else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }
}
#endif
