import Foundation
import VersaillesCore

/// Why an approved element can no longer be acted on. Carries attribute names only, never screen text.
public enum ApprovedElementError: Error, Hashable, Sendable {
    /// The reader no longer knows the element, or it left the screen.
    case vanished(ElementID)
    /// The live element differs from the approved one in the named attribute.
    case changed(ElementID, attribute: String)
    /// The element is still there, but something else would receive a click at the given point.
    case covered(ElementID)
}

/// Decides whether a live element is still the one the safety check approved.
///
/// Element ids are only the reading order of one snapshot, so an id alone never identifies a control
/// across two readings.
public enum ElementIdentity {
    /// Movement always tolerated, in points, for controls too small for the proportional rule.
    public static let minimumPositionTolerance = 8.0
    /// Movement never exceeded, in points, however large the element is.
    public static let maximumPositionTolerance = 48.0
    /// Growth always tolerated, in points: a one-line field that wraps its text onto a second line.
    public static let growthTolerance = 24.0

    /// Returns the first attribute that differs, or nil when `live` is still `approved`.
    ///
    /// Ids, values, focus and enabled state are not identity: ids are recycled and the rest changes while
    /// the control stays the same. An element without title or label is the exception: its placeholder, its
    /// help and, for roles that only show content, its value are all that names it.
    ///
    /// - Parameter approvedValueIsRedacted: `approved` went through the screen observer, which replaces
    ///   private values. Its value then matches a live value that would be redacted to the same text.
    public static func mismatch(
        approved: ScreenElement,
        live: ScreenElement,
        approvedValueIsRedacted: Bool = false
    ) -> String? {
        if approved.rawRole != live.rawRole || approved.role != live.role { return "role" }
        if normalized(approved.subrole) != normalized(live.subrole) { return "subrole" }
        if normalized(approved.title) != normalized(live.title) { return "title" }
        if normalized(approved.label) != normalized(live.label) { return "label" }
        if !isSameApplication(approved.app, live.app) { return "application" }
        if normalized(approved.title).isEmpty, normalized(approved.label).isEmpty {
            if normalized(approved.placeholder) != normalized(live.placeholder) { return "placeholder" }
            if normalized(approved.help) != normalized(live.help) { return "help" }
            if rolesNamedByValue.contains(approved.role),
               !isSameValue(approved.value, live.value, approvedIsRedacted: approvedValueIsRedacted) {
                return "value"
            }
        }
        guard isApproximatelySamePosition(approved.frame, live.frame) else { return "position" }
        guard isApproximatelySameSize(approved.frame, live.frame) else { return "size" }
        return nil
    }

    /// Whether `live` is the display that `approved` was, with another number in it.
    ///
    /// Calculator on Windows says in the name what it shows ("Display is 8"), so each key typed there gives it another one. For who has
    /// just typed in it, and for nothing else: the name of a row or of a button is which one it is. It has to be the very same element,
    /// by its id and by all that tells one from another, with the same words around the number.
    public static func isDisplay(_ approved: ScreenElement, nowShowing live: ScreenElement) -> Bool {
        guard approved.role == .staticText, live.id == approved.id,
              let was = aroundNumber(approved.title), let now = aroundNumber(live.title), was.before == now.before,
              was.after == now.after || max(was.after.split(separator: " ").count, now.after.split(separator: " ").count) <= 1 else { return false }
        var renamed = live
        renamed.title = approved.title
        return mismatch(approved: approved, live: renamed, approvedValueIsRedacted: true) == nil
    }

    /// What a name says before and after the only number in it. After one may come the mark that was just typed: "Display is 8 point".
    private static func aroundNumber(_ name: String?) -> (before: String, after: String)? {
        guard let name, let first = name.firstIndex(where: \.isNumber), let last = name.lastIndex(where: \.isNumber),
              name[first...last].allSatisfy({ $0.isNumber || ".,'’eE+-−\u{A0}\u{202F}".contains($0) }) else { return nil }
        let signs = CharacterSet(charactersIn: "-−").union(.whitespaces)
        return (name[..<first].trimmingCharacters(in: signs), name[name.index(after: last)...].trimmingCharacters(in: .whitespaces))
    }

    /// Roles that show content instead of holding state, so another value means another thing.
    private static let rolesNamedByValue: Set<ElementRole> = [.staticText, .link, .cell, .menuItem]

    /// A process known on one side only proves nothing, so it does not match.
    private static func isSameApplication(_ approved: AppRef?, _ live: AppRef?) -> Bool {
        guard let approved, let live else { return approved == nil && live == nil }
        if let approvedBundle = approved.bundleID, let liveBundle = live.bundleID, approvedBundle != liveBundle {
            return false
        }
        return approved.pid == live.pid
    }

    public static func isSameValue(_ approved: String?, _ live: String?, approvedIsRedacted: Bool) -> Bool {
        if normalized(approved) == normalized(live) { return true }
        guard approvedIsRedacted, let approved, let live else { return false }
        // The two forms the observer writes: a hidden value that keeps only its length, and redacted text.
        return approved == "<hidden len=\(live.count)>"
            || normalized(approved) == normalized(PrivacyRedactor().redactText(live).text)
    }

    /// Two frames match when the live center is still inside the approved frame, within
    /// `minimumPositionTolerance` and never beyond `maximumPositionTolerance`. Both missing also match; only
    /// one missing, or a frame that is not finite, does not.
    static func isApproximatelySamePosition(_ approved: Rect?, _ live: Rect?) -> Bool {
        guard let approved, let live else { return approved == nil && live == nil }
        guard isFinite(approved), isFinite(live) else { return false }
        func tolerance(_ length: Double) -> Double {
            min(maximumPositionTolerance, max(minimumPositionTolerance, length / 2))
        }
        return abs(approved.center.x - live.center.x) <= tolerance(approved.size.width)
            && abs(approved.center.y - live.center.y) <= tolerance(approved.size.height)
    }

    /// Each side may halve or double, or grow by `growthTolerance`.
    private static func isApproximatelySameSize(_ approved: Rect?, _ live: Rect?) -> Bool {
        guard let approved, let live else { return true }
        func matches(_ approved: Double, _ live: Double) -> Bool {
            live >= approved / 2 && live <= max(approved * 2, approved + growthTolerance)
        }
        return matches(approved.size.width, live.size.width) && matches(approved.size.height, live.size.height)
    }

    private static func isFinite(_ frame: Rect) -> Bool {
        frame.origin.x.isFinite && frame.origin.y.isFinite
            && frame.size.width.isFinite && frame.size.height.isFinite
    }

    private static func normalized(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
