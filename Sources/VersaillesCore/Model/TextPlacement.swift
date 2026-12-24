import Foundation

/// Where typed text goes in the field that has the focus, when that is not simply where the cursor is. Whatever it says, only
/// text the assistant typed itself ever leaves the field: what the person had selected stays, and so does all they wrote.
public enum TextPlacement: Hashable, Sendable {
    /// On a line of its own, below the paragraph the cursor is in.
    case ownLine
    /// In the place of this text, which the assistant typed there.
    case replacing(String)
    /// Below this text, which the assistant typed there.
    case after(String)
    /// As `ownLine`, for this text itself: with it there already, nothing is to be typed.
    case unlessThere(String)
    /// Where the cursor is, on a new line when that is right after this text, which the assistant typed there.
    case beside(String)

    /// What to select in a field that holds `value`, where `selected` is what is selected now. In UTF-16 units, as
    /// accessibility counts.
    public func selection(in value: String, selected: Range<Int>?) -> TextSelection {
        let units = Array(value.utf16)
        let isEmpty = value.allSatisfy(\.isWhitespace)
        let end = TextSelection(range: units.count..<units.count, before: isEmpty ? "" : "\n\n", foundText: false)
        switch self {
        case .ownLine:
            var place = min(max(selected?.upperBound ?? units.count, 0), units.count)
            while place < units.count, !Self.isLineBreak(units[place]) { place += 1 }
            let line = units[..<place].reversed().prefix { !Self.isLineBreak($0) }
            return TextSelection(range: place..<place, before: line.allSatisfy(Self.isSpace) ? "" : "\n", foundText: true)
        case let .replacing(text):
            guard let own = Self.onlyRange(of: text, in: units), Self.isSurelyItsOwn(own, in: units, cursor: selected?.upperBound) else { return end }
            return TextSelection(range: own, before: "", foundText: true)
        case let .after(text):
            return Self.onlyRange(of: text, in: units).map {
                TextSelection(range: $0.upperBound..<$0.upperBound, before: Self.separator(after: text), foundText: true)
            } ?? end
        case let .unlessThere(text):
            if let last = Self.ranges(of: text, in: units).last { return TextSelection(range: last.upperBound..<last.upperBound, before: "", foundText: true) }
            var place = TextPlacement.ownLine.selection(in: value, selected: selected)
            place.foundText = false
            return place
        case let .beside(text):
            let end = min(max(selected?.upperBound ?? units.count, 0), units.count), start = min(max(selected?.lowerBound ?? end, 0), end)
            let isGlued = start == end && Self.ranges(of: text, in: units).contains { $0.upperBound == end }
            return TextSelection(range: start..<end, before: isGlued ? "\n" : "", foundText: isGlued)
        }
    }

    /// A blank line between the stanzas or the paragraphs of a text that has them, else a new line.
    public static func separator(after text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n\n") ? "\n\n" : "\n"
    }

    /// Twice says nothing of which one was the assistant's.
    private static func onlyRange(of text: String, in units: [UInt16]) -> Range<Int>? {
        let found = ranges(of: text, in: units)
        return found.count == 1 ? found[0] : nil
    }

    /// A few words may be the person's own, in another note: only the cursor still right after them says they were just typed.
    private static func isSurelyItsOwn(_ range: Range<Int>, in units: [UInt16], cursor: Int?) -> Bool {
        if range.count >= 40 || units[range].contains(where: isLineBreak) { return true }
        guard let cursor, (range.upperBound...units.count).contains(cursor) else { return false }
        return units[range.upperBound..<cursor].allSatisfy { isSpace($0) || isLineBreak($0) }
    }

    /// Where `text` is, whole and as it was typed. Inside a word it is another word.
    private static func ranges(of text: String, in units: [UInt16]) -> [Range<Int>] {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.map(plain), held = units.map(plain)
        guard !wanted.isEmpty, wanted.count <= held.count else { return [] }
        var found: [Range<Int>] = []
        for start in 0...(held.count - wanted.count) where held[start] == wanted[0] {
            guard held[start..<(start + wanted.count)].elementsEqual(wanted) else { continue }
            let place = start..<(start + wanted.count)
            let isInAWord = start > 0 && isOfAWord(held[start - 1]) && isOfAWord(wanted[0])
                || place.upperBound < held.count && isOfAWord(held[place.upperBound]) && isOfAWord(wanted[wanted.count - 1])
            if !isInAWord { found.append(place) }
        }
        return found
    }

    /// Editors put their own quotes, spaces and line ends, each in the place of one that was typed.
    fileprivate static func plain(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0x201C, 0x201D: 0x22
        case 0x2018, 0x2019: 0x27
        case 0xA0: 0x20
        case 0x0D, 0x2028, 0x2029: 0x0A
        default: unit
        }
    }

    private static func isLineBreak(_ unit: UInt16) -> Bool { plain(unit) == 0x0A }
    private static func isSpace(_ unit: UInt16) -> Bool { plain(unit) == 0x20 || unit == 0x09 }

    /// Half of a pair (an emoji, a rare letter) counts as part of a word: a text is never cut in the middle of one.
    private static func isOfAWord(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return CharacterSet.alphanumerics.contains(scalar)
    }
}

/// What is to be selected in a field before some text is typed there, and what goes before that text.
public struct TextSelection: Hashable, Sendable {
    /// In UTF-16 units. Empty: only the cursor goes there, and nothing is taken away.
    public var range: Range<Int>
    /// Keeps the new text apart from what comes before it.
    public var before: String
    /// False: the text it was to go by is not there as it was typed, so the new one goes below everything.
    public var foundText: Bool

    public init(range: Range<Int>, before: String, foundText: Bool) {
        self.range = range
        self.before = before
        self.foundText = foundText
    }

    /// Whether `selected`, which the application says is selected now, is what this was to select in `value`.
    public func isWhat(_ selected: String, selectedIn value: String) -> Bool {
        let units = Array(value.utf16)
        return range.upperBound <= units.count && units[range].map(TextPlacement.plain) == selected.utf16.map(TextPlacement.plain)
    }
}
