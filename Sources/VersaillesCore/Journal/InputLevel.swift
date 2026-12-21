import Foundation

/// How an action reached the screen, from the least to the most intrusive for the person.
///
/// The journal keeps it so that a later reader can tell "the app was asked to press the button" from
/// "the real mouse was moved and clicked". A step that used several ways keeps the most intrusive one.
public enum InputLevel: String, CaseIterable, Hashable, Codable, Sendable, Comparable {
    /// An accessibility action or value: no cursor movement, no keystrokes.
    case accessibility
    /// Synthetic keystrokes to whichever app is in front.
    case keys
    /// The real mouse cursor was moved, clicked, dragged or scrolled.
    case mouse

    private var rank: Int {
        switch self {
        case .accessibility: 0
        case .keys: 1
        case .mouse: 2
        }
    }

    public static func < (lhs: InputLevel, rhs: InputLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}
