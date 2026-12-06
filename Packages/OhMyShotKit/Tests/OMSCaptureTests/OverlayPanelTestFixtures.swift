import AppKit
import CoreGraphics
import OMSCore
import Testing
@testable import OMSCapture

@MainActor
enum OverlayPanelTestFixtures {
    final class ManualRefreshSleeper {
        private var waiters: [CheckedContinuation<Void, Error>] = []
        private var startObservers: [(Int, CheckedContinuation<Void, Never>)] = []
        private var resumeObservers: [(Int, CheckedContinuation<Void, Never>)] = []
        private(set) var startedCount = 0
        private(set) var resumedCount = 0

        func sleep(for _: Duration) async throws {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(continuation)
                startedCount += 1
                let ready = startObservers.filter { $0.0 <= startedCount }
                startObservers.removeAll { $0.0 <= startedCount }
                ready.forEach { $0.1.resume() }
            }
            resumedCount += 1
            let ready = resumeObservers.filter { $0.0 <= resumedCount }
            resumeObservers.removeAll { $0.0 <= resumedCount }
            ready.forEach { $0.1.resume() }
        }

        func waitForSleeps(_ count: Int) async {
            guard startedCount < count else { return }
            await withCheckedContinuation { startObservers.append((count, $0)) }
        }

        func waitForResumptions(_ count: Int) async {
            guard resumedCount < count else { return }
            await withCheckedContinuation { resumeObservers.append((count, $0)) }
        }

        func advance() {
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    final class WeakPanelReference {
        weak var value: OverlayPanel?

        init(_ panel: OverlayPanel) {
            value = panel
        }
    }

    static func displays() -> [DisplayInfo] {
        [CGPoint.zero, CGPoint(x: 800, y: 0), CGPoint(x: 0, y: 600)].enumerated().map { index, origin in
            DisplayInfo(
                id: CGDirectDisplayID(index + 1), name: "Display \(index + 1)",
                frame: CGRect(origin: origin, size: CGSize(width: 800, height: 600)),
                pixelSize: CGSize(width: 800, height: 600), backingScale: 1, maximumPotentialEDR: 1
            )
        }
    }

    static func solidFrame(on display: DisplayInfo) throws -> CapturedFrame {
        let width = Int(display.pixelSize.width)
        let height = Int(display.pixelSize.height)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return CapturedFrame(image: try #require(context.makeImage()), hdrImage: nil, displayID: display.id, frame: display.frame)
    }

    static func panels(on displays: [DisplayInfo], in controller: OverlayController) throws -> [OverlayPanel] {
        try displays.map { display in
            try #require(controller.debugPanel(for: display.id))
        }
    }

    static func frameDictionary(for displays: [DisplayInfo]) throws -> [CGDirectDisplayID: CapturedFrame] {
        try Dictionary(uniqueKeysWithValues: displays.map { display in
            (display.id, try solidFrame(on: display))
        })
    }

    static func haveSameInstances(_ expected: [OverlayPanel], _ actual: [OverlayPanel]) -> Bool {
        zip(expected, actual).allSatisfy { $0.0 === $0.1 }
    }

    static func haveDifferentInstances(_ expected: [OverlayPanel], _ actual: [OverlayPanel]) -> Bool {
        zip(expected, actual).allSatisfy { $0.0 !== $0.1 }
    }

    static func waitForScheduledRefresh(_ controller: OverlayController) async {
        for _ in 0..<100 where controller.debugHasScheduledPanelRefresh {
            await Task.yield()
        }
    }

    static func waitForRefreshTaskCompletion(_ controller: OverlayController, count: Int) async {
        for _ in 0..<100 where controller.debugCompletedPanelRefreshTasks < count {
            await Task.yield()
        }
    }

    static func waitForRelease(_ panels: [WeakPanelReference]) async {
        for _ in 0..<100 where panels.contains(where: { $0.value != nil }) {
            await Task.yield()
        }
    }
}
