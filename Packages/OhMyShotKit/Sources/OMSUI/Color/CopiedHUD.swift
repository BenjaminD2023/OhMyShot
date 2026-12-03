import AppKit
import OMSCore
import OMSDesign

/// What was just copied or noticed, in a reading capsule by the point it came from, for a moment: a picked
/// color with its swatch, a measurement, or a short status notice. It takes no clicks and no focus and goes
/// by itself, scaling its hold duration with message length before fading over 0.12 s.
public final class CopiedHUD {
    private var panel: NSPanel?
    private let reading = ReadingCapsule(showsSwatch: true)
    private var fade: Task<Void, Never>?
    private var windowLease: ActiveResources.Lease?
    /// Room around the capsule for its shadow: twice the reading capsule's blur (8) and its drop (2).
    private static let margin: CGFloat = 8 * 2 + 2

    /// The least time anything it says stays up.
    private let minimumHold: Duration

    /// `minimumHold` is for a HUD that only says sentences (why something could not be done): the default time
    /// counts characters, and a sentence in Chinese or Japanese counts few, so it would be gone before it is read.
    public init(minimumHold: Duration = .zero) {
        self.minimumHold = minimumHold
    }

    /// How long `text` stays: the time asked for, else the default for its length, and never less than the least.
    func hold(for text: String, duration: Duration? = nil) -> Duration {
        max(duration ?? Self.defaultDuration(for: text), minimumHold)
    }

    /// Default visibility duration scaled to text length: short readings (~0.9 s), medium notices (~2.5 s),
    /// and longer notices (~3.2 s).
    public static func defaultDuration(for text: String) -> Duration {
        switch text.count {
        case ...20: .milliseconds(900)
        case ...50: .milliseconds(2500)
        default: .milliseconds(3200)
        }
    }

    /// Places a capsule of `size` below and right of `point`, flipping away from `visible`'s edges and
    /// clamping inside `visible.insetBy(dx: 6, dy: 6)` so long messages never clip off-screen.
    public static func origin(for size: CGSize, near point: CGPoint, in visible: CGRect) -> CGPoint {
        let safe = visible.insetBy(dx: 6, dy: 6)
        var origin = CGPoint(x: point.x + 14, y: point.y - 14 - size.height)
        if origin.x + size.width > safe.maxX { origin.x = point.x - 14 - size.width }
        if origin.y < safe.minY { origin.y = point.y + 14 }
        let maxX = max(safe.minX, safe.maxX - size.width)
        let maxY = max(safe.minY, safe.maxY - size.height)
        origin.x = min(max(origin.x, safe.minX), maxX)
        origin.y = min(max(origin.y, safe.minY), maxY)
        return origin
    }

    /// Shows `text`, led by `swatch` for a color, by `point` in AppKit's global coordinates.
    public func show(_ text: String, swatch: CGColor? = nil, near point: CGPoint, duration: Duration? = nil) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        let dark = NSApp.effectiveAppearance.isDark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reading.setScale(screen?.backingScaleFactor ?? 2)
        reading.applyAppearance(dark: dark, contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
        reading.swatch = swatch
        reading.text = text
        reading.layer.isHidden = false
        reading.layer.frame.origin = CGPoint(x: Self.margin, y: Self.margin)
        CATransaction.commit()
        // Below and right of the point, where the magnifier's reading was, turned away from and clamped to the screen's edges.
        let size = reading.layer.bounds.size
        let visible = screen?.visibleFrame ?? CGRect(origin: point, size: .zero).insetBy(dx: -500, dy: -500)
        let origin = Self.origin(for: size, near: point, in: visible)
        let frame = CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height).insetBy(dx: -Self.margin, dy: -Self.margin)
        panel.setFrame(frame.integral, display: false)
        fade?.cancel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        windowLease = windowLease ?? ActiveResources.shared.acquire(.window)
        if let view = panel.contentView {
            VoiceOver.announce(text, from: view)
        }
        let hold = hold(for: text, duration: duration)
        fade = Task { [weak self] in
            try? await Task.sleep(for: hold)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    private func fadeOut() {
        guard let panel else { return }
        let duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Theme.Motion.fade
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }
        fade = Task { [weak self] in
            if duration > 0 { try? await Task.sleep(for: .seconds(duration)) }
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
            self?.windowLease = nil
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Over everything, the measuring overlay included (⌘C copies while it stays), and click-through.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(reading.layer)
        panel.contentView = view
        return panel
    }
}
