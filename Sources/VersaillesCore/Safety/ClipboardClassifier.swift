import Foundation

/// Classification-only result for clipboard text. It never carries the raw
/// clipboard contents, so it is safe to hand to the safety gate and to logs.
///
/// `containsSensitiveData` is the union the gate cares about: a credential
/// shape (`containsSecret`) or a payment-card number (`containsPaymentCard`).
public struct ClipboardClassification: Sendable, Hashable, Codable {
    public var isEmpty: Bool
    public var textLength: Int
    public var containsSecret: Bool
    public var containsPaymentCard: Bool

    public init(
        isEmpty: Bool,
        textLength: Int,
        containsSecret: Bool,
        containsPaymentCard: Bool
    ) {
        self.isEmpty = isEmpty
        self.textLength = textLength
        self.containsSecret = containsSecret
        self.containsPaymentCard = containsPaymentCard
    }

    /// True when the clipboard carries a secret shape or a payment card.
    public var containsSensitiveData: Bool {
        containsSecret || containsPaymentCard
    }
}

/// The single public classifier for clipboard text.
///
/// It reuses the safety layer's own matchers instead of a second local
/// detector:
///
/// - Secrets: `SafetyTextAnalysis.containsSecretRespectingEvasion`, which
///   also checks the evasion-normalized text (zero-width characters,
///   confusables, compatibility forms), so `sk\u{200B}-ant-…` is recognized.
/// - Payment cards: the old detection, kept as the base — join digits
///   ignoring separators and invisible characters and look for a window
///   of 13–19 digits passing Luhn — with only the two exclusions that
///   motivated the false-positive fix added on top:
///
///   1. digits glued to a letter or underscore (inside an alphanumeric
///      identifier) never match, including through a hyphen or dot
///      glued to that letter (`pedido-4111-…`, `4111-…-BR`);
///   2. a slice of a longer *contiguous* digit run never matches:
///      windows start and end only at digit-group boundaries, so a
///      contiguous run longer than 19 digits can never contribute its
///      Luhn-valid tail, and a run of 13–19 digits counts only as a
///      whole.
///
///   Separators between digit groups may be mixed freely (space, dot,
///   hyphen, tab, newline, Unicode spaces, fullwidth hyphen) and the
///   grouping may be irregular — including digit by digit — because
///   those are trivial disguises that change nothing for whoever reads
///   the number. Invisible characters, tabs and line breaks inside the
///   number are treated as separators, never deleted, so a single one
///   cannot hide or merge groups. There is deliberately no
///   issuer-prefix (IIN) filter: schemes such as Elo and Hipercard
///   would be missed, and on doubt the classifier asks for
///   confirmation. The normalized text is tried as well, so repeated
///   whitespace and compatibility forms (also a disguise) do not hide
///   it either.
///
/// Shell-syntax detection is deliberately not part of this classifier: it is
/// a property of how the caller interprets the pasted text, not of the
/// clipboard contents. Callers combine this result with their own shell
/// markers when building a `ClipboardAssessment`.
public enum ClipboardClassifier {
    /// Classifies clipboard text without retaining it.
    public static func classify(_ text: String) -> ClipboardClassification {
        ClipboardClassification(
            isEmpty: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            textLength: text.count,
            containsSecret: SafetyTextAnalysis.containsSecretRespectingEvasion(text),
            containsPaymentCard: containsPaymentCard(in: text)
        )
    }

    private static func containsPaymentCard(in text: String) -> Bool {
        if containsPaymentCardWindow(in: text) { return true }
        let normalizedText = SafetyTextAnalysis.normalized(text)
        guard normalizedText != text else { return false }
        return containsPaymentCardWindow(in: normalizedText)
    }

    /// Scans digit groups left to right. A window may start at any digit
    /// group that is not glued to a letter or underscore (a hyphen or
    /// dot glued to a letter on its far side also blocks the start),
    /// and may end at any later group boundary: neighbouring groups
    /// separated by a space do not disqualify the card between them.
    /// Windows never start or end inside a contiguous digit group, so
    /// a run of more than 19 contiguous digits can never contribute a
    /// card-shaped tail. Each candidate window is bounded (at most 19
    /// digits), so the total cost stays linear in the text length.
    private static func containsPaymentCardWindow(in text: String) -> Bool {
        let characters = Array(text)
        // Classify each character once: windows re-read nearby
        // characters many times, and the scalar checks are the costly
        // part on long digit runs. The arrays stay index-aligned
        // with `characters`.
        var digitValues: [Int] = []
        var separatorFlags: [Bool] = []
        digitValues.reserveCapacity(characters.count)
        separatorFlags.reserveCapacity(characters.count)
        for character in characters {
            let digit = digitValue(character)
            digitValues.append(digit ?? -1)
            separatorFlags.append(digit == nil && isCardSeparator(character))
        }
        var index = 0
        while index < characters.count {
            guard digitValues[index] >= 0 else {
                index += 1
                continue
            }
            // Advance by whole digit groups: windows start only at a
            // group boundary, never in the middle of a group.
            let groupStart = index
            while index < characters.count, digitValues[index] >= 0 {
                index += 1
            }
            if canStartWindow(characters: characters, at: groupStart),
               hasCardWindow(
                   characters: characters,
                   digitValues: digitValues,
                   separatorFlags: separatorFlags,
                   startingAt: groupStart
               ) {
                return true
            }
        }
        return false
    }

    /// Tries every prefix ending at a group boundary, up to 19 digits,
    /// starting at `start`: groups joined by any single separator
    /// atom each (separators may be mixed between groups, and invisible
    /// characters, tabs and line breaks count as separators), in any
    /// grouping, passing Luhn, and not glued to a letter or underscore
    /// at its end.
    private static func hasCardWindow(
        characters: [Character],
        digitValues: [Int],
        separatorFlags: [Bool],
        startingAt start: Int
    ) -> Bool {
        var position = start
        var digitCount = 0
        // Luhn sums maintained incrementally, split by the parity of
        // each digit's position in the window: extending the window
        // at the right flips which parity is doubled, and both sums
        // are then already known, so each boundary costs O(1).
        var plainEven = 0
        var plainOdd = 0
        var doubledEven = 0
        var doubledOdd = 0
        var evenPosition = true
        while position < characters.count, digitValues[position] >= 0 {
            while position < characters.count, digitValues[position] >= 0 {
                let digit = digitValues[position]
                var doubled = digit * 2
                if doubled > 9 { doubled -= 9 }
                if evenPosition {
                    plainEven += digit
                    doubledEven += doubled
                } else {
                    plainOdd += digit
                    doubledOdd += doubled
                }
                evenPosition.toggle()
                digitCount += 1
                position += 1
            }

            if digitCount > 19 {
                return false
            }
            if (13...19).contains(digitCount),
               passesLuhn(
                   plainEven: plainEven, plainOdd: plainOdd,
                   doubledEven: doubledEven, doubledOdd: doubledOdd,
                   digitCount: digitCount
               ),
               hasUngluedEnd(characters: characters, at: position) {
                return true
            }
            // Extend to the next group only through a single separator
            // atom followed by a digit. Anything else (a second
            // separator in a row, a letter, punctuation) ends this
            // run; later groups get their own try from the outer scan.
            guard position < characters.count,
                  separatorFlags[position],
                  position + 1 < characters.count,
                  digitValues[position + 1] >= 0
            else { return false }
            position += 1
        }
        return false
    }

    /// A window may start at the beginning of the text, after
    /// punctuation, or after a separator following another digit group
    /// or word — but not glued to a letter, digit or underscore, and
    /// not after a hyphen or dot that is itself glued to a letter or
    /// underscore (`pedido-4111-…` is one alphanumeric token).
    /// Invisible characters between the digits and that neighbour do
    /// not break the glue.
    private static func canStartWindow(characters: [Character], at start: Int) -> Bool {
        guard let previous = previousVisibleCharacter(characters, before: start) else {
            return true
        }
        if isWordCharacter(previous.character) {
            return false
        }
        if isHyphenOrDot(previous.character),
           let before = previousVisibleCharacter(characters, before: previous.index),
           before.character.isLetter || before.character == "_" {
            return false
        }
        return true
    }

    /// The end of a window must not be glued to a letter or underscore,
    /// including through a hyphen or dot (`4111-…-BR` is one token)
    /// and including across invisible characters. A following digit
    /// group across a separator is fine: the window is then followed
    /// by another group, which does not disqualify it.
    private static func hasUngluedEnd(characters: [Character], at end: Int) -> Bool {
        guard let next = nextVisibleCharacter(characters, from: end) else { return true }
        if next.character.isLetter || next.character == "_" {
            return false
        }
        if isHyphenOrDot(next.character),
           let after = nextVisibleCharacter(characters, from: next.index + 1),
           after.character.isLetter || after.character == "_" {
            return false
        }
        return true
    }

    /// The closest character before `index` that is not invisible.
    /// Invisible characters never break a token, so they are skipped
    /// when judging whether the digits are glued to a neighbour.
    private static func previousVisibleCharacter(
        _ characters: [Character],
        before index: Int
    ) -> (character: Character, index: Int)? {
        var position = index - 1
        while position >= 0, isInvisible(characters[position]) {
            position -= 1
        }
        guard position >= 0 else { return nil }
        return (characters[position], position)
    }

    /// The closest character at or after `index` that is not invisible.
    private static func nextVisibleCharacter(
        _ characters: [Character],
        from index: Int
    ) -> (character: Character, index: Int)? {
        var position = index
        while position < characters.count, isInvisible(characters[position]) {
            position += 1
        }
        guard position < characters.count else { return nil }
        return (characters[position], position)
    }

    /// Luhn over the window digits, from the per-parity sums: a digit
    /// at window position `i` is doubled exactly when its parity
    /// differs from the last position's parity.
    private static func passesLuhn(
        plainEven: Int, plainOdd: Int,
        doubledEven: Int, doubledOdd: Int,
        digitCount: Int
    ) -> Bool {
        // The last position is even exactly when digitCount is odd.
        let sum = digitCount % 2 == 1
            ? doubledOdd + plainEven
            : doubledEven + plainOdd
        return sum % 10 == 0
    }

    /// One separator atom between digit groups: a space, dot or hyphen
    /// (including the fullwidth hyphen), any Unicode whitespace (tab,
    /// line breaks, no-break and other space separators), or an
    /// invisible character. Invisibles, tabs and line breaks are
    /// separators here, never deleted, so inserting one inside the
    /// number cannot merge two groups into an unrecognized shape.
    private static func isCardSeparator(_ character: Character) -> Bool {
        if character == " " || character == "." || character == "-" {
            return true
        }
        return character.unicodeScalars.allSatisfy { scalar in
            scalar.value == 0xFF0D
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar)
                || isInvisibleScalarValue(scalar.value)
        }
    }

    /// Invisible characters: the same set the normalized pass drops
    /// (soft hyphen, zero-width and directional marks, word joiner,
    /// byte-order mark). They separate digit groups like a space and
    /// are skipped only when looking for a glued letter or underscore.
    private static func isInvisible(_ character: Character) -> Bool {
        // Fast path for the overwhelmingly common single-scalar
        // characters; the ranges are the invisible set above.
        guard character.unicodeScalars.count == 1,
              let value = character.unicodeScalars.first?.value else { return false }
        return isInvisibleScalarValue(value)
    }

    private static func isInvisibleScalarValue(_ value: UInt32) -> Bool {
        switch value {
        case 0x00AD, 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0xFEFF:
            return true
        default:
            return false
        }
    }

    private static func isHyphenOrDot(_ character: Character) -> Bool {
        character == "-" || character == "." || character == "\u{FF0D}"
    }

    private static func digitValue(_ character: Character) -> Int? {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first,
              CharacterSet.decimalDigits.contains(scalar) else { return nil }
        return scalar.properties.numericValue.flatMap { Int($0) }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character == "_" || character.isLetter || digitValue(character) != nil
    }
}
