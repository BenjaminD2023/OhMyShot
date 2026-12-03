import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

/// A capture that leaves the Dock out keeps what the Dock draws beneath the desktop's icons (the wallpaper, where the
/// Dock draws it) and drops the Dock itself.
struct DockFilterTests {
    @Test func onlyTheDockItselfGoes() {
        #expect(ShareableContentCache.dockKeeps(layer: Int(CGWindowLevelForKey(.desktopWindow))))
        #expect(!ShareableContentCache.dockKeeps(layer: Int(CGWindowLevelForKey(.dockWindow))))
        #expect(!ShareableContentCache.dockKeeps(layer: Int(CGWindowLevelForKey(.popUpMenuWindow))))
    }
}

#if DEBUG
/// Capture Area tells how it was left (an area, or windows) only in a session begun to remember it, and opens in
/// window mode when asked to.
@MainActor
struct CaptureMethodMemoryTests: OverlayControllerTestSupport {
    @Test func spaceIsRememberedOnlyWhenAskedFor() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var told: [CaptureMethod] = []
        controller.onCaptureMethodChange = { told.append($0) }
        controller.freezesScreen = false

        controller.begin(mode: .area, purpose: .screenshot, options: .init(remembersMethod: true)) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didPressSpace: false)
        #expect(view.mode == .window)
        controller.overlayView(view, didPressSpace: false)
        #expect(view.mode == .area)
        #expect(told == [.window, .area])
        controller.cancel()

        told = []
        controller.begin(mode: .area, purpose: .screenshot) { _ in }
        let plain = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(plain, didPressSpace: false)
        #expect(plain.mode == .window)
        #expect(told.isEmpty)
    }

    @Test func allInOneNeverTellsIt() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        var told: [CaptureMethod] = []
        controller.onCaptureMethodChange = { told.append($0) }
        controller.freezesScreen = false
        controller.begin(mode: .area, purpose: .screenshot, options: .init(allInOne: .init(), remembersMethod: true)) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        controller.overlayView(view, didPressSpace: false)
        #expect(told.isEmpty)
    }

    @Test func captureAreaCanOpenPointingAtWindows() throws {
        let controller = try makeController()
        defer { controller.cancel() }
        controller.freezesScreen = false
        controller.begin(mode: .window, purpose: .screenshot, options: .init(remembersMethod: true)) { _ in }
        let view = try #require(controller.overlayView(for: Self.displayA.id))
        #expect(view.mode == .window)
    }
}
#endif
