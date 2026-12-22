import Foundation
import VersaillesCore

/// A field the page put in the place of the one that was approved, as soon as that one got the focus. Common in pages built
/// from components: a light field is drawn first, and the real one takes over when somebody uses it.
///
/// Only a field that takes ordinary text counts, never a password, a card or a document number, and only one that is
/// where the approved one was, or goes by its name. One that says how much is paid, or to whom, always has to go by its
/// name. That it has the keyboard focus, in the same window of the same application, is what the reader answers for
/// (`AccessibilityReader.pinFocused(inWindowOf:)`).
enum ReplacedField {
    /// - Parameter byName: whether the name alone is enough. Before typing, only once the approved field is gone: two
    ///   fields of the same name may be on screen, and only one of them was approved.
    static func isSuccessor(_ other: ScreenElement, of approved: ScreenElement, byName: Bool) -> Bool {
        guard FieldFinder.isTextField(approved), FieldFinder.isTextField(other), other.isEnabled,
              let app = approved.app, other.app?.pid == app.pid,
              // A document never takes over from a field of one line.
              other.role != .textArea || approved.role == .textArea,
              FieldFinder.takesOrdinaryText(other, app: app) else { return false }
        let isNamesake = !Set(FieldFinder.names(of: approved)).isDisjoint(with: FieldFinder.names(of: other))
        // The next page of a form may have the amount where the message was.
        if ConfirmationCategoryPolicy.isPaymentDetail(other), !isNamesake { return false }
        if covers(approved.frame, other.frame) { return true }
        return byName && isNamesake
    }

    /// Whether `text` is in `field`, letters and digits only (`WrittenTextCheck`).
    static func holds(_ text: String, _ field: ScreenElement) -> Bool {
        holds(text, value: field.value)
    }

    static func holds(_ text: String, value: String?) -> Bool {
        let written = WrittenTextCheck.folded(text)
        return !written.isEmpty && WrittenTextCheck.folded(value ?? "").contains(written)
    }

    /// The two share at least half of the smaller one, and the new one is no more than four times the size.
    static func covers(_ approved: Rect?, _ other: Rect?) -> Bool {
        guard let approved, let other else { return false }
        func area(_ width: Double, _ height: Double) -> Double { max(0, width) * max(0, height) }
        let width = min(approved.origin.x + approved.size.width, other.origin.x + other.size.width) - max(approved.origin.x, other.origin.x)
        let height = min(approved.origin.y + approved.size.height, other.origin.y + other.size.height) - max(approved.origin.y, other.origin.y)
        let (old, new) = (area(approved.size.width, approved.size.height), area(other.size.width, other.size.height))
        let shared = area(width, height)
        guard old.isFinite, new.isFinite, shared.isFinite, old > 0, new > 0 else { return false }
        return shared >= min(old, new) / 2 && new <= old * 4
    }
}
