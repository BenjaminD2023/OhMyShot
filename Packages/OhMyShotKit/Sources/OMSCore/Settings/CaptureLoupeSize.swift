import Foundation

/// How the capture overlay's magnifier shows the pixels at the pointer before an area is chosen, in screenshots and
/// Annotate Area. Pick Color, Capture Text, recording, and scrolling keep the magnified lens.
public enum CaptureLoupeStyle: String, CaseIterable, Codable, Sendable {
    /// The lens below and right of the pointer, 15 captured pixels across at 8 pt each, with a grid and the crosshair:
    /// for placing an edge on the exact pixel.
    case magnified
    /// A lens centered on the pointer, the screen in it at its own scale and undimmed, its center cell the target; gone
    /// from the first press until a click with no drag, the crosshair staying.
    case actualSize

    public var title: String {
        switch self {
        case .magnified: String(localized: "Magnified", bundle: .module)
        case .actualSize: String(localized: "Actual Size", bundle: .module)
        }
    }
}


/// The centered screenshot and annotation picker's approximate device-pixel magnification.
public enum CaptureLoupeMagnification: String, CaseIterable, Sendable {
    case one
    case two
    case four
    case eight

    public var factor: CGFloat {
        switch self {
        case .one: 1
        case .two: 2
        case .four: 4
        case .eight: 8
        }
    }

    public var title: String {
        switch self {
        case .one: "1×"
        case .two: "2×"
        case .four: "4×"
        case .eight: "8×"
        }
    }
}

/// The size of the actual-size lens (`CaptureLoupeStyle.actualSize`).
public enum CaptureLoupeSize: String, CaseIterable, Codable, Sendable {
    case small
    case medium
    case large

    /// The picker diameter in points; the surrounding screen stays at its original scale.
    public var diameter: CGFloat {
        switch self {
        case .small: 75
        case .medium: 90
        case .large: 120
        }
    }

    /// An odd count keeps one exact center cell, with the chosen rendered device pixels per source pixel.
    public func pixelsAcross(backingScale: CGFloat, magnification: CaptureLoupeMagnification = .four) -> Int {
        let half = Int((diameter * backingScale / magnification.factor / 2).rounded(.down))
        return max(3, half * 2 + 1)
    }

    public var title: String {
        switch self {
        case .small: String(localized: "Small", bundle: .module)
        case .medium: String(localized: "Medium", bundle: .module)
        case .large: String(localized: "Large", bundle: .module)
        }
    }
}
