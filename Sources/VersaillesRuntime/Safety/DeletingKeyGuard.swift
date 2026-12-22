import Foundation
import VersaillesCore
import VersaillesPlatform

/// Keys that delete what they land on, and the one item they may land on.
///
/// Delete (backspace) and Forward Delete, with any modifiers: ⌘⌫ moves the selected file to the Trash, ⌥⌫
/// deletes a word. Such a key goes out only when it would land on the item this request itself acted on last
/// (clicked, typed into, filled, pressed by accessibility): the item holds the focus, or it is selected in the list
/// that holds it. Otherwise nothing reaches the screen and the loop decides again with the reason.
///
/// The retest of 21/12/2026 (G4): for "apaga a nota Teste Versailles" the model clicked the note's row by the
/// mouse, which did not select it, and a few keys later its Delete went to the editor of another note, which lost a
/// letter. The focus check before keys only made sure the focus had not moved since the gate looked, and the gate
/// had looked at that editor.
enum DeletingKeyGuard {
    /// Whether `combo` deletes what it lands on.
    static func deletes(_ combo: KeyCombo) -> Bool {
        combo.key == "delete" || combo.key == "forward-delete"
    }

    /// Whether a deleting key from `origin` needs an item chosen earlier in the request. The person's own words
    /// ("aperta delete") name the key for the focus they left; a model's plan does not know where the focus is.
    static func needsSubject(_ origin: ActionOrigin) -> Bool {
        switch origin {
        case .user, .fastPath: false
        case .planner, .untrusted: true
        }
    }

    /// Whether the request's own last step chose an item a deleting key may later land on.
    static func choosesItem(_ action: Action) -> Bool {
        switch action {
        case .click, .typeText, .setValue, .performElementAction:
            return true
        default:
            return false
        }
    }

    /// Where a deleting key would land, and what it would delete.
    struct Landing: Equatable {
        /// The focused element, which takes the key: the approved target the executor checks live.
        var holder: ScreenElement
        /// The item chosen by the request, as it is now: what the confirmation names.
        var item: ScreenElement
    }

    /// The element that would take a deleting key meant for `subject`, read from `snapshot`; nil when the key would
    /// land anywhere else.
    ///
    /// The key goes to the focused element. That is right when the focused element is the subject itself (the field
    /// the request typed into), or when it holds the subject and the subject, or the row it sits in, is selected (a
    /// list with the chosen note selected). A selection alone is not enough: in Notes the row of a note stays selected
    /// while the focus is in its editor, where Delete removes a letter.
    static func landing(for subject: ScreenElement, in snapshot: AccessibilitySnapshot) -> Landing? {
        guard let live = same(subject, in: snapshot),
              let focused = snapshot.elements.first(where: \.isFocused) else { return nil }
        let item = live
        if focused.id == live.id { return Landing(holder: focused, item: item) }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var selected = false
        var current: ScreenElement? = live
        var steps = 0
        while let element = current, steps <= snapshot.elements.count {
            if element.id == focused.id { return selected ? Landing(holder: focused, item: item) : nil }
            selected = selected || element.isSelected
            current = element.parent.flatMap { byID[$0] }
            steps += 1
        }
        return nil
    }

    /// `subject` as it is in `snapshot`: the element under the same id when it is still the same one, otherwise the
    /// only element with its identity (`ElementIdentity`). Nil when it is gone or several look the same.
    static func same(_ subject: ScreenElement, in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let same = snapshot.elements.filter {
            ElementIdentity.mismatch(approved: subject, live: $0, approvedValueIsRedacted: true) == nil
        }
        if let exact = same.first(where: { $0.id == subject.id }) { return exact }
        return same.count == 1 ? same[0] : nil
    }

    /// For the planner's next round, in its language.
    static let reason = "Delete key not sent: the focus is not on the item this request acted on, nor on the list "
        + "where that item is selected. Prefer the item's own accessibility action, or select the item (it must show "
        + "as selected, with its list focused) and use the app's menu or the key."
    static var userMessage: String {
        appText("Não apertei a tecla de apagar: o item do pedido não estava selecionado.",
                "I didn't press the delete key: the item you asked about wasn't selected.")
    }
}
