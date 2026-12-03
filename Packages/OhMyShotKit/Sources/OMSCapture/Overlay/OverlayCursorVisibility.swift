import AppKit

/// Owns one balanced cursor hide while the selection draws its pointer. Native controls temporarily
/// give that hide back; ending selection ownership prevents later tracking events from hiding again.
///
/// The overlay's app is seldom the one in front (the overlay takes the keyboard without it), and some apps in front keep
/// the pointer shown over a hide made from behind them; the image set from behind still shows. So while hidden the
/// pointer is also the blank cursor, put back on every move (`keepHidden`), and it comes back as the arrow.
@MainActor
final class OverlayCursorVisibility {
    /// An explicit transparent image also keeps the canvas clear if AppKit restores a native cursor.
    static let canvasCursor = NSCursor(
        image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { rect in
            NSColor.clear.setFill()
            rect.fill(using: .copy)
            return true
        },
        hotSpot: .zero
    )

    static func restoreCanvasCursor() {
        if NSCursor.current === canvasCursor { NSCursor.arrow.set() }
    }

    private(set) var isHidden = false
    private var drawsPointer = false
    private let hide: () -> Void
    private let unhide: () -> Void
    private let keepHidden: () -> Void

    init(
        hide: @escaping () -> Void = { NSCursor.hide() },
        unhide: @escaping () -> Void = { NSCursor.unhide(); NSCursor.arrow.set() },
        keepHidden: @escaping () -> Void = { OverlayCursorVisibility.canvasCursor.set() }
    ) {
        self.hide = hide
        self.unhide = unhide
        self.keepHidden = keepHidden
    }

    func begin(drawsPointer: Bool, overControls: Bool) {
        self.drawsPointer = drawsPointer
        update(overControls: overControls)
    }

    func update(overControls: Bool) {
        setHidden(drawsPointer && !overControls)
        if isHidden { keepHidden() }
    }

    func end() {
        drawsPointer = false
        setHidden(false)
    }

    private func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        if hidden { hide() } else { unhide() }
    }

    isolated deinit {
        if isHidden { unhide() }
    }
}
