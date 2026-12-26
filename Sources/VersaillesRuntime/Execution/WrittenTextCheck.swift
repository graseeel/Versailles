import Foundation
import VersaillesCore
import VersaillesPlatform

/// Whether text written into a field is still there right after (N3).
///
/// Lenient on purpose: an app may format what it gets ("(11) 99999-8888"), correct a word or change the case, so
/// the text counts as kept when the field holds it, letters and digits only, or merely changed. It counts as lost
/// only when the field is empty, or holds exactly what it held before.
enum WrittenTextCheck {
    /// Raw roles of fields that hold text of their own.
    static let textRawRoles: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// Whether the field is read again after `text` was written into it: a text field, neither secure nor showing
    /// its value masked, and text with letters or digits. After `type`, text with a line break or a tab is not
    /// checked: the Return or the Tab may send the form or move on, and an empty field is then what is expected. Nor is a
    /// sum that ends in "=" on Linux: the result takes its place, and may be the one that was there.
    static func shouldRead(text: String, field: ScreenElement, typed: Bool, on system: HostSystem = .current) -> Bool {
        let isTextField = [ElementRole.textField, .textArea, .comboBox].contains(field.role)
            || textRawRoles.contains(field.rawRole)
        guard isTextField,
              !WrittenFieldReading.isSecure(rawRole: field.rawRole, subrole: field.subrole),
              !WrittenFieldReading.isMasked(field.value),
              !folded(text).isEmpty else { return false }
        if typed, text.contains(where: { $0.isNewline || $0 == "\t" }) { return false }
        if system == .linux, typed, text.hasSuffix("="), !text.contains(where: \.isLetter) { return false }
        return true
    }

    /// Whether the text written is not in the field: the field does not hold it, and it is empty or holds what it
    /// held before.
    static func isLost(written: String, before: String?, now: String) -> Bool {
        let text = folded(written)
        guard !text.isEmpty else { return false }
        let current = folded(now)
        if current.contains(text) { return false }
        return current.isEmpty || current == folded(before ?? "")
    }

    /// An editor that draws its own text (VS Code) takes the keys in a field of no size, which is always empty.
    static func tellsNothing(_ field: ScreenElement, now: String?) -> Bool {
        guard now?.isEmpty == true, let size = field.frame?.size else { return false }
        return size.width <= 0 || size.height <= 0
    }

    /// Lowercased letters and digits only, without accents.
    static func folded(_ text: String) -> String {
        let decomposed = text.lowercased().decomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for scalar in decomposed.unicodeScalars where scalar.properties.generalCategory != .nonspacingMark {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { scalars.append(scalar) }
        }
        return String(scalars)
    }
}
