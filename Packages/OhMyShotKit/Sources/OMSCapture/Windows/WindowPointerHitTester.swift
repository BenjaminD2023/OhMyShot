import CoreGraphics
import OMSCore

/// A bit per source pixel. Keep partial opacity hittable, including translucent panels and antialiased edges.
nonisolated struct WindowAlphaMask: Sendable {
    private let width: Int
    private let height: Int
    private let pixels: [UInt8]

    init?(image: CGImage, frame: CGRect, scale: CGFloat) {
        width = image.width
        height = image.height
        // A shadow, letterbox, or stale resize cannot be mapped over the bare window bounds.
        guard scale.isFinite, scale > 0, frame.width > 0, frame.height > 0,
              abs(CGFloat(width) - frame.width * scale) <= 1,
              abs(CGFloat(height) - frame.height * scale) <= 1 else { return nil }
        let (count, overflow) = width.multipliedReportingOverflow(by: height)
        guard !overflow, count > 0, count <= 32 * 1024 * 1024,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
              ), let data = context.data else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let alpha = data.assumingMemoryBound(to: UInt8.self)
        let rowBytes = context.bytesPerRow
        var bits = [UInt8](repeating: 0, count: (count + 7) / 8)
        for y in 0..<height {
            guard !Task.isCancelled else { return nil }
            for x in 0..<width where alpha[y * rowBytes + 4 * x + 3] != 0 {
                let index = y * width + x
                bits[index / 8] |= 1 << (index % 8)
            }
        }
        pixels = bits
    }

    var byteCount: Int { pixels.count }

    func contains(_ point: CGPoint, in frame: CGRect) -> Bool {
        guard frame.contains(point) else { return false }
        let x = min(width - 1, Int((point.x - frame.minX) / frame.width * CGFloat(width)))
        // AppKit coordinates start at the bottom, bitmap rows at the top.
        let y = height - 1 - min(height - 1, Int((point.y - frame.minY) / frame.height * CGFloat(height)))
        let index = y * width + x
        return pixels[index / 8] & (1 << (index % 8)) != 0
    }
}

@MainActor
final class WindowPointerHitTester {
    private nonisolated struct Key: Hashable {
        let id: CGWindowID
        let pid: pid_t?
        let frame: CGRect

        init(_ target: WindowTarget) {
            id = target.id
            pid = target.pid
            frame = target.frame
        }
    }

    private let store: WindowSnapshotStore
    private let layout: DisplayLayout
    private let cachedSnapshot: (WindowTarget) -> WindowSnapshot?
    private let didResolve: () -> Void
    private var masks: [Key: (alpha: WindowAlphaMask, frame: CGRect)] = [:]
    private var unavailable: Set<Key> = []
    private var remainingBytes = 32 * 1024 * 1024
    private var pending: Task<Void, Never>?

    init(
        store: WindowSnapshotStore, layout: DisplayLayout = DisplayLayout(displays: []),
        cachedSnapshot: @escaping (WindowTarget) -> WindowSnapshot? = { _ in nil }, didResolve: @escaping () -> Void
    ) {
        self.store = store
        self.layout = layout
        self.cachedSnapshot = cachedSnapshot
        self.didResolve = didResolve
    }

    func hits(_ target: WindowTarget, at point: CGPoint) -> Bool {
        guard target.frame.contains(point) else { return false }
        let key = Key(target)
        if let mask = masks[key] { return mask.alpha.contains(point, in: mask.frame) }
        if pending == nil, remainingBytes > 0, !unavailable.contains(key) {
            pending = Task { [weak self, store, layout] in
                let snapshot: WindowSnapshot?
                if let cached = self?.cachedSnapshot(target), Self.canMap(cached, onto: target, in: layout) {
                    snapshot = cached
                } else {
                    snapshot = try? await store.snapshot(for: target, priority: .prefetch)
                }
                let result: (alpha: WindowAlphaMask, frame: CGRect)?
                if let snapshot, Self.canMap(snapshot, onto: target, in: layout), !Task.isCancelled {
                    let picture = snapshot.selectionPictureFrame(in: layout)
                    let scan = Task.detached(priority: .userInitiated) {
                        WindowAlphaMask(image: snapshot.frame.image, frame: picture, scale: snapshot.pixelsPerPoint)
                    }
                    let mask = await withTaskCancellationHandler {
                        await scan.value
                    } onCancel: {
                        scan.cancel()
                    }
                    result = mask.map { ($0, picture) }
                } else {
                    result = nil
                }
                guard let self, !Task.isCancelled else { return }
                pending = nil
                store.discardUnpinned()
                if let result, result.alpha.byteCount <= remainingBytes {
                    masks[key] = result
                    remainingBytes -= result.alpha.byteCount
                } else {
                    unavailable.insert(key)
                }
                didResolve()
            }
        }
        // A padded menu's WindowServer rectangle also contains its shadow. Only a resolved
        // menu body can take pointer hits; keyboard cycling and the chooser still list the menu.
        return !target.isElevatedDisplayCovering && !target.hasPaddedPopupBounds
    }

    private static func canMap(_ snapshot: WindowSnapshot, onto target: WindowTarget, in layout: DisplayLayout) -> Bool {
        let frame = snapshot.selectionFrame(in: layout)
        return frame == target.frame || (target.hasPaddedPopupBounds && target.frame.contains(frame))
    }

    func close() {
        pending?.cancel()
        store.close()
    }
}
