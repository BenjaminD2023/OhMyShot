import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import OMSCapture

@MainActor
struct WindowSnapshotStoreTests {
    private enum TestError: Error {
        case captureFailed
    }

    private static let image = CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 32,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!.makeImage()!

    private func target(_ id: CGWindowID, pid: pid_t? = 100) -> WindowTarget {
        WindowTarget(id: id, frame: CGRect(x: 0, y: 0, width: 4, height: 4), ownerName: "Test", title: nil, pid: pid)
    }

    private static func snapshot(_ target: WindowTarget, session: UUID, serial: Int, hdr: Bool = false) -> WindowSnapshot {
        WindowSnapshot(
            sessionID: session, target: target,
            frame: CapturedFrame(image: image, hdrImage: hdr ? image : nil, displayID: 1, frame: target.frame),
            pictureFrame: target.frame, pixelsPerPoint: 1, capturedAt: Date(timeIntervalSince1970: Double(serial))
        )
    }

    @Test func capturePixelSizeIncludesSnapshotShadows() {
        let session = UUID()
        let firstTarget = target(1)
        let secondTarget = target(2)
        let first = WindowSnapshot(
            sessionID: session, target: firstTarget,
            frame: CapturedFrame(image: Self.image, hdrImage: nil, displayID: 1, frame: firstTarget.frame),
            pictureFrame: CGRect(x: 0, y: 0, width: 6, height: 5), pixelsPerPoint: 1, capturedAt: Date()
        )
        let second = WindowSnapshot(
            sessionID: session, target: secondTarget,
            frame: CapturedFrame(image: Self.image, hdrImage: nil, displayID: 1, frame: secondTarget.frame),
            pictureFrame: CGRect(x: 5, y: 0, width: 6, height: 5), pixelsPerPoint: 1, capturedAt: Date()
        )
        #expect(WindowSnapshot.capturePixelSize([first]) == CGSize(width: 4, height: 4))
        #expect(WindowSnapshot.capturePixelSize([first, second]) == CGSize(width: 11, height: 5))
    }

    @Test func cacheUsesWindowIDAndPIDAndRefreshesLRUOnRead() async throws {
        let session = UUID()
        let bytes = Self.image.bytesPerRow * Self.image.height
        var captures = 0
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler(), budgetBytes: 2 * bytes) {
            captures += 1
            return Self.snapshot($0, session: session, serial: captures)
        }
        let first = target(1)
        let second = target(2)
        let reusedID = target(1, pid: 200)
        let original = try await store.snapshot(for: first, priority: .prefetch)
        _ = try await store.snapshot(for: second, priority: .prefetch)
        #expect(store.cached(reusedID) == nil)
        #expect(store.cached(target(1, pid: nil)) == nil)
        #expect(store.cached(first)?.capturedAt == original.capturedAt)
        let replacement = try await store.snapshot(for: reusedID, priority: .selection)
        #expect(replacement.target.pid == 200)
        #expect(store.cached(second) == nil)
        let hit = try await store.snapshot(for: first, priority: .selection)
        #expect(hit.capturedAt == original.capturedAt)
        #expect(captures == 3)
    }

    @Test func pinnedImagesUseByteBudgetAndReleasingPinsAllowsRetry() async throws {
        let session = UUID()
        let bytes = Self.image.bytesPerRow * Self.image.height
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler(), budgetBytes: 2 * bytes) {
            Self.snapshot($0, session: session, serial: 1, hdr: $0.id == 2)
        }
        let first = target(1)
        let second = target(2)
        let pinned = try await store.snapshot(for: first, priority: .selection)
        try store.pin(pinned)
        store.retainPins(for: [first])
        await #expect(throws: WindowSnapshotStore.StoreError.budgetExceeded) {
            try await store.snapshot(for: second, priority: .selection)
        }
        #expect(store.cached(first) != nil)
        #expect(store.cached(second) == nil)
        store.retainPins(for: [target(1, pid: 200)])
        let hdr = try await store.snapshot(for: second, priority: .selection)
        #expect(store.cached(first) == nil)
        #expect(store.cached(second)?.frame.hdrImage != nil)
        try store.pin(hdr)
        #expect(throws: WindowSnapshotStore.StoreError.budgetExceeded) { try store.pin(pinned) }
        #expect(store.cached(second) != nil)
    }

    @Test func invalidAndFailedCapturesCanBeRetried() async throws {
        let session = UUID()
        let oldSession = UUID()
        let window = target(1)
        let wrongPID = target(1, pid: 200)
        let state = RetryCaptureState()
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) {
            state.attempts += 1
            return try Self.snapshotForRetry(
                $0, attempt: state.attempts, session: session, oldSession: oldSession, wrongPID: wrongPID
            )
        }
        await #expect(throws: TestError.captureFailed) { try await store.snapshot(for: window, priority: .selection) }
        await expectInvalidSnapshot(from: store, for: window)
        await expectInvalidSnapshot(from: store, for: window)
        #expect(store.cached(window) == nil)
        #expect(throws: WindowSnapshotStore.StoreError.invalidSnapshot) {
            try store.pin(Self.snapshot(window, session: oldSession, serial: 0))
        }
        _ = try await store.snapshot(for: window, priority: .selection)
        #expect(state.attempts == 4)
        store.close()
        #expect(store.cached(window) == nil)
        await #expect(throws: CancellationError.self) { try await store.snapshot(for: window, priority: .selection) }
    }

    private final class RetryCaptureState {
        var attempts = 0
    }

    private static func snapshotForRetry(
        _ target: WindowTarget, attempt: Int, session: UUID, oldSession: UUID, wrongPID: WindowTarget
    ) throws -> WindowSnapshot {
        switch attempt {
        case 1:
            throw TestError.captureFailed
        case 2:
            return snapshot(target, session: oldSession, serial: attempt)
        case 3:
            return snapshot(wrongPID, session: session, serial: attempt)
        default:
            return snapshot(target, session: session, serial: attempt)
        }
    }

    private func expectInvalidSnapshot(from store: WindowSnapshotStore, for target: WindowTarget) async {
        await #expect(throws: WindowSnapshotStore.StoreError.invalidSnapshot) {
            try await store.snapshot(for: target, priority: .selection)
        }
    }

    private final class CaptureGate {
        var calls: [CGWindowID] = []
        var active = 0
        var peak = 0
        var wasCancelled = false
        var blocked: CheckedContinuation<Void, Never>?

        func capture(_ target: WindowTarget, session: UUID) async -> WindowSnapshot {
            calls.append(target.id)
            let serial = calls.count
            active += 1
            peak = max(peak, active)
            if target.id == 1, !calls.dropLast().contains(1) {
                await withCheckedContinuation { blocked = $0 }
            }
            wasCancelled = wasCancelled || Task.isCancelled
            active -= 1
            return WindowSnapshotStoreTests.snapshot(target, session: session, serial: serial)
        }

        func release() {
            blocked?.resume()
            blocked = nil
        }
    }

    private func begin(
        _ store: WindowSnapshotStore, _ target: WindowTarget, priority: WindowSnapshotStore.Priority
    ) async -> Task<WindowSnapshot, any Error> {
        // The child signals on MainActor, then registers the request before it suspends.
        let (signal, started) = AsyncStream<Void>.makeStream()
        let task = Task {
            started.yield(())
            started.finish()
            return try await store.snapshot(for: target, priority: priority)
        }
        for await _ in signal { break }
        return task
    }

    private func waitForCapture(_ gate: CaptureGate) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while gate.blocked == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        try #require(gate.blocked != nil)
    }

    @Test func cancellingOneWaiterKeepsSharedCaptureAndItsSlot() async throws {
        let gate = CaptureGate()
        let session = UUID()
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) {
            await gate.capture($0, session: session)
        }
        defer {
            store.close()
            gate.release()
        }
        let first = await begin(store, target(1), priority: .prefetch)
        try await waitForCapture(gate)
        let shared = await begin(store, target(1), priority: .selection)
        first.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        let next = await begin(store, target(2), priority: .selection)
        #expect(gate.calls == [1])
        gate.release()
        let sharedSnapshot = try await shared.value
        #expect(store.cached(target(1))?.capturedAt == sharedSnapshot.capturedAt)
        _ = try await next.value
        #expect(gate.calls == [1, 2])
        #expect(gate.peak == 1)
        #expect(!gate.wasCancelled)
    }

    @Test func refreshDropsUnpinnedEntriesAndInvalidatesOutstandingRequests() async throws {
        let gate = CaptureGate()
        let session = UUID()
        let store = WindowSnapshotStore(sessionID: session, scheduler: WindowSnapshotScheduler()) {
            await gate.capture($0, session: session)
        }
        defer {
            store.close()
            gate.release()
        }
        let pinned = try await store.snapshot(for: target(2), priority: .selection)
        try store.pin(pinned)
        _ = try await store.snapshot(for: target(3), priority: .prefetch)
        let running = await begin(store, target(1), priority: .prefetch)
        try await waitForCapture(gate)
        let queued = await begin(store, target(4), priority: .prefetch)
        store.discardUnpinned()
        await #expect(throws: CancellationError.self) { try await running.value }
        await #expect(throws: CancellationError.self) { try await queued.value }
        #expect(store.cached(target(2))?.capturedAt == pinned.capturedAt)
        #expect(store.cached(target(3)) == nil)

        let fresh = await begin(store, target(1), priority: .selection)
        #expect(gate.calls == [2, 3, 1])
        gate.release()
        let refreshed = try await fresh.value
        #expect(refreshed.capturedAt == Date(timeIntervalSince1970: 4))
        #expect(store.cached(target(1))?.capturedAt == refreshed.capturedAt)
        #expect(gate.calls == [2, 3, 1, 1])
        #expect(gate.peak == 1)
        #expect(!gate.wasCancelled)
    }

    @Test func closingOldSessionKeepsActualSlotAndNewSelectionsRunBeforePrefetch() async throws {
        let gate = CaptureGate()
        let scheduler = WindowSnapshotScheduler()
        let oldID = UUID()
        let newID = UUID()
        let old = WindowSnapshotStore(sessionID: oldID, scheduler: scheduler) {
            await gate.capture($0, session: oldID)
        }
        let new = WindowSnapshotStore(sessionID: newID, scheduler: scheduler) {
            await gate.capture($0, session: newID)
        }
        defer {
            old.close()
            new.close()
            gate.release()
        }
        let running = await begin(old, target(1), priority: .prefetch)
        try await waitForCapture(gate)
        let oldQueued = await begin(old, target(2), priority: .selection)
        old.close()
        await #expect(throws: CancellationError.self) { try await running.value }
        await #expect(throws: CancellationError.self) { try await oldQueued.value }
        let prefetch = await begin(new, target(3), priority: .prefetch)
        let promoted = await begin(new, target(4), priority: .prefetch)
        let cancelled = await begin(new, target(5), priority: .selection)
        let selected = await begin(new, target(4), priority: .selection)
        let laterSelection = await begin(new, target(6), priority: .selection)
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(gate.calls == [1])
        gate.release()
        let promotedSnapshot = try await promoted.value
        let selectedSnapshot = try await selected.value
        #expect(promotedSnapshot.capturedAt == selectedSnapshot.capturedAt)
        #expect(selectedSnapshot.sessionID == newID)
        _ = try await laterSelection.value
        _ = try await prefetch.value
        #expect(gate.calls == [1, 4, 6, 3])
        #expect(gate.peak == 1)
        #expect(!gate.wasCancelled)
        #expect(old.cached(target(1)) == nil)
        #expect(new.cached(target(1)) == nil)
    }
}
