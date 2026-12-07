import AppKit
import SwiftUI

/// Creates and updates small Liquid Glass capsule containers on macOS 26+, falling back cleanly to a solid capsule
/// surface on macOS 15 or when Reduce Transparency is enabled.
@MainActor
public enum GlassSurface {
    public static func makeContainer(
        reduceTransparency: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    ) -> NSView {
        if !reduceTransparency, #available(macOS 26, *) {
            return NSGlassEffectView()
        }
        let solid = NSView()
        solid.wantsLayer = true
        return solid
    }

    public static func isGlass(_ view: NSView) -> Bool {
        if #available(macOS 26, *) {
            return view is NSGlassEffectView
        }
        return false
    }

    public static func install(content: NSView, backing: NSView, in container: NSView) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            backing.wantsLayer = true
            backing.addSubview(content)
            glass.contentView = backing
        } else {
            container.addSubview(content)
        }
    }

    public static func attach(backing: NSView, to container: NSView) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            glass.contentView = backing
        } else {
            container.addSubview(backing)
        }
    }

    public static func layout(container: NSView, backing: NSView? = nil, cornerRadius: CGFloat) {
        if #available(macOS 26, *), let glass = container as? NSGlassEffectView {
            glass.cornerRadius = cornerRadius
            if let backing {
                backing.frame = glass.bounds
                backing.layer?.cornerRadius = cornerRadius
            }
        } else {
            container.layer?.cornerRadius = cornerRadius
        }
    }

    public static func contentBounds(of container: NSView, backing: NSView) -> CGRect {
        if #available(macOS 26, *), container is NSGlassEffectView {
            return backing.bounds
        }
        return container.bounds
    }

    public static func setBackgroundColor(_ color: CGColor, container: NSView, backing: NSView) {
        if #available(macOS 26, *), container is NSGlassEffectView {
            backing.layer?.backgroundColor = color
        } else {
            container.layer?.backgroundColor = color
        }
    }
}

public extension View {
    /// Uses `.glassProminent` on macOS 26+ and `.borderedProminent` on macOS 15.
    @ViewBuilder
    func prominentGlassButtonStyle() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }

    /// Uses `.glass` on macOS 26+ and `.bordered` on macOS 15.
    @ViewBuilder
    func subtleGlassButtonStyle() -> some View {
        if #available(macOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}
