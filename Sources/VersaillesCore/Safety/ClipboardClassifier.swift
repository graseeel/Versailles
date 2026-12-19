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
/// - Payment cards: `SecretPatternMatcher.paymentCardMatches` (digit groups
///   separated by space, `.` or `-`, Luhn-checked). Because that pattern
///   anchors with `(?<!\d)…(?!\d)`, a card pasted right after another number
///   (`123 4111 1111 1111 1111`) or glued to one would be swallowed by the
///   neighboring digits when matched against the whole text. The classifier
///   therefore also runs the same matcher on candidate substrings starting
///   at each digit group of a digit/separator run (and, for short runs, at
///   every digit), which recovers the card without widening the pattern.
///   The normalized text is tried as well, so invisible characters inside
///   the number do not hide it.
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
        if containsPaymentCardMatch(in: text) { return true }
        let normalizedText = SafetyTextAnalysis.normalized(text)
        guard normalizedText != text else { return false }
        return containsPaymentCardMatch(in: normalizedText)
    }

    private static func containsPaymentCardMatch(in text: String) -> Bool {
        if !SecretPatternMatcher.paymentCardMatches(in: text).isEmpty { return true }

        let characters = Array(text)
        var index = 0
        while index < characters.count {
            guard isCardDigit(characters[index]) else {
                index += 1
                continue
            }
            var runEnd = index
            var digitCount = 0
            while runEnd < characters.count,
                  isCardDigit(characters[runEnd]) || isCardSeparator(characters[runEnd]) {
                if isCardDigit(characters[runEnd]) { digitCount += 1 }
                runEnd += 1
            }
            while runEnd > index && isCardSeparator(characters[runEnd - 1]) {
                runEnd -= 1
            }

            // Candidate starts: every digit that follows a separator (the
            // start of each digit group), plus — for short runs — every
            // digit, which covers a card glued directly onto another number.
            // Each candidate is truncated to a window longer than any match
            // the pattern can produce (19 digits + 18 separators = 37
            // characters), so the lookahead at the window edge still sees the
            // following character of the original text.
            let windowLimit = runEnd
            let triesEveryDigit = digitCount <= 64
            var start = index
            while start < windowLimit {
                let followsSeparator = start == index || isCardSeparator(characters[start - 1])
                if isCardDigit(characters[start]), followsSeparator || triesEveryDigit {
                    let end = min(windowLimit, start + 40)
                    let candidate = String(characters[start..<end])
                    if !SecretPatternMatcher.paymentCardMatches(in: candidate).isEmpty {
                        return true
                    }
                }
                start += 1
            }
            index = runEnd
        }
        return false
    }

    private static func isCardDigit(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return false }
        return CharacterSet.decimalDigits.contains(scalar)
    }

    private static func isCardSeparator(_ character: Character) -> Bool {
        character == " " || character == "." || character == "-"
    }
}
