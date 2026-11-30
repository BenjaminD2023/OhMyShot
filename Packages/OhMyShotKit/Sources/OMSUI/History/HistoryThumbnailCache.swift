import CoreGraphics
import Foundation

struct HistoryThumbnailCache {
    let byteLimit: Int
    private var images: [UUID: CGImage] = [:]
    private var recency: [UUID] = []
    private var visible = Set<UUID>()
    private(set) var byteCount = 0

    init(byteLimit: Int = 24 * 1024 * 1024) { self.byteLimit = byteLimit }

    subscript(id: UUID) -> CGImage? {
        get { images[id] }
        set {
            if let old = images.removeValue(forKey: id) { byteCount -= old.bytesPerRow * old.height }
            recency.removeAll { $0 == id }
            if let image = newValue {
                images[id] = image
                byteCount += image.bytesPerRow * image.height
                recency.append(id)
            }
            trim()
        }
    }

    mutating func setVisible(_ id: UUID, _ isVisible: Bool) {
        if isVisible {
            visible.insert(id)
            if images[id] != nil {
                recency.removeAll { $0 == id }
                recency.append(id)
            }
        } else {
            visible.remove(id)
            trim()
        }
    }

    mutating func retain(_ ids: Set<UUID>) {
        visible.formIntersection(ids)
        for id in recency where !ids.contains(id) { self[id] = nil }
    }

    private mutating func trim() {
        while byteCount > byteLimit || images.count > 96, let index = recency.firstIndex(where: { !visible.contains($0) }) {
            if let old = images.removeValue(forKey: recency.remove(at: index)) { byteCount -= old.bytesPerRow * old.height }
        }
    }
}
