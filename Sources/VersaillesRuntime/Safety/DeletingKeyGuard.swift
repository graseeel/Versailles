import Foundation
import VersaillesCore
import VersaillesPlatform

/// Keys that delete what they land on, and the one item they may land on.
///
/// Delete (backspace) and Forward Delete, with any modifiers: ⌘⌫ moves the selected file to the Trash, ⌥⌫
/// deletes a word. Such a key goes out only when it would land on the item this request itself acted on last
/// (clicked, typed into, filled, pressed by accessibility): the item holds the focus, or it is selected in the list
/// that holds it. A request that acted on no item may still delete, once, the text its own keys selected or the one item
/// that was selected when it came, when that is what the person's words ask (`landing(of:asked:selectedIn:isFirst:on:)`).
/// Otherwise nothing reaches the screen and the loop decides again with the reason.
///
/// The retest of 21/12/2026 (G4): for "apaga a nota Teste Versailles" the model clicked the note's row by the
/// mouse, which did not select it, and a few keys later its Delete went to the editor of another note, which lost a
/// letter. The focus check before keys only made sure the focus had not moved since the gate looked, and the gate
/// had looked at that editor.
enum DeletingKeyGuard {
    /// Whether `combo` deletes what it lands on. On Windows Ctrl+D does too, in the Explorer, in the mail and in the lists of files that other
    /// applications open, which `screen` tells.
    static func deletes(_ combo: KeyCombo, on screen: AccessibilitySnapshot? = nil, of system: HostSystem = .current) -> Bool {
        if combo.key == "delete" || combo.key == "forward-delete" { return true }
        guard combo.mayDelete(on: system), let screen else { return false }
        var target = TargetContext(app: screen.app, element: screen.elements.first(where: \.isFocused),
                                   isWebPage: screen.elements.contains { $0.rawRole == "AXWebArea" })
        target.system = system
        return combo.meaning(at: target).key == "delete"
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

        /// What the gate judges. In a column of the Finder the item is the field with its name, and the key takes the file from the list, not that text.
        var judged: ScreenElement { item.id != holder.id && FieldFinder.isTextField(item) ? holder : item }
    }

    /// The element that would take a deleting key meant for `subject`, read from `snapshot`; nil when the key would
    /// land anywhere else.
    ///
    /// The key goes to the focused element. That is right when the focused element is the subject itself (the field
    /// the request typed into), or when it holds the subject and the subject, or the row it sits in, is selected (a
    /// list with the chosen note selected). A selection alone is not enough: in Notes the row of a note stays selected
    /// while the focus is in its editor, where Delete removes a letter.
    static func landing(for subject: ScreenElement, in snapshot: AccessibilitySnapshot, on system: HostSystem = .current) -> Landing? {
        guard let live = same(subject, in: snapshot),
              let focused = focus(in: snapshot), !isInAText(insteadOf: focused, in: snapshot) else { return nil }
        let item = live
        if focused.id == live.id { return Landing(holder: focused, item: item) }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let list = Self.list(around: focused, byID, on: system)
        var selected = false
        var current: ScreenElement? = live
        var steps = 0
        while let element = current, steps <= snapshot.elements.count {
            if element.id == focused.id || element.id == list?.id { return selected ? Landing(holder: focused, item: item) : nil }
            selected = selected || element.isSelected
            current = element.parent.flatMap { byID[$0] }
            steps += 1
        }
        return nil
    }

    /// The list whose selection takes the key while `focused` has the focus. The Finder gives it to the list; GNOME, to a line of it, which
    /// stays with it when another line is selected by accessibility.
    private static func list(around focused: ScreenElement, _ byID: [ElementID: ScreenElement], on system: HostSystem) -> ScreenElement? {
        guard system == .linux else { return focused.role == .list ? focused : nil }
        var holder: ScreenElement? = focused
        for _ in byID where holder.map({ [.row, .cell].contains($0.role) }) == true { holder = holder?.parent.flatMap { byID[$0] } }
        return holder?.role == .list ? holder : nil
    }

    /// What the application says has the focus. In the Finder every cell claims it too, those of the places on the side first.
    private static func focus(in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        snapshot.elements.first { $0.id == snapshot.focusedElement } ?? snapshot.elements.first(where: \.isFocused)
    }

    /// Whether the application says that the cursor is in a text while `focused` claims the focus too, as the chosen line does in the notes.
    private static func isInAText(insteadOf focused: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        FieldFinder.withTheFocus(on: snapshot).map { $0.id != focused.id } == true
    }

    /// Whether `action` selects text in the field with the focus: ⌘A, or ⇧ with an arrow, Home or End.
    static func selectsText(_ action: Action) -> Bool {
        guard case let .press(combo) = action else { return false }
        if combo.key == "a" { return combo.modifiers == [.command] }
        return ["up", "down", "left", "right", "home", "end"].contains(combo.key) && combo.modifiers.contains(.shift)
            && combo.modifiers.isSubset(of: [.shift, .option, .command])
    }

    /// The field with the focus, when it holds ordinary text: no secret, no payment, no terminal, nothing of Versailles itself.
    static func textField(on observation: ObservationUpdate) -> ScreenElement? {
        guard let field = FieldFinder.focused(on: observation.snapshot), !ConfirmationCategoryPolicy.isPaymentDetail(field) else { return nil }
        guard let metadata = observation.metadata else { return field }
        return metadata.focusedElement.map { $0.id == field.id } == false || metadata.focusedElementIsSecure
            || metadata.secureElementIDs.contains(field.id) || metadata.ownVersaillesElementIDs.contains(field.id) ? nil : field
    }

    /// Where the key may land when this request acted on no item, by the person's words (`AskedDeletion`): "apaga a última estrofe"
    /// on the text its own keys selected in `field`, while that field keeps the focus; "apaga isso", as the first thing the
    /// request does, on the only item selected in the list with the focus. A list not read whole may have more of them selected.
    static func landing(
        of combo: KeyCombo, asked request: String?, selectedIn field: ScreenElement?, isFirst: Bool, on observation: ObservationUpdate,
        of system: HostSystem = .current
    ) -> Landing? {
        let snapshot = observation.snapshot
        if let field {
            // With ⌘ it may take more than what is selected: the rest of the line.
            guard combo.modifiers.isSubset(of: [.option]), let live = same(field, in: snapshot), textField(on: observation)?.id == live.id,
                  AskedDeletion.isOfText(request, besides: names(ofRowsIn: snapshot).map(\.value)) else { return nil }
            return Landing(holder: live, item: live)
        }
        guard isFirst, !snapshot.truncated, snapshot.offscreenLeftOut != true,
              let focused = focus(in: snapshot), !isInAText(insteadOf: focused, in: snapshot) else { return nil }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let list = Self.list(around: focused, byID, on: system), observation.metadata?.ownVersaillesElementIDs.contains(list.id) != true else { return nil }
        // Of a selected row, not also the cells in it.
        let selected = snapshot.elements.filter { element in
            guard element.isSelected else { return false }
            var holder = element.parent.flatMap { byID[$0] }
            for _ in snapshot.elements {
                guard let current = holder, !current.isSelected else { return false }
                if current.id == list.id { return true }
                holder = current.parent.flatMap { byID[$0] }
            }
            return false
        }
        guard selected.count == 1, let item = selected.first else { return nil }
        let names = names(ofRowsIn: snapshot)
        let name = names[item.id] ?? ConfirmationQuestion.name(of: item)
        guard AskedDeletion.isOfSelectedItem(request, named: name, among: names.filter { $0.key != item.id }.map(\.value)) else { return nil }
        return Landing(holder: focused, item: item)
    }

    /// Whether the key would take all the text this request selected in `field` for the item it asks to delete: the model clicked in the
    /// text of a note, and ⌘A and Delete there delete no note.
    static func takesTextForAnItem(asked request: String?, selectedIn field: ScreenElement?, on observation: ObservationUpdate) -> Bool {
        field != nil && asksForAnItem(request, on: observation.snapshot)
    }

    /// Whether the words ask to delete a thing kept on its own, by what it is or by its name in a list of `snapshot`.
    static func asksForAnItem(_ request: String?, on snapshot: AccessibilitySnapshot) -> Bool {
        AskedDeletion.isOfAnItem(request, among: names(ofRowsIn: snapshot).map(\.value))
    }

    private static func names(ofRowsIn snapshot: AccessibilitySnapshot) -> [ElementID: String] {
        let own = snapshot.elements.filter { [.row, .cell].contains($0.role) }.compactMap { row in ConfirmationQuestion.name(of: row).map { (row.id, $0) } }
        return ListRowName.names(in: snapshot.elements).merging(own) { _, own in own }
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
    static let reason = "Delete key not sent: it goes only to the item this request acted on, selected in its focused list, "
        + "or once to text its own keys selected if the user asked to delete it. Prefer the item's own accessibility "
        + "action or the app's menu; to replace text, type over it."
    static var userMessage: String {
        appText("Não apertei a tecla de apagar: o item do pedido não estava selecionado.",
                "I didn't press the delete key: the item you asked about wasn't selected.")
    }
}
