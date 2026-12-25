import VersaillesCore

/// What is selected in an element, asked of the application right before a step that would type over it or delete it. The reading of
/// the screen has no such thing: it says what a field holds and which rows it saw.
public enum ElementSelection: Hashable, Sendable {
    /// In a text; empty when there is only the cursor.
    case text(String)
    /// How many in a list, the ones out of sight too, and what a person reads first in one of them. That may be in a field
    /// whose text the reading of the screen hides.
    case items(Int, first: String?)
}
