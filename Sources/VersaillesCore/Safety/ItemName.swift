import Foundation

/// Tells the name of a thing to open (an e-mail, a song, a note, a file, a headline) from a control that says what it
/// does. "Seu pedido foi enviado" on a row is the title of an e-mail, and "Send My Love" the title of a song.
enum ItemName {
    /// Longest text of a link still read as a command wherever its verb is ("Finalizar compra"). A longer one only
    /// counts when it opens with the verb (`ActionVerbs.opens`).
    private static let linkCommandWords = 3

    /// Words that open a longer command on a page.
    private static let commandLeads: Set<String> = [
        "sim", "yes", "quero", "desejo", "clique", "click", "continuar", "continue", "prosseguir", "proceed",
    ]

    /// Whether the text of `element` names an item, so no word in it is a command.
    static func isName(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        switch element.role {
        case .row, .cell, .list, .link, .staticText: break
        default: return false
        }
        let text = text(of: element)
        let words = RequestIntent.words(text)
        switch element.role {
        case .row, .cell, .list:
            // A list also holds plain commands: "Sair", "Sair da conta", "Excluir conta", "Esvaziar Lixo".
            guard words.count > 1 else { return false }
            if words.count <= linkCommandWords, ActionVerbs.delete.union(ActionVerbs.empty).contains(words[0]) { return false }
            return !SafetyTextAnalysis.containsAnyTerm(text, RiskClassifier.signOutLabelTerms)
        case .link, .staticText:
            // "Sim, quero comprar com 1 clique", "Clique aqui para comprar", "Continuar para o pagamento".
            return words.count > linkCommandWords && !commandLeads.contains(words[0])
        default:
            return false
        }
    }

    /// Whether the request asks to open or play the very thing `element` is named after: "abre o pagar aluguel", for an
    /// event drawn as a button "Pagar aluguel, dia inteiro".
    static func isCited(_ element: ScreenElement?, in intent: RequestIntent) -> Bool {
        guard let element, element.role != .menuItem else { return false }
        return text(of: element).replacingOccurrences(of: " - ", with: "|").split(whereSeparator: { ",|:;()–—•·".contains($0) }).contains { part in
            let words = RequestIntent.words(String(part))
            return words.count > 1 && intent.asksToOpenItem(named: words)
        }
    }

    private static func text(of element: ScreenElement) -> String {
        SafetyTextAnalysis.normalized([element.title, element.label].compactMap { $0 }.joined(separator: " "))
    }
}
