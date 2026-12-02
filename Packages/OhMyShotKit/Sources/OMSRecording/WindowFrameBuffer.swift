import CoreMedia
import Foundation

final class WindowFrameBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = 0
    private var admission: WindowFrameAdmission
    private var buffering = false
    private var newest: CMSampleBuffer?
    private var bridgeTimes: ClosedRange<CMTime>?
    private var lastIsolatedTime: CMTime?

    init(admission: WindowFrameAdmission) {
        self.admission = admission
    }

    @discardableResult
    func reset(to admission: WindowFrameAdmission, buffering: Bool = false, bridgeFrom: CMTime? = nil) -> Int {
        lock.withLock {
            generation &+= 1
            self.admission = admission
            self.buffering = buffering
            bridgeTimes = bridgeFrom.map { $0...($0 + CMTime(value: 1, timescale: 1)) }
            newest = nil
            return generation
        }
    }

    func endBridge(generation: Int) {
        lock.withLock {
            if self.generation == generation { bridgeTimes = nil }
        }
    }

    func receiveIsolated(_ sample: CMSampleBuffer, generation: Int, now: CMTime, append: (CMSampleBuffer) -> Void) {
        let time = sample.presentationTimeStamp
        lock.withLock {
            guard self.generation == generation, buffering, let bridgeTimes, bridgeTimes.contains(now),
                  time.isNumeric, bridgeTimes.contains(time), time <= now, isAfterLastIsolated(time) else { return }
            lastIsolatedTime = time
            append(sample)
        }
    }

    private func isAfterLastIsolated(_ time: CMTime) -> Bool {
        lastIsolatedTime.map { time > $0 } ?? true
    }

    func receive(_ sample: CMSampleBuffer, append: (CMSampleBuffer) -> Void) {
        let context = lock.withLock { () -> (WindowFrameAdmission, Int)? in
            guard buffering else { return (admission, generation) }
            let time = sample.presentationTimeStamp
            if time.isNumeric, newest.map({ time > $0.presentationTimeStamp }) ?? true { newest = sample }
            return nil
        }
        guard let (policy, generation) = context else { return }
        write(sample, policy: policy, generation: generation, append: append)
    }

    func abandon(generation: Int) {
        lock.withLock {
            guard self.generation == generation, buffering else { return }
            buffering = false
            newest = nil
        }
    }

    func resume(with policy: WindowFrameAdmission, generation: Int, append: (CMSampleBuffer) -> Void) {
        let sample = lock.withLock { () -> CMSampleBuffer? in
            guard self.generation == generation, buffering else { return nil }
            admission = policy
            buffering = false
            defer { newest = nil }
            return newest
        }
        if let sample { write(sample, policy: policy, generation: generation, append: append) }
    }

    private func write(_ sample: CMSampleBuffer, policy: WindowFrameAdmission, generation: Int,
                       append: (CMSampleBuffer) -> Void) {
        guard policy.accepts(sample.presentationTimeStamp) else { return }
        lock.withLock {
            if self.generation == generation, isAfterLastIsolated(sample.presentationTimeStamp) { append(sample) }
        }
    }
}
