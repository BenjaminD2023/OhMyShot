import AppKit
import OMSDesign

/// What a screen canvas toolbar says in words beside its capsule, where its chips cannot: with Click Through on, that
/// clicks and keys go to the apps, and how to come back. The reading capsule in a clear panel of its own that takes
/// no clicks, travels with the toolbar as its child, and stays out of captures. It stands under the capsule, or over
/// it where the display leaves no room below.
@MainActor
final class ScreenCanvasToolbarNote {
    /// From the toolbar's capsule to the note.
    static let gap: CGFloat = 6
    /// Room around the capsule for its shadow: twice the reading capsule's blur (8) and its drop (2).
    private static let margin: CGFloat = 8 * 2 + 2

    private let reading = ReadingCapsule()
    private var panel: NSPanel?
    private var moves: (any NSObjectProtocol)?
    private weak var toolbar: NSWindow?
    private var capsuleFrame: () -> CGRect = { .zero }

    /// What it says now; nil while it is down.
    private(set) var text: String?

    /// How far off its chip a hover tag stands: its own 12 pt, and past the note while the note is up, so that neither
    /// covers the other.
    var hoverTagGap: CGFloat {
        text == nil ? 12 : 12 + reading.layer.bounds.height + Self.gap
    }

    isolated deinit {
        if let moves { NotificationCenter.default.removeObserver(moves) }
    }

    /// Says `text` beside `toolbar`, whose capsule `capsuleFrame` gives in screen coordinates.
    func show(_ text: String, beside toolbar: NSWindow, capsuleFrame: @escaping () -> CGRect) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        self.capsuleFrame = capsuleFrame
        self.text = text
        let visible = (toolbar.screen ?? NSScreen.main)?.visibleFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        reading.setScale(toolbar.backingScaleFactor)
        reading.applyAppearance(
            dark: toolbar.effectiveAppearance.isDark, contrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
        // One line on any display wide enough for the toolbar; held to the display on one that is not.
        reading.maximumTextWidth = max(160, (visible?.width ?? 800) - 2 * Self.margin - 30)
        reading.text = text
        reading.layer.isHidden = false
        reading.layer.frame.origin = CGPoint(x: Self.margin, y: Self.margin)
        CATransaction.commit()

        if self.toolbar !== toolbar {
            if let moves { NotificationCenter.default.removeObserver(moves) }
            self.toolbar = toolbar
            // Dragged to the foot of a display, the toolbar leaves no room under it: the note goes over it.
            moves = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification, object: toolbar, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            }
        }
        place()
        panel.level = toolbar.level
        if panel.parent !== toolbar {
            panel.parent?.removeChildWindow(panel)
            toolbar.addChildWindow(panel, ordered: .above)
        }
        if toolbar.isVisible { panel.orderFront(nil) }
    }

    func hide() {
        text = nil
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    /// Where the note stands on screen; nil while it is down.
    var frame: CGRect? {
        guard text != nil, let toolbar else { return nil }
        let capsule = capsuleFrame()
        let visible = (toolbar.screen ?? NSScreen.main)?.visibleFrame ?? capsule.insetBy(dx: -1000, dy: -1000)
        return Self.frame(of: reading.layer.bounds.size, beside: capsule, within: visible)
    }

    /// Where a note of `size` stands beside the toolbar's `capsule`: centered on it, `gap` under it, or over it where
    /// `visible` leaves no room below, and kept inside `visible`.
    static func frame(of size: CGSize, beside capsule: CGRect, within visible: CGRect) -> CGRect {
        HoverTag.frame(of: size, beside: capsule, edge: .minY, gap: gap, within: visible)
    }

    #if DEBUG
    /// Lets the note into captures, for scripted renders of a toolbar kept behind the desktop picture: the capture of
    /// the toolbar's window takes the note in as its child.
    func debugLetIntoCaptures() {
        panel?.sharingType = .readOnly
    }
    #endif

    private func place() {
        guard let panel, let frame else { return }
        panel.setFrame(frame.insetBy(dx: -Self.margin, dy: -Self.margin), display: true)
    }

    /// Click Through's hover tag while it is off: its name and key, and what turning it on hands over, since the key
    /// that turns it on cannot turn it off.
    static var clickThroughHelp: String {
        let title = String(localized: "Click Through", bundle: .module)
        return "\(title) (T)\n" + String(localized: "Clicks and keys go to the apps until you pick a tool again.", bundle: .module)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Chrome, never content: kept out of captures taken while it shows.
        panel.sharingType = .none
        // VoiceOver hears the sentence as the mode changes; the panel itself is nothing to land on.
        panel.setAccessibilityElement(false)
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(reading.layer)
        panel.contentView = view
        return panel
    }
}
