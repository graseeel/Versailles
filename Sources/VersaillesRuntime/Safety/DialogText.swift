import Foundation
import VersaillesCore

/// The words of the dialog a step answers: the sheet, the alert or the popover around its target, or the one open in front
/// when the target is outside every dialog's tree (a key, or a reader that lost the parents).
enum DialogText {
    /// A dialog asks in a few lines; past this it is a whole panel.
    private static let limit = 800

    static func around(_ element: ScreenElement?, in snapshot: AccessibilitySnapshot) -> String? {
        dialog(around: element, in: snapshot) { $0.role == .staticText }.flatMap { found in words(of: [found.itself] + found.inside.map(\.item)) }
    }

    /// What that dialog says by itself: not what people wrote, which a page puts in a field, a post, a list or a log, nor the names of
    /// its other controls, nor a title that repeats what was written ("Convite", the subject of an e-mail).
    static func ownWords(around element: ScreenElement?, in snapshot: AccessibilitySnapshot) -> String? {
        let written = Set(snapshot.elements.filter { writing.contains($0.role) }.compactMap(\.value))
        return dialog(around: element, in: snapshot) { $0.role == .staticText }.flatMap { found in
            let own = found.inside.filter { !$0.holders.contains { $0.role.isControl || holdsWhatPeopleWrote($0) } }
            return words(of: [found.itself] + own.map(\.item), leavingOut: written)
        }
    }

    /// Whether the dialog around `button` only tells something: it asks and accepts nothing, and there is nothing else in it to press.
    static func onlyTells(around button: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        guard let found = dialog(around: button, in: snapshot, holding: { $0.role == .staticText || $0.role.isControl }),
              let words = words(of: [found.itself] + found.inside.map(\.item).filter { $0.role == .staticText }) else { return false }
        return !words.contains("?") && !SendingPlace.letsSomebodyIn(words)
            && !SendingPlace.doesMoreThanSend(dialog: words, elements: found.inside.map(\.item))
            && found.inside.allSatisfy { $0.item.role == .staticText || $0.item.id == button.id || $0.item.subrole == "AXCloseButton" }
    }

    /// The innermost dialog around `element`, or the last one opened when none is, and what is `holding` in it, each with its holders
    /// up to the dialog.
    private static func dialog(
        around element: ScreenElement?, in snapshot: AccessibilitySnapshot, holding wanted: (ScreenElement) -> Bool
    ) -> (itself: ScreenElement, inside: [(item: ScreenElement, holders: [ScreenElement])])? {
        let dialogs = snapshot.elements.filter(isDialog)
        guard !dialogs.isEmpty else { return nil }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func holders(of item: ScreenElement, in dialog: ScreenElement) -> [ScreenElement]? {
            var parent = item.parent, holders: [ScreenElement] = []
            for _ in 0..<snapshot.elements.count {
                guard let id = parent else { return nil }
                if id == dialog.id { return holders }
                guard let holder = byID[id] else { return nil }
                holders.append(holder)
                parent = holder.parent
            }
            return nil
        }
        guard let dialog = element.flatMap({ item in dialogs.last { holders(of: item, in: $0) != nil } })
            ?? (element?.parent == nil || element?.isFocused == true ? dialogs.last : nil) else { return nil }
        let hasChildren = snapshot.elements.contains { $0.parent == dialog.id }
        return (dialog, snapshot.elements.filter(wanted).compactMap { item in
            (hasChildren ? holders(of: item, in: dialog) : item.parent == nil ? [] : nil).map { (item, $0) }
        })
    }

    private static func words(of elements: [ScreenElement], leavingOut written: Set<String> = []) -> String? {
        let words = elements.flatMap { [$0.title, $0.label, $0.value] }.compactMap { $0 }.filter { !$0.isEmpty }
        var seen = written
        let text = words.filter { seen.insert($0).inserted }.joined(separator: " ")
        return text.isEmpty ? nil : String(text.prefix(limit))
    }

    private static let writing: Set<ElementRole> = [.textField, .textArea, .comboBox]

    /// A post, a list, a table or a log of messages.
    private static func holdsWhatPeopleWrote(_ holder: ScreenElement) -> Bool {
        [.list, .row, .cell].contains(holder.role) || ["AXDocumentArticle", "AXApplicationLog"].contains(holder.subrole)
            || ["AXTable", "AXOutline", "AXGrid"].contains(holder.rawRole)
    }

    /// `snapshot` without the text inside `field`, the one in focus: what the person is writing there is not what the screen says.
    static func withoutTheDraft(in field: ScreenElement?, of snapshot: AccessibilitySnapshot) -> AccessibilitySnapshot {
        guard let field, writing.contains(field.role),
              let place = snapshot.elements.firstIndex(where: { $0.id == field.id }) else { return snapshot }
        var snapshot = snapshot
        let inside = snapshot.elements[(place + 1)...].prefix { $0.depth > field.depth }.indices
        let kept = snapshot.elements[inside].filter { $0.role != .staticText }
        snapshot.elements.replaceSubrange(inside, with: kept)
        return snapshot
    }

    /// Whether `element` is inside a dialog, a sheet or a popover of `snapshot`.
    static func holds(_ element: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var parent = element.parent
        for _ in 0..<snapshot.elements.count {
            guard let holder = parent.flatMap({ byID[$0] }) else { return false }
            if isDialog(holder) { return true }
            parent = holder.parent
        }
        return false
    }

    static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole)
            || ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationAlertDialog", "AXApplicationDialog"].contains(element.subrole ?? "")
    }
}
