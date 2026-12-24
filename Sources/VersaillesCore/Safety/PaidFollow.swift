import Foundation

/// Following somebody costs nothing, and a button that charges often opens with the same verb: "Subscribe · $4.99/month",
/// "Inscrever-se e pagar", "Subscribe with PayPal". Whoever asked to follow asked for none of that.
public enum PaidFollow {
    /// Whether what a button says, whole and with its help, charges too: a price, words of billing, or, after the verb that
    /// follows, another verb that pays or a way to pay. Who is followed may be called by one of those: "Follow PayPal",
    /// "Seguir Compra Certa", "Subscribe to 5 Dollar Dinners".
    public static func charges(_ element: ScreenElement) -> Bool {
        price(on: element) != nil || texts(of: element).contains(where: paysToo)
    }

    /// The price on a control, as it is written there and with the words right after it: "R$ 9,90/mês". What is free ("$0") or
    /// only counted ("1.234 seguidores") has none.
    public static func price(on element: ScreenElement) -> String? { texts(of: element).lazy.compactMap(price(in:)).first }

    /// Whether `element` is "Inscrever-se" or "Subscribe" in a dialog that sells. "Seguir" beside the price is still free.
    public static func isSold(_ element: ScreenElement, by dialog: String) -> Bool {
        texts(of: element).contains { firstWord(of: $0).map { $0 == "subscribe" || $0.hasPrefix("inscrev") } == true } && sells(dialog)
    }

    /// Whether pressing `target` may pay, for whoever asked only to follow ("se inscreve", "subscribe"). The gate already reads
    /// it as paying or buying, so only a button that opens with the verb that follows, and charges nothing, says otherwise.
    static func pays(_ target: TargetContext) -> Bool {
        guard let element = target.element, target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) else { return true }
        return !isToFollow(element) || charges(element) || target.dialogText.map(sells) == true
    }

    /// Whether the button's own name opens with a verb that follows. "Assinar" is one too when it is all the button says, or
    /// is said of a channel; "Assinar agora" and "Assinar Premium" sell something.
    private static func isToFollow(_ element: ScreenElement) -> Bool {
        let names = [element.title, element.label].compactMap { $0 }.map { name in
            RequestIntent.words(SafetyTextAnalysis.normalized(name)).drop { leadingIn.contains($0) || ActionVerbs.agreeing.contains($0) }
        }
        guard !names.contains(where: { $0.first.map(orderingFirst.contains) == true }) else { return false }
        return names.contains { words in
            guard let verb = words.first else { return false }
            if ActionVerbs.labelFollow.contains(verb) { return true }
            let said = words.dropFirst().drop { ["o", "a", "no", "na", "ao"].contains($0) }
            return signingUp.contains(verb) && said.first.map(SubscriptionButton.channels.contains) != false
        }
    }

    /// "Clique aqui para se inscrever", "Click to follow": what only leads to the verb.
    private static let leadingIn: Set<String> = ["clique", "clica", "click", "aqui", "here", "para", "pra", "to", "se"]

    /// A price by the month, or a payment going on. Money off for whoever signs up ("R$ 20 na primeira compra") is no price.
    private static func sells(_ dialog: String) -> Bool {
        SecretPatternMatcher.containsMatch(regex: byTheMonth, in: SafetyTextAnalysis.normalized(dialog)) || SubscriptionButton.tellsOfAPayment(dialog)
    }

    private static func texts(of element: ScreenElement) -> [String] {
        [element.label, element.title, element.value, element.help].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func firstWord(of text: String) -> String? { RequestIntent.words(SafetyTextAnalysis.normalized(text)).first }

    // MARK: - Who is followed

    /// One text of a control, in one line, ready to be looked into.
    private struct Line {
        /// As it is written.
        var written: [Character]
        /// The same, plain, a character for each written one, so that a place in this line is the same place in the other. The
        /// name of who is followed is blanked: a name charges nothing.
        var plain: String
        var opensByFollowing: Bool

        init(_ text: String) {
            let lines = text.split(whereSeparator: \.isNewline).joined(separator: " · ")
            written = Array(lines.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            var characters = written.map { SafetyTextAnalysis.normalized(String($0)).first ?? $0 }
            let whole = String(characters)
            opensByFollowing = SecretPatternMatcher.containsMatch(regex: PaidFollow.openingByFollowing, in: whole)
            if let found = PaidFollow.named?.firstMatch(in: whole, range: NSRange(whole.startIndex..., in: whole)),
               let range = Range(found.range(at: 1), in: whole) {
                let name = String(whole[range])
                let start = whole.distance(from: whole.startIndex, to: range.lowerBound)
                let end = PaidFollow.chargingInAName?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name))
                    .flatMap { Range($0.range, in: name)?.lowerBound } ?? name.endIndex
                let blanked = name.distance(from: name.startIndex, to: end)
                if name.contains(where: \.isLetter), start + blanked <= characters.count {
                    characters.replaceSubrange(start..<(start + blanked), with: repeatElement("~", count: blanked))
                }
            }
            plain = String(characters)
        }
    }

    private static let follow = #"(?:seguir|siga|segue|follow|subscribe|inscrev\w+)"#
    private static let openingByFollowing = try? NSRegularExpression(pattern: #"^\W*(?:(?:sim|yes|ok)\W+)?(?:se\s)?\#(follow)\b"#)
    /// Right after the verb that follows, or after "em", "no" or "to": the name of who is followed, up to a mark. "Por" and
    /// "for" open what it costs, and "por mês" goes on with it.
    private static let named = try? NSRegularExpression(
        pattern: #"^\W*(?:(?:sim|yes|ok)\W+)?(?:se\s)?\#(follow)(?>(?:[-\s]se\b)?)(?>\s+)(?>(?:(?:em|no|na|nos|nas|to|ao|a|o)\s+)?)"#
            + #"(?!(?:com|with|via|using|usando|por|pelo|pela|through|for|e|and|ou|or|then|depois)\b|[-–—]\s)"#
            + #"((?:(?!\s-\s|\s(?:por|for)\s(?!(?:mes|month|ano|year|semana|week)\b)|[,:](?!\d))[^·•|;(\[{—–])+)"#)
    /// What is no part of a name even with no mark before it: a price with cents or by the month, how often it is billed, and,
    /// when it ends the label, any amount, a way to pay, a paid plan or the end of a card's number ("to Ana $5", "to Ana with
    /// PayPal", not "to 5 Dollar Dinners").
    private static let chargingInAName = try? NSRegularExpression(
        pattern: #"(?:[a-z]{0,2}\p{Sc}\s?\d[\d.]*[.,]\d{2}\b|\b\#(codes)\s?\d[\d.]*[.,]\d{2}\b|\d[\d.]*[.,]\d{2}\s?(?:\p{Sc}|\#(codesAfter)\b)|"#
            + #"\#(amountByTheMonth)|(?<=\S\s)(?:billed|charged|cobrad[oa]|cobranca)\s+(?:monthly|yearly|annually|weekly|mensal(?:mente)?|anual(?:mente)?|"#
            + #"semanal(?:mente)?|(?:por|per|every|a cada)\s+(?:mes|month|ano|year|semana|week))\b|"#
            + #"(?:(?:\#(RiskClassifier.moneyAmountRegex?.pattern ?? "(?!)"))[\d.,]*|\d[\d.,]*\s?(?:cents|centavos)|\#(paidPlan)|"#
            + #"\b(?:com|with|via|using|usando|pelo|pela|through)\s+\#(whose)(?:\w+\s?pay|\#(oneOf(SubscriptionButton.waysToPay)))"#
            + #"(?:\s+(?:de\s+)?(?:credito|debito|salvo|saved|on file))?|"#
            + #"(?:\b(?:final|finais|terminad[oa]|termina|ending|ends)(?:\s+(?:em|in|with))?|\bx{2,}|\.{3,}|…)[-:\s]*(?!(?:19|20)\d\d\b)\d{4})"#
            + #"(?:\s+(?:now|today|agora|hoje|ja))?\W*$)"#)

    // MARK: - A price

    private static func price(in text: String) -> String? {
        guard text.contains(where: \.isNumber) else { return nil }
        let line = Line(text)
        let places = [RiskClassifier.moneyAmountRegex, anyCurrency, codeAfter, cents, byTheMonth, withNoCurrency, afterAMark].flatMap { regex in
            regex?.matches(in: line.plain, range: NSRange(line.plain.startIndex..., in: line.plain)).compactMap {
                Range($0.range, in: line.plain)?.lowerBound
            } ?? []
        }.map { min(line.plain.distance(from: line.plain.startIndex, to: $0), line.written.count - 1) }
        return places.sorted().lazy.compactMap { amount(opening: line.written[$0...]) }.first
    }

    /// The amount `rest` opens with, up to a mark or a few words later; nil when it is zero.
    private static func amount(opening rest: ArraySlice<Character>) -> String? {
        let number = rest.drop { !$0.isNumber }.prefix { $0.isNumber || ".,".contains($0) }
        guard number.contains(where: { $0.isNumber && $0 != "0" }) else { return nil }
        var shown = ""
        for word in String(rest.prefix { !"·•|;()".contains($0) }).split(separator: " ") {
            guard shown.isEmpty || shown.count + word.count < 24 else { break }
            shown += (shown.isEmpty ? "" : " ") + word.prefix(24)
            if word.last.map({ ".,:!".contains($0) }) == true { break }
        }
        return shown.trimmingCharacters(in: CharacterSet(charactersIn: ".,:! "))
    }

    private static let codes = "(?:brl|usd|eur|gbp|jpy|chf|cad|aud|ars|mxn|clp|cop|btc|eth|usdt|usdc)"
    /// The same after a number, without the two that are also words.
    private static let codesAfter = "(?:brl|usd|eur|gbp|jpy|chf|cad|aud|mxn|clp|btc|eth|usdt|usdc)"
    /// The sign of any currency beside a number.
    private static let anyCurrency = try? NSRegularExpression(pattern: #"\p{Sc}\s?\d|\d\s?\p{Sc}"#)
    /// "4.99 CAD".
    private static let codeAfter = try? NSRegularExpression(pattern: #"\b\d[\d.,]*\s?\#(codesAfter)\b"#)
    /// "99 cents", "por 1 centavo". "50 Cent" is somebody.
    private static let cents = try? NSRegularExpression(pattern: #"\b\d+\s?(?:cents|centavos)\b|(?<=\b(?:por|for)\s)\d+\s?(?:cent|centavo)\b"#)
    private static let period = #"(?:\s?(?:/\s?|(?:por|ao|a|per|each|every|cada)\s)(?:mes|month|mo|ano|year|yr|semana|week|wk)|"#
        + #"\s(?:monthly|yearly|annually|weekly|mensal|mensais|anual|anuais|semanal|semanais))"#
    /// "$4.99/month", "10 reais por mês", and "9,90/mês", which names no currency.
    private static let amountByTheMonth =
        #"(?:\p{Sc}\s?\d[\d.,]*|\d[\d.,]*\s?(?:\p{Sc}|reais|real|dolares|dollars?|euros?|usd|brl|eur|gbp)|\b\d{1,5}[.,]\d{2})\#(period)\b"#
    private static let byTheMonth = try? NSRegularExpression(pattern: amountByTheMonth)
    /// Not "1,25 mi de inscritos", a rating, a size or a date.
    private static let noCount = #"(?![.,]?\d|\s?(?:[%★]|(?:mil|mi|k|m|mm|bi|b|x|gb|mb|km|kg|h|min|estrelas?|stars?)\b))"#
    /// "Por 9,90", "for 4.99", "149 kr/month". Not how often something comes.
    private static let withNoCurrency = try? NSRegularExpression(
        pattern: #"\b(?:por|for|from|at|only|apenas|follow|subscribe|seguir|inscrever|se)\s\d{1,5}[.,]\d{2}\b\#(noCount)|"#
            + #"\b\d{1,5}(?:\s?(?!(?:mil|mi|bi|mm|eps?|vid)\b)\p{L}{2,3})?\s?/\s?(?:mes|month|mo|ano|year|yr)\b"#)
    /// "· 9,90", "(9,90)", "- 10 por mês", "por 10 ao mês": after a mark, an amount written as a price needs no currency.
    private static let afterAMark = try? NSRegularExpression(
        pattern: #"(?<=[·•|(\[{:—–]\s?|\s-\s|\b(?:por|for)\s)(?:\d{1,5}[.,]\d{2}\b\#(noCount)|"#
            + #"\d{1,5}\s?(?:/\s?|(?:por|ao|a|per|each|every|cada)\s)(?:mes|month|mo|ano|year|yr)\b)"#)

    // MARK: - Another verb, a way to pay, words of billing

    /// "… e pagar", "… · Buy now", "… (paid)", "… with PayPal", "… em 3 parcelas", "Billed monthly".
    private static func paysToo(_ text: String) -> Bool {
        let whole = SafetyTextAnalysis.normalized(text.split(whereSeparator: \.isNewline).joined(separator: " · "))
        let found = { (regex: NSRegularExpression?, line: String) in SecretPatternMatcher.containsMatch(regex: regex, in: line) }
        if [anotherVerb, saidToBePaid, inInstallments].contains(where: { found($0, whole) }) { return true }
        let line = Line(text)
        if SubscriptionButton.tellsOfAPayment(line.plain) || found(wayToPay, line.plain) || found(saidToCharge, line.plain) { return true }
        // The help and the description of a button do not repeat its verb.
        return !line.opensByFollowing && (found(wayToPayAlone, line.plain) || found(installments, line.plain))
    }

    private static let signingUp = ActionVerbs.forms(["assinar"])
    /// The forms a button gives an order in. "Compra" and "paga" are as often a noun in somebody's name.
    private static let paying = ActionVerbs.forms(["pagar", "comprar", "assinar", "doar", "contratar", "adquirir"])
        .subtracting(["compra", "paga", "assina", "doa", "contrata"]).union(["pay", "buy", "purchase", "donate", "checkout"])
    /// A button that opens with one of these orders something, whatever it says next.
    private static let orderingFirst = paying.subtracting(signingUp).union(ComposerNeighborhood.finishing).union(ComposerNeighborhood.purchases)
    private static let following = #"\b(?:seguir|siga|follow|subscribe|inscrev\w+)\b.*?"#
    private static let mark = #"[&+/·•|,;:(\[—–]\s*|\s-\s"#
    private static func oneOf(_ words: Set<String>) -> String { "(?:" + words.sorted().joined(separator: "|") + ")" }
    private static let buying = oneOf(ComposerNeighborhood.finishing) + #"\s+(?:(?:o|a|seu|sua|the|your|my)\s+)?"# + oneOf(ComposerNeighborhood.purchases)
    private static let anotherVerb = try? NSRegularExpression(
        pattern: #"\#(following)(?:\b(?:e|and|ou|or|then|depois)\s+|\#(mark))(?:\#(oneOf(paying))|\#(buying))\b"#)
    /// Only by itself after a mark: "Follow Paid Search Weekly" is somebody's name.
    private static let saidToBePaid = try? NSRegularExpression(pattern: #"\#(following)(?:\#(mark))(?:pag[oa]|paid)\s*(?:$|[)\],;·•|])"#)
    private static let whose = #"(?:(?:o|a|um|uma|meu|minha|seu|sua|my|your|the|saved|stored|salvo|salva)\s+)*"#
    private static let balance = #"saldo|(?:account\s+)?balance"#
    private static let wayToPay = try? NSRegularExpression(
        pattern: following + #"\b(?:with|com|via|using|usando|por|pelo|pela|through)\s+\#(whose)(?:\w+\s?pay|\#(balance)|"#
            + SubscriptionButton.waysToPay.union(RiskClassifier.moneyWords).sorted().joined(separator: "|") + #")\b"#)
    private static let wayToPayAlone = try? NSRegularExpression(
        pattern: #"\b(?:with|com|via|using|usando|pelo|pela|through)\s+\#(whose)(?:\w+\s?pay|\#(balance)|\#(oneOf(SubscriptionButton.waysToPay)))\b"#)
    private static let paidPlan = #"\b(?:(?:assinatura|inscricao|plano|conteudo)\s+pag[oa]|paid\s+(?:membership|subscription|plan|content))\b"#
    /// "Sem cobrança" and "never billed" say the opposite.
    private static let saidToCharge = try? NSRegularExpression(
        pattern: #"(?<!\b(?:sem|nao|not|never|no|nunca)\s)\b(?:billed|charged|cobrad[oa]s?|cobranca)\b|\#(paidPlan)|"#
            + #"\b(?:saved|stored)\s+(?:card|cartao)\b|\b(?:card|cartao)\s+(?:salvo|cadastrado|saved|on file)\b"#)
    /// "Em 3 parcelas", "in 12x". "Método 3 Parcelas de Gratidão" is a name.
    private static let inInstallments = try? NSRegularExpression(
        pattern: #"(?:\b(?:em|in)\s+|(?<=[·•|(\[{:—–])\s?|\s-\s)\d{1,2}\s?(?:x|vezes|parcelas|installments|payments)\b"#
            + #"(?=\s*(?:$|[^\p{L}\s]|(?:sem|no|on|of|de)\b))"#)
    private static let installments = try? NSRegularExpression(pattern: #"\b\d{1,2}\s?(?:parcelas|installments)\b"#)
}
