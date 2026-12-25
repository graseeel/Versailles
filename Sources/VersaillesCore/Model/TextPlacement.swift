import Foundation

/// Where typed text goes in the field that has the focus, when that is not simply where the cursor is. Only text the assistant
/// typed itself leaves the field, and what the person asked to be another (`instead`): what they had selected stays, and so does all
/// they wrote. The quotes and the capital letters the system put in the assistant's text while it was typed change nothing (`TypedText`).
public enum TextPlacement: Hashable, Sendable {
    /// On a line of its own, below the paragraph the cursor is in.
    case ownLine
    /// In the place of this text, which the assistant typed there. `from`: where the cursor was then, in UTF-16 units, when that is known.
    case replacing(String, from: Int? = nil)
    /// In the place of this text of the person's, which they asked to be another: it is what they selected, or all that the field
    /// holds. `only`: the one stretch of it that changes (`TextChange.difference`), in UTF-16 units of it without the blanks at its two
    /// ends. With anything else there by now, nothing is to be typed (`TextSelection.foundText`).
    case instead(of: String, only: Range<Int>? = nil)
    /// Below this text, which the assistant typed there.
    case after(String)
    /// As `ownLine`, for this text itself: with it there already, nothing is to be typed.
    case unlessThere(String)
    /// Where the cursor is, on a new line when that is right after this text, which the assistant typed there.
    case beside(String)
    /// On a line of its own above everything: a title.
    case atTop
    /// On a line of its own below everything.
    case atEnd
    /// Right after what is selected, which stays as it is.
    case afterSelected
    /// Where the cursor is, apart from the words on its two sides and never inside one: on a line of its own in a list.
    case apart
    /// The cursor alone, at this place in UTF-16 units: where the person had it.
    case cursor(Int)

    /// The text whose place the new one takes.
    public var givesWay: String? {
        switch self {
        case let .replacing(text, _), let .instead(text, _): text
        default: nil
        }
    }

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
        case let .replacing(text, start):
            guard let own = Self.onlyRange(of: text, in: value), Self.isSurelyItsOwn(own, in: units, from: start, cursor: selected?.upperBound)
            else { return end }
            return TextSelection(range: own, before: "", foundText: true)
        case let .instead(text, part):
            let found = Self.exactRanges(of: text, in: units)
            let asked = [selected ?? 0..<0, units.indices].lazy.compactMap { Self.inside($0.clamped(to: units.indices), of: units) }
                .first { Self.isAll(text, of: String(decoding: units[$0], as: UTF16.self)) }
            // No longer selected, and there only once.
            guard let there = asked ?? (found.count == 1 ? found[0] : nil), part.map({ $0.upperBound <= there.count }) != false else { return end }
            let changes = part ?? 0..<there.count
            return TextSelection(range: there.lowerBound + changes.lowerBound..<there.lowerBound + changes.upperBound, before: "", foundText: true)
        case let .after(text):
            return Self.onlyRange(of: text, in: value).map {
                TextSelection(range: $0.upperBound..<$0.upperBound, before: Self.separator(after: text), foundText: true)
            } ?? end
        case let .unlessThere(text):
            if let last = Self.ranges(of: text, in: value).last { return TextSelection(range: last.upperBound..<last.upperBound, before: "", foundText: true) }
            var place = TextPlacement.ownLine.selection(in: value, selected: selected)
            place.foundText = false
            return place
        case let .beside(text):
            let end = min(max(selected?.upperBound ?? units.count, 0), units.count), start = min(max(selected?.lowerBound ?? end, 0), end)
            let isGlued = start == end && Self.ranges(of: text, in: value).contains { $0.upperBound == end }
            return TextSelection(range: start..<end, before: isGlued ? "\n" : "", foundText: isGlued)
        case .atTop:
            return TextSelection(range: 0..<0, before: "", after: isEmpty ? "" : "\n", foundText: true)
        case .atEnd: return TextPlacement.ownLine.selection(in: value, selected: nil)
        case .afterSelected:
            let chosen = (selected ?? units.count..<units.count).clamped(to: units.indices)
            guard let last = units[chosen].lastIndex(where: Self.isInk) else { return TextSelection(range: chosen.upperBound..<chosen.upperBound, before: "", foundText: true) }
            // A whole paragraph is selected with the break at its end, which stays after the new words.
            let place = last + 1, isInAWord = place < units.count && Self.isOfAWord(units[place])
            return TextSelection(range: place..<place, before: " ", after: isInAWord ? " " : "", foundText: true)
        case .apart:
            var place = min(max(selected?.upperBound ?? units.count, 0), units.count)
            let start = units[..<place].lastIndex(where: Self.isLineBreak).map { $0 + 1 } ?? 0, end = units[place...].firstIndex(where: Self.isLineBreak) ?? units.count
            let isInAList = Self.isALine(units[start..<end], ofAListIn: units)
            guard units[start..<place].contains(where: Self.isInk) else {
                return TextSelection(range: place..<place, before: "", after: !units[place..<end].contains(where: Self.isInk) ? "" : isInAList ? "\n" : " ", foundText: true)
            }
            if isInAList { return TextPlacement.ownLine.selection(in: value, selected: place..<place) }
            while place < end, Self.isOfAWord(units[place]), Self.isOfAWord(units[place - 1]) { place += 1 }
            let isBeforeAWord = place < end && Self.isOfAWord(units[place])
            return TextSelection(range: place..<place, before: Self.isSpace(units[place - 1]) ? "" : " ", after: isBeforeAWord ? " " : "", foundText: true)
        case let .cursor(place):
            let place = min(max(place, 0), units.count)
            return TextSelection(range: place..<place, before: "", foundText: true)
        }
    }

    /// A short line that ends no sentence, among others: what is added there goes on a line of its own.
    private static func isALine(_ line: ArraySlice<UInt16>, ofAListIn units: [UInt16]) -> Bool {
        guard units.split(whereSeparator: isLineBreak).count(where: { $0.contains(where: isInk) }) > 1, let last = line.last(where: isInk) else { return false }
        return line.split(whereSeparator: isSpace).count <= 8 && !".!?:;,\u{2026}".utf16.contains(last)
    }

    /// Whether `text` is all that `value` holds, whatever blanks are around it.
    public static func isAll(_ text: String, of value: String) -> Bool {
        let wanted = Array(text.utf16), held = Array(value.utf16)
        guard let one = inside(wanted.indices, of: wanted), let other = inside(held.indices, of: held) else { return false }
        return wanted[one].map(plain) == held[other].map(plain)
    }

    /// Selects again what was `selected` in a field that holds `value`, for a change of it that is not typed after all. Nil when it holds
    /// nothing.
    public static func back(to selected: Range<Int>, in value: String) -> TextPlacement? {
        let units = Array(value.utf16)
        guard let ink = inside(units.indices, of: units) else { return nil }
        let place = selected.clamped(to: ink)
        return .instead(of: value, only: place.lowerBound - ink.lowerBound..<place.upperBound - ink.lowerBound)
    }

    /// A blank line between the stanzas or the paragraphs of a text that has them, else a new line.
    public static func separator(after text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).contains("\n\n") ? "\n\n" : "\n"
    }

    /// Twice says nothing of which one was the assistant's.
    private static func onlyRange(of text: String, in value: String) -> Range<Int>? {
        let found = ranges(of: text, in: value)
        return found.count == 1 ? found[0] : nil
    }

    /// As it was typed, else as the system corrects what is typed.
    private static func ranges(of text: String, in value: String) -> [Range<Int>] {
        let exact = exactRanges(of: text, in: Array(value.utf16))
        return exact.isEmpty ? TypedText.ranges(of: text, in: value, allowing: .none) : exact
    }

    /// Whether `text`, a few words that any note may have, is in `value` at another place than the `start` it was typed at, with the cursor
    /// away from it: they are then of another note.
    public static func isOfAnother(_ text: String, from start: Int?, in value: String, cursor: Int?) -> Bool {
        let units = Array(value.utf16)
        guard let start, let cursor, let found = onlyRange(of: text, in: value), !isBlank(from: start, to: found.lowerBound, in: units) else { return false }
        return !isSurelyItsOwn(found, in: units, from: start, cursor: cursor)
    }

    private static func isBlank(from start: Int, to end: Int, in units: [UInt16]) -> Bool {
        (0...units.count).contains(start) && (start...units.count).contains(end) && !units[start..<end].contains(where: isInk)
    }

    /// A few words, or two short lines, may be the person's own, in another note: only the cursor still right after them, or in them where
    /// they were typed, says they were just typed, and never when what was typed began somewhere else.
    private static func isSurelyItsOwn(_ range: Range<Int>, in units: [UInt16], from start: Int?, cursor: Int?) -> Bool {
        if range.count >= 40 || units[range].split(whereSeparator: isLineBreak).count(where: { $0.contains(where: isInk) }) > 2 { return true }
        let beginsThere = start.map { isBlank(from: $0, to: range.lowerBound, in: units) }
        // A word of it was changed since, and the cursor was left there. A note that was just opened has the cursor before everything.
        if beginsThere == true, let cursor, cursor > range.lowerBound, cursor < range.upperBound { return true }
        return cursor.map { isBlank(from: range.upperBound, to: $0, in: units) } == true && beginsThere != false
    }

    /// `text` without the blanks at its two ends, by the same rule as in the field.
    static func withoutBlanks(_ text: String) -> String {
        let units = Array(text.utf16)
        return inside(units.indices, of: units).map { String(decoding: units[$0], as: UTF16.self) } ?? ""
    }

    /// `range` without the blanks at its two ends; nil when there is nothing else in it.
    private static func inside(_ range: Range<Int>, of units: [UInt16]) -> Range<Int>? {
        guard let first = units[range].firstIndex(where: isInk), let last = units[range].lastIndex(where: isInk) else { return nil }
        return first..<(last + 1)
    }

    /// Where `text` is, whole and as it was typed. Inside a word it is another word.
    static func exactRanges(of text: String, in units: [UInt16]) -> [Range<Int>] {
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
    static func plain(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0x201C, 0x201D: 0x22
        case 0x2018, 0x2019: 0x27
        case 0xA0: 0x20
        case 0x0D, 0x2028, 0x2029: 0x0A
        default: unit
        }
    }

    fileprivate static func isLineBreak(_ unit: UInt16) -> Bool { plain(unit) == 0x0A }
    private static func isSpace(_ unit: UInt16) -> Bool { plain(unit) == 0x20 || unit == 0x09 }
    static func isInk(_ unit: UInt16) -> Bool { !isSpace(unit) && !isLineBreak(unit) }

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
    /// Keeps the new text apart from what comes before it, and from what comes after it.
    public var before: String, after: String
    /// False: the text it was to go by is not there as it was typed, so the new one goes below everything.
    public var foundText: Bool

    public init(range: Range<Int>, before: String, after: String = "", foundText: Bool) {
        (self.range, self.before, self.after, self.foundText) = (range, before, after, foundText)
    }

    /// Whether `selected`, which the application says is selected now, is what this was to select in `value`.
    public func isWhat(_ selected: String, selectedIn value: String) -> Bool {
        let units = Array(value.utf16)
        return range.upperBound <= units.count && units[range].map(TextPlacement.plain) == selected.utf16.map(TextPlacement.plain)
    }

    /// The words of `value` right before the cursor this puts there, else right after it, on one line and never cut in the middle of a
    /// character. An editor that counts in another way takes the same number for another place, and only the words tell. Nil when there
    /// are none.
    public func words(in value: String) -> Range<Int>? {
        let units = Array(value.utf16), place = min(max(range.lowerBound, 0), units.count), most = 60
        if let last = units[..<place].lastIndex(where: TextPlacement.isInk) {
            let start = last + 1 - min(most, units[...last].reversed().prefix { !TextPlacement.isLineBreak($0) }.count)
            return (UTF16.isTrailSurrogate(units[start]) ? start + 1 : start)..<(last + 1)
        }
        guard let first = units[place...].firstIndex(where: TextPlacement.isInk) else { return nil }
        let end = first + min(most, units[first...].prefix { !TextPlacement.isLineBreak($0) }.count)
        return first..<(end < units.count && UTF16.isTrailSurrogate(units[end]) ? end - 1 : end)
    }
}
