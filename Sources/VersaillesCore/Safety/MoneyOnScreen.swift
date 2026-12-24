import Foundation

/// What on a screen is of somebody's money: a button that pays, the card it comes from, what there is in an account, a bill, a bid, a bet.
/// Told by the words any bank, store or auction uses, never by whose page or application it is, and never by what was typed.
///
/// It only keeps words that may be for somebody else from a model. The safety gate asks before a payment by its own signs, and does not
/// read this.
public enum MoneyOnScreen {
    /// Whether one of them is there, which is enough by itself, in a page and in an application. `title`: "Apostas ao vivo | …" says it when the
    /// buttons only have numbers.
    public static func isShown(in elements: [ScreenElement], title: String? = nil) -> Bool {
        if title.map(isTheNameOfBets) == true { return true }
        let parts = elements.compactMap(Part.init)
        var ways: Set<String> = []
        for (index, part) in parts.enumerated() {
            if part.pays || part.bids || part.isOfABill || part.isOfAnAccount || part.texts.contains(where: SubscriptionButton.showsACard) { return true }
            if part.uncovers { return true }
            if part.isOfAnAmount, part.hasAnAmount || parts[(index + 1)...].prefix(2).contains(where: \.isOnlyAnAmount)
                || index > 0 && parts[index - 1].isOnlyAnAmount { return true }
            if let way = part.wayToPay { ways.insert(way) }
        }
        // One may be anything ("Pix", in a footer). Two are to be chosen from.
        return ways.count > 1
    }

    /// The same, and whatever may be of a bill, for a page whose name already has a word of paying: any doubt counts.
    public static func mayBeShown(in elements: [ScreenElement], title: String? = nil) -> Bool {
        isShown(in: elements, title: title) || elements.lazy.compactMap(Part.init).contains { $0.wayToPay != nil || $0.mayBeOfABill }
    }

    private static func isTheNameOfBets(_ title: String) -> Bool {
        title.replacingOccurrences(of: #"\s[-–—/·•:»]+\s|\s*\|\s*"#, with: "\n", options: .regularExpression).split(separator: "\n").contains { part in
            let words = RequestIntent.words(SafetyTextAnalysis.normalized(String(part)))
            return words.count <= 3 && words.prefix(2).contains { ["apostas", "bets", "betting"].contains($0) }
        }
    }

    /// An element that says something, and what it says.
    private struct Part {
        let role: ElementRole
        let texts: [String]
        /// Of all of it, with no number and no sign of a currency.
        let words: [String]
        let isPayButton: Bool
        /// The page itself and its headings have no role of their own, and "Quem deve pagar o IPTU" is the name of both.
        private let isAButton: Bool

        init?(_ element: ScreenElement) {
            guard ![.textField, .textArea, .comboBox].contains(element.role) else { return nil }
            var texts: [String] = []
            for text in [element.title, element.label, element.value] { if let text, !text.isEmpty, !texts.contains(text) { texts.append(text) } }
            guard !texts.isEmpty else { return nil }
            (role, self.texts) = (element.role, texts)
            words = RequestIntent.words(SafetyTextAnalysis.normalized(texts.joined(separator: " "))).filter { !$0.contains(where: \.isNumber) && !["r", "us", "brl", "usd", "eur"].contains($0) }
            isPayButton = ComposerNeighborhood.isPayButton(element, offers: false)
            isAButton = role == .button || role == .other && !["AXWebArea", "AXHeading"].contains(element.rawRole) && element.actions.contains("AXPress")
        }

        /// "Aceitar e pagar", "Agree and pay $49.90". A link is a headline as often as an order ("Quem deve pagar o IPTU"): only a short one that opens with it.
        var pays: Bool {
            isAButton ? isPayButton || words.count <= 8 && words.contains { ["pagar", "pague", "pay"].contains($0) } : role == .link && isPayButton && words.count <= 3
        }

        /// "Dar lance", "Place bid", "Apostar agora". "Melhores lances" is a match, and "aposta única leva o prêmio" is the news.
        var bids: Bool {
            guard isAButton || role == .link, let first = words.first, words.count <= 5 else { return has(MoneyOnScreen.slips) }
            if isAButton, ["apostar", "aposte", "bet"].contains(first) { return true }
            return !Set(words).isDisjoint(with: ["lance", "aposta", "bid", "bet"]) && (MoneyOnScreen.placing.contains(first) || ["bid", "bet"].contains(first) && words.last == "now")
                || has(MoneyOnScreen.slips)
        }

        /// What nobody has on a screen but to pay it, whatever its name.
        var isOfABill: Bool { has(MoneyOnScreen.toPay) || texts.contains(where: MoneyOnScreen.isACodeToPay) }

        /// "Extrato", "Ver extrato", "Account statement": what an account has moved. "Extrato de tomate" is in a kitchen.
        var isOfAnAccount: Bool {
            let words = words.drop { ["ver", "abrir", "o", "seu", "meu", "view", "see", "your", "my"].contains($0) }
            return MoneyOnScreen.statements.contains { words.elementsEqual($0) }
        }

        /// In a page that may be of a payment: "vencimento" is also of a task, and "extrato" of a tomato.
        var mayBeOfABill: Bool { words.count <= 6 && (has(MoneyOnScreen.maybeToPay) || has(MoneyOnScreen.ofAnAmount)) }

        /// What an amount beside it is: what somebody has, owes, bids or bets. It opens with that: "Saldo de gols" has no amount, "New Balance" is a
        /// shoe, and "balança tem saldo de US$ 8 bi" is the news.
        var isOfAnAmount: Bool {
            guard words.count <= 6 else { return false }
            let words = words.drop { ["o", "a", "seu", "sua", "meu", "minha", "the", "my"].contains($0) }
            return MoneyOnScreen.ofAnAmount.contains { words.starts(with: $0) }
        }

        /// "Mostrar saldo", "hide balance": there is one, whether it is shown now or not.
        var uncovers: Bool {
            isAButton && words.count <= 5 && words.first.map { ["mostrar", "ocultar", "esconder", "exibir", "ver", "show", "hide"].contains($0) } == true
                && words.contains { ["saldo", "saldos", "balance", "balances"].contains($0) }
        }

        var hasAnAmount: Bool { texts.contains(where: MoneyOnScreen.hasAnAmount) }
        var isOnlyAnAmount: Bool { words.count <= 1 && hasAnAmount }

        /// The way to pay that a control offers: "Pix", "Cartão de crédito".
        var wayToPay: String? {
            guard [.button, .radio, .checkbox, .popUpButton].contains(role), let named = texts.first(where: SubscriptionButton.isOnlyAWayToPay) else { return nil }
            return SubscriptionButton.waysToPay.intersection(RequestIntent.words(SafetyTextAnalysis.normalized(named))).min()
        }

        private func has(_ phrases: [[String]]) -> Bool {
            words.count <= 8 && phrases.contains { phrase in words.indices.contains { words[$0...].starts(with: phrase) } }
        }
    }

    private static func hasAnAmount(_ text: String) -> Bool {
        text.range(of: #"(?i)(?:r\$|us\$|\$|€|£|\b(?:brl|usd|eur|gbp)\b)\s*-?\d|\b\d{1,3}(?:\.\d{3})*,\d{2}\b|\b\d{1,3}(?:,\d{3})*\.\d{2}\b|[•●∙*]{3,}"#, options: .regularExpression) != nil
    }

    /// The numbers under a bar code, or what a Pix is copied from.
    private static func isACodeToPay(_ text: String) -> Bool {
        guard text.count >= 44 else { return false }
        return text.range(of: #"\d{5}\.?\d{5}\s?\d{5}\.?\d{6}\s?\d{5}\.?\d{6}\s?\d\s?\d{14}|(?:\d{11}[-\s]?\d\s*){4}|(?i:br\.gov\.bcb\.pix)"#, options: .regularExpression) != nil
    }

    private static func phrases(_ all: String...) -> [[String]] { all.map { $0.split(separator: " ").map(String.init) } }

    private static let placing = ActionVerbs.forms(["dar", "fazer", "enviar", "confirmar", "cobrir", "aumentar", "registrar", "encerrar"])
        .union(["place", "submit", "confirm", "increase", "raise", "make"])
    private static let slips = phrases("cupom de apostas", "bilhete de apostas", "minhas apostas", "bet slip", "betslip", "my bets", "cash out", "cashout")
    private static let toPay = phrases("linha digitavel", "pix copia e cola", "copiar codigo pix", "copiar codigo do pix", "copiar codigo de barras", "copiar pix", "copiar linha")
    private static let statements = phrases("extrato", "extrato da conta", "extrato bancario", "extrato completo", "extrato detalhado", "account statement", "bank statement")
    private static let maybeToPay = phrases(
        "vencimento", "vence", "due", "extrato", "statement", "copiar codigo", "copiar o codigo", "codigo de barras", "copy code", "barcode", "fatura", "invoice")
    private static let ofAnAmount = phrases(
        "saldo", "patrimonio", "limite disponivel", "credito disponivel", "valor investido", "total investido", "total a pagar", "valor a pagar", "valor da fatura", "fatura atual",
        "lance atual", "lance minimo", "lance inicial", "maior lance", "valor da aposta", "available balance", "account balance", "current balance", "total balance", "your balance",
        "wallet balance", "balance due", "available credit", "net worth", "portfolio value", "amount due", "total due", "current bid", "starting bid", "minimum bid", "highest bid")
}
