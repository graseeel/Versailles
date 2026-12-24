import Foundation

/// A text the assistant typed, looked for as the field holds it now.
///
/// The system corrects what is typed while it comes: a capital letter at the start of a line, curly quotes, one dash for two,
/// one sign for three dots, a full stop for two spaces, a word spelled right or written out. With nothing else changed it is
/// still the same text; with a line changed by somebody it is not.
public enum TypedText {
    /// How much more than the letter case, the quotes, the dashes and the dots may be another now.
    public enum Corrections: Hashable, Sendable {
        /// No word.
        case none
        /// One word, by a letter or two, in a text of several.
        case aWord
        /// It was typed this very moment, and nobody else had the time to change it: a few words, whatever took their place. `from`
        /// is where the cursor was before, in UTF-16 units: what begins there is surely it.
        case justTyped(from: Int?)

        var isJustTyped: Bool { if case .justTyped = self { true } else { false } }
    }

    /// Where `value` holds `typed` now, in UTF-16 units. Nil when it is not there, or is there twice: only the `cursor`, still right after
    /// what was typed this very moment, says then which one it is.
    public static func place(of typed: String, in value: String, allowing corrections: Corrections, cursor: Int? = nil) -> Range<Int>? {
        if case let .justTyped(start?) = corrections, let there = range(of: typed, from: start, in: value) { return there }
        let found = places(of: typed, in: value, allowing: corrections)
        guard found.count > 1, corrections.isJustTyped, let cursor else { return found.count == 1 ? found[0] : nil }
        let units = Array(value.utf16)
        return found.first { ($0.upperBound...units.count).contains(cursor) && !units[$0.upperBound..<cursor].contains(where: TextPlacement.isInk) }
    }

    /// A text typed in pieces is one text: the piece at `place` with `earlier`, when it was put right after it, right before it or inside
    /// it, and nothing of anybody else's is between the two. `place` itself when it was not.
    public static func whole(of place: Range<Int>, with earlier: String, in value: String) -> Range<Int> {
        let units = Array(value.utf16)
        // The two sides of the piece, without the blanks that keep them apart from it.
        let left = (units[..<place.lowerBound].lastIndex(where: TextPlacement.isInk) ?? -1) + 1
        let right = units[place.upperBound...].firstIndex(where: TextPlacement.isInk) ?? units.count
        let before = Array(units[left..<place.lowerBound]), after = Array(units[place.upperBound..<right])
        // Whichever of the blanks were there before the piece was.
        for gap in [before, after, before + after, []] {
            let cut = left + gap.count, was = String(decoding: Array(units[..<left]) + gap + Array(units[right...]), as: UTF16.self)
            guard let own = places(of: earlier, in: was, allowing: .aWord).first(where: { $0.lowerBound <= cut && $0.upperBound >= left }) else { continue }
            return (own.lowerBound < left ? own.lowerBound : place.lowerBound)..<(own.upperBound > cut ? own.upperBound - cut + right : place.upperBound)
        }
        return place
    }

    /// As it was typed, else as it may have been corrected.
    private static func places(of typed: String, in value: String, allowing corrections: Corrections) -> [Range<Int>] {
        let exact = TextPlacement.exactRanges(of: typed, in: Array(value.utf16))
        return exact.isEmpty ? ranges(of: typed, in: value, allowing: corrections) : exact
    }

    /// `typed` where the cursor was as it began. As much as half of it may be corrected: what is there is nobody else's.
    private static func range(of typed: String, from start: Int, in value: String) -> Range<Int>? {
        let wanted = tokens(typed.trimmingCharacters(in: .whitespacesAndNewlines)), held = tokens(value), words = wanted.count { $0.isWord }
        guard !wanted.isEmpty, let first = held.firstIndex(where: { $0.range.lowerBound >= start && !$0.isBlank && !$0.isLines }),
              let end = end(of: wanted, from: first, in: held, allowed: max(1, words / 2), .justTyped(from: start)) else { return nil }
        return held[first].range.lowerBound..<held[end - 1].range.upperBound
    }

    /// Each place of `value` where `typed` is, in UTF-16 units.
    static func ranges(of typed: String, in value: String, allowing corrections: Corrections) -> [Range<Int>] {
        let wanted = tokens(typed.trimmingCharacters(in: .whitespacesAndNewlines)), held = tokens(value)
        guard !wanted.isEmpty else { return [] }
        let words = wanted.count { $0.isWord }
        let allowed = switch corrections {
        case .none: 0
        case .aWord: words >= 8 ? 1 : 0
        // A few words with one of them another may be somebody else's.
        case .justTyped: words >= 4 ? max(1, words / 8) : 0
        }
        var found: [Range<Int>] = [], start = 0
        while start < held.count {
            if let end = end(of: wanted, from: start, in: held, allowed: allowed, corrections) {
                found.append(held[start].range.lowerBound..<held[end - 1].range.upperBound)
                start = end
            } else {
                start += 1
            }
        }
        return found
    }

    // MARK: - Side by side

    /// Where in `held` the whole of `wanted` ends when it begins at `start`; nil when something else is there.
    private static func end(of wanted: [Token], from start: Int, in held: [Token], allowed: Int, _ corrections: Corrections) -> Int? {
        var (here, there, left) = (0, start, allowed)
        while here < wanted.count {
            if there < held.count, isSame(wanted[here], held[there], corrections) {
                (here, there) = (here + 1, there + 1)
            } else if case .blank(isWide: true) = wanted[here].kind, there + 1 < held.count, held[there].kind == .sign("."), held[there + 1].isBlank {
                (here, there) = (here + 1, there + 2)
            } else if left > 0, let (out, into) = correction(wanted, here, held, there, corrections) {
                (here, there, left) = (here + out, there + into, left - 1)
            } else {
                return nil
            }
        }
        return there
    }

    private static func isSame(_ one: Token, _ other: Token, _ corrections: Corrections) -> Bool {
        // An editor of the web may count the lines between two paragraphs in its own way.
        if corrections.isJustTyped, case .lines = one.kind, case .lines = other.kind { return true }
        if one.isBlank, other.isBlank { return true }
        return one.kind == other.kind
    }

    /// How many pieces of each side are one correction, with the text going on right after it as it was typed.
    private static func correction(_ wanted: [Token], _ here: Int, _ held: [Token], _ there: Int, _ corrections: Corrections) -> (Int, Int)? {
        func goesOn(_ out: Int, _ into: Int) -> Bool {
            let rest = wanted.dropFirst(here + out).prefix(3)
            return held.count - there - into >= rest.count && zip(rest, held.dropFirst(there + into)).allSatisfy { isSame($0, $1, corrections) }
        }
        guard here < wanted.count, there < held.count else { return nil }
        if isAlike(wanted[here], held[there]), goesOn(1, 1) { return (1, 1) }
        // "Omw" and "On my way!", "(c)" and "©". At the end nothing would tell where it stops.
        guard corrections.isJustTyped, here > 0 else { return nil }
        for size in 2...10 {
            for out in max(0, size - 8)...min(3, size) where here + out < wanted.count && there + size - out <= held.count {
                let gone = wanted[here..<(here + out)], new = held[there..<(there + size - out)]
                // No number becomes another by itself.
                if (gone + new).contains(where: \.isLines) || gone.contains(where: \.hasDigits) && new.contains(where: \.hasDigits) { continue }
                if goesOn(out, size - out) { return (out, size - out) }
            }
        }
        return nil
    }

    /// A word spelled right: the same but for a letter or two. A number is never corrected.
    private static func isAlike(_ one: Token, _ other: Token) -> Bool {
        guard case let .word(typed) = one.kind, case let .word(held) = other.kind else { return false }
        return isAlike(typed, held)
    }

    static func isAlike(_ typed: String, _ held: String) -> Bool {
        let (a, b) = (Array(typed), Array(held)), longest = max(a.count, b.count)
        guard abs(a.count - b.count) <= 2, (a + b).allSatisfy(\.isLetter) else { return false }
        func bare(_ word: String) -> String { word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        return longest >= 3 && changes(a, b) <= min(2, longest / 3) || bare(typed) == bare(held)
    }

    /// The letters put in, taken out, changed, or swapped with the next one.
    private static func changes(_ a: [Character], _ b: [Character]) -> Int {
        var before: [Int] = [], last = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], before[j - 2] + 1) }
            }
            (before, last) = (last, row)
        }
        return last[b.count]
    }

    // MARK: - Pieces

    private struct Token {
        enum Kind: Hashable {
            /// With its first letter small: the system writes the first one of a line, and of a name, large.
            case word(String)
            case sign(String)
            /// Two spaces or more.
            case blank(isWide: Bool)
            /// How many line breaks, and the spaces after the last one.
            case lines(Int, indent: Int)
        }

        var kind: Kind
        /// In UTF-16 units.
        var range: Range<Int>

        var isWord: Bool { if case .word = kind { true } else { false } }
        var isBlank: Bool { if case .blank = kind { true } else { false } }
        var isLines: Bool { if case .lines = kind { true } else { false } }
        var hasDigits: Bool { if case let .word(text) = kind { text.contains(where: \.isWholeNumber) } else { false } }
    }

    private static func tokens(_ text: String) -> [Token] {
        var tokens: [Token] = [], word = "", start = 0, at = 0
        func close() {
            guard !word.isEmpty else { return }
            tokens.append(Token(kind: .word(word.prefix(1).lowercased() + word.dropFirst()), range: start..<at))
            word = ""
        }
        for character in text {
            let width = character.utf16.count
            defer { at += width }
            if isOfAWord(character) {
                if word.isEmpty { start = at }
                word.append(character)
                continue
            }
            close()
            let kind: Token.Kind = character.isNewline ? .lines(1, indent: 0) : character.isWhitespace ? .blank(isWide: false) : .sign(sign(character))
            if let last = tokens.last, let both = joined(last.kind, kind) {
                tokens[tokens.count - 1] = Token(kind: both, range: last.range.lowerBound..<(at + width))
            } else {
                tokens.append(Token(kind: kind, range: at..<(at + width)))
            }
        }
        close()
        return tokens
    }

    /// Blanks, line breaks, dashes and dots count as one with the ones before them.
    private static func joined(_ last: Token.Kind, _ next: Token.Kind) -> Token.Kind? {
        switch (last, next) {
        case (.blank, .blank): .blank(isWide: true)
        case (.blank, .lines): next
        case let (.lines(count, _), .lines): .lines(count + 1, indent: 0)
        case let (.lines(count, indent), .blank): .lines(count, indent: indent + 1)
        case (.sign("-"), .sign("-")): last
        case (.sign("."), .sign(".")): .sign("..")
        case (.sign(".."), .sign(".")), (.sign("..."), .sign(".")): .sign("...")
        default: nil
        }
    }

    private static func sign(_ character: Character) -> String {
        switch character {
        case "\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{AB}", "\u{BB}": "\""
        case "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2039}", "\u{203A}": "'"
        case "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}": "-"
        case "\u{2026}": "..."
        default: String(character)
        }
    }

    private static func isOfAWord(_ character: Character) -> Bool {
        character.unicodeScalars.first.map(CharacterSet.alphanumerics.contains) == true
    }
}
