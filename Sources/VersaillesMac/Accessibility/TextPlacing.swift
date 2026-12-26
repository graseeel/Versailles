import VersaillesCore

/// Puts the cursor or the selection of one text field where a placement says, through what its system lets be asked and set. What was
/// asked for is read back: an editor may put the cursor elsewhere, or count its text in another way, and what is typed next takes the
/// place of what is selected.
struct TextPlacing {
    let value: String
    /// In UTF-16 units of `value`; empty where the cursor is. Nil when the application does not say.
    let selected: () -> Range<Int>?
    let selectedText: () -> String?
    /// Whether the application took it, which says nothing of what is selected then.
    let select: (Range<Int>) -> Bool

    func put(_ placement: TextPlacement) -> TextSelection? {
        let before = selected(), place = placement.selection(in: value, selected: before)
        switch placement {
        // The cursor is already there.
        case .beside: return before == nil ? nil : place
        // Nothing is to be typed, so nothing moves.
        case .instead where !place.foundText: return place
        default: break
        }
        func isSelected(_ range: Range<Int>) -> Bool { select(range) && selected() == range }
        // For the cursor alone the number is all that comes back, and it is the one asked for: the words next to it tell where it is.
        let words = place.range.isEmpty ? place.words(in: value) : place.range
        let isThere = words.map { isSelected($0) && Self.isWhat(selectedText(), of: value, in: $0) } != false
            && (!place.range.isEmpty || isSelected(place.range))
        // With nothing to be typed there, the next key of the person must not take the place of the words selected to look.
        if !isThere, let before { _ = select(before) }
        // Not typed again, wherever the cursor is.
        if case .unlessThere = placement, place.foundText { return place }
        return isThere ? place : nil
    }

    /// `range`, when what is selected there is what a field that holds `value` has there.
    static func selection(_ range: Range<Int>, holding value: String, selectedText: () -> String?) -> Range<Int>? {
        range.isEmpty ? range.lowerBound <= value.utf16.count ? range : nil : isWhat(selectedText(), of: value, in: range) ? range : nil
    }

    private static func isWhat(_ words: String?, of value: String, in range: Range<Int>) -> Bool {
        let place = TextSelection(range: range, before: "", foundText: true)
        return words.map { place.isWhat($0, selectedIn: value) } == true
    }
}
