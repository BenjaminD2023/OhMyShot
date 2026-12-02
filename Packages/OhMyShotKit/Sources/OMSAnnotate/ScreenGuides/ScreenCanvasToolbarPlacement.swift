import AppKit
import Foundation

@MainActor
protocol ScreenCanvasToolbarFrameSource {
    var capsuleFrame: CGRect { get }
}

public struct ScreenCanvasToolbarFrame {
    var rect: CGRect
    let visibleFrame: CGRect?

    init(from source: ScreenCanvasToolbarFrameSource, visibleFrames: [CGRect] = NSScreen.screens.map(\.visibleFrame)) {
        let capsule = source.capsuleFrame
        rect = capsule
        let midpoint = CGPoint(x: capsule.midX, y: capsule.midY)
        visibleFrame = visibleFrames.first { $0.contains(midpoint) }
    }
}

enum ScreenCanvasToolbarPlacement {
    static func avoidingOverlap(
        frame: ScreenCanvasToolbarFrame,
        occupied: ScreenCanvasToolbarFrame
    ) -> ScreenCanvasToolbarFrame {
        let gap: CGFloat = 12
        let frameRect = frame.rect
        let occupiedRect = occupied.rect
        guard frameRect.intersects(occupiedRect.insetBy(dx: -gap, dy: -gap)) else { return frame }

        let candidates = [
            CGRect(x: occupiedRect.maxX + gap, y: frameRect.minY, width: frameRect.width, height: frameRect.height),
            CGRect(x: occupiedRect.minX - gap - frameRect.width, y: frameRect.minY, width: frameRect.width, height: frameRect.height),
            CGRect(x: frameRect.minX, y: occupiedRect.minY - gap - frameRect.height, width: frameRect.width, height: frameRect.height),
            CGRect(x: frameRect.minX, y: occupiedRect.maxY + gap, width: frameRect.width, height: frameRect.height),
        ]
        guard let visibleFrame = frame.visibleFrame,
              let target = candidates.first(where: { visibleFrame.contains($0) }) else { return frame }
        var targetFrame = frame
        targetFrame.rect = target
        return targetFrame
    }
}
