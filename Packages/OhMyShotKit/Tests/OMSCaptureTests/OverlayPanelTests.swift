import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlayPanelTests {
    @Test func joinsTheActiveFullscreenAppSpace() {
        let panel = OverlayPanel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))

        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.canJoinAllApplications))
        #expect(!panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    @Test func preparedPanelsAreReusedAcrossCaptureSessions() throws {
        let displays = OverlayPanelTestFixtures.displays()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache())
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try OverlayPanelTestFixtures.panels(on: displays, in: controller)
        let frames = try OverlayPanelTestFixtures.frameDictionary(for: displays)
        controller.injectedFrames = frames
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let first = try OverlayPanelTestFixtures.panels(on: displays, in: controller)
        controller.cancel()

        controller.injectedFrames = frames
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let second = try OverlayPanelTestFixtures.panels(on: displays, in: controller)

        #expect(OverlayPanelTestFixtures.haveSameInstances(prepared, first))
        #expect(OverlayPanelTestFixtures.haveSameInstances(first, second))
        #expect(zip(second, displays).allSatisfy { $0.0.frame == $0.1.frame })
    }

    @Test func beginRefreshesOnlyStalePanelsWhenTheSpaceRefreshIsPending() throws {
        let displays = OverlayPanelTestFixtures.displays()
        let notifications = NotificationCenter()
        let controller = OverlayController(
            layoutProvider: { DisplayLayout(displays: displays) },
            capturer: ScreenCapturer(content: ShareableContentCache()),
            spaceNotifications: notifications,
            panelRefreshDelay: .seconds(10)
        )
        controller.presentsPanels = false
        controller.freezesScreen = false
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try OverlayPanelTestFixtures.panels(on: displays, in: controller)
        notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        controller.injectedFrames = try OverlayPanelTestFixtures.frameDictionary(for: displays)
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let refreshed = try OverlayPanelTestFixtures.panels(on: displays, in: controller)

        #expect(OverlayPanelTestFixtures.haveDifferentInstances(prepared, refreshed))
    }

    @Test func prepareRebuildsPanelsWhenDisplayGeometryChanges() throws {
        let firstDisplay = DisplayInfo(
            id: 1, name: "Display", frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        let secondDisplay = DisplayInfo(
            id: 1, name: "Display", frame: CGRect(x: 0, y: 0, width: 1000, height: 700),
            pixelSize: CGSize(width: 2000, height: 1400), backingScale: 2, maximumPotentialEDR: 1
        )
        var layout = DisplayLayout(displays: [firstDisplay])
        let controller = OverlayController(
            layoutProvider: { layout }, capturer: ScreenCapturer(content: ShareableContentCache())
        )
        defer { controller.cancel() }

        controller.prepare()
        let prepared = try #require(controller.debugPanel(for: firstDisplay.id))
        let addedDisplay = DisplayInfo(
            id: 2, name: "Added", frame: CGRect(x: 1000, y: 0, width: 800, height: 600),
            pixelSize: CGSize(width: 1600, height: 1200), backingScale: 2, maximumPotentialEDR: 1
        )
        layout = DisplayLayout(displays: [secondDisplay, addedDisplay])
        controller.prepare()

        let refreshed = try #require(controller.debugPanel(for: secondDisplay.id))
        let added = try #require(controller.debugPanel(for: addedDisplay.id))
        #expect(prepared !== refreshed)
        #expect(refreshed.frame == secondDisplay.frame)

        layout = DisplayLayout(displays: [addedDisplay])
        controller.prepare()
        #expect(controller.debugPanel(for: secondDisplay.id) == nil)
        #expect(controller.debugPanel(for: addedDisplay.id) === added)
    }
}
