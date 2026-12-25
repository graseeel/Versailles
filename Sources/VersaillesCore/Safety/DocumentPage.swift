import Foundation

/// A text that fills the page it is in, as the body of a document does: there Return only breaks the line.
///
/// Told by its shape, never by the site. Where Return sends, the box is a small part of the page, says that it writes to somebody,
/// or has the button that sends in sight.
public enum DocumentPage {
    /// With Command and Shift, what web editors share: three kinds of list, and the text to the left, centred, to the right and justified.
    public static let stylingKeys: Set<String> = ["7", "8", "9", "l", "e", "r", "j"]

    public static func isADocument(_ field: ScreenElement, in snapshot: AccessibilitySnapshot, tree: ScreenTree) -> Bool {
        // A part of the screen that was not read may be the button.
        guard !snapshot.truncated, field.role == .textArea, field.isEnabled, !SafetyTextAnalysis.isSecureElementEvidence(field),
              !SafetyTextAnalysis.isSearchField(field), let page = tree.page(of: field), let area = tree.visibleArea(of: page),
              let box = field.frame?.intersection(area), size(box) > size(area) / 2 else { return false }
        let names = [field.title, field.label, field.placeholder, field.help]
        guard !says(writingToSomebody, in: names), !says(runningCommands, in: names + [page.title, page.label, snapshot.windowTitle]),
              !ComposerNeighborhood.hasSendButton(for: field, in: naming(tree.holders(of: field), in: snapshot)),
              !ComposerNeighborhood.hasPayButton(in: snapshot) else { return false }

        let around = tree.inside(page)
        // With only the controls of the page read, a dialog over it would not be known.
        guard snapshot.offscreenLeftOut != true || around.contains(where: { [.staticText, .group].contains($0.role) }) else { return false }
        // What is written in the document is no button of it, and neither is what belongs to a comment beside it.
        let written = Set(tree.inside(field).map(\.id))
        return !around.contains { element in
            if ScreenTree.isDialog(element) || element.role == .menu { return true }
            guard commits(element), !written.contains(element.id) else { return false }
            return !tree.holders(of: element).contains { [.row, .cell].contains($0.role) || $0.subrole == "AXDocumentArticle" }
        }
    }

    /// `snapshot` with what holds the text said to be groups: a page with no name is no button without words beside its own text.
    private static func naming(_ holders: [ScreenElement], in snapshot: AccessibilitySnapshot) -> AccessibilitySnapshot {
        let around = Set(holders.map(\.id))
        var snapshot = snapshot
        for index in snapshot.elements.indices where snapshot.elements[index].role == .other && around.contains(snapshot.elements[index].id) {
            snapshot.elements[index].role = .group
        }
        return snapshot
    }

    /// Whether a control sends, pays, confirms or accepts: its name opens with that order, or has it further on ("Salvar e enviar").
    /// "Comment" is one only when it opens the name: "Add comment" lets one be written.
    private static func commits(_ element: ScreenElement) -> Bool {
        guard element.isPressable || element.role == .other, ![.menuItem, .tab].contains(element.role) else { return false }
        return [.send, .pay, .confirm].contains { ActionVerbs.opens(element, with: $0) }
            || says(ConfirmationCategoryPolicy.acceptingTerms + orders, in: [element.title, element.label])
    }
    private static let orders = [
        "enviar", "publicar", "postar", "pagar", "comprar", "confirmar", "send", "publish", "submit", "pay", "buy", "checkout", "confirm",
    ]

    private static func says(_ terms: [String], in names: [String?]) -> Bool {
        SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.normalized(names.compactMap { $0 }.joined(separator: " ")), terms)
    }

    private static func size(_ rect: Rect) -> Double { rect.size.width * rect.size.height }

    private static let writingToSomebody = [
        "mensagem", "message", "comentario", "comment", "responder", "resposta", "reply", "chat", "conversa", "conversation",
    ]
    /// A terminal in a page is a text like any other.
    private static let runningCommands = [
        "terminal", "console", "shell", "bash", "zsh", "ssh", "prompt", "linha de comando", "command line",
    ]
}
