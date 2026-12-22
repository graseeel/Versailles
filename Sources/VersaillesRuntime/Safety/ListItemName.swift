import Foundation
import VersaillesCore
import VersaillesPlatform

/// The name of a list item, for the confirmation that asks about it.
///
/// A row in Notes has no title, description or value of its own: the note's title is a text inside it. Without it
/// the question could only say "Apagar um item em Notas?" (M10, 21/12/2026). The name is the text a person reads
/// first in the row (`ListRowName`): the topmost, not the first in the tree, which in Notes is the preview
/// (M12, reteste 05:26). The Mac reader already names rows this way; this covers snapshots that come without it.
enum ListItemName {
    /// `element` with a label read from the texts inside it, when it is a row or a cell with no name of its own;
    /// any other element as it is.
    static func named(_ element: ScreenElement, in snapshot: AccessibilitySnapshot?) -> ScreenElement {
        guard ListRowName.needsName(element), let snapshot,
              let name = ListRowName.names(in: snapshot.elements)[element.id]
        else { return element }
        var named = element
        named.label = name
        return named
    }
}
