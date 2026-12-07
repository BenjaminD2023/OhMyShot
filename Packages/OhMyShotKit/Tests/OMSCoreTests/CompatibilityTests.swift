import AppKit
import Observation
import Testing
@testable import OMSCore

@MainActor
@Observable
private final class ObservedCounter {
    var value: Int? = 0
}

@MainActor
struct CompatibilityTests {
    @Test func observeValuesTrackingEmitsInitialAndUpdates() async {
        let counter = ObservedCounter()
        var received: [Int] = []
        let task = Task { @MainActor in
            for await value in observeValuesTracking({ counter.value ?? -1 }) {
                received.append(value)
                if received.count == 3 { break }
            }
        }
        while received.count < 1 { await Task.yield() }
        counter.value = 1
        while received.count < 2 { await Task.yield() }
        counter.value = 2
        await task.value
        #expect(received == [0, 1, 2])
    }

    @Test func observeValuesUntilNilTrackingStopsWhenNil() async {
        let counter = ObservedCounter()
        var received: [Int] = []
        let task = Task { @MainActor in
            for await value in observeValuesUntilNilTracking({ counter.value }) {
                received.append(value)
            }
        }
        while received.count < 1 { await Task.yield() }
        counter.value = 10
        while received.count < 2 { await Task.yield() }
        counter.value = nil
        await task.value
        #expect(received == [0, 10])
    }

    @Test func screenDisplayIDMatchesMainScreen() {
        if let screen = NSScreen.main {
            #expect(screen.displayID != nil)
        }
    }
}
