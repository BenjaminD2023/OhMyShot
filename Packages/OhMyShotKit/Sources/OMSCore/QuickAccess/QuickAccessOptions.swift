import CoreGraphics
import Foundation

/// Which corner of the screen Quick Access cards stack in.
public enum QuickAccessCorner: String, CaseIterable, Sendable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight

    /// Whether cards come in from the left edge of the screen, and leave toward it.
    public var slidesFromLeft: Bool { self == .bottomLeft || self == .topLeft }

    /// Whether the stack anchors to the top edge of the visible frame.
    public var isTop: Bool { self == .topLeft || self == .topRight }
}

/// How large Quick Access cards are: Small, Medium, or Large, or any width between the narrowest and the widest, which
/// dragging a card's inner edge sets.
public struct QuickAccessSize: Hashable, Sendable {
    /// A card's width in points; medium is `CardPicture.width`.
    public let cardWidth: CGFloat

    /// A width rounded to a whole point and kept between the narrowest and the widest.
    public init(width: CGFloat) {
        cardWidth = min(max(width.rounded(), Self.narrowest), Self.widest)
    }

    public static let small = QuickAccessSize(width: 180)
    public static let medium = QuickAccessSize(width: CardPicture.width)
    public static let large = QuickAccessSize(width: 260)
    /// The sizes Settings name.
    public static let presets: [QuickAccessSize] = [.small, .medium, .large]

    /// The narrowest a card can be: Small, which still has room for Copy and Save side by side and the buttons
    /// down both sides.
    public static let narrowest: CGFloat = 180
    /// The widest a card can be.
    public static let widest: CGFloat = 400

    /// The size an edge dragged to `width` gives: a preset when within a few points of one, so a card dragged back to
    /// its old size is that size again, and otherwise the width itself.
    public static func dragged(to width: CGFloat) -> QuickAccessSize {
        presets.first { abs($0.cardWidth - width) <= 4 } ?? QuickAccessSize(width: width)
    }

    /// Whether this is one of the sizes Settings name, rather than a width dragged out.
    public var isPreset: Bool { Self.presets.contains(self) }

    /// As kept in Settings: a preset's name, or the width in points.
    public var rawValue: String {
        switch self {
        case .small: "small"
        case .medium: "medium"
        case .large: "large"
        default: String(Int(cardWidth))
        }
    }

    public init?(rawValue: String) {
        switch rawValue {
        case "small": self = .small
        case "medium": self = .medium
        case "large": self = .large
        default:
            guard let width = Double(rawValue), width.isFinite else { return nil }
            self.init(width: CGFloat(width))
        }
    }

    /// The most a card's picture stands tall: `CardPicture.tallest` at this size's width.
    public var tallest: CGFloat {
        (CardPicture.tallest * cardWidth / CardPicture.width).rounded()
    }

    /// The least a card stands tall at any size, which is what its two buttons and the corner buttons need.
    public static let shortest: CGFloat = 100

    /// A card's height for a picture of this many pixels: its shape at the card's width, kept between the
    /// shortest and the tallest (extreme shapes letterbox).
    public func cardHeight(pixelWidth: Int, pixelHeight: Int) -> CGFloat {
        let aspect = CGFloat(pixelHeight) / CGFloat(max(pixelWidth, 1))
        return min(max(cardWidth * aspect, Self.shortest), tallest)
    }
}

/// What a card does when its time is up.
public enum QuickAccessCloseAction: String, CaseIterable, Sendable {
    /// Closes; the capture stays in Capture History, unless History keeps nothing, when it goes with its card.
    case close
    /// Saves a copy to the export folder first, unless the card has been saved, and closes.
    case saveAndClose
}

/// How Quick Access looks and behaves, as Settings has it. Read each time a card appears.
public struct QuickAccessPreferences: Equatable, Sendable {
    public var corner: QuickAccessCorner
    /// How far the cards stand in from `corner`, beyond its usual distance from the edges, in points: across from its
    /// side and up or down from its edge. Zero in the corner itself; set by holding Option and dragging the cards.
    public var offset: CGSize
    public var size: QuickAccessSize
    /// Whether the cards go to the display with the pointer, instead of the one the capture was taken on.
    public var onPointerDisplay: Bool
    /// Whether the Quick Access stack automatically tucks to the screen edge when idle, revealing on hover.
    public var autoHidesAtEdge: Bool
    /// Seconds a card stays before it closes by itself; 0 for never.
    public var closeAfter: Int
    public var closeAction: QuickAccessCloseAction
    /// Whether copying, saving, pinning, printing, or dragging a card closes it automatically.
    public var closesAfterAction: Bool
    /// Whether a card's Delete erases its capture at once rather than moving it to the Trash.
    public var deletesImmediately: Bool

    public init(
        corner: QuickAccessCorner = .bottomLeft,
        offset: CGSize = .zero,
        size: QuickAccessSize = .medium,
        onPointerDisplay: Bool = false,
        autoHidesAtEdge: Bool = false,
        closeAfter: Int = 0,
        closeAction: QuickAccessCloseAction = .close,
        closesAfterAction: Bool = true,
        deletesImmediately: Bool = false
    ) {
        self.corner = corner
        self.offset = offset
        self.size = size
        self.onPointerDisplay = onPointerDisplay
        self.autoHidesAtEdge = autoHidesAtEdge
        self.closeAfter = closeAfter
        self.closeAction = closeAction
        self.closesAfterAction = closesAfterAction
        self.deletesImmediately = deletesImmediately
    }

    /// How long a card stays, or nil for ever.
    public var closeInterval: TimeInterval? {
        closeAfter > 0 ? TimeInterval(closeAfter) : nil
    }

    /// Whether a card that closes by itself takes its capture with it when it was not saved: with `history` keeping
    /// nothing, a capture lives only as long as its card, and Close does not keep it (Save and Close does).
    public func closingDiscardsUnsavedCaptures(history: HistoryRetention) -> Bool {
        closeInterval != nil && closeAction == .close && history == .never
    }
}
