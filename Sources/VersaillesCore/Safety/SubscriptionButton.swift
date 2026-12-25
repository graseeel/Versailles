import Foundation

/// A button that opens the page of a plan: "Assinar o plano pessoal", "Subscribe to the Pro plan". Nothing is paid until that
/// page is filled in, and the person has read the whole name out loud.
///
/// "Assinar" also ends a payment, so only what is clearly the way to a plan passes: its name says so, the request is that one
/// click and nothing else, and it is on a page that shows no payment going on. Whatever leaves a doubt asks.
public enum SubscriptionButton {
    /// Whether pressing it needs no question from a voice that called with nothing playing.
    static func onlyOpensThePlan(_ step: ActionStep, reasons: [SafetyReason], context: SafetyContext, requestText: String?) -> Bool {
        let target = context.target
        guard Set(reasons) == [.payment, .purchase], ConfirmationCategoryPolicy.isClickLike(step.action),
              let element = target.element, let name = planName(element),
              target.isWebPage, target.url != nil, !target.mayTakeAPayment,
              target.sensitiveFlows.isDisjoint(with: [.checkout, .banking, .sensitiveForm]), DialogPurpose.ofReturn(target) == nil,
              costsNothing(name.dropFirst().joined(separator: " "), step: step, context: context) else { return false }
        return isOnlyThisClick(requestText ?? "", name: name)
    }

    /// Whether the button says that it opens a plan. The rest of the screen is worth reading only then.
    public static func opensAPlan(_ element: ScreenElement?) -> Bool { element.flatMap(planName) != nil }

    // MARK: - The button

    /// The words of a button that subscribes to a plan by its name, a newsletter or a channel; nil for any other.
    private static func planName(_ element: ScreenElement) -> [String]? {
        guard [.button, .link].contains(element.role), !(element.value ?? "").contains(where: \.isNumber) else { return nil }
        let labels = [element.title, element.label].compactMap { $0.map(ShortcutHint.removed) }
        // A second order, a price or a way to pay comes after a mark or with a number: "Assinar o plano Pro · 12x".
        guard labels.allSatisfy({ $0.trimmingCharacters(in: ending).allSatisfy { $0.isLetter || $0 == " " || $0 == "\u{A0}" || "-'’".contains($0) } }) else { return nil }
        // Two names, and nobody knows which of them the person read.
        let names = Set(labels.map { RequestIntent.words(SafetyTextAnalysis.normalized($0)) }.filter { !$0.isEmpty })
        guard names.count == 1, let words = names.first, let verb = words.first, verbs.contains(verb) else { return nil }
        let own = words.dropFirst().filter { !joining.contains($0) }
        guard own.count <= 4, notAName.isDisjoint(with: own) else { return nil }
        let isAPlan = !plans.isDisjoint(with: own) && own.contains { !plans.contains($0) }
        return isAPlan || !channels.isDisjoint(with: own) ? words : nil
    }

    /// Whether the rest of the button, without its verb, has no reason of its own to ask.
    private static func costsNothing(_ rest: String, step: ActionStep, context: SafetyContext) -> Bool {
        var alone = context
        alone.target.element?.title = rest
        alone.target.element?.label = nil
        return RiskClassifier.classify(step: step, context: alone).reasons.isEmpty
    }

    /// An arrow or a full stop after the name.
    private static let ending = CharacterSet(charactersIn: " .!→›»>\u{A0}")
    private static let verbs = ActionVerbs.forms(["assinar"]).union(["subscribe"])
    private static let plans: Set<String> = ["plano", "planos", "plan", "plans"]
    static let channels: Set<String> = ["newsletter", "canal", "channel"]
    private static let joining: Set<String> = ["o", "a", "os", "as", "do", "da", "de", "nosso", "nossa", "esse", "essa", "este", "esta", "the", "to", "our", "this"]
    /// Beside "plano" they name none: it pays again, at once, in some way, or does a second thing.
    private static let notAName: Set<String> = [
        "novamente", "novo", "again", "mesmo", "ja", "agora", "hoje", "aqui", "now", "today", "here", "clique", "cliques", "click", "clicks", "imediato", "imediata",
        "imediatamente", "immediate", "immediately", "instantly", "rapido", "quick", "express", "vez", "vezes", "parcelas", "parcelado", "installments",
        "credito", "debito", "credit", "debit", "cartao", "card", "boleto", "pix", "paypal", "carteira", "wallet", "salvo", "saved", "saldo", "balance",
        "cobranca", "cobrar", "charge", "renovacao", "renewal", "automatico", "automatica", "auto", "teste", "trial", "gratis", "gratuito", "free", "doacao", "donation",
        "upgrade", "confirmar", "confirm", "continuar", "continue", "finalizar", "finish", "concluir",
        "e", "ou", "com", "por", "pelo", "pela", "via", "usando", "mediante", "no", "na", "em", "and", "or", "with", "for", "using", "by", "in", "on", "it",
        // "Assinar" is also to sign.
        "documento", "documentos", "contrato", "contratos", "papel", "papeis", "pdf", "termo", "termos", "acordo", "proposta", "procuracao", "declaracao",
        "peticao", "ata", "recibo", "ordem", "eletronicamente", "digitalmente",
    ]

    // MARK: - The request

    /// Whether `text` is the name of the button, or the order to click it, and not one word more: "ele me disse, clica em…" tells
    /// something, and "… no fim do mês" puts it off. In two lines, it is an answer and what was asked before it.
    private static func isOnlyThisClick(_ text: String, name: [String]) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: { $0.isNewline || $0 == "?" }) else { return false }
        var said = RequestIntent.words(SafetyTextAnalysis.normalized(text))[...]
        func dropCourtesy() {
            for words in courtesies {
                if said.starts(with: words) { said.removeFirst(words.count) }
                if said.count >= words.count, said.suffix(words.count).elementsEqual(words) { said.removeLast(words.count) }
            }
        }
        dropCourtesy()
        if let first = said.first, first == SpokenName.written || SpokenName.likeness(of: first) == .whole { said.removeFirst() }
        dropCourtesy()
        if said.elementsEqual(name) { return true }
        guard let verb = said.first, RequestIntent.pressVerbs.contains(verb),
              !RequestIntent.playingVerbs.contains(verb) || RequestIntent.touches(said.dropFirst()) else { return false }
        said = said.dropFirst().drop { pointing.contains($0) }
        if said.count == name.count + 1, let last = said.last, ["button", "link"].contains(last) { said.removeLast() }
        return said.elementsEqual(name)
    }

    private static let courtesies = [["por", "favor"], ["please"], ["pfv"]]
    private static let pointing: Set<String> = ["em", "no", "na", "o", "on", "the", "botao", "link", "button", "de"]

    // MARK: - The screen

    /// Whether `text`, anything written on the screen, says that a payment is going on: the end of a card's number, what is
    /// charged today, how it is paid. "O desconto é aplicado no pagamento" is about a later page.
    public static func tellsOfAPayment(_ text: String) -> Bool {
        guard text.contains(where: \.isLetter) || text.contains(where: \.isNumber) else { return false }
        if matches(text, hiddenNumber) { return true }
        let text = SafetyTextAnalysis.normalized(text)
        return SafetyTextAnalysis.containsAnyTerm(text, goingOn) || matches(text, endOfACard) || matches(text, chargedToday)
    }

    /// Whether `text` is only the card that will be charged: "Visa •••• 4242", "Mastercard final 4242". People tell of a card in
    /// longer sentences, and "Final 2026" is a match.
    static func isACard(_ text: String) -> Bool {
        let name = SafetyTextAnalysis.normalized(text), words = RequestIntent.words(name)
        guard words.count <= cardWords else { return false }
        return matches(text, hiddenNumber) || matches(name, endOfACard) && (isAWayToPay(text) || !words.contains { matches($0, #"^(19|20)\d\d$"#) })
    }
    private static let cardWords = 6

    /// Whether a sentence, however long, tells of a card by its last numbers: "em 3x no Visa •••• 4242", "no cartão com final 4242". "Que
    /// venha... 2027" has none.
    public static func namesACard(_ text: String) -> Bool {
        guard text.contains(where: \.isNumber) else { return false }
        if matches(text, masked) { return true }
        let name = SafetyTextAnalysis.normalized(text)
        return (matches(text, hiddenNumber) || matches(name, endOfACard))
            && (isAWayToPay(text) || !RequestIntent.words(name).contains { matches($0, #"^(19|20)\d\d$"#) })
    }

    /// The same on a screen that nobody said is of a payment: dots before four digits are a card, and "… 3400 comentários" is one only with the name of it.
    static func showsACard(_ text: String) -> Bool {
        guard text.contains(where: \.isNumber) else { return false }
        if matches(text, #"[•●∙]{2,}[-\s]*\d{4}(?!\d)"#) { return true }
        let name = SafetyTextAnalysis.normalized(text)
        return (matches(text, hiddenNumber) || matches(name, endOfACard)) && !waysToPay.union(cards).isDisjoint(with: RequestIntent.words(name))
    }
    private static let cards: Set<String> = ["visa", "mastercard", "elo", "amex", "hipercard", "maestro"]

    /// Whether an option to choose is a way to pay.
    public static func isAWayToPay(_ option: String) -> Bool {
        !waysToPay.isDisjoint(with: RequestIntent.words(SafetyTextAnalysis.normalized(option)))
    }

    /// Whether a text or a button is little more than a way to pay: "Pix", "Cartão de crédito", "Pay with card". In a sentence the
    /// same word may be about anything.
    public static func isOnlyAWayToPay(_ text: String) -> Bool {
        isAWayToPay(text) && RequestIntent.words(SafetyTextAnalysis.normalized(text)).count <= 3
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    private static let masked = #"[•●∙·*]{2,}[-\s]*\d{4}"#
    /// "•••• 4242", "....4242", "… 4242", "XXXX-XXXX-XXXX-4242", "1234 1234 1234 1234". Dots also end a sentence: after them only
    /// four digits count, not "… 10000 pessoas".
    private static let hiddenNumber = masked + #"|(?:\.{3,}|…|\b[xX]{2,})[-\s]*\d{4}(?!\d)|\d{4}[ -]\d{4}[ -]\d{4}[ -]\d{4}"#
    /// "Final 4242", "terminado em 4242", "ending in 4242".
    private static let endOfACard = #"\b(final|finais|terminad[oa]|termina|ending|ends|digitos|digits)( em| in| with)?:? *\d{4}\b"#
    private static let chargedToday = #"\b(cobra(d[oa]s?|nca|r|mos|remos)|charged?|total|pag(ar?|ue|o))\b.{0,40}\b(hoje|today)\b|\b(hoje|today)\b.{0,40}\b(cobra(d[oa]s?|nca|r|mos|remos)|charged?|total)\b"#
    private static let goingOn = [
        "sera cobrado", "sera cobrada", "serao cobrados", "total cobrado", "be charged", "due today", "due now", "total due", "forma de pagamento", "formas de pagamento",
        "metodo de pagamento", "metodos de pagamento", "meio de pagamento", "meios de pagamento", "payment method", "payment methods", "resumo do pedido", "resumo da compra",
        "order summary",
    ]
    static let waysToPay: Set<String> = ["pix", "boleto", "cartao", "card", "paypal", "credito", "debito", "credit", "debit"]
}
