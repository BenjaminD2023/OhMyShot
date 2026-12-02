import CoreGraphics
import Testing
@testable import OMSCore

struct WindowCaptureSceneTests {
    let frame = CGRect(x: -500, y: 120, width: 300, height: 240)

    private func row(_ id: CGWindowID, _ rect: CGRect, layer: Int = 0, pid: pid_t = 78) -> [String: Any] {
        [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
         kCGWindowLayer as String: layer, kCGWindowBounds as String: rect.dictionaryRepresentation,
         kCGWindowIsOnscreen as String: true]
    }

    @Test func aVisibleTargetDoesNotEnumerateHiddenWindows() throws {
        var calls: [CGWindowListOption] = []
        let scene = WindowCaptureScene.read(windowID: 1, expectedPID: 78) { option in
            calls.append(option)
            return [row(2, frame, pid: 55), row(1, frame)]
        }
        #expect(scene?.frame == frame && scene?.isOnScreen == true)
        #expect(calls == [.optionOnScreenOnly])
    }

    @Test func aMinimizedTargetIsFoundInAllWindowsAndOnlyADestroyedTargetIsMissing() {
        var hidden = row(1, frame)
        hidden.removeValue(forKey: kCGWindowIsOnscreen as String)
        for exists in [true, false] {
            var calls: [CGWindowListOption] = []
            let scene = WindowCaptureScene.read(windowID: 1, expectedPID: 78) { option in
                calls.append(option)
                return exists && option == .optionAll ? [hidden] : []
            }
            #expect(calls == [.optionOnScreenOnly, .optionAll])
            #expect(scene == (exists ? WindowCaptureScene(frame: frame, pid: 78, isOnScreen: false) : nil))
        }
    }

    @Test func missingOrReusedWindowIDsCannotMatch() {
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 1, expectedPID: 12) == nil)
        #expect(WindowCaptureScene.scene(in: [row(1, frame)], windowID: 2, expectedPID: nil) == nil)
    }

    @Test func aWindowWithoutTheOnscreenKeyIsNotVisible() throws {
        var target = row(1, frame)
        target.removeValue(forKey: kCGWindowIsOnscreen as String)
        let scene = try #require(WindowCaptureScene.scene(in: [row(3, frame), target], windowID: 1, expectedPID: nil))
        #expect(!scene.isOnScreen)
    }
}
