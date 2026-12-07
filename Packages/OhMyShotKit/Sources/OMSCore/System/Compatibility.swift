import AppKit
import CoreGraphics
import Observation

public extension NSScreen {
    /// The screen's `CGDirectDisplayID`, working on both macOS 15 and macOS 26+.
    @MainActor
    var displayID: CGDirectDisplayID? {
        if #available(macOS 26, *) {
            return cgDirectDisplayID
        }
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }
}

/// Yields the initial value of `read` and every subsequent value whenever an `@Observable` dependency read by `read`
/// changes. Uses Swift's native `Observations` on macOS 26+ and a race-free `withObservationTracking` sequence on macOS 15.
@MainActor
public func observeValues<Value: Sendable>(
    _ read: @escaping @MainActor () -> Value
) -> AnyObservedSequence<Value> {
    if #available(macOS 26, *) {
        return AnyObservedSequence(native: Observations(read))
    }
    return observeValuesTracking(read)
}

/// Yields each non-nil value of `read` as its `@Observable` dependencies change, finishing as soon as `read` returns `nil`.
@MainActor
public func observeValuesUntilNil<Value: Sendable>(
    _ read: @escaping @MainActor () -> Value?
) -> AnyObservedSequence<Value> {
    if #available(macOS 26, *) {
        let sequence = Observations.untilFinished { () -> Observations<Value, Never>.Iteration in
            if let value = read() { return .next(value) }
            return .finish
        }
        return AnyObservedSequence(native: sequence)
    }
    return observeValuesUntilNilTracking(read)
}

func observeValuesTracking<Value: Sendable>(
    _ read: @escaping @MainActor () -> Value
) -> AnyObservedSequence<Value> {
    AnyObservedSequence(tracking: { Optional(read()) })
}

func observeValuesUntilNilTracking<Value: Sendable>(
    _ read: @escaping @MainActor () -> Value?
) -> AnyObservedSequence<Value> {
    AnyObservedSequence(tracking: read)
}

/// An `AsyncSequence` backed by `Observation.Observations` on macOS 26+ and `withObservationTracking` on macOS 15.
public struct AnyObservedSequence<Element: Sendable>: AsyncSequence, Sendable {
    private let makeIteratorClosure: @Sendable () -> Iterator

    @available(macOS 26, *)
    init(native sequence: Observations<Element, Never>) {
        makeIteratorClosure = {
            var iterator = sequence.makeAsyncIterator()
            return Iterator { await iterator.next() }
        }
    }

    init(tracking read: @escaping @MainActor () -> Element?) {
        makeIteratorClosure = {
            let state = TrackingState(read: read)
            return Iterator { await state.next() }
        }
    }

    public func makeAsyncIterator() -> Iterator {
        makeIteratorClosure()
    }

    public struct Iterator: AsyncIteratorProtocol {
        private let nextClosure: () async -> Element?

        init(_ nextClosure: @escaping () async -> Element?) {
            self.nextClosure = nextClosure
        }

        public mutating func next() async -> Element? {
            await nextClosure()
        }
    }
}

@MainActor
private final class TrackingState<Element: Sendable> {
    private let read: @MainActor () -> Element?
    private var started = false
    private var finished = false
    private var pending = false
    private var waiter: CheckedContinuation<Void, Never>?

    nonisolated init(read: @escaping @MainActor () -> Element?) {
        self.read = read
    }

    func next() async -> Element? {
        guard !finished, !Task.isCancelled else { return nil }
        if started {
            await withTaskCancellationHandler {
                await waitForChange()
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel()
                }
            }
            guard !finished, !Task.isCancelled else { return nil }
        } else {
            started = true
        }
        pending = false
        let value = withObservationTracking(read) { [weak self] in
            Task { @MainActor [weak self] in
                self?.fire()
            }
        }
        if value == nil {
            finished = true
        }
        return value
    }

    private func fire() {
        if let waiter {
            self.waiter = nil
            waiter.resume()
        } else {
            pending = true
        }
    }

    private func cancel() {
        finished = true
        if let waiter {
            self.waiter = nil
            waiter.resume()
        }
    }

    private func waitForChange() async {
        if finished || pending || Task.isCancelled {
            pending = false
            return
        }
        await withCheckedContinuation { continuation in
            if finished || pending || Task.isCancelled {
                pending = false
                continuation.resume()
            } else {
                waiter = continuation
            }
        }
    }
}
