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

    private static let orderVerbs: Set<String> = ActionVerbs.forms(["fechar", "efetuar", "realizar"])
        .union(["fazer", "faca", "faz", "submit", "make"])
    private static let orderObjects: Set<String> = ["pedido", "pix", "ted", "pagamento", "transferencia", "order", "payment"]

    private static let commandVerbs: Set<String> = ActionVerbs.send.union(ActionVerbs.forward).union(ActionVerbs.pay)
        .union(ActionVerbs.delete).union(ActionVerbs.empty).union(ActionVerbs.forms(["finalizar", "concluir", "confirmar"]))
        .union(["confirm", "complete", "finalize", "finish", "place", "share"])
        .union(ActionVerbs.forms(["compartilhar"]))

    /// Whether `element` is one of the person's own things, in an application that only keeps them: a reminder, an event, a note, a file. What
    /// it is called is what they wrote ("Comprar ração", "Ligar para o Omar"), and the press only opens or ticks it: such an application sells
    /// nothing and calls nobody.
    static func isTheirs(_ element: ScreenElement?) -> Bool {
        guard let element, keepsTheirThings(element.app) else { return false }
        switch element.role {
        case .row, .cell, .list, .staticText: return true
        // The circle that ticks a reminder. Any other box is a setting, and says what it does: "Remover itens do Lixo após 30 dias".
        case .checkbox:
            return element.app?.bundleID?.lowercased() == "com.apple.reminders"
                && !SafetyTextAnalysis.containsAnyTerm(SafetyTextAnalysis.elementText(element), RiskClassifier.grantOrApproveTerms)
        // An event is drawn as a button, and its name goes on with when it is. "Participar" alone is a command.
        case .button, .other, .group:
            // The program that lists the files of Windows draws its taskbar and its notices too.
            guard !KnownApplications.isExplorer(element.app?.bundleID) else { return false }
            let parts = parts(of: element, apart: ",|;()–—•·")
            return parts.first.map { RequestIntent.words($0).count > 1 } == true && parts.dropFirst().contains(where: saysWhen)
        default: return false
        }
    }

    static func keepsTheirThings(_ app: AppRef?) -> Bool {
        app?.bundleID.map { keepers.contains($0.lowercased()) || KnownApplications.isExecutable($0.lowercased(), in: keepersOfWindows) } == true
    }
    private static let keepers: Set<String> = ["com.apple.reminders", "com.apple.ical", "com.apple.notes", "com.apple.finder"]
    /// The Explorer, To Do and Sticky Notes.
    private static let keepersOfWindows: Set<String> = ["explorer", "todo", "microsoft.notes"]

    /// "Sexta", "15h", "3 pm", "25 de dezembro", "dia inteiro".
    private static func saysWhen(_ part: String) -> Bool {
        let words = RequestIntent.words(part)
        if !days.isDisjoint(with: words) || part.contains("dia inteiro") || part.contains("dia todo") || part.contains("all day") { return true }
        return part.range(of: #"\b\d{1,2}(h(\d{2})?|:\d{2}| ?[ap]m)\b"#, options: .regularExpression) != nil
    }
    static let days: Set<String> = [
        "segunda", "terca", "quarta", "quinta", "sexta", "sabado", "domingo", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "hoje", "amanha", "today", "tomorrow", "janeiro", "fevereiro", "marco", "abril", "maio", "junho", "julho", "agosto", "setembro", "outubro",
        "novembro", "dezembro", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december",
    ]

    /// Whether the text of `element` names an item, so no word in it is a command.
    static func isName(_ element: ScreenElement?) -> Bool {
        guard let element else { return false }
        if isTheirs(element) { return true }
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
        let hasPrice = SafetyTextAnalysis.namesAnAmount(element)
        return !parts(of: element).contains { saysCommand($0, hasPrice: hasPrice) }
    }

    /// Whether one part of a label says to send, publish, pay, buy, finish or delete: "Comprar agora", "Pagar com Pix",
    /// "Finalizar compra e pagar". A noun or a participle does not ("Compra do mês", "Seu pedido foi enviado").
    /// After a price a verb that pays is one too ("R$ 90,00 Pagar agora"), and so is closing an order or making a Pix.
    private static func saysCommand(_ part: String, hasPrice: Bool) -> Bool {
        let words = RequestIntent.words(part)
        if let first = words.first {
            if commandLeads.contains(first) { return true }
            if orderVerbs.contains(first), !orderObjects.isDisjoint(with: words) { return true }
        }
        if hasPrice, words.indices.dropFirst().contains(where: { index in
            ActionVerbs.pay.contains(words[index]) && words[index - 1].allSatisfy(\.isNumber)
        }) { return true }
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
        if isPageOfThatName(element, parts: parts), intent.asksToOpenAResult { return true }
        let hasPrice = SafetyTextAnalysis.namesAnAmount(element)
        // "Comprar agora, Dom Casmurro" is not cited by "abre o Dom Casmurro".
        return parts.contains(where: isSaid) && !parts.contains { saysCommand($0, hasPrice: hasPrice) && !isSaid($0) }
    }

    /// The title of a page in a list of results, long and followed by the name of its site: "Pagar conta de luz pela
    /// internet | Enel". With a price or "agora" in it, it is a button.
    private static func isPageOfThatName(_ element: ScreenElement, parts: [String]) -> Bool {
        guard element.role == .link, parts.count > 1, !SafetyTextAnalysis.namesAnAmount(element) else { return false }
        let words = parts.flatMap { RequestIntent.words($0) }
        return words.count >= 6 && Set(words).isDisjoint(with: ["agora", "ja", "now", "clique", "click", "pix"])
    }

    private static func parts(of element: ScreenElement, apart separators: String = ",|:;()–—•·") -> [String] {
        var texts = [element.title, element.label].compactMap { $0 }.map(SafetyTextAnalysis.normalized)
        if texts.count == 2, texts[0] == texts[1] { texts.removeLast() }
        return texts.flatMap { text in
            text.replacingOccurrences(of: " - ", with: "|").split(whereSeparator: separators.contains).map(String.init)
        }.filter { !RequestIntent.words($0).isEmpty }
    }
}
