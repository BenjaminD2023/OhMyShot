import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

#if DEBUG
@MainActor
struct OverlayAllInOneSnapshotSetupTests: OverlayControllerTestSupport {
    @Test func dismissedPopupTextUsesOnlyItsIsolatedPregrab() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        var popup = WindowTarget(
            id: 71, frame: CGRect(x: 100_150, y: 220, width: 250, height: 180), ownerName: "Menu", title: nil
        )
        popup.isPopupMenu = true
        popup.isFocusSensitive = true
        let displayPixels = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        let pixels = try #require(displayPixels.cropped(to: popup.frame))
        let snapshot = WindowSnapshot(
            sessionID: UUID(), target: popup, frame: pixels, pictureFrame: popup.frame,
            pixelsPerPoint: 2, capturedAt: Date()
        )
        controller.injectPregrabbedWindow(snapshot)

        controller.endAllInOne(.text, popup.frame, on: Self.displayA, targets: [popup])

        guard case .allInOneWindows(.text, let targets, _, _, let isolated) = outcome else {
            Issue.record("Expected text capture from the isolated popup snapshot")
            return
        }
        guard let isolated else { Issue.record("Expected isolated popup pixels"); return }
        #expect(targets == [popup])
        #expect(isolated.frame == popup.frame)
        #expect(samplePixel(isolated.image, x: isolated.image.width / 2, y: isolated.image.height / 2) == [0, 0, 255, 255])
    }

    @Test func focusSensitiveTextUsesReadySetupSnapshotWithoutStartupPregrab() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        var target = WindowTarget(id: 73, frame: frame, ownerName: "Utility", title: nil)
        target.isFocusSensitive = true
        let nativePixels = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1).cropped(to: frame))
        var captures = 0
        controller.injectWindowSnapshots { sessionID, selected in
            captures += 1
            return WindowSnapshot(
                sessionID: sessionID, target: selected, frame: nativePixels, pictureFrame: frame,
                pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([target])
        #expect(controller.pregrabbedWindow(for: target) == nil)
        controller.overlayView(view, didSelectWindows: [target], modifiers: [])

        let setup = try #require(controller.allInOneSetup)
        let loading = setup.accessibilityValue() as? String
        for _ in 0..<200 where setup.accessibilityValue() as? String == loading {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(setup.accessibilityValue() as? String != loading)
        #expect(controller.pregrabbedWindow(for: target) == nil)

        controller.endAllInOne(.text, setup.area, on: setup.display)
        guard case .allInOneWindows(.text, let targets, _, _, let pixels) = outcome else {
            Issue.record("Expected Text from the ready native setup snapshot")
            return
        }
        #expect(targets.map(\.id) == [target.id])
        let composite = try #require(pixels)
        #expect(composite.frame == frame)
        #expect(samplePixel(composite.image, x: composite.image.width / 2, y: composite.image.height / 2) == [0, 0, 255, 255])
        #expect(captures == 1)
    }

    @Test func setupRehostsAfterAConfirmedWindowMovesDisplays() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.presentsPanels = true
        controller.injectedDisplayCapture = { display in
            try Self.solidFrame(on: display, red: 0, green: 0, blue: 0)
        }
        let sourceFrame = CGRect(x: 100_200, y: 220, width: 250, height: 180)
        let movedFrame = sourceFrame.offsetBy(dx: 900, dy: 0)
        let target = WindowTarget(id: 71, frame: sourceFrame, ownerName: "App", title: nil)
        let image = try Self.solidFrame(on: Self.displayB, red: 0, green: 0, blue: 1).image
        controller.injectWindowSnapshots { sessionID, selected in
            var confirmed = WindowTarget(
                id: selected.id, frame: movedFrame, ownerName: selected.ownerName,
                title: selected.title, pid: selected.pid
            )
            confirmed.isPopupMenu = selected.isPopupMenu
            confirmed.isFocusSensitive = selected.isFocusSensitive
            let pixels = CapturedFrame(image: image, hdrImage: nil, displayID: Self.displayB.id, frame: movedFrame)
            return WindowSnapshot(
                sessionID: sessionID, target: confirmed, frame: pixels, pictureFrame: movedFrame,
                pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        controller.begin(options: .init(allInOne: .init())) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([target])
        controller.overlayView(view, didSelectWindows: [target], modifiers: [])

        try await waitUntil(200, interval: .milliseconds(2)) {
            controller.allInOneSetup?.display.id == Self.displayB.id
        }
        #expect(controller.overlayView(for: Self.displayB.id)?.frame()?.frame == Self.displayB.frame)
        #expect(controller.overlayView(for: Self.displayB.id)?.window?.isVisible == true)
        #expect(controller.debugPanel(for: Self.displayB.id)?.ignoresMouseEvents == false)
        #expect(controller.allInOneSetup?.area == movedFrame)
    }

    @Test func setupRehostsBySelectedPixelsInsteadOfUnselectedMiddleDisplay() async throws {
        let middle = DisplayInfo(
            id: 102, name: "Middle", frame: CGRect(x: 100_800, y: 0, width: 1_600, height: 600),
            pixelSize: CGSize(width: 3_200, height: 1_200), backingScale: 2, maximumPotentialEDR: 1
        )
        let right = DisplayInfo(
            id: 103, name: "Right", frame: CGRect(x: 102_400, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1_600, height: 1_200), backingScale: 2, maximumPotentialEDR: 1
        )
        let displays = [Self.displayA, middle, right]
        let layout = DisplayLayout(displays: displays)
        let controller = OverlayController(
            layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache())
        )
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.presentsPanels = true
        controller.injectedFrames = [
            Self.displayA.id: try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0),
            middle.id: try Self.solidFrame(on: middle, red: 0, green: 1, blue: 0),
            right.id: try Self.solidFrame(on: right, red: 0, green: 0, blue: 1),
        ]
        controller.injectedDisplayCapture = { display in
            try Self.solidFrame(on: display, red: 0, green: 0, blue: 0)
        }

        let leftFrame = CGRect(x: 100_100, y: 100, width: 100, height: 100)
        let rightFrame = CGRect(x: 102_900, y: 120, width: 200, height: 150)
        let left = WindowTarget(id: 81, frame: leftFrame, ownerName: "Left", title: nil)
        let selectedRight = WindowTarget(id: 82, frame: rightFrame, ownerName: "Right", title: nil)
        let leftPixels = try #require(Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0).cropped(to: leftFrame))
        let rightPixels = try #require(Self.solidFrame(on: right, red: 0, green: 0, blue: 1).cropped(to: rightFrame))
        controller.injectWindowSnapshots { sessionID, target in
            let frame = target.id == left.id ? leftFrame : rightFrame
            let pixels = target.id == left.id ? leftPixels : rightPixels
            return WindowSnapshot(
                sessionID: sessionID, target: target, frame: pixels, pictureFrame: frame,
                pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        controller.begin(options: .init(allInOne: .init())) { _ in }

        let union = leftFrame.union(rightFrame)
        #expect(controller.startAllInOneSetup(on: middle, area: union, targets: [left, selectedRight]))
        let initialSetup = try #require(controller.allInOneSetup)
        #expect(initialSetup.display.id == middle.id)
        try await waitUntil(200, interval: .milliseconds(2)) {
            controller.allInOneSetup?.display.id == right.id
        }

        #expect(controller.allInOneSetup?.display.id == right.id)
        #expect(controller.allInOneSetup?.display.id != middle.id)
    }

    @Test func mixedPopupTextLoadsOrdinarySnapshotsAndKeepsSelectionOrder() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        let normalFrame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        let normal = WindowTarget(id: 72, frame: normalFrame, ownerName: "App", title: nil)
        let ordinaryPixels = try #require(Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0).cropped(to: normalFrame))
        controller.injectWindowSnapshots { sessionID, target in
            WindowSnapshot(
                sessionID: sessionID, target: target, frame: ordinaryPixels, pictureFrame: normalFrame,
                pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        var popup = WindowTarget(id: 71, frame: normalFrame.offsetBy(dx: 30, dy: 0), ownerName: "Menu", title: nil)
        popup.isPopupMenu = true
        popup.isFocusSensitive = true
        let popupPixels = try #require(Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1).cropped(to: popup.frame))
        controller.injectPregrabbedWindow(WindowSnapshot(
            sessionID: UUID(), target: popup, frame: popupPixels, pictureFrame: popup.frame,
            pixelsPerPoint: 2, capturedAt: Date()
        ))

        controller.endAllInOne(.text, normalFrame, on: Self.displayA, targets: [normal, popup])

        try await waitUntil(200, interval: .milliseconds(2)) { outcome != nil }
        guard case .allInOneWindows(.text, let targets, _, _, let pixels) = outcome else {
            Issue.record("Expected text capture from ordinary and isolated popup snapshots")
            return
        }
        #expect(targets.map(\.id) == [normal.id, popup.id])
        let composite = try #require(pixels)
        let scale = CGFloat(composite.image.width) / composite.frame.width
        let y = composite.image.height / 2
        let normalOnlyX = Int((normalFrame.minX + 10 - composite.frame.minX) * scale)
        let overlapX = Int((normalFrame.maxX - 10 - composite.frame.minX) * scale)
        #expect(samplePixel(composite.image, x: normalOnlyX, y: y) == [255, 0, 0, 255])
        #expect(samplePixel(composite.image, x: overlapX, y: y) == [0, 0, 255, 255])
    }

    @Test func confirmedSetupGeometryPreservesSelectionOrderForTextAttribution() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        let firstFrame = CGRect(x: 100_150, y: 220, width: 180, height: 120)
        let secondFrame = CGRect(x: 100_450, y: 250, width: 180, height: 120)
        let first = WindowTarget(id: 71, frame: firstFrame, ownerName: "App A", title: nil)
        let second = WindowTarget(id: 72, frame: secondFrame, ownerName: "App B", title: nil)
        let confirmedFrames: [CGWindowID: CGRect] = [
            first.id: firstFrame.offsetBy(dx: 8, dy: 0), second.id: secondFrame.offsetBy(dx: -8, dy: 0)
        ]
        let pixels = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        controller.injectWindowSnapshots { sessionID, selected in
            let frame = confirmedFrames[selected.id] ?? selected.frame
            var target = WindowTarget(
                id: selected.id, frame: frame, ownerName: selected.ownerName,
                title: selected.title, pid: selected.pid
            )
            target.isPopupMenu = selected.isPopupMenu
            target.isFocusSensitive = selected.isFocusSensitive
            let image = try #require(pixels.cropped(to: frame))
            return WindowSnapshot(
                sessionID: sessionID, target: target, frame: image, pictureFrame: frame,
                pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([first, second])
        controller.overlayView(view, didSelectWindows: [first, second], modifiers: [])
        let confirmedArea = confirmedFrames.values.reduce(CGRect.null) { $0.union($1) }
        try await waitUntil(200, interval: .milliseconds(2)) {
            controller.allInOneSetup?.area == confirmedArea
        }

        controller.endAllInOne(.text, confirmedArea, on: Self.displayA)

        guard case .allInOneWindows(.text, let targets, _, _, _) = outcome else {
            Issue.record("Expected setup text capture")
            return
        }
        #expect(targets.map(\.id) == [first.id, second.id])
    }

    @Test func failedPopupTextRetriesSelectionAndAllowsExplicitArea() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        var snapshotErrors = 0
        controller.onWindowSnapshotError = { _ in snapshotErrors += 1 }
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didChooseMode: .text)
        var popup = WindowTarget(
            id: 71, frame: CGRect(x: 100_150, y: 220, width: 250, height: 180), ownerName: "Menu", title: nil
        )
        popup.isPopupMenu = true
        popup.isFocusSensitive = true

        controller.endAllInOne(.text, popup.frame, on: Self.displayA, targets: [popup])

        #expect(controller.isActive)
        #expect(snapshotErrors == 1)
        #expect(outcome == nil)
        #expect(controller.allInOneCaptureWindows.map(\.id) == [popup.id])

        let area = CGRect(x: 100_400, y: 300, width: 120, height: 80)
        controller.endAllInOne(.text, area, on: Self.displayA)
        #expect(controller.isActive)
        #expect(snapshotErrors == 2)
        #expect(controller.allInOneCaptureWindows.map(\.id) == [popup.id])
        #expect(outcome == nil)

        controller.selectAllInOne(area, on: Self.displayA, targets: [], scrollingWindowID: nil)
        #expect(!controller.isActive)
        #expect(controller.allInOneCaptureWindows.isEmpty)
        #expect(snapshotErrors == 2)
        #expect(outcome != nil)
    }

}

@MainActor
struct OverlayAllInOneWindowSelectionTests: OverlayControllerTestSupport {
    @Test(arguments: [false, true])
    func automaticWindowSetupPassesAnExplicitTargetAndEditsConvertItToRegion(adjustsArea: Bool) throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let point = CGPoint(x: 100_200, y: 300)
        let frame = CGRect(x: 100_150, y: 220, width: 250, height: 180)
        let front = WindowTarget(id: 71, frame: frame, ownerName: "Front", title: nil)
        let back = WindowTarget(id: 72, frame: frame, ownerName: "Back", title: nil)
        controller.injectHoverWindows([front, back])
        controller.overlayView(view, didMovePointerTo: point)
        #expect(controller.overlayView(view, cycleAutomaticWindowBackward: false))

        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: [])
        let setup = try #require(controller.allInOneSetup)
        #expect(setup.area == frame)
        #expect(setup.setArea(AreaFrame.local(frame, on: Self.displayA)))
        if adjustsArea {
            _ = setup.debugAct("right")
            _ = setup.debugAct("left")
            #expect(setup.area == frame)
        }
        _ = setup.debugAct("return")

        switch outcome {
        case .allInOneWindows(_, let targets, let area, _, _) where !adjustsArea:
            #expect(targets == [back])
            #expect(area == frame)
        case .allInOne(_, let area, _, _) where adjustsArea:
            #expect(area == frame)
        default:
            Issue.record("Unexpected capture target")
        }
    }

    @Test(arguments: ["return", "o"])
    func liveWindowSelectionTakesFreshPixelsAndConfirmationKeepsThem(_ action: String) async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        func windowImage(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
            let context = CGContext(
                data: nil, width: 596, height: 456, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 596, height: 456))
            context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
            context.fill(CGRect(x: 48, y: 48, width: 500, height: 360))
            return context.makeImage()!
        }
        let hover = windowImage(red: 1, green: 0, blue: 0)
        let preview = windowImage(red: 0, green: 0, blue: 1)
        let later = windowImage(red: 0, green: 1, blue: 0)
        final class Source {
            var image: CGImage
            var captureCount = 0
            init(image: CGImage) { self.image = image }
        }
        let source = Source(image: hover)
        controller.injectWindowSnapshots { sessionID, target in
            source.captureCount += 1
            let windowPixels = CapturedFrame(image: source.image, hdrImage: nil, displayID: Self.displayA.id, frame: target.frame)
            return WindowSnapshot(
                sessionID: sessionID, target: target, frame: windowPixels,
                pictureFrame: target.frame.insetBy(dx: -24, dy: -24), pixelsPerPoint: 2, capturedAt: Date()
            )
        }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        let point = CGPoint(x: 100_720, y: 300)
        let frame = CGRect(x: 100_700, y: 220, width: 250, height: 180)
        let target = WindowTarget(id: 71, frame: frame, ownerName: "App", title: nil)
        controller.injectHoverWindows([target])
        controller.overlayView(view, didMovePointerTo: point)
        try await waitUntil(200, interval: .milliseconds(2)) { source.captureCount != 0 }
        #expect(source.captureCount == 1)

        source.image = preview
        controller.overlayView(view, didPressAt: point)
        controller.overlayView(view, didReleaseWith: [])
        let setup = try #require(controller.allInOneSetup)
        try await waitUntil(100, interval: .milliseconds(2)) { source.captureCount >= 2 }
        source.image = later
        _ = setup.debugAct(action)
        try await waitUntil(100, interval: .milliseconds(2)) { outcome != nil }
        #expect(source.captureCount == 2)
        #expect(setup.barSummary.hasPrefix("596 × 456"))
        let previewFrame = CapturedFrame(image: preview, hdrImage: nil, displayID: Self.displayA.id, frame: frame)
        assertLiveWindowOutcome(outcome, action: action, target: target, frame: frame, preview: previewFrame)
    }

    private func assertLiveWindowOutcome(
        _ outcome: OverlayController.Outcome?, action: String, target: WindowTarget, frame: CGRect, preview: CapturedFrame
    ) {
        let expectedArea = frame.intersection(Self.displayA.frame)
        switch outcome {
        case .allInOneWindowSnapshots(let snapshots, _, let area, _, let attribution, _) where action == "return":
            #expect(snapshots.count == 1 && snapshots.first?.frame.image === preview.image)
            #expect(snapshots.first?.pictureFrame == frame.insetBy(dx: -24, dy: -24))
            #expect(area == expectedArea)
            #expect(snapshots.first?.frame.frame == frame)
            #expect(attribution == target)
        case .allInOneWindows(.text, let targets, let area, _, let pixels) where action == "o":
            guard let pixels else { Issue.record("Expected composed text pixels"); return }
            #expect(area == expectedArea)
            #expect(pixels.frame == frame)
            #expect(pixels.image.width == Int(frame.width * 2))
            #expect(pixels.image.height == Int(frame.height * 2))
            #expect(samplePixel(pixels.image, x: pixels.image.width / 2, y: pixels.image.height / 2)
                    == samplePixel(preview.image, x: pixels.image.width / 2 + 48, y: pixels.image.height / 2 + 48))
            #expect(targets == [target])
        default:
            Issue.record("Expected the selected window pixels for \(action)")
        }
    }

    @Test func windowChooserExportsTheCursorPreviewItDisplayed() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let cursor = try Self.solidFrame(on: Self.displayA, red: 0, green: 0, blue: 1)
        let target = WindowTarget(id: 71, frame: Self.displayA.frame, ownerName: "App", title: "Window", pid: 123)
        var refreshes: [Bool] = []
        controller.injectWindowSnapshotChoices { refreshing in
            refreshes.append(refreshing)
            return [.init(target: target, processID: 123, isOnScreen: true)]
        }
        controller.injectWindowSnapshots { _, _ in
            Issue.record("The chooser requested a cursorless preview")
            throw CaptureError.emptyResult
        }
        var cursorCaptures = 0
        controller.injectWindowSnapshots(includesCursor: true) { sessionID, target in
            cursorCaptures += 1
            return WindowSnapshot(sessionID: sessionID, target: target, frame: cursor, pictureFrame: target.frame,
                                  pixelsPerPoint: 2, capturedAt: Date())
        }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayViewDidRequestWindowPicker(view)
        let picker = try #require(controller.activeWindowPicker)
        await picker.reload().value
        #expect(refreshes == [false])
        #expect(picker.confirmedSnapshot?.frame.image === cursor.image)
        picker.window?.contentView?.keyDown(with: try key("\r", code: 36))

        guard case .allInOneWindowSnapshots(let snapshots, _, _, _, _, _) = outcome else {
            Issue.record("Expected the cursor-bearing preview")
            return
        }
        #expect(cursorCaptures == 1)
        #expect(snapshots.first?.frame.image === cursor.image)
    }

}

@MainActor
struct OverlayAllInOneSetupFlowTests: OverlayControllerTestSupport {
    @Test func oversizedNativeCompositeKeepsTheSetupOpen() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcome: OverlayController.Outcome?
        controller.begin(options: .init(allInOne: .init())) { outcome = $0 }
        let image = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0).image
        let frame = CGRect(x: 100_100, y: 220, width: 250, height: 180)
        let left = WindowTarget(id: 71, frame: frame, ownerName: "Left", title: nil)
        let far = WindowTarget(id: 72, frame: frame.offsetBy(dx: 9_000, dy: 0), ownerName: "Far", title: nil)
        var captureCount = 0
        controller.injectWindowSnapshots { sessionID, target in
            captureCount += 1
            let capture = CapturedFrame(image: image, hdrImage: nil, displayID: Self.displayA.id, frame: target.frame)
            return WindowSnapshot(sessionID: sessionID, target: target, frame: capture, pictureFrame: target.frame,
                                  pixelsPerPoint: 2, capturedAt: Date())
        }
        controller.injectHoverWindows([left, far])
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.injectHoverWindows([left, far])
        controller.overlayView(view, didSelectWindows: [left, far], modifiers: [])
        let setup = try #require(controller.allInOneSetup)
        _ = setup.debugAct("return")

        let loading = setup.accessibilityValue() as? String
        for _ in 0..<100 where setup.accessibilityValue() as? String == loading { try await Task.sleep(for: .milliseconds(2)) }
        #expect(captureCount == 2)
        #expect(setup.accessibilityValue() as? String != loading)
        #expect(controller.allInOneSetup === setup)
        #expect(outcome == nil)
    }

    /// `U-02`: Choosing multiple windows while All-In-One is in Record mode enters recording setup for their
    /// union area instead of ending and dropping the session.
    @Test func allInOneRecordWithMultipleWindowsEntersRecordingSetup() throws {
        let controller = try makeController()
        defer { controller.cancel() }

        var outcomes: [OverlayController.Outcome] = []
        var willSetUpCount = 0
        controller.onWillSetUpRecording = { willSetUpCount += 1 }
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init())) { outcomes.append($0) }

        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(viewA, didChooseMode: .record)

        let first = WindowTarget(id: 1, frame: CGRect(x: 100_100, y: 100, width: 200, height: 150), ownerName: "AppA", title: "One")
        let second = WindowTarget(id: 2, frame: CGRect(x: 100_250, y: 200, width: 200, height: 150), ownerName: "AppB", title: "Two")
        let expectedUnion = first.frame.union(second.frame)
        controller.injectHoverWindows([first, second])

        controller.overlayView(viewA, didSelectWindows: [first, second], modifiers: [])

        #expect(controller.isActive)
        #expect(outcomes.isEmpty)
        #expect(willSetUpCount == 1)
        #expect(controller.didSetUpRecording)
        let setup = try #require(controller.recordingSetup)
        #expect(setup.target == .area(expectedUnion))

        // Confirming Record completes with `.record(.area(expectedUnion), ...)`.
        setup.debugRecord()
        #expect(!controller.isActive)
        #expect(outcomes.count == 1)
        if case .record(let target, let display, _) = outcomes.first {
            #expect(target == .area(expectedUnion))
            #expect(display == Self.displayA)
        } else {
            Issue.record("Expected .record outcome, got \(String(describing: outcomes.first))")
        }
    }

    /// `F-01`: Pressing Delete/Backspace, Space, or W in All-In-One's framed setup exits back into area
    /// selection, direct window selection, or the window picker without ending the session.
    @Test func allInOneSetupBackspaceSpaceAndWReturnToSelectionModes() async throws {
        let controller = try makeController()
        defer { controller.cancel() }

        let initialArea = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init()), choosing: initialArea) { outcomes.append($0) }

        let setup1 = try #require(controller.allInOneSetup)
        expectActiveSession(controller, outcomes: outcomes)

        // Backspace clears the framed area and returns to free area selection across both displays.
        _ = setup1.debugAct("backspace")
        #expect(controller.isActive)
        #expect(outcomes.isEmpty)
        #expect(controller.allInOneSetup == nil)
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        let viewB = try #require(controller.overlayView(for: Self.displayB.id))
        expectSelectionMode(.area, on: [viewA, viewB])
        #expect(controller.keyDisplayID == Self.displayA.id)
        #expect(controller.firstResponder(on: Self.displayA.id) === viewA)

        // Frame an area again, then press Space to enter direct window selection mode.
        controller.simulateSelection(initialArea)
        let setup2 = try #require(controller.allInOneSetup)
        _ = setup2.debugAct("space")
        expectActiveSession(controller, outcomes: outcomes)
        #expect(controller.allInOneSetup == nil)
        expectSelectionMode(.window, on: [viewA, viewB])

        // Switch back to area, frame again, then press W to open the Window Picker.
        controller.overlayView(viewA, didSwitchTo: .area)
        controller.simulateSelection(initialArea)
        let setup3 = try #require(controller.allInOneSetup)
        _ = setup3.debugAct("w")
        expectActiveSession(controller, outcomes: outcomes)
        #expect(controller.allInOneSetup == nil)
        #expect(controller.activeWindowPicker != nil)
    }

    private func expectActiveSession(_ controller: OverlayController, outcomes: [OverlayController.Outcome]) {
        #expect(controller.isActive)
        #expect(outcomes.isEmpty)
    }

    private func expectSelectionMode(_ mode: OverlayView.Mode, on views: [OverlayView]) {
        for view in views {
            #expect(view.mode == mode)
            #expect(!view.isAnnotating)
        }
    }

    @Test func allInOneSetupMarkUpStartsInPlaceAnnotation() async throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let frame = try Self.solidFrame(on: Self.displayA, red: 0.2, green: 0.4, blue: 0.8)
        let initialArea = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        var annotated: [(CGRect, DisplayInfo)] = []
        var outcomes: [OverlayController.Outcome] = []
        controller.onAnnotate = { request in
            annotated.append((request.area, request.display))
        }
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init()), choosing: initialArea) { outcomes.append($0) }
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        viewA.show(frame, frozen: true)
        let setup = try #require(controller.allInOneSetup)

        _ = setup.debugAct("e")
        #expect(controller.allInOneSetup == nil)
        #expect(outcomes.isEmpty)
        #expect(annotated.count == 1)
        #expect(annotated.first?.0 == initialArea)
        #expect(annotated.first?.1 == Self.displayA)
    }

    @Test func allInOneSetupColorTurnsOverlayToColorPicker() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        let frame = try Self.solidFrame(on: Self.displayA, red: 1, green: 0, blue: 0)
        let initialArea = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        var outcomes: [OverlayController.Outcome] = []
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init()), choosing: initialArea) { outcomes.append($0) }
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))
        viewA.show(frame, frozen: true)
        let setup = try #require(controller.allInOneSetup)

        _ = setup.debugAct("c")
        #expect(controller.isActive)
        #expect(outcomes.isEmpty)
        #expect(controller.allInOneSetup == nil)
        #expect(viewA.isFrozen && !viewA.isAllInOne)
        #expect(viewA.accessibilityHelp()?.hasPrefix("Click or press Return to copy the color") == true)
    }

    @Test func allInOneSetupSelfTimerAndTranslateDeliverChoices() throws {
        let initialArea = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        for (action, expected): (String, AllInOneChoice) in [("d", .selfTimer(nil)), ("t", .translate)] {
            let controller = try makeController()
            defer { controller.cancel() }
            var outcomes: [OverlayController.Outcome] = []
            controller.freezesScreen = false
            controller.begin(
                mode: .area, purpose: .screenshot, options: .init(allInOne: .init(selfTimerDelay: 5)), choosing: initialArea
            ) { outcomes.append($0) }
            let setup = try #require(controller.allInOneSetup)
            _ = setup.debugAct(action)
            #expect(!controller.isActive, "\(action)")
            guard case .allInOne(let choice, let area, let display, _) = outcomes.first else {
                Issue.record("Expected .allInOne outcome for \(action), got \(String(describing: outcomes.first))")
                continue
            }
            #expect(choice == expected, "\(action)")
            #expect(area == initialArea, "\(action)")
            #expect(display == Self.displayA, "\(action)")
        }
    }

    @Test func allInOnePreSelectionSelfTimerModeShowsDelayBarAndDeliversSelectedDelay() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var outcomes: [OverlayController.Outcome] = []
        controller.freezesScreen = false
        controller.begin(
            mode: .area, purpose: .screenshot, options: .init(allInOne: .init(selfTimerDelay: 5))
        ) { outcomes.append($0) }
        let viewA = try #require(controller.overlayView(for: Self.displayA.id))

        controller.overlayView(viewA, didChooseMode: .selfTimer(nil))
        #expect(viewA.debugSelfTimerDelay == 5)
        controller.overlayView(viewA, didChangeSelfTimerDelay: 10)
        #expect(viewA.debugSelfTimerDelay == 10)

        let area = CGRect(x: 100_100, y: 120, width: 320, height: 200)
        controller.simulateSelection(area)
        #expect(!controller.isActive)
        guard case .allInOne(let choice, let selectedArea, _, _) = outcomes.first else {
            Issue.record("Expected .allInOne(.selfTimer(10), ...), got \(String(describing: outcomes.first))")
            return
        }
        #expect(choice == .selfTimer(10))
        #expect(selectedArea == area)
    }

}

private func samplePixel(_ image: CGImage, x: Int, y: Int) -> [UInt8]? {
    guard let colorSpace = image.colorSpace else { return nil }
    var bytes = [UInt8](repeating: 0, count: 4)
    return bytes.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(
            data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return Array(buffer.bindMemory(to: UInt8.self))
    }
}
#endif
