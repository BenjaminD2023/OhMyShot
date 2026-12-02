import CoreGraphics
import Darwin
import Foundation
import OMSCore

/// The pixels and their screen mapping, frozen together for one overlay session.
nonisolated public struct WindowSnapshot: Sendable {
    public let sessionID: UUID
    public let target: WindowTarget
    public let frame: CapturedFrame
    public let pictureFrame: CGRect
    public let pixelsPerPoint: CGFloat
    public let capturedAt: Date
    let isFrozenDisplayCrop: Bool

    init(
        sessionID: UUID, target: WindowTarget, frame: CapturedFrame, pictureFrame: CGRect,
        pixelsPerPoint: CGFloat, capturedAt: Date, isFrozenDisplayCrop: Bool = false
    ) {
        self.sessionID = sessionID
        self.target = target
        self.frame = frame
        self.pictureFrame = pictureFrame
        self.pixelsPerPoint = pixelsPerPoint
        self.capturedAt = capturedAt
        self.isFrozenDisplayCrop = isFrozenDisplayCrop
    }

    // A full-screen window is selected at its display bounds. Its live geometry can change as
    // the system's top bar appears during a capture, while the selection scene still uses the catalog frame.
    func selectionFrame(in layout: DisplayLayout) -> CGRect {
        let initial = target.frame
        let live = frame.frame
        guard abs(initial.width - live.width) <= 1, abs(initial.height - live.height) <= 64,
              abs(initial.minX - live.minX) <= 1, abs(initial.maxY - live.maxY) <= 64 else { return live }
        return target.fillsDisplay(in: layout) ? initial : live
    }

    public func selectionPictureFrame(in layout: DisplayLayout) -> CGRect {
        // ScreenCaptureKit can include the full-screen titlebar in a display-sized bitmap even though
        // the catalog and filter rect both describe only the content window below it.
        if let display = layout.displays.first(where: matchesDisplayBitmap) {
            return display.frame
        }
        let window = selectionFrame(in: layout)
        return pictureFrame.offsetBy(dx: window.minX - frame.frame.minX, dy: window.maxY - frame.frame.maxY)
    }

    private func matchesDisplayBitmap(_ display: DisplayInfo) -> Bool {
        let bounds = display.frame
        let window = frame.frame
        let topInset = bounds.maxY - window.maxY
        return !isFrozenDisplayCrop && topInset > 1 && window.height >= bounds.height * 0.75
            && abs(window.minX - bounds.minX) <= 1 && abs(window.maxX - bounds.maxX) <= 1
            && abs(window.minY - bounds.minY) <= 1
            && abs(CGFloat(frame.image.width) - bounds.width * pixelsPerPoint) <= 1
            && abs(CGFloat(frame.image.height) - bounds.height * pixelsPerPoint) <= 1
    }
}

extension WindowSnapshot {
    /// The sharpest selected window sets the output resolution.
    public static func outputScale(_ snapshots: [Self]) -> CGFloat {
        snapshots.map(\.pixelsPerPoint).max() ?? 1
    }

    public static func outputPictureFrame(_ snapshots: [Self], in layout: DisplayLayout? = nil) -> CGRect {
        snapshots.reduce(CGRect.null) { bounds, snapshot in
            bounds.union(layout.map { snapshot.selectionPictureFrame(in: $0) } ?? snapshot.pictureFrame)
        }
    }

    static func capturePixelSize(_ snapshots: [Self], in layout: DisplayLayout? = nil) -> CGSize? {
        if snapshots.count == 1, let image = snapshots.first?.frame.image {
            return CGSize(width: image.width, height: image.height)
        }
        return ScreenCapturer.windowCanvasSize(
            outputPictureFrame(snapshots, in: layout), scale: outputScale(snapshots), limitsCanvas: false
        )
    }

    static func fitsCompositeCanvas(_ snapshots: [Self], in layout: DisplayLayout? = nil) -> Bool {
        guard snapshots.count > 1 else { return true }
        return ScreenCapturer.windowCanvasSize(outputPictureFrame(snapshots, in: layout), scale: outputScale(snapshots)) != nil
    }

    /// Joins already captured pixels in drawing order, without looking at the desktop again.
    public static func composite(_ snapshots: [Self], in layout: DisplayLayout? = nil) -> CapturedFrame? {
        guard let sharpest = snapshots.reversed().max(by: { $0.pixelsPerPoint < $1.pixelsPerPoint }) else { return nil }
        if snapshots.count == 1 {
            guard let layout else { return sharpest.frame }
            return CapturedFrame(
                image: sharpest.frame.image, hdrImage: sharpest.frame.hdrImage, displayID: sharpest.frame.displayID,
                frame: sharpest.selectionFrame(in: layout)
            )
        }
        return ScreenCapturer.compositeWindowPictures(
            snapshots.map { snapshot in
                let content = layout.map { snapshot.selectionFrame(in: $0) } ?? snapshot.frame.frame
                let picture = layout.map { snapshot.selectionPictureFrame(in: $0) } ?? snapshot.pictureFrame
                return (snapshot.frame.image, content, picture)
            },
            scale: sharpest.pixelsPerPoint, displayID: sharpest.frame.displayID
        )
    }
}

@MainActor
final class WindowSnapshotStore {
    enum Priority {
        case prefetch, selection
    }

    enum StoreError: Error, Equatable {
        case invalidSnapshot
        case budgetExceeded
    }

    private nonisolated struct WindowKey: Hashable {
        let id: CGWindowID
        let pid: pid_t?

        init(_ target: WindowTarget) {
            id = target.id
            pid = target.pid
        }
    }

    private struct Entry {
        let snapshot: WindowSnapshot
        let bytes: Int
        var pinned: Bool
        var isStartup = false
    }

    private struct Waiter {
        let priority: Priority
        let continuation: CheckedContinuation<WindowSnapshot, any Error>
    }

    private final class Request {
        let id = UUID()
        var waiters: [UUID: Waiter] = [:]

        var priority: Priority {
            waiters.values.contains { $0.priority == .selection } ? .selection : .prefetch
        }
    }

    private let sessionID: UUID
    private let scheduler: WindowSnapshotScheduler
    private let budgetBytes: Int
    private let capture: @MainActor (WindowTarget) async throws -> WindowSnapshot
    private var entries: [WindowKey: Entry] = [:]
    private var recency: [WindowKey] = []
    private var usedBytes = 0
    private var requests: [WindowKey: Request] = [:]
    private var isClosed = false

    init(
        sessionID: UUID, scheduler: WindowSnapshotScheduler, budgetBytes: Int = 192 * 1024 * 1024,
        capture: @escaping @MainActor (WindowTarget) async throws -> WindowSnapshot
    ) {
        self.sessionID = sessionID
        self.scheduler = scheduler
        self.budgetBytes = max(0, budgetBytes)
        self.capture = capture
    }

    func snapshot(for target: WindowTarget, priority: Priority) async throws -> WindowSnapshot {
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        if let snapshot = cached(target) { return snapshot }

        let snapshot = try await requestSnapshot(for: target, priority: priority)
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        return snapshot
    }

    private func requestSnapshot(for target: WindowTarget, priority: Priority) async throws -> WindowSnapshot {
        let key = WindowKey(target)
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let waiter = Waiter(priority: priority, continuation: continuation)
                if let request = requests[key] {
                    request.waiters[waiterID] = waiter
                    scheduler.setPriority(request.priority, for: request.id)
                } else {
                    let request = Request()
                    request.waiters[waiterID] = waiter
                    requests[key] = request
                    scheduler.enqueue(id: request.id, priority: priority) { [weak self, capture] in
                        let result: Result<WindowSnapshot, any Error>
                        do {
                            result = .success(try await capture(target))
                        } catch {
                            result = .failure(error)
                        }
                        self?.finish(request, for: key, with: result)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancelWaiter(waiterID, for: key) }
        }
    }

    func peek(_ target: WindowTarget) -> WindowSnapshot? {
        entries[WindowKey(target)]?.snapshot
    }

    func cached(_ target: WindowTarget) -> WindowSnapshot? {
        let key = WindowKey(target)
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.snapshot
    }

    func pin(_ snapshot: WindowSnapshot) throws {
        guard !isClosed else { throw CancellationError() }
        guard snapshot.sessionID == sessionID else { throw StoreError.invalidSnapshot }
        try insert(snapshot, for: WindowKey(snapshot.target), pinned: true)
    }

    func retainStartupSnapshot(_ snapshot: WindowSnapshot) {
        let key = WindowKey(snapshot.target)
        guard entries[key]?.snapshot.frame.image === snapshot.frame.image else { return }
        entries[key]?.isStartup = true
    }

    func retainPins(for targets: [WindowTarget]) {
        let retained = Set(targets.map(WindowKey.init))
        for key in recency where !retained.contains(key) {
            entries[key]?.pinned = false
        }
    }

    func discardUnpinned() {
        for key in recency where entries[key]?.pinned == false {
            if let entry = entries.removeValue(forKey: key) { usedBytes -= entry.bytes }
        }
        recency.removeAll { entries[$0] == nil }

        // Removing the request invalidates its completion even if a fresh request uses the same key.
        for key in Array(requests.keys) where entries[key]?.pinned != true {
            cancelRequest(for: key)
        }
    }

    func close() {
        isClosed = true
        for key in Array(requests.keys) {
            cancelRequest(for: key)
        }
        entries.removeAll()
        recency.removeAll()
        usedBytes = 0
    }

    private func cancelRequest(for key: WindowKey) {
        guard let request = requests.removeValue(forKey: key) else { return }
        scheduler.removeQueued(request.id)
        for waiter in request.waiters.values {
            waiter.continuation.resume(throwing: CancellationError())
        }
        request.waiters.removeAll()
    }

    private func cancelWaiter(_ id: UUID, for key: WindowKey) {
        guard let request = requests[key], let waiter = request.waiters.removeValue(forKey: id) else { return }
        if request.waiters.isEmpty, scheduler.removeQueued(request.id) {
            requests.removeValue(forKey: key)
        } else {
            scheduler.setPriority(request.priority, for: request.id)
        }
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func finish(
        _ request: Request, for key: WindowKey, with result: Result<WindowSnapshot, any Error>
    ) {
        guard requests[key] === request else { return }
        requests.removeValue(forKey: key)
        guard !request.waiters.isEmpty else { return }
        let stored = result.flatMap { snapshot in
            Result {
                guard snapshot.sessionID == sessionID, WindowKey(snapshot.target) == key else {
                    throw StoreError.invalidSnapshot
                }
                // A caller can pin earlier pixels while a new capture is in progress.
                if let entry = entries[key], entry.pinned {
                    touch(key)
                    return entry.snapshot
                }
                try insert(snapshot, for: key, pinned: false)
                return snapshot
            }
        }
        for waiter in request.waiters.values {
            waiter.continuation.resume(with: stored)
        }
    }

    private func insert(_ snapshot: WindowSnapshot, for key: WindowKey, pinned: Bool) throws {
        guard let bytes = Self.byteCost(snapshot.frame) else { throw StoreError.budgetExceeded }
        let pinnedBytes = entries.reduce(0) { total, item in
            total + (item.key != key && item.value.pinned ? item.value.bytes : 0)
        }
        guard bytes <= budgetBytes - pinnedBytes else { throw StoreError.budgetExceeded }

        let old = entries.removeValue(forKey: key)
        if let old { usedBytes -= old.bytes }
        while usedBytes > budgetBytes - bytes,
              let victim = recency.first(where: { entries[$0]?.pinned == false && entries[$0]?.isStartup == false })
                ?? recency.first(where: { entries[$0]?.pinned == false }),
              let entry = entries.removeValue(forKey: victim) {
            recency.removeAll { $0 == victim }
            usedBytes -= entry.bytes
        }
        entries[key] = Entry(snapshot: snapshot, bytes: bytes, pinned: pinned, isStartup: old?.isStartup ?? false)
        usedBytes += bytes
        touch(key)
    }

    private func touch(_ key: WindowKey) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private static func byteCost(_ frame: CapturedFrame) -> Int? {
        let (sdr, sdrOverflow) = frame.image.bytesPerRow.multipliedReportingOverflow(by: frame.image.height)
        guard !sdrOverflow else { return nil }
        guard let hdr = frame.hdrImage else { return sdr }
        let (hdrBytes, hdrOverflow) = hdr.bytesPerRow.multipliedReportingOverflow(by: hdr.height)
        let (total, sumOverflow) = sdr.addingReportingOverflow(hdrBytes)
        return hdrOverflow || sumOverflow ? nil : total
    }
}

/// Shared by overlay sessions so an old capture still holds its slot until ScreenCaptureKit returns.
@MainActor
final class WindowSnapshotScheduler {
    private struct Job {
        let id: UUID
        var priority: WindowSnapshotStore.Priority
        let run: @MainActor () async -> Void
    }

    private var queued: [Job] = []
    private var isDraining = false

    fileprivate func enqueue(
        id: UUID, priority: WindowSnapshotStore.Priority, run: @escaping @MainActor () async -> Void
    ) {
        queued.append(Job(id: id, priority: priority, run: run))
        guard !isDraining else { return }
        isDraining = true
        // This worker owns the actual capture lifetime independently of any waiter.
        Task {
            while !queued.isEmpty {
                let next = queued.firstIndex { $0.priority == .selection } ?? queued.startIndex
                await queued.remove(at: next).run()
            }
            isDraining = false
        }
    }

    fileprivate func setPriority(_ priority: WindowSnapshotStore.Priority, for id: UUID) {
        if let index = queued.firstIndex(where: { $0.id == id }) {
            queued[index].priority = priority
        }
    }

    @discardableResult
    fileprivate func removeQueued(_ id: UUID) -> Bool {
        guard let index = queued.firstIndex(where: { $0.id == id }) else { return false }
        queued.remove(at: index)
        return true
    }
}
