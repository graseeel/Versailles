import Foundation

/// Tells the name of a thing to open (an e-mail, a song, a note, a file, a headline) from a control that says what it
/// does. "Seu pedido foi enviado" on a row is the title of an e-mail, and "Send My Love" the title of a song.
enum ItemName {
    /// Longest text of a link still read as a command wherever its verb is ("Finalizar compra"). A longer one only
    /// counts when it says a command (`saysCommand`).
    private static let linkCommandWords = 3

    /// Words that open a longer command on a page.
    private static let commandLeads: Set<String> = [
        "sim", "yes", "quero", "desejo", "clique", "click", "continuar", "continue", "prosseguir", "proceed",
    ]

    private static let commandVerbs: Set<String> = ActionVerbs.send.union(ActionVerbs.forward).union(ActionVerbs.pay)
        .union(ActionVerbs.delete).union(ActionVerbs.empty).union(ActionVerbs.forms(["finalizar", "concluir", "confirmar"]))
        .union(["confirm", "complete", "finalize", "finish", "place"])

    /// Whether the text of `element` names an item, so no word in it is a command.
    static func isName(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        switch element.role {
        case .row, .cell, .list, .link, .staticText: break
        default: return false
        }
        let text = parts(of: element).joined(separator: " ")
        let count = RequestIntent.words(text).count
        let isLink = element.role == .link || element.role == .staticText
        // A list also holds plain commands: "Sair", "Sair da conta".
        guard count > (isLink ? linkCommandWords : 1),
              isLink || !SafetyTextAnalysis.containsAnyTerm(text, RiskClassifier.signOutLabelTerms) else { return false }
        return !parts(of: element).contains(where: saysCommand)
    }

    /// Whether one part of a label says to send, publish, pay, buy, finish or delete: "Comprar agora", "Pagar com Pix",
    /// "Finalizar compra e pagar". A noun or a participle does not ("Compra do mês", "Seu pedido foi enviado").
    private static func saysCommand(_ part: String) -> Bool {
        let words = RequestIntent.words(part)
        if let first = words.first, commandLeads.contains(first) { return true }
        return words.indices.contains { index in
            guard index == 0 || ["e", "and"].contains(words[index - 1]) else { return false }
            return commandVerbs.contains(words[index])
                && !RequestIntent.isNoun(words[index], before: index + 1 < words.count ? words[index + 1] : nil)
        }
    }

    /// Whether the request asks to open or play the very thing `element` is named after: "abre o pagar aluguel", for an
    /// event drawn as a button "Pagar aluguel, dia inteiro". A button that says nothing else ("Enviar para todos") is a
    /// command, unless the person says what kind of thing it is ("abre o evento Pagar aluguel").
    static func isCited(_ element: ScreenElement?, in intent: RequestIntent) -> Bool {
        guard let element, element.role != .menuItem else { return false }
        let parts = parts(of: element)
        let isItem = [.row, .cell, .list, .link, .staticText].contains(element.role)
        let label = Set(parts.flatMap { RequestIntent.words($0) })
        func isSaid(_ part: String) -> Bool {
            let words = RequestIntent.words(part)
            return words.count > 1 && intent.asksToOpenItem(named: words, label: label, needsKind: !isItem && parts.count == 1)
        }
        // "Comprar agora, Dom Casmurro" is not cited by "abre o Dom Casmurro".
        return parts.contains(where: isSaid) && !parts.contains { saysCommand($0) && !isSaid($0) }
    }

    private static func parts(of element: ScreenElement) -> [String] {
        var texts = [element.title, element.label].compactMap { $0 }.map(SafetyTextAnalysis.normalized)
        if texts.count == 2, texts[0] == texts[1] { texts.removeLast() }
        return texts.flatMap { text in
            text.replacingOccurrences(of: " - ", with: "|").split(whereSeparator: { ",|:;()–—•·".contains($0) }).map(String.init)
        }.filter { !RequestIntent.words($0).isEmpty }
    }
}
