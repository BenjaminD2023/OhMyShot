import CoreGraphics
import CoreMedia
import Foundation
import OMSCore

public typealias WindowTrackingValidity = @MainActor () -> Bool

enum WindowFrameAdmission: Sendable {
    case unrestricted, blocked
    case window(WindowTrackingSource, from: CMTime, read: @Sendable () -> WindowCaptureScene?)

    func accepts(_ time: CMTime) -> Bool {
        switch self {
        case .unrestricted: return true
        case .blocked: return false
        case let .window(source, from, read):
            guard time.isNumeric, time >= from else { return false }
            if source.displayFrame == nil { return true }
            return read().map(source.permits) ?? false
        }
    }
}

public struct WindowTrackingSource: Equatable, Sendable {
    public var windowFrame: CGRect?
    public let displayFrame: CGRect?
    public init(windowFrame: CGRect?, displayFrame: CGRect?) {
        self.windowFrame = windowFrame
        self.displayFrame = displayFrame
    }

    func permits(_ scene: WindowCaptureScene) -> Bool {
        displayFrame == nil || (scene.frame == windowFrame && crop(for: scene) != nil)
    }

    func crop(for scene: WindowCaptureScene) -> CGRect? {
        guard let displayFrame, scene.isOnScreen, displayFrame.contains(scene.frame) else { return nil }
        return scene.frame.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
    }
}

struct WindowTrackingPlan {
    enum Update: Equatable {
        case none, crop(CGRect), isolate, restore(CGRect), refresh
    }

    private(set) var applied: WindowTrackingSource
    private var resolvedScene: WindowCaptureScene?
    private var nextRefresh: ContinuousClock.Instant?
    private var retryAt: ContinuousClock.Instant?
    private var retryDelay: Duration = .milliseconds(250)
    private enum Repair: Equatable { case refresh, crop, cachedFilter }
    private var repair: Repair?
    private let supportsMotion: Bool
    private(set) var motionBackdrop: WindowTrackingSource?
    private var previousFrame: CGRect?
    private var unconfirmedFrame: CGRect?
    private var lastMove: ContinuousClock.Instant?

    var pollInterval: Duration { unconfirmedFrame == nil ? .milliseconds(50) : .milliseconds(20) }

    init(applied: WindowTrackingSource, supportsMotion: Bool = false) {
        self.applied = applied
        self.supportsMotion = supportsMotion
        previousFrame = applied.windowFrame
    }

    mutating func update(for scene: WindowCaptureScene, at now: ContinuousClock.Instant) -> Update {
        if previousFrame != scene.frame {
            previousFrame = scene.frame
            lastMove = now
        }
        if let retryAt, now < retryAt { return .none }
        if repair == .refresh { return pacedRefresh(at: now) }
        if let motionBackdrop {
            return settleMotion(on: motionBackdrop, scene: scene, at: now)
        }
        return updateCapture(for: scene, at: now)
    }

    private mutating func updateCapture(for scene: WindowCaptureScene, at now: ContinuousClock.Instant) -> Update {
        if repair == .cachedFilter { return .isolate }
        if let rect = applied.crop(for: scene) { return updateCrop(rect, frame: scene.frame) }
        unconfirmedFrame = nil
        if !scene.isOnScreen { return updateHidden(at: now) }
        if applied.displayFrame == nil, resolvedScene == scene { return .none }
        return pacedRefresh(at: now)
    }

    private mutating func updateHidden(at now: ContinuousClock.Instant) -> Update {
        guard applied.displayFrame != nil else {
            resolvedScene = nil
            return .none
        }
        return supportsMotion ? .isolate : pacedRefresh(at: now)
    }

    private mutating func updateCrop(_ rect: CGRect, frame: CGRect) -> Update {
        let candidate = unconfirmedFrame
        unconfirmedFrame = nil
        if repair == .crop { return .crop(rect) }
        guard frame != applied.windowFrame else { return .none }
        guard supportsMotion else { return .crop(rect) }
        if let candidate { return frame == candidate ? .crop(rect) : .isolate }
        unconfirmedFrame = frame
        return .none
    }

    private mutating func settleMotion(on backdrop: WindowTrackingSource, scene: WindowCaptureScene, at now: ContinuousClock.Instant) -> Update {
        let stillMoving = lastMove.map { now - $0 < .milliseconds(120) } ?? false
        if !scene.isOnScreen || stillMoving { return repair == .cachedFilter ? .isolate : .none }
        if let rect = backdrop.crop(for: scene) { return .restore(rect) }
        return pacedRefresh(at: now)
    }

    private mutating func pacedRefresh(at now: ContinuousClock.Instant) -> Update {
        if let nextRefresh, now < nextRefresh { return .none }
        nextRefresh = now.advanced(by: .milliseconds(250))
        return .refresh
    }

    mutating func succeeded(_ source: WindowTrackingSource, scene: WindowCaptureScene, update: Update = .refresh) {
        motionBackdrop = update == .isolate ? (motionBackdrop ?? applied) : nil
        applied = source
        resolvedScene = update == .refresh && source.windowFrame != scene.frame ? nil : scene
        repair = nil
        retryDelay = .milliseconds(250)
        retryAt = nil
    }

    mutating func failed(_ update: Update, at now: ContinuousClock.Instant) {
        switch update {
        case .isolate, .restore: repair = .cachedFilter
        case .refresh: repair = .refresh
        case .crop: repair = .crop
        case .none: return
        }
        retryAt = now.advanced(by: retryDelay)
        retryDelay = min(.seconds(2), retryDelay * 2)
    }
}

@MainActor
final class WindowRecordingTracker {
    typealias Refresh = @MainActor (@escaping WindowTrackingValidity) async throws -> WindowTrackingSource
    typealias Crop = @MainActor (CGRect, @escaping WindowTrackingValidity) async throws -> Void
    typealias CachedFilter = @MainActor (CGRect?, @escaping WindowTrackingValidity) async throws -> Void

    private var task: Task<Void, Never>?
    private var active = true
    private var plan: WindowTrackingPlan
    private let current: WindowTrackingValidity
    private let read: @Sendable () -> WindowCaptureScene?
    private let crop: Crop
    private let cachedFilter: CachedFilter?
    private let refresh: Refresh
    private let didApply: @MainActor (WindowTrackingSource) -> Void
    private let onTargetClosed: @MainActor () -> Void
    private let onFailure: @MainActor (any Error) -> Void
    private let now: @MainActor () -> ContinuousClock.Instant
    private var consecutiveFailures = 0
    private var missedLastTick = false

    init(
        applied: WindowTrackingSource, isCurrent: @escaping WindowTrackingValidity,
        read: @escaping @Sendable () -> WindowCaptureScene?,
        crop: @escaping Crop, cachedFilter: CachedFilter? = nil, refresh: @escaping Refresh,
        didApply: @escaping @MainActor (WindowTrackingSource) -> Void, onTargetClosed: @escaping @MainActor () -> Void = {},
        onFailure: @escaping @MainActor (any Error) -> Void, now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        plan = WindowTrackingPlan(applied: applied, supportsMotion: cachedFilter != nil)
        current = isCurrent
        self.read = read
        self.crop = crop
        self.cachedFilter = cachedFilter
        self.refresh = refresh
        self.didApply = didApply
        self.onTargetClosed = onTargetClosed
        self.onFailure = onFailure
        self.now = now
    }

    func start() {
        task = Task { [weak self] in
            while self?.isCurrent == true {
                await self?.tick()
                guard let interval = self?.plan.pollInterval else { return }
                do { try await Task.sleep(for: interval) } catch { return }
            }
        }
    }

    func cancel() {
        active = false
        task?.cancel()
        task = nil
    }

    deinit { task?.cancel() }

    private var isCurrent: Bool { active && !Task.isCancelled && current() }

    func tick() async {
        guard isCurrent else { return }
        let observation = await Self.sample(read)
        guard isCurrent else { return }
        guard let scene = observation else { return targetMissing() }
        missedLastTick = false
        await reconcile(scene)
    }

    private func targetMissing() {
        if missedLastTick {
            cancel()
            onTargetClosed()
        }
        missedLastTick = true
    }

    private func reconcile(_ scene: WindowCaptureScene) async {
        let update = plan.update(for: scene, at: now())
        let valid: WindowTrackingValidity = { [weak self] in self?.isCurrent == true }
        do {
            guard let source = try await apply(update, scene: scene, valid: valid), valid() else { return }
            plan.succeeded(source, scene: scene, update: update)
            consecutiveFailures = 0
            didApply(source)
        } catch {
            guard valid() else { return }
            consecutiveFailures += 1
            if consecutiveFailures == 5 {
                cancel()
                onFailure(error)
            } else {
                plan.failed(update, at: now())
            }
        }
    }

    private func apply(_ update: WindowTrackingPlan.Update, scene: WindowCaptureScene,
                       valid: @escaping WindowTrackingValidity) async throws -> WindowTrackingSource? {
        switch update {
        case .none: return nil
        case .crop(let rect):
            try await crop(rect, valid)
            var source = plan.applied
            source.windowFrame = scene.frame
            return source
        case .isolate:
            try await cachedFilter?(nil, valid)
            return .init(windowFrame: scene.frame, displayFrame: nil)
        case .restore(let rect):
            try await cachedFilter?(rect, valid)
            var source = plan.motionBackdrop
            source?.windowFrame = scene.frame
            return source
        case .refresh:
            return try await refresh(valid)
        }
    }

    @concurrent private static func sample(_ read: @Sendable () -> WindowCaptureScene?) async -> WindowCaptureScene? {
        read()
    }
}
