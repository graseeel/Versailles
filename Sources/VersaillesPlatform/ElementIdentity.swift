import Foundation
import VersaillesCore

/// Why an approved element can no longer be acted on. Carries attribute names only, never screen text.
public enum ApprovedElementError: Error, Hashable, Sendable {
    /// The reader no longer knows the element, or it left the screen.
    case vanished(ElementID)
    /// The live element differs from the approved one in the named attribute.
    case changed(ElementID, attribute: String)
}

/// Decides whether a live element is still the one the safety check approved.
///
/// Element ids are only the reading order of one snapshot, so an id alone never identifies a control
/// across two readings.
public enum ElementIdentity {
    /// Movement always tolerated, in points, for controls too small for the proportional rule.
    public static let minimumPositionTolerance = 8.0

    /// Returns the first attribute that differs, or nil when `live` is still `approved`.
    ///
    /// Ids, values, focus and enabled state are not identity: ids are recycled and the rest changes while
    /// the control stays the same. Static text without title or label is the exception, because its value
    /// is the only thing that names it; callers comparing a redacted value pass `comparesTextValue: false`.
    public static func mismatch(
        approved: ScreenElement,
        live: ScreenElement,
        comparesTextValue: Bool = true
    ) -> String? {
        if approved.rawRole != live.rawRole || approved.role != live.role { return "role" }
        if normalized(approved.subrole) != normalized(live.subrole) { return "subrole" }
        if normalized(approved.title) != normalized(live.title) { return "title" }
        if normalized(approved.label) != normalized(live.label) { return "label" }
        if let approvedPID = approved.app?.pid, let livePID = live.app?.pid, approvedPID != livePID {
            return "application"
        }
        if comparesTextValue, approved.role == .staticText,
           normalized(approved.title).isEmpty, normalized(approved.label).isEmpty,
           normalized(approved.value) != normalized(live.value) {
            return "value"
        }
        guard isApproximatelySamePosition(approved.frame, live.frame) else { return "position" }
        return nil
    }

    /// Two frames match when the live center is still inside the approved frame, within
    /// `minimumPositionTolerance`. Both missing also match; only one missing does not.
    static func isApproximatelySamePosition(_ approved: Rect?, _ live: Rect?) -> Bool {
        guard let approved, let live else { return approved == nil && live == nil }
        let toleranceX = max(minimumPositionTolerance, approved.size.width / 2)
        let toleranceY = max(minimumPositionTolerance, approved.size.height / 2)
        return abs(approved.center.x - live.center.x) <= toleranceX
            && abs(approved.center.y - live.center.y) <= toleranceY
    }

    private static func normalized(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
