import Foundation

/// What becomes of the text a field holds when a step writes over it, for a question to be asked only when some of the person's may go
/// with nobody asking for that.
public enum WrittenOver {
    /// Whether the words ask for all that is written in the field they are in to go: "limpa esse campo", "esvazia essa caixa", "empty it".
    /// `sayingTheField`: only pointing at it is not enough, as when the words may be for somebody else.
    public static func isToBeEmptied(_ requestText: String?, sayingTheField: Bool) -> Bool {
        let intent = RequestIntent(requestText)
        return sayingTheField ? intent.asksToEmptyAField : intent.asksToEmptyIt
    }

    /// Whether all of the text that was there is still in the new one: then the step only adds, as at the cursor.
    static func keepsAll(_ step: ActionStep, field: ScreenElement) -> Bool {
        guard let new = SafetyTextAnalysis.typedPayload(step.action), let old = old(for: step, in: field) else { return false }
        return keepsAll(of: old, in: new)
    }

    /// Whether the person asked for their text to be another ("deixa mais simpático", "troca quarta por quinta"), and the step puts one in
    /// the place of that very text. That it is a version of it, and leaves out nothing else, was judged with the text at hand
    /// (`ExistingTextProtection`).
    static func isAsked(_ step: ActionStep, requestText: String?) -> Bool {
        guard case .instead? = step.textPlacement, !step.isOfAnotherText, let requestText else { return false }
        let said = Addressing.stripWake(normalized: TextNormalizer.normalize(requestText), original: requestText, config: FastPathConfig()).originalRemainder ?? requestText
        return TextIntent(said) != nil
    }

    /// The text that gives way: the one the loop read right before the step, or the value on the screen. Nil when it cannot be read.
    private static func old(for step: ActionStep, in field: ScreenElement) -> String? {
        if case let .instead(old, _)? = step.textPlacement { return old }
        guard step.textPlacement == nil, let value = field.value, !value.hasPrefix("<hidden len=") else { return nil }
        return value
    }

    /// Whether every word, sign and line of `old` is in `new`, in the same order. What comes between them comes in few places, one for each
    /// sentence, item or line: words spread over another text are no longer that text.
    static func keepsAll(of old: String, in new: String) -> Bool {
        let was = pieces(old), now = pieces(new)
        guard !was.isEmpty else { return true }
        var next = 0, parted = 0
        for (index, piece) in was.enumerated() {
            guard let found = now[next...].firstIndex(of: piece) else { return false }
            if index > 0, found > next { parted += 1 }
            next = found + 1
        }
        return parted <= 1 + was.count { $0 == "\n" || $0.count == 1 && ".!?;,\u{2026}".contains($0) }
    }

    /// A word, a number or an address is one piece: "50" is not in "500", nor in "50.000". So is each sign and each picture, and the breaks
    /// between two lines, however many. The blanks between words are not counted.
    private static func pieces(_ text: String) -> [String] {
        let characters = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var pieces: [String] = [], word = ""
        func isOfAWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        for (index, character) in characters.enumerated() {
            let joins = !word.isEmpty && ".,:/@_-'\u{2019}".contains(character) && index + 1 < characters.count && isOfAWord(characters[index + 1])
            if isOfAWord(character) || joins {
                word.append(character)
                continue
            }
            if !word.isEmpty { pieces.append(word) }
            word = ""
            if character.isNewline {
                if pieces.last != "\n" { pieces.append("\n") }
            } else if !character.isWhitespace {
                pieces.append(straight[character] ?? String(character))
            }
        }
        return word.isEmpty ? pieces : pieces + [word]
    }
    /// A model writes a quote one way, and an editor turns it another.
    private static let straight: [Character: String] = ["\u{201C}": "\"", "\u{201D}": "\"", "\u{2018}": "'", "\u{2019}": "'"]
}
