import AppKit
import Foundation
import OMSCore
import Testing
@testable import OMSAnnotate

/// Unit tests for Guides & Layout (model geometry, layout grids & columns, snapping, spacing, persistence,
/// saved Guide Sets, undo/redo, keyboard shortcuts, and toolbar state).
@MainActor
private struct ToolbarFrameFixture: ScreenCanvasToolbarFrameSource {
    let capsuleFrame: CGRect
}

@MainActor
struct ScreenGuidesTests {
    private func makeController(suiteName: String? = nil) -> (controller: ScreenGuidesController, defaults: UserDefaults, suite: String) {
        let suite = suiteName ?? "ohmyshot.tests.guides.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (ScreenGuidesController(defaults: defaults), defaults, suite)
    }

    @Test func screenCanvasInputRoutingSwitchesOwnersAndRestoresOnExit() {
        var router = ScreenCanvasInputRouter()
        let drawingOnly = router.route(guidesActive: false, drawingActive: true)
        #expect(drawingOnly.selectedTool == .drawing)
        #expect(drawingOnly.drawingCanReceiveInput && !drawingOnly.guidesCanReceiveInput)

        let guidesSelected = router.route(guidesActive: true, drawingActive: true, selecting: .guides)
        #expect(guidesSelected.isCoexisting && guidesSelected.selectedTool == .guides)
        #expect(guidesSelected.guidesCanReceiveInput && !guidesSelected.drawingCanReceiveInput)

        let drawingSelected = router.route(guidesActive: true, drawingActive: true, selecting: .drawing)
        #expect(drawingSelected.drawingCanReceiveInput && !drawingSelected.guidesCanReceiveInput)

        let afterGuidesExit = router.route(guidesActive: false, drawingActive: true)
        #expect(!afterGuidesExit.isCoexisting && afterGuidesExit.selectedTool == .drawing)
        #expect(afterGuidesExit.drawingCanReceiveInput)

        _ = router.route(guidesActive: true, drawingActive: true, selecting: .guides)
        let afterDrawingExit = router.route(guidesActive: true, drawingActive: false)
        #expect(!afterDrawingExit.isCoexisting && afterDrawingExit.selectedTool == .guides)
        #expect(afterDrawingExit.guidesCanReceiveInput)

        let stopped = router.route(guidesActive: false, drawingActive: false)
        #expect(stopped.selectedTool == nil)
        #expect(!stopped.guidesCanReceiveInput && !stopped.drawingCanReceiveInput)
    }

    @Test func newCanvasToolbarAvoidsOverlapAndKeepsAnExistingPosition() {
        let visibleFrame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let existing = CGRect(x: 362, y: 716, width: 300, height: 40)
        let defaultFrame = existing
        let defaultToolbar = ScreenCanvasToolbarFrame(from: ToolbarFrameFixture(capsuleFrame: defaultFrame), visibleFrames: [visibleFrame])
        let existingToolbar = ScreenCanvasToolbarFrame(from: ToolbarFrameFixture(capsuleFrame: existing), visibleFrames: [visibleFrame])
        let moved = ScreenCanvasToolbarPlacement.avoidingOverlap(
            frame: defaultToolbar,
            occupied: existingToolbar
        )

        #expect(moved.rect != defaultFrame)
        #expect(visibleFrame.contains(moved.rect))
        #expect(!moved.rect.intersects(existing))

        let draggedExisting = CGRect(x: 500, y: 716, width: 300, height: 40)
        let draggedToolbar = ScreenCanvasToolbarFrame(from: ToolbarFrameFixture(capsuleFrame: draggedExisting), visibleFrames: [visibleFrame])
        let movedBesideDragged = ScreenCanvasToolbarPlacement.avoidingOverlap(
            frame: defaultToolbar,
            occupied: draggedToolbar
        )
        #expect(movedBesideDragged.rect != defaultFrame)
        #expect(!movedBesideDragged.rect.intersects(draggedExisting))
        #expect(draggedExisting == CGRect(x: 500, y: 716, width: 300, height: 40))

        let userPosition = CGRect(x: 20, y: 160, width: 300, height: 40)
        let userToolbar = ScreenCanvasToolbarFrame(from: ToolbarFrameFixture(capsuleFrame: userPosition), visibleFrames: [visibleFrame])
        #expect(ScreenCanvasToolbarPlacement.avoidingOverlap(
            frame: userToolbar,
            occupied: existingToolbar
        ).rect == userPosition)
    }

    @Test func newToolbarStaysOnItsDisplayWhenItsShadowCrossesTheSeam() {
        let upper = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let lower = upper.offsetBy(dx: 0, dy: -900)
        let capsule = CGRect(x: 420, y: -54, width: 600, height: 42)
        let panel = capsule.insetBy(dx: -24, dy: -24)
        #expect(panel.maxY == upper.minY + 12)

        let toolbar = ScreenCanvasToolbarFrame(from: ToolbarFrameFixture(capsuleFrame: capsule), visibleFrames: [upper, lower])
        let target = ScreenCanvasToolbarPlacement.avoidingOverlap(frame: toolbar, occupied: toolbar)
        #expect(toolbar.visibleFrame == lower)
        #expect(lower.contains(target.rect))
        #expect(!target.rect.intersects(capsule))
    }

    @Test func guideCanvasInputSuppressionPreservesClickThroughChoice() throws {
        let (controller, defaults, suite) = makeController()
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let view = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 400, height: 300))
        let panel = try #require(view.window as? GuidesPanel)
        var toolSelections = 0
        controller.onToolSelected = { toolSelections += 1 }
        controller.choose(.vertical)
        #expect(toolSelections == 1)

        controller.setCanvasInputMode(.suspended)
        #expect(panel.ignoresMouseEvents && !panel.allowsKey)
        #expect(!controller.clicksThrough)

        controller.setClicksThrough(true)
        controller.setCanvasInputMode(.enabled)
        #expect(controller.clicksThrough)
        #expect(panel.ignoresMouseEvents && !panel.allowsKey)

        controller.setClicksThrough(false)
        #expect(!panel.ignoresMouseEvents && panel.allowsKey)
    }

    @Test func resumingSuppressedGuidesCanvasRequestsInputOwnership() throws {
        let (controller, defaults, suite) = makeController()
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let view = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 400, height: 300))
        let panel = try #require(view.window as? GuidesPanel)
        var ownershipRequests = 0
        controller.onToolSelected = { [weak controller] in
            ownershipRequests += 1
            controller?.setCanvasInputMode(.enabledTakingKeyboard)
        }

        controller.setCanvasInputMode(.suspended)
        controller.setClicksThrough(true)
        controller.setClicksThrough(false)

        #expect(ownershipRequests == 1)
        #expect(!controller.clicksThrough)
        #expect(!panel.ignoresMouseEvents && panel.allowsKey)
    }

    // MARK: Geometry & Layout Calculations

    @Test func columnRectsRespectMarginsGuttersAndCenteredMaxContainerWidth() {
        let bounds = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let safe = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let config = LayoutOverlayConfig(
            isEnabled: true,
            kind: .columns,
            columnCount: 12,
            columnGutter: 24,
            columnMargin: 24,
            maxContainerWidth: 1280,
            rowCount: 0,
            respectsSafeArea: true
        )

        let container = ScreenGuidesGeometry.containerRect(in: bounds, safeArea: safe, config: config)
        #expect(container == CGRect(x: 320, y: 30, width: 1280, height: 1050))

        let cols = ScreenGuidesGeometry.columnRects(in: container, config: config)
        #expect(cols.count == 12)
        // Inner width = 1280 - 48 = 1232; total gutter = 11 * 24 = 264; each col = 968 / 12 = 80.666...
        #expect(abs(cols.first!.minX - 344) < 0.01)
        #expect(abs(cols.last!.maxX - (320 + 1280 - 24)) < 0.01)
        #expect(abs(cols[1].minX - cols[0].maxX - 24) < 0.01)
        #expect(cols[0].minY == 30 && cols[0].height == 1050)
    }

    @Test func ruleOfThirdsPresetProducesThreeByThreeBands() {
        let config = LayoutPreset.ruleOfThirds.apply(preservingColor: .blue, opacity: 0.2)
        #expect(config.isEnabled)
        #expect(config.color == .blue)
        #expect(config.opacity == 0.2)
        let container = CGRect(x: 0, y: 0, width: 900, height: 600)
        let cols = ScreenGuidesGeometry.columnRects(in: container, config: config)
        let rows = ScreenGuidesGeometry.rowRects(in: container, config: config)
        #expect(cols.count == 3)
        #expect(rows.count == 3)
        #expect(abs(cols[0].width - 300) < 0.01)
        #expect(abs(rows[0].height - 200) < 0.01)
    }

    @Test func gridLinesAndBaselineLinesMarkMajorSubdivisions() {
        let container = CGRect(x: 0, y: 0, width: 64, height: 64)
        let gridConfig = LayoutPreset.grid8pt.apply(preservingColor: .red, opacity: 0.16)
        let grid = ScreenGuidesGeometry.gridLines(in: container, config: gridConfig)
        #expect(grid.horizontal.count == 9) // 0, 8, 16, 24, 32, 40, 48, 56, 64
        #expect(grid.vertical.count == 9)
        #expect(grid.horizontal.last?.major == true)
        #expect(grid.horizontal[1].major == false)

        let baselineConfig = LayoutPreset.baseline8pt.apply(preservingColor: .green, opacity: 0.16)
        let baseline = ScreenGuidesGeometry.gridLines(in: container, config: baselineConfig)
        #expect(baseline.horizontal.count == 9)
        #expect(baseline.vertical.isEmpty)
        #expect(baseline.horizontal[4].major == true) // every 4th (32 pt)
    }

    /// The guide colors stand in the order the editor's palette has them, so a swatch keeps its place between the two.
    @Test func theGuideColorsKeepTheEditorsPaletteOrder() {
        let places = ScreenGuidesController.colors.compactMap { StyleCapsule.palette.firstIndex(of: $0) }
        #expect(places.count == ScreenGuidesController.colors.count)
        #expect(places == places.sorted())
    }

    /// The popover's lengths read in the unit the guides' labels read in, not always in points.
    @Test func thePopoversLengthsReadInTheGuidesUnit() {
        let model = LayoutPopoverModel(config: LayoutOverlayConfig())
        #expect(model.reading(16) == "16 pt")
        model.unit = .pixels
        #expect(model.reading(16) == "32 px")
        model.backingScale = 1
        #expect(model.reading(16) == "16 px")
    }

    @Test func majorLineStepperCanReachOffAndPreservesTheSubdivisionRange() {
        let model = LayoutPopoverModel(config: LayoutOverlayConfig(gridSubdivisions: 2))
        #expect(model.majorLineStepperIndex == 1)

        model.setMajorLineStepperIndex(model.majorLineStepperIndex - 1)
        #expect(model.config.gridSubdivisions == 0)
        #expect(model.majorLineStepperIndex == 0)

        model.setMajorLineStepperIndex(model.majorLineStepperIndex + 1)
        #expect(model.config.gridSubdivisions == 2)
        model.setMajorLineStepperIndex(6)
        #expect(model.config.gridSubdivisions == 7)
        model.setMajorLineStepperIndex(15)
        #expect(model.config.gridSubdivisions == 16)
    }

    @Test func adjacentAndConsecutiveGapsAndHitTestingWorkAsExpected() {
        let g1 = ScreenGuide(axis: .horizontal, position: 100)
        let g2 = ScreenGuide(axis: .horizontal, position: 260)
        let locked = ScreenGuide(axis: .horizontal, position: 260, isLocked: true)
        let v1 = ScreenGuide(axis: .vertical, position: 400)

        let consecutive = ScreenGuidesGeometry.consecutiveGaps(axis: .horizontal, guides: [g2, g1, v1])
        #expect(consecutive.count == 1)
        #expect(consecutive[0].start == 100 && consecutive[0].end == 260 && consecutive[0].length == 160)

        let adjacent = ScreenGuidesGeometry.adjacentGaps(around: 180, axis: .horizontal, guides: [g1, g2], extent: 900)
        #expect(adjacent.before?.length == 80 && adjacent.before?.isBetweenGuides == true)
        #expect(adjacent.after?.length == 80 && adjacent.after?.isBetweenGuides == true)

        // Unlocked guide wins hit-test tie over locked guide at identical position.
        let hit = ScreenGuidesGeometry.hitTest(at: CGPoint(x: 50, y: 261), guides: [locked, g2])
        #expect(hit?.id == g2.id)

        // Snapping and edge detection.
        #expect(ScreenGuidesGeometry.snapped(23, step: 8, within: 900) == 24)
        #expect(ScreenGuidesGeometry.isNearEdge(4, extent: 900))
        #expect(ScreenGuidesGeometry.isNearEdge(896, extent: 900))
        #expect(!ScreenGuidesGeometry.isNearEdge(50, extent: 900))
    }

    @Test func formatRespectsMeasureUnitsAndBackingScale() {
        #expect(ScreenGuidesGeometry.format(120, unit: .points, backingScale: 2) == "120 pt")
        #expect(ScreenGuidesGeometry.format(120, unit: .pixels, backingScale: 2) == "240 px")
        #expect(ScreenGuidesGeometry.format(30.5, unit: .points, backingScale: 2) == "30.5 pt")
        #expect(ScreenGuidesGeometry.format(30.5, unit: .pixels, backingScale: 2) == "61 px")
    }

    @Test func placementAndDraggingSnapToTheDrawnGridOrigin() throws {
        let (controller, defaults, suite) = makeController()
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let safe = CGRect(x: 11, y: 27, width: 565, height: 365)
        let view = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 600, height: 400), safeArea: safe, display: 1)
        let config = LayoutOverlayConfig(isEnabled: true, kind: .grid, gridSpacing: 16, maxContainerWidth: 250)
        controller.updateLayout(config)
        controller.toggleSnapToGrid()
        controller.choose(.crosshair)
        let container = ScreenGuidesGeometry.containerRect(in: view.bounds, safeArea: safe, config: config)
        let grid = ScreenGuidesGeometry.gridLines(in: container, config: config)
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let target = CGPoint(x: grid.vertical[3].position, y: grid.horizontal[4].position)
        view.mouseMoved(with: try mouse(.mouseMoved, CGPoint(x: target.x + 2, y: target.y + 3)))
        #expect(view.commitPreviewGuide())
        #expect(view.guides.map(\.position) == [target.y, target.x])
        controller.choose(.select)
        let down = CGPoint(x: target.x, y: target.y + 30)
        view.mouseDown(with: try mouse(.leftMouseDown, down))
        let drag = CGPoint(x: grid.vertical[5].position + 3, y: down.y)
        view.mouseDragged(with: try mouse(.leftMouseDragged, drag))
        view.mouseUp(with: try mouse(.leftMouseUp, drag))
        #expect(view.guides[1].position == grid.vertical[5].position)
    }

    @Test(arguments: [UInt16(49), 36, 76])
    func placementFollowsThePreviewEvenWhenAnotherDisplayHasTheKeyboard(code: UInt16) throws {
        let (controller, defaults, suite) = makeController()
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let first = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 500, height: 300), display: 1)
        let second = controller.debugAttachBoard(frame: CGRect(x: -8500, y: -9000, width: 500, height: 300), display: 2)
        controller.choose(.vertical)
        _ = controller.addGuide(on: 1, axis: .vertical, position: 75)
        let point = CGPoint(x: 132, y: 26)
        let move = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: second.convert(point, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: second.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        second.mouseMoved(with: move)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: code == 49 ? " " : "\r", charactersIgnoringModifiers: code == 49 ? " " : "\r", isARepeat: false, keyCode: code))
        #expect(controller.handle(key, onDisplay: 1))
        #expect(first.guides.map(\.position) == [75])
        #expect(second.guides.map(\.position) == [132])
        #expect(second.selectedGuideID == second.guides.first?.id)
    }

    @Test func accessibleGuideChildrenRetainIdentityAndReportLiveValuesAndFocus() throws {
        let (controller, defaults, suite) = makeController()
        defer { controller.stop(); defaults.removePersistentDomain(forName: suite) }
        let view = controller.debugAttachBoard(frame: CGRect(x: -9000, y: -9000, width: 400, height: 250), backingScale: 2, display: 2)
        let window = try #require(view.window)
        window.makeFirstResponder(view)
        let horizontal = try #require(controller.addGuide(on: 2, axis: .horizontal, position: 75))
        _ = controller.addGuide(on: 2, axis: .vertical, position: 125)
        let children = try #require(view.accessibilityChildren()).compactMap { $0 as? NSAccessibilityElement }
        #expect(children.count == 2)
        let item = try #require(children.first)
        #expect(item.accessibilityRole() == .layoutItem)
        #expect(item.accessibilityLabel() == ScreenGuidesController.Tool.horizontal.name)
        #expect((item.accessibilityValue() as? String)?.contains("75 pt") == true)
        #expect(children.last?.isAccessibilitySelected() == true)
        #expect(controller.selectAdjacentGuide(on: 2, forward: true))
        #expect(item.isAccessibilitySelected() && item.isAccessibilityFocused())
        #expect(view.accessibilitySelectedChildren()?.first as? NSAccessibilityElement === item)
        let frame = item.accessibilityFrame()
        let expected = window.convertPoint(toScreen: view.convert(CGPoint(x: 200, y: 75), to: nil))
        #expect(frame.width == 400 && frame.contains(expected))
        #expect(controller.nudgeSelected(dx: 0, dy: 1))
        let unlocked = item.accessibilityValue() as? String
        #expect(unlocked?.contains("76 pt") == true && item.accessibilityFrame().midY == frame.midY - 1)
        controller.toggleLock(for: horizontal.id, on: 2)
        #expect(item.accessibilityValue() as? String != unlocked)
        #expect(!controller.nudgeSelected(dx: 0, dy: 1))
        controller.setUnit(.pixels)
        #expect((item.accessibilityValue() as? String)?.contains("152 px") == true)
        #expect(view.accessibilityChildren()?.first as? NSAccessibilityElement === item)
        #expect(children.last?.accessibilityPerformPress() == true)
        #expect(!item.isAccessibilitySelected())
    }

    // MARK: Controller, Keyboard, Undo/Redo, Sets & Persistence

    @Test func toolbarMatchesCapsuleHeightAndTracksState() {
        let (controller, defaults, suite) = makeController()
        defer { defaults.removePersistentDomain(forName: suite) }

        controller.choose(.vertical)
        let bar = GuidesToolbarView(controller: controller)
        #expect(bar.fittingSize.height == 42)
        let look = bar.debugLook
        #expect(look.toolsOn == [.vertical])
        #expect(!look.layoutOn && look.labelsOn && !look.snapOn && !look.dashedOn)
        #expect(!look.undo && !look.redo && !look.clear && !look.clicksThrough)
        #expect(!bar.debugHasCaptureChip)

        controller.setClicksThrough(true)
        bar.refresh()
        #expect(bar.debugLook.toolsOn.isEmpty && bar.debugLook.clicksThrough)
        #expect(bar.debugClickThroughTooltip == String(localized: "Click here to resume editing guides", bundle: .module))

        controller.choose(.horizontal)
        bar.refresh()
        #expect(bar.debugLook.toolsOn == [.horizontal] && !bar.debugLook.clicksThrough)
    }

    /// With Click Through on the canvas gives the keyboard up, so T and Escape cannot bring editing back: the toolbar
    /// says so in words under its capsule, with the way back, until a tool is chosen.
    @Test func clickingThroughSaysWhereClicksAndKeysGoUnderTheToolbar() throws {
        let (controller, defaults, suite) = makeController()
        defer { defaults.removePersistentDomain(forName: suite) }
        let toolbar = GuidesToolbar(controller: controller)
        defer { toolbar.close() }
        let bar = try #require(toolbar.contentView as? GuidesToolbarView)
        toolbar.refresh()
        #expect(toolbar.note.text == nil)
        #expect(bar.hoverTagGap == 12)
        let help = try #require(bar.debugClickThroughTooltip)
        #expect(help.hasPrefix(String(localized: "Click Through", bundle: .module) + " (T)\n"))

        controller.setClicksThrough(true)
        toolbar.refresh()
        #expect(toolbar.note.text == String(localized: "Clicks and keys go to the apps. Pick a tool to edit guides again.", bundle: .module))
        let note = try #require(toolbar.note.frame)
        #expect(bar.hoverTagGap == 12 + note.height + ScreenCanvasToolbarNote.gap)

        controller.choose(.vertical)
        toolbar.refresh()
        #expect(toolbar.note.text == nil)
        #expect(bar.hoverTagGap == 12)
    }

    @Test func keyboardShortcutsControlToolsNudgingTogglesUndoAndDeletion() throws {
        let (controller, defaults, suite) = makeController()
        defer {
            controller.stop()
            defaults.removePersistentDomain(forName: suite)
        }
        let view = controller.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), backingScale: 2, display: 1)

        func key(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ))
        }

        // Switch tools 1..4
        #expect(controller.handle(try key("3", code: 20), onDisplay: 1))
        #expect(controller.tool == .vertical)
        #expect(controller.handle(try key("4", code: 21), onDisplay: 1))
        #expect(controller.tool == .crosshair)
        #expect(controller.handle(try key("2", code: 19), onDisplay: 1))
        #expect(controller.tool == .horizontal)

        // Place guide with Space at default center preview (720, 450)
        #expect(controller.handle(try key(" ", code: 49), onDisplay: 1))
        #expect(view.guides.count == 1)
        #expect(view.guides[0].axis == .horizontal)
        #expect(view.guides[0].position == 450)

        // Down arrow nudges 1 pt; Shift+Down nudges 10 pt; Option+Down nudges 0.5 pt (1 px on 2x)
        #expect(controller.handle(try key("\u{F701}", code: 125), onDisplay: 1))
        #expect(view.guides[0].position == 451)
        #expect(controller.handle(try key("\u{F701}", code: 125, modifiers: .shift), onDisplay: 1))
        #expect(view.guides[0].position == 461)
        #expect(controller.handle(try key("\u{F701}", code: 125, modifiers: .option), onDisplay: 1))
        #expect(view.guides[0].position == 461.5)

        // Command-D duplicates
        #expect(controller.handle(try key("d", code: 2, modifiers: .command), onDisplay: 1))
        #expect(view.guides.count == 2)
        #expect(view.guides[1].position == 477.5)

        // G toggles layout, L toggles labels, S toggles snap, D toggles dashed, U toggles units, [ / ] steps width
        #expect(controller.handle(try key("g", code: 5), onDisplay: 1))
        #expect(controller.layout.isEnabled)
        #expect(controller.handle(try key("l", code: 37), onDisplay: 1))
        #expect(!controller.showsLabels)
        #expect(controller.handle(try key("s", code: 1), onDisplay: 1))
        #expect(controller.snapsToGrid)
        #expect(controller.handle(try key("d", code: 2), onDisplay: 1))
        #expect(controller.dashed)
        #expect(view.guides[1].dashed) // also applies to selected unlocked guide
        #expect(controller.handle(try key("u", code: 32), onDisplay: 1))
        #expect(controller.unit == .pixels)
        #expect(controller.handle(try key("]", code: 30), onDisplay: 1))
        #expect(controller.lineWidth == .medium)
        #expect(controller.handle(try key("[", code: 33), onDisplay: 1))
        #expect(controller.lineWidth == .thin)

        // Delete removes selected guide, Command-Z restores it, Command-Delete clears all
        #expect(controller.handle(try key("\u{7F}", code: 51), onDisplay: 1))
        #expect(view.guides.count == 1)
        #expect(controller.handle(try key("z", code: 6, modifiers: .command), onDisplay: 1))
        #expect(view.guides.count == 2)
        #expect(controller.handle(try key("\u{7F}", code: 51, modifiers: .command), onDisplay: 1))
        #expect(view.guides.isEmpty)
        #expect(controller.handle(try key("z", code: 6, modifiers: .command), onDisplay: 1))
        #expect(view.guides.count == 2)
        #expect(controller.handle(try key("z", code: 6, modifiers: [.command, .shift]), onDisplay: 1))
        #expect(view.guides.isEmpty)
    }

    @Test func guideSetsAndWorkspacePersistAcrossReloads() throws {
        let suite = "ohmyshot.tests.guides.persist.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = ScreenGuidesController(defaults: defaults)
        let view1 = first.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 42)
        first.choose(.blue)
        first.choose(.hairline)
        first.addGuide(on: 42, axis: .horizontal, position: 120)
        first.addGuide(on: 42, axis: .vertical, position: 320)
        first.applyLayoutPreset(.columns12Web1280)
        let saved = try #require(first.saveCurrentSet(named: "Dashboard Spec", fromDisplay: 42))
        #expect(view1.guides.count == 2)
        first.stop()

        // Reload in a fresh controller instance: guides, style, layout, and saved set all return.
        let second = ScreenGuidesController(defaults: defaults)
        defer { second.stop() }
        let view2 = second.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 42)
        #expect(second.color == .blue)
        #expect(second.lineWidth == .hairline)
        #expect(second.layout.isEnabled && second.layout.columnCount == 12 && second.layout.maxContainerWidth == 1280)
        #expect(view2.guides.count == 2)
        #expect(second.sets.count == 1 && second.sets[0].name == "Dashboard Spec")

        // Clearing then applying the saved set restores both guides and layout.
        second.clearGuides()
        second.toggleLayout()
        #expect(view2.guides.isEmpty && !second.layout.isEnabled)
        second.applySet(id: saved.id, onDisplay: 42)
        #expect(view2.guides.count == 2 && second.layout.isEnabled)

        second.renameSet(id: saved.id, to: "Hero Layout")
        #expect(second.sets[0].name == "Hero Layout")
        second.deleteSet(id: saved.id)
        #expect(second.sets.isEmpty)
    }

    /// Clear Guides takes what is on screen: the guides kept for a display that is not connected now stay for when it
    /// is back, since nothing shows them and no Undo would bring them back once Guides closes.
    @Test func clearingGuidesLeavesThoseKeptForADisplayThatIsNotConnected() throws {
        let suite = "ohmyshot.tests.guides.clear.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let both = ScreenGuidesController(defaults: defaults)
        _ = both.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 42)
        _ = both.debugAttachBoard(frame: CGRect(x: 1280, y: 0, width: 1920, height: 1080), display: 43)
        both.addGuide(on: 42, axis: .horizontal, position: 120)
        both.addGuide(on: 43, axis: .vertical, position: 640)
        both.stop()

        // The second display is unplugged: only the first has a canvas.
        let laptop = ScreenGuidesController(defaults: defaults)
        let view = laptop.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 42)
        #expect(view.guides.count == 1)
        laptop.clearGuides()
        #expect(view.guides.isEmpty)
        laptop.stop()

        let again = ScreenGuidesController(defaults: defaults)
        defer { again.stop() }
        #expect(again.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 42).guides.isEmpty)
        #expect(again.debugAttachBoard(frame: CGRect(x: 1280, y: 0, width: 1920, height: 1080), display: 43).guides.count == 1)
    }

    /// The guide menu shows the keys the canvas answers, names Clear as the toolbar does, and leaves a locked guide
    /// alone, as the Delete key does.
    @Test func theGuideMenuShowsItsKeysAndLeavesALockedGuide() throws {
        let (controller, defaults, suite) = makeController()
        defer { defaults.removePersistentDomain(forName: suite) }
        defer { controller.stop() }
        let view = controller.debugAttachBoard(frame: CGRect(x: 0, y: 0, width: 1280, height: 800), display: 7)
        controller.addGuide(on: 7, axis: .horizontal, position: 400)
        func rightClick(y: CGFloat) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: CGPoint(x: 300, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        func item(_ title: String, in menu: NSMenu) throws -> NSMenuItem {
            try #require(menu.items.first { $0.title == title })
        }

        let onGuide = try #require(view.menu(for: try rightClick(y: 400)))
        #expect(!onGuide.autoenablesItems)
        let duplicate = try item(String(localized: "Duplicate", bundle: .module), in: onGuide)
        #expect(duplicate.keyEquivalent == "d" && duplicate.keyEquivalentModifierMask == .command)
        let delete = try item(String(localized: "Delete Guide", bundle: .module), in: onGuide)
        #expect(delete.keyEquivalent == "\u{8}" && delete.keyEquivalentModifierMask.isEmpty && delete.isEnabled)

        controller.toggleLock(for: try #require(view.guides.first?.id), on: 7)
        let onLocked = try #require(view.menu(for: try rightClick(y: 400)))
        #expect(!(try item(String(localized: "Delete Guide", bundle: .module), in: onLocked)).isEnabled)
        #expect(!(try item(String(localized: "Flip Orientation", bundle: .module), in: onLocked)).isEnabled)

        let onCanvas = try #require(view.menu(for: try rightClick(y: 200)))
        let clear = try item(String(localized: "Clear Guides", bundle: .module), in: onCanvas)
        #expect(clear.keyEquivalent == "\u{8}" && clear.keyEquivalentModifierMask == .command)
        #expect((try item(String(localized: "Click Through", bundle: .module), in: onCanvas)).keyEquivalent == "t")
        #expect((try item(String(localized: "Show Layout Overlay", bundle: .module), in: onCanvas)).keyEquivalent == "g")
        #expect((try item(String(localized: "Show Labels & Spacing", bundle: .module), in: onCanvas)).keyEquivalent == "l")
    }

    /// A drag of the Opacity slider is one undo step, where it was none: its first change records it. A change outside
    /// a drag, as the arrow keys make, is a step each.
    @Test func aDragOfTheLayoutOpacitySliderIsOneUndoStep() {
        let (controller, defaults, suite) = makeController()
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = LayoutPopoverModel(config: controller.layout)
        var recorded: [Bool] = []
        model.onChange = { _, recordUndo in recorded.append(recordUndo) }
        let start = model.config.opacity
        model.sliding(true)
        model.slide { $0.opacity = start }
        #expect(recorded.isEmpty)
        model.slide { $0.opacity = start + 0.1 }
        model.slide { $0.opacity = start + 0.2 }
        model.sliding(false)
        #expect(recorded == [true, false])
        model.slide { $0.opacity = start + 0.1 }
        model.slide { $0.opacity = start }
        #expect(recorded == [true, false, true, true])
    }

    @Test func clearGuidesPanelCapturesClicksUntilClickThroughIsEnabled() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        // Disjoint from ScreenSketchTests' (120..180) so parallel test suites never overlap on screen.
        let frame = CGRect(x: screen.frame.minX + 260, y: screen.frame.minY + 260, width: 60, height: 60)
        let (controller, defaults, suite) = makeController()
        defer { defaults.removePersistentDomain(forName: suite) }
        let panel = GuidesPanel(frame: frame)
        panel.contentView = GuidesCanvasView(
            frame: CGRect(origin: .zero, size: frame.size),
            safeArea: CGRect(origin: .zero, size: frame.size),
            backingScale: screen.backingScaleFactor,
            display: screen.guideDisplayID,
            controller: controller
        )
        panel.orderFrontRegardless()
        defer {
            panel.orderOut(nil)
            panel.close()
        }
        let mid = CGPoint(x: frame.midX, y: frame.midY)
        for _ in 0..<100 where NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0) != panel.windowNumber {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0) == panel.windowNumber)

        panel.ignoresMouseEvents = true
        for _ in 0..<100 where NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0) == panel.windowNumber {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(NSWindow.windowNumber(at: mid, belowWindowWithWindowNumber: 0) != panel.windowNumber)
    }
}
