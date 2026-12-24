import Foundation
import VersaillesCore

/// The words of the dialog a step answers: the sheet, the alert or the popover around its target, or the one open in front
/// when the target is outside every dialog's tree (a key, or a reader that lost the parents).
enum DialogText {
    /// A dialog asks in a few lines; past this it is a whole panel.
    private static let limit = 800

    static func around(_ element: ScreenElement?, in snapshot: AccessibilitySnapshot) -> String? {
        let dialogs = snapshot.elements.filter(isDialog)
        guard !dialogs.isEmpty else { return nil }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func isInside(_ item: ScreenElement, _ dialog: ScreenElement) -> Bool {
            var parent = item.parent
            for _ in 0..<snapshot.elements.count {
                guard let id = parent else { return false }
                if id == dialog.id { return true }
                parent = byID[id]?.parent
            }
            return false
        }
        // The innermost one around the target; the last one opened when none is.
        guard let dialog = element.flatMap({ item in dialogs.last { isInside(item, $0) } })
            ?? (element?.parent == nil || element?.isFocused == true ? dialogs.last : nil) else { return nil }
        let hasChildren = snapshot.elements.contains { $0.parent == dialog.id }
        let texts = snapshot.elements.filter { item in
            guard item.role == .staticText else { return false }
            return hasChildren ? isInside(item, dialog) : item.parent == nil
        }
        let words = ([dialog] + texts).flatMap { [$0.title, $0.label, $0.value] }.compactMap { $0 }.filter { !$0.isEmpty }
        var seen: Set<String> = []
        let text = words.filter { seen.insert($0).inserted }.joined(separator: " ")
        return text.isEmpty ? nil : String(text.prefix(limit))
    }

    /// `snapshot` without the text inside `field`, the one in focus: what the person is writing there is not what the screen says.
    static func withoutTheDraft(in field: ScreenElement?, of snapshot: AccessibilitySnapshot) -> AccessibilitySnapshot {
        guard let field, [.textField, .textArea, .comboBox].contains(field.role),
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

    private static func isDialog(_ element: ScreenElement) -> Bool {
        ["AXSheet", "AXPopover"].contains(element.rawRole)
            || ["AXDialog", "AXSystemDialog", "AXApplicationAlert", "AXApplicationAlertDialog", "AXApplicationDialog"].contains(element.subrole ?? "")
    }
}
