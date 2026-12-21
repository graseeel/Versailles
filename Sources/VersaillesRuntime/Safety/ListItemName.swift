import Foundation
import VersaillesCore
import VersaillesPlatform

/// The name of a list item, for the confirmation that asks about it.
///
/// A row in Notes has no title, description or value of its own: the note's title is a text inside it. Without it
/// the question could only say "Apagar um item em Notas?" (M10, 21/12/2026). The name is the same text the gate
/// would read if the click went to that text instead of its row.
enum ListItemName {
    /// `element` with a label read from its first named descendant, when it is a row or a cell with no name of its
    /// own; any other element as it is.
    static func named(_ element: ScreenElement, in snapshot: AccessibilitySnapshot?) -> ScreenElement {
        guard element.role == .row || element.role == .cell,
              ConfirmationQuestion.name(of: element) == nil,
              let snapshot else { return element }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func descends(_ candidate: ScreenElement) -> Bool {
            var parent = candidate.parent
            var steps = 0
            while let id = parent, steps <= snapshot.elements.count {
                if id == element.id { return true }
                parent = byID[id]?.parent
                steps += 1
            }
            return false
        }
        guard let name = snapshot.elements.lazy
            .filter(descends)
            .compactMap(ConfirmationQuestion.name(of:))
            .first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return element }
        var named = element
        named.label = name
        return named
    }
}
