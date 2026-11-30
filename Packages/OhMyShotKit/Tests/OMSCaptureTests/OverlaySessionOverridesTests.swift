import CoreGraphics
import Foundation
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
struct OverlaySessionOverridesTests {
    private let retinaDisplay = DisplayInfo(
        id: 1, name: "Retina", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        pixelSize: CGSize(width: 2880, height: 1800), backingScale: 2, maximumPotentialEDR: 1
    )

    @Test func fixedAreaCentersExactPixelDimensionsAroundPointer() throws {
        let area = try #require(
            OverlayController.fixedArea(
                pixelSize: CGSize(width: 1280, height: 720),
                around: CGPoint(x: 720, y: 450),
                on: retinaDisplay
            )
        )
        #expect(area.width == 640)
        #expect(area.height == 360)
        #expect(abs(area.midX - 720) <= 0.5)
        #expect(abs(area.midY - 450) <= 0.5)
        #expect(retinaDisplay.frame.contains(area))
    }

    @Test func fixedAreaClampsNearDisplayEdgesAndOversizedRequests() throws {
        let edgeArea = try #require(
            OverlayController.fixedArea(
                pixelSize: CGSize(width: 1280, height: 720),
                around: CGPoint(x: 10, y: 10),
                on: retinaDisplay
            )
        )
        #expect(edgeArea.width == 640)
        #expect(edgeArea.height == 360)
        #expect(retinaDisplay.frame.contains(edgeArea))

        let oversized = try #require(
            OverlayController.fixedArea(
                pixelSize: CGSize(width: 10000, height: 10000),
                around: CGPoint(x: 500, y: 500),
                on: retinaDisplay
            )
        )
        #expect(oversized == retinaDisplay.frame)

        #expect(OverlayController.fixedArea(pixelSize: CGSize(width: 0, height: 100), around: .zero, on: retinaDisplay) == nil)
    }

    @Test func tinyPresetUsesFramebufferPixelsEvenInAScaledRetinaMode() throws {
        let display = DisplayInfo(id: 2, name: "Scaled Retina", frame: CGRect(x: 100_000, y: 0, width: 1000, height: 800),
                                  pixelSize: CGSize(width: 1300, height: 1040), backingScale: 2, maximumPotentialEDR: 1)
        var overrides = OverlayController.SessionOverrides()
        let size = CGSize(width: 16, height: 17)
        overrides.fixedPixelSize = size
        let area = try #require(OverlayController.fixedArea(pixelSize: size, around: CGPoint(x: 100_160, y: 500), on: display))
        let kept = try #require(AreaFrame.fitted(area, in: display.frame, minimum: overrides.minimumAreaSide(on: display), pixelsPerPoint: display.pixelsPerPoint))
        #expect((kept.width * display.pixelsPerPoint).rounded() == size.width)
        #expect((kept.height * display.pixelsPerPoint).rounded() == size.height)
    }

    @Test func sessionOverridesMapsResolvedCaptureOptions() throws {
        let suite = "OMSCaptureTests-Overrides-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)

        var shortcut = CustomCaptureShortcut(name: "Square Pointer", mode: .area)
        shortcut.capture.showsPointer = true
        shortcut.capture.loupeStyle = .actualSize
        shortcut.capture.loupeSize = .large
        shortcut.capture.snapSelectionToText = true
        shortcut.capture.selection = .aspectRatio(width: 1, height: 1)

        let resolved = shortcut.resolved(with: settings)
        let overrides = OverlayController.SessionOverrides(resolved: resolved)
        #expect(overrides.showsPointer == true)
        #expect(overrides.captureLoupeStyle == .actualSize)
        #expect(overrides.captureLoupeSize == .large)
        #expect(overrides.snapsToText == true)
        #expect(overrides.lockedAspectRatio == .square)
        #expect(overrides.fixedPixelSize == nil)
    }
}
