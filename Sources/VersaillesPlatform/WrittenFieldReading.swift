import Foundation
import VersaillesCore

/// What a text field holds right after Versailles wrote into it (N3).
///
/// Retest 7c: a field that loses the focus and clears itself got "Pronto" with nothing in it, after
/// `set-value` and after `type`. The executor reads the field once more, through the same reader that pinned it,
/// and fails the step when the text is not there. Secure fields and fields that show their value masked are never
/// read: what they hold is not for Versailles to see.
public enum WrittenFieldReading: Equatable, Sendable {
    /// The field's value as read now (nil when it has none to give), and whether it still has the keyboard focus.
    case read(value: String?, isFocused: Bool)
    /// Not read: a secure or masked field, a reader that cannot read one element again, or no handle for it.
    case notRead

    /// Characters a field shows in place of what it holds.
    static let maskCharacters: Set<Character> = ["•", "●", "∙", "·", "*", "◦", "⦁"]

    /// Whether a field with this role and subrole is a secure one.
    public static func isSecure(rawRole: String?, subrole: String?) -> Bool {
        rawRole == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    /// Whether `value` is shown masked: only mask characters, at least one.
    public static func isMasked(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        return value.allSatisfy { maskCharacters.contains($0) }
    }

    /// The reading of a field, unless it is secure or masked.
    public static func reading(rawRole: String?, subrole: String?, value: String?, isFocused: Bool) -> Self {
        guard !isSecure(rawRole: rawRole, subrole: subrole), !isMasked(value) else { return .notRead }
        return .read(value: value, isFocused: isFocused)
    }
}
