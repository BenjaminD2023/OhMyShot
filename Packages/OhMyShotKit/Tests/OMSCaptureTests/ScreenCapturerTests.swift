import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing
@testable import OMSCapture
@testable import OMSCore

struct ScreenCapturerTests {
    @Test func displayBoundWindowCaptureRequiresAVisibleWindowFullyOnOneDisplay() {
        let displays = [CGRect(x: 0, y: 0, width: 1200, height: 800), CGRect(x: 1200, y: 0, width: 1600, height: 900)]
        #expect(ScreenCapturer.displayBoundWindowIndex(
            for: CGRect(x: 100, y: 80, width: 600, height: 400), isOnScreen: true, displayFrames: displays
        ) == 0)
        #expect(ScreenCapturer.displayBoundWindowIndex(
            for: CGRect(x: 1100, y: 80, width: 300, height: 400), isOnScreen: true, displayFrames: displays
        ) == nil)
        #expect(ScreenCapturer.displayBoundWindowIndex(
            for: CGRect(x: 100, y: 80, width: 600, height: 400), isOnScreen: false, displayFrames: displays
        ) == nil)
    }

    @Test func displayBoundWindowSourceRectIsLocalToItsDisplay() {
        let display = CGRect(x: -1600, y: 100, width: 1600, height: 900)
        let window = CGRect(x: -1400, y: 240, width: 600, height: 400)
        #expect(ScreenCapturer.displayBoundWindowSourceRect(for: window, on: display) == CGRect(x: 200, y: 140, width: 600, height: 400))
        #expect(ScreenCapturer.displayBoundWindowSourceRect(
            for: CGRect(x: -1600, y: 100, width: 600, height: 400), on: display
        ) == CGRect(x: 0, y: 0, width: 600, height: 400))
        #expect(ScreenCapturer.displayBoundWindowSourceRect(
            for: CGRect(x: -200, y: 240, width: 600, height: 400), on: display
        ) == nil)
    }

    @Test func wallpaperAllowlistExcludesDesktopIconsWidgetsAndOffDisplayWindows() {
        let display = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let onDisplay = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let offDisplay = CGRect(x: 1600, y: 0, width: 1600, height: 900)
        let desktopLevel = Int(CGWindowLevelForKey(.desktopWindow))
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))

        #expect(ScreenCapturer.isWallpaperWindow(layer: desktopLevel - 1, isOnScreen: true, frame: onDisplay, on: display))
        #expect(ScreenCapturer.isWallpaperWindow(layer: desktopLevel, isOnScreen: true, frame: onDisplay, on: display))
        #expect(!ScreenCapturer.isWallpaperWindow(layer: iconLevel, isOnScreen: true, frame: onDisplay, on: display))
        #expect(!ScreenCapturer.isWallpaperWindow(layer: iconLevel + 2, isOnScreen: true, frame: onDisplay, on: display))
        #expect(!ScreenCapturer.isWallpaperWindow(layer: -1, isOnScreen: true, frame: onDisplay, on: display))
        #expect(!ScreenCapturer.isWallpaperWindow(layer: desktopLevel, isOnScreen: false, frame: onDisplay, on: display))
        #expect(!ScreenCapturer.isWallpaperWindow(layer: desktopLevel, isOnScreen: true, frame: offDisplay, on: display))
    }

    @Test func displayBoundShadowCaptureOverridesTheScreenshotDefault() {
        guard #available(macOS 26, *) else { return }
        let shadowed = SCScreenshotConfiguration()
        ScreenCapturer.configureWindowScreenshotShadows(shadowed, shadow: true, isDisplayBound: true)
        #expect(!shadowed.ignoreShadows)
        #expect(!shadowed.ignoreClipping)

        let shadowless = SCScreenshotConfiguration()
        ScreenCapturer.configureWindowScreenshotShadows(shadowless, shadow: false, isDisplayBound: true)
        #expect(shadowless.ignoreShadows)
        #expect(shadowless.ignoreClipping)

        let independent = SCScreenshotConfiguration()
        ScreenCapturer.configureWindowScreenshotShadows(independent, shadow: true, isDisplayBound: false)
        #expect(!independent.ignoreShadows)
    }

    @Test func requestWindowIDsDoNotLeakIntoOverlappingCaptures() {
        let capturer = ScreenCapturer(content: ShareableContentCache())
        capturer.includedWindowIDs = { [17, 23] }
        let withGuides = capturer.resolvedIncludedWindowIDs([23, 42])
        let withoutGuides = capturer.resolvedIncludedWindowIDs([])
        #expect(withGuides == [17, 23, 42])
        #expect(withoutGuides == [17, 23])
        #expect(capturer.resolvedIncludedWindowIDs([42], includingOwnWindows: true).isEmpty)
    }

    static func display(_ frame: CGRect) -> DisplayInfo {
        DisplayInfo(
            id: 9,
            name: "Test",
            frame: frame,
            pixelSize: CGSize(width: frame.width * 2, height: frame.height * 2),
            backingScale: 2,
            maximumPotentialEDR: 1
        )
    }

    @Test func snapshotSourceSharesItsInitialFetchAndOneMissRefresh() async throws {
        struct UnexpectedCapture: Error {}
        var loads = 0
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: DisplayLayout(displays: []), shadow: true, showsCursor: false
        ) {
            loads += 1
            await Task.yield()
            return []
        }
        let target = WindowTarget(id: 42, frame: .zero, ownerName: "Test", title: nil, pid: 17)
        func captureMissingWindow() async throws {
            do {
                _ = try await source.capture(target)
                throw UnexpectedCapture()
            } catch CaptureError.windowNotFound(let id) {
                #expect(id == target.id)
            }
        }

        async let choices = source.availableWindows()
        async let firstMiss: Void = captureMissingWindow()
        async let secondMiss: Void = captureMissingWindow()
        let (available, _, _) = try await (choices, firstMiss, secondMiss)
        #expect(available.isEmpty)
        #expect(loads == 2)

        try await captureMissingWindow()
        #expect(loads == 2)
        _ = try await source.availableWindows(refreshing: true)
        try await captureMissingWindow()
        #expect(loads == 3)
    }

    @Test func cancelledRefreshDoesNotRestartSharedInitialEnumeration() async throws {
        let initialStarted = AsyncStream<Void>.makeStream()
        let refreshStarted = AsyncStream<Void>.makeStream()
        var releaseInitial: CheckedContinuation<Void, Never>?
        var loads = 0
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: DisplayLayout(displays: []), shadow: true, showsCursor: false
        ) {
            loads += 1
            if loads == 1 {
                await withCheckedContinuation {
                    releaseInitial = $0
                    initialStarted.continuation.yield(())
                }
            }
            return []
        }

        let prefetch = Task { try await source.availableWindows() }
        for await _ in initialStarted.stream { break }
        let initialLoad = Task { try await source.availableWindows() }
        let refresh = Task {
            refreshStarted.continuation.yield(())
            return try await source.availableWindows(refreshing: true)
        }
        for await _ in refreshStarted.stream { break }
        refresh.cancel()
        releaseInitial?.resume()

        do {
            _ = try await refresh.value
            Issue.record("The cancelled refresh should throw")
        } catch is CancellationError {}
        let prefetched = try await prefetch.value
        let loaded = try await initialLoad.value
        #expect(prefetched.isEmpty && loaded.isEmpty)
        #expect(loads == 1)

        _ = try await source.availableWindows(refreshing: true)
        #expect(loads == 2)
    }

    @Test func explicitSnapshotCatalogRefreshRecoversAfterFailedLoad() async throws {
        enum LoadError: Error { case unavailable }
        var loads = 0
        let source = ScreenCapturer.WindowSnapshotSource(
            sessionID: UUID(), layout: DisplayLayout(displays: []), shadow: true, showsCursor: false
        ) {
            loads += 1
            if loads == 1 { throw LoadError.unavailable }
            return []
        }

        do {
            _ = try await source.availableWindows()
            Issue.record("The initial load should fail")
        } catch LoadError.unavailable {}
        try await source.refreshWindowCatalog()
        let reloaded = try await source.availableWindows()
        #expect(reloaded.isEmpty)
        let target = WindowTarget(id: 42, frame: .zero, ownerName: "Test", title: nil)
        await #expect(throws: CaptureError.windowNotFound(target.id)) { try await source.capture(target) }
        #expect(loads == 2)
    }

    @Test func snapshotSourceMatchesBothKnownWindowIDAndOwner() {
        let target = WindowTarget(id: 42, frame: .zero, ownerName: "Test", title: nil, pid: 17)
        #expect(ScreenCapturer.WindowSnapshotSource.matches(target, id: 42, pid: 17))
        #expect(!ScreenCapturer.WindowSnapshotSource.matches(target, id: 42, pid: 18))
        #expect(!ScreenCapturer.WindowSnapshotSource.matches(target, id: 42, pid: nil))
        #expect(!ScreenCapturer.WindowSnapshotSource.matches(target, id: 43, pid: 17))
    }

    @Test func snapshotGeometryMustStayStableAcrossCapture() {
        let initial = CGRect(x: -240, y: 80, width: 640, height: 480)
        #expect(ScreenCapturer.WindowSnapshotSource.sameGeometry(initial, initial.offsetBy(dx: 0.25, dy: -0.25)))
        #expect(!ScreenCapturer.WindowSnapshotSource.sameGeometry(initial, initial.offsetBy(dx: 1, dy: 0)))
        #expect(!ScreenCapturer.WindowSnapshotSource.sameGeometry(initial, CGRect(x: -240, y: 80, width: 641, height: 480)))
    }

    @Test func snapshotGeometryUsesCurrentBoundsOnlyForTheVerifiedOwner() throws {
        let target = WindowTarget(id: 42, frame: .zero, ownerName: "Test", title: nil, pid: 17)
        let entry: [String: Any] = [
            kCGWindowNumber as String: CGWindowID(42),
            kCGWindowOwnerPID as String: pid_t(17),
            kCGWindowBounds as String: ["X": CGFloat(-240), "Y": 80, "Width": 640, "Height": 480],
        ]
        let bounds = try ScreenCapturer.WindowSnapshotSource.currentBounds(of: target, expectedPID: 17, in: [entry])
        #expect(bounds == CGRect(x: -240, y: 80, width: 640, height: 480))
        let layout = DisplayLayout(displays: [Self.display(CGRect(x: 0, y: 0, width: 1440, height: 900))])
        #expect(layout.flipped(try #require(bounds)) == CGRect(x: -240, y: 340, width: 640, height: 480))
        #expect(throws: CaptureError.self) {
            try ScreenCapturer.WindowSnapshotSource.currentBounds(of: target, expectedPID: 18, in: [entry])
        }
    }

    @Test func snapshotCompositionRejectsTooWideAndTooLargeCanvases() throws {
        let image = try Self.solid(width: 1, height: 1, red: 1, blue: 0)
        let origin = CGRect(x: 0, y: 0, width: 1, height: 1)
        for remote in [origin.offsetBy(dx: 20_000, dy: 0), origin.offsetBy(dx: 10_000, dy: 10_000)] {
            let composite = ScreenCapturer.compositeWindowPictures(
                [(image, origin, origin), (image, remote, remote)], scale: 1, displayID: 9
            )
            #expect(composite == nil)
        }
    }

    @Test func compositeWindowPicturesUsesStoredPlacementAndDrawsFrontWindowLast() throws {
        let back = try Self.solid(width: 20, height: 20, red: 1, blue: 0)
        let front = try Self.solid(width: 10, height: 10, red: 0, blue: 1)
        let frame = try #require(ScreenCapturer.compositeWindowPictures(
            [
                (back, CGRect(x: 5, y: 5, width: 10, height: 10), CGRect(x: 0, y: 0, width: 20, height: 20)),
                (front, CGRect(x: 15, y: 15, width: 10, height: 10), CGRect(x: 15, y: 15, width: 10, height: 10)),
            ],
            scale: 1, displayID: 9
        ))
        #expect(frame.frame == CGRect(x: 5, y: 5, width: 20, height: 20))
        #expect(frame.image.width == 25 && frame.image.height == 25)
        let overlap = try Self.pixel(of: frame.image, x: 17, y: 7)
        #expect(overlap.blue > 200 && overlap.red < 50)
    }

    @Test func regionOnThePrimaryDisplayIsMeasuredFromItsTopLeft() {
        let primary = Self.display(CGRect(x: 0, y: 0, width: 3440, height: 1440))
        let rect = CGRect(x: 100, y: 1340, width: 100, height: 50)
        #expect(AreaFrame.local(rect, on: primary) == CGRect(x: 100, y: 50, width: 100, height: 50))
    }

    @Test func onlyTheRequestedWindowOwnedByThisProcessCanBeExplicitlyIncluded() {
        #expect(ScreenCapturer.isScopedOwnWindow(requestedID: 17, actualID: 17, ownerProcessID: 42, currentProcessID: 42))
        #expect(!ScreenCapturer.isScopedOwnWindow(requestedID: 17, actualID: 18, ownerProcessID: 42, currentProcessID: 42))
        #expect(!ScreenCapturer.isScopedOwnWindow(requestedID: 17, actualID: 17, ownerProcessID: 43, currentProcessID: 42))
        #expect(!ScreenCapturer.isScopedOwnWindow(requestedID: nil, actualID: 17, ownerProcessID: 42, currentProcessID: 42))
    }

    @Test func failedExplicitLauncherLookupFallsBackToNoOwnWindowException() {
        #expect(ScreenCapturer.scopedOwnWindows(nil, requestedID: 17, currentProcessID: 42).isEmpty)
    }

    @Test func regionOnADisplayLeftOfAndAboveTheOrigin() {
        let builtIn = Self.display(CGRect(x: -2056, y: 111, width: 2056, height: 1329))
        let rect = CGRect(x: -2000, y: 200, width: 300, height: 100)
        #expect(AreaFrame.local(rect, on: builtIn) == CGRect(x: 56, y: 1140, width: 300, height: 100))
    }

    @Test func wholeDisplayMapsToItsOwnBounds() {
        let builtIn = Self.display(CGRect(x: -2056, y: 111, width: 2056, height: 1329))
        #expect(AreaFrame.local(builtIn.frame, on: builtIn) == CGRect(x: 0, y: 0, width: 2056, height: 1329))
    }

    @Test func windowsArePutTogetherWhereTheyAreNowBackToFront() {
        let notes = WindowTarget(id: 1, frame: CGRect(x: 0, y: 0, width: 100, height: 100), ownerName: "Notes", title: nil)
        let mail = WindowTarget(id: 2, frame: CGRect(x: 200, y: 0, width: 100, height: 100), ownerName: "Mail", title: nil)
        let offScreen = WindowTarget(id: 3, frame: CGRect(x: 400, y: 0, width: 50, height: 50), ownerName: "Maps", title: nil)
        // Since they were chosen, Notes was moved and made larger, Mail came to the front, and Maps left the screen
        // (closed, minimized, or on another Space).
        let notesNow = WindowTarget(id: 1, frame: CGRect(x: 50, y: 60, width: 300, height: 200), ownerName: "Notes", title: nil)
        let other = WindowTarget(id: 9, frame: CGRect(x: 0, y: 0, width: 800, height: 600), ownerName: "Safari", title: nil)
        let placed = ScreenCapturer.backToFront([notes, mail, offScreen], in: [mail, other, notesNow])
        #expect(placed.map(\.id) == [3, 1, 2])
        #expect(placed.map(\.frame) == [offScreen.frame, notesNow.frame, mail.frame])
    }

    @Test func compositeWindowsCombinesMultipleWindowsInBoundingBox() throws {
        func solidWindow(width: Int, height: Int, color: CGColor) throws -> CGImage {
            let ctx = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return try #require(ctx.makeImage())
        }
        let imgA = try solidWindow(width: 200, height: 100, color: CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        let imgB = try solidWindow(width: 100, height: 100, color: CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        let composited = try #require(ScreenCapturer.compositeWindows(
            [
                (image: imgA, windowFrame: CGRect(x: 100, y: 100, width: 100, height: 50), pixelsPerPoint: 2),
                (image: imgB, windowFrame: CGRect(x: 180, y: 120, width: 50, height: 50), pixelsPerPoint: 2),
            ],
            scale: 2,
            displayID: 9
        ))
        #expect(composited.frame == CGRect(x: 100, y: 100, width: 130, height: 70))
        #expect(composited.image.width == 260 && composited.image.height == 140)
    }
    @Test func compositeWindowsPreservesMixedDisplayScalesAndShadows() throws {
        func solid(_ width: Int, _ height: Int, _ color: CGColor) throws -> CGImage {
            let context = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(color)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return try #require(context.makeImage())
        }
        // The 2× window has a 5 pt shadow margin; the 1× window has none.
        let retina = try solid(220, 120, CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        let standard = try solid(50, 50, CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        let result = try #require(ScreenCapturer.compositeWindows([
            (image: retina, windowFrame: CGRect(x: 100, y: 100, width: 100, height: 50), pixelsPerPoint: 2),
            (image: standard, windowFrame: CGRect(x: 220, y: 100, width: 50, height: 50), pixelsPerPoint: 1),
        ], scale: 2, displayID: 9))
        #expect(result.frame == CGRect(x: 100, y: 100, width: 170, height: 50))
        #expect(result.image.width == 350 && result.image.height == 120)
        // Sample an interior portion that only the correctly scaled 1× image can fill.
        let pixel = try #require(result.image.cropping(to: CGRect(x: 330, y: 30, width: 1, height: 1)))
        let sample = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        sample.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(sample.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[2] == 255 && bytes[3] == 255)
    }


    @Test func windowsFromA2xAndA1xDisplayKeepTheirSizeTogether() throws {
        func solid(width: Int, height: Int) throws -> CGImage {
            let ctx = try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            return try #require(ctx.makeImage())
        }
        // Two windows of 100 × 50 points, one taken on a 2× display, the other on a 1× display, put together at 1×.
        let composited = try #require(ScreenCapturer.compositeWindows(
            [
                (image: try solid(width: 200, height: 100), windowFrame: CGRect(x: 0, y: 0, width: 100, height: 50), pixelsPerPoint: 2),
                (image: try solid(width: 100, height: 50), windowFrame: CGRect(x: 200, y: 0, width: 100, height: 50), pixelsPerPoint: 1),
            ],
            scale: 1,
            displayID: 9
        ))
        #expect(composited.frame == CGRect(x: 0, y: 0, width: 300, height: 50))
        #expect(composited.image.width == 300 && composited.image.height == 50)
    }

    @Test func aWindowFromALowerScaleDisplayKeepsItsSizeInPoints() throws {
        let red = try Self.solid(width: 200, height: 100, red: 1, blue: 0)
        // 50 by 50 points from a 1x display: 50 by 50 pixels, to fill 100 by 100 on the 2x canvas.
        let blue = try Self.solid(width: 50, height: 50, red: 0, blue: 1)
        let composited = try #require(ScreenCapturer.compositeWindows(
            [
                (image: red, windowFrame: CGRect(x: 100, y: 100, width: 100, height: 50), pixelsPerPoint: 2),
                (image: blue, windowFrame: CGRect(x: 180, y: 120, width: 50, height: 50), pixelsPerPoint: 1),
            ],
            scale: 2,
            displayID: 9
        ))
        #expect(composited.image.width == 260 && composited.image.height == 140)
        // The blue window's top-right corner, which it reaches only at its size in points.
        let corner = try Self.pixel(of: composited.image, x: 250, y: 10)
        #expect(corner.blue > 200 && corner.red < 50 && corner.alpha > 200)
    }

    @Test func liveWindowFrameUsesFreshSCWindowFrameFlippedToAppKitSpace() {
        let primary = Self.display(CGRect(x: 0, y: 0, width: 1440, height: 900))
        let layout = DisplayLayout(displays: [primary])
        let stale = CGRect(x: 100, y: 200, width: 400, height: 300)
        // Fresh SCWindow resized in CG coordinates (y down from primary top): top=100, height=400 -> AppKit y=400..800.
        let freshCG = CGRect(x: 120, y: 100, width: 600, height: 400)
        #expect(
            ScreenCapturer.liveWindowFrame(scWindowFrame: freshCG, fallback: stale, layout: layout)
                == CGRect(x: 120, y: 400, width: 600, height: 400)
        )
        #expect(ScreenCapturer.liveWindowFrame(scWindowFrame: .zero, fallback: stale, layout: layout) == stale)
    }

    private static func solid(width: Int, height: Int, red: CGFloat, blue: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: red, green: 0, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// The pixel at `x`, `y` from the image's top-left.
    private static func pixel(of image: CGImage, x: Int, y: Int) throws -> (red: UInt8, blue: UInt8, alpha: UInt8) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -x, y: y + 1 - image.height, width: image.width, height: image.height))
        return (bytes[0], bytes[2], bytes[3])
    }
}
