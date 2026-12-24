import Foundation

/// Following somebody costs nothing, and a button that charges often opens with the same verb: "Subscribe · $4.99/month",
/// "Inscrever-se e pagar", "Subscribe with PayPal". Whoever asked to follow asked for none of that.
public enum PaidFollow {
    /// Whether what a button says, whole and with its help, charges too: a price, or, after the verb that follows, another verb that
    /// pays or a way to pay. Who is followed may be called by one of those: "Follow PayPal", "Seguir Compra Certa".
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

    /// Whether pressing `target` may pay, for whoever asked only to follow ("se inscreve", "subscribe"): its own words say so, or
    /// what is around it does.
    static func pays(_ target: TargetContext) -> Bool {
        guard let element = target.element, target.sensitiveFlows.isDisjoint(with: [.checkout, .banking]) else { return true }
        // "Assinar" with no price is often how a page calls following.
        let opensByPaying = texts(of: element).contains { firstWord(of: $0).map { paying.contains($0) && !signingUp.contains($0) } == true }
        return opensByPaying || charges(element) || target.dialogText.map(sells) == true
    }

    /// A price by the month, or a payment going on. Money off for whoever signs up ("R$ 20 na primeira compra") is no price.
    private static func sells(_ dialog: String) -> Bool {
        SecretPatternMatcher.containsMatch(regex: byTheMonth, in: SafetyTextAnalysis.normalized(dialog)) || SubscriptionButton.tellsOfAPayment(dialog)
    }

    private static func texts(of element: ScreenElement) -> [String] {
        [element.label, element.title, element.value, element.help].compactMap { $0 }.filter { !$0.isEmpty }
    }

    private static func firstWord(of text: String) -> String? { RequestIntent.words(SafetyTextAnalysis.normalized(text)).first }

    // MARK: - A price

    private static func price(in text: String) -> String? {
        guard text.contains(where: \.isNumber) else { return nil }
        let written = Array(text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        // A plain character for each written one, so that a place in this line is the same place in the other.
        let plain = String(written.map { SafetyTextAnalysis.normalized(String($0)).first ?? $0 })
        let places = [RiskClassifier.moneyAmountRegex, anyCurrency, byTheMonth, withNoCurrency].flatMap { regex in
            regex?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap { Range($0.range, in: plain)?.lowerBound } ?? []
        }.map { min(plain.distance(from: plain.startIndex, to: $0), written.count - 1) }
        return places.sorted().lazy.compactMap { amount(opening: written[$0...]) }.first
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

    /// The sign of any currency beside a number.
    private static let anyCurrency = try? NSRegularExpression(pattern: #"\p{Sc}\s?\d|\d\s?\p{Sc}"#)
    /// "$4.99/month", "10 reais por mês", and "9,90/mês", which names no currency.
    private static let byTheMonth = try? NSRegularExpression(
        pattern: #"(?:\p{Sc}\s?\d[\d.,]*|\d[\d.,]*\s?(?:\p{Sc}|reais|real|dolares|dollars?|euros?|usd|brl|eur|gbp)|\b\d{1,5}[.,]\d{2})(?:"#
            + #"\s?(?:/\s?|(?:por|ao|a|per|each|every|cada)\s)(?:mes|month|mo|ano|year|yr|semana|week|wk)|"#
            + #"\s(?:monthly|yearly|annually|weekly|mensal|mensais|anual|anuais|semanal|semanais))\b"#)
    /// "Por 9,90", "for 4.99", "149 kr/month". Not "1,25 mi de inscritos", a rating or how often something comes.
    private static let withNoCurrency = try? NSRegularExpression(
        pattern: #"\b(?:por|for|from|at|only|apenas|follow|subscribe|seguir|inscrever|se)\s\d{1,5}[.,]\d{2}\b(?![.,]?\d|\s?(?:[%★]|(?:mil|mi|k|m|mm|bi|b|x|estrelas?|stars?)\b))|"#
            + #"\b\d{1,5}(?:\s?(?!(?:mil|mi|bi|mm|eps?|vid)\b)\p{L}{2,3})?\s?/\s?(?:mes|month|mo|ano|year|yr)\b"#)

    // MARK: - Another verb, a way to pay

    /// "… e pagar", "… · Buy now", "… e finalizar compra", "… (paid)", "… with PayPal", after the verb that follows.
    private static func paysToo(_ text: String) -> Bool {
        let line = SafetyTextAnalysis.normalized(text.split(whereSeparator: \.isNewline).joined(separator: " · "))
        return [anotherVerb, saidToBePaid, wayToPay].contains { SecretPatternMatcher.containsMatch(regex: $0, in: line) }
    }

    private static let signingUp = ActionVerbs.forms(["assinar"])
    /// The forms a button gives an order in. "Compra" and "paga" are as often a noun in somebody's name.
    private static let paying = ActionVerbs.forms(["pagar", "comprar", "assinar", "doar", "contratar", "adquirir"])
        .subtracting(["compra", "paga", "assina", "doa", "contrata"]).union(["pay", "buy", "purchase", "donate", "checkout"])
    private static let following = #"\b(?:seguir|siga|follow|subscribe|inscrev\w+)\b.*?"#
    private static let mark = #"[&+/·•|,;:(\[—–]\s*|\s-\s"#
    private static func oneOf(_ words: Set<String>) -> String { "(?:" + words.sorted().joined(separator: "|") + ")" }
    private static let buying = oneOf(ComposerNeighborhood.finishing) + #"\s+(?:(?:o|a|seu|sua|the|your|my)\s+)?"# + oneOf(ComposerNeighborhood.purchases)
    private static let anotherVerb = try? NSRegularExpression(
        pattern: #"\#(following)(?:\b(?:e|and|ou|or|then|depois)\s+|\#(mark))(?:\#(oneOf(paying))|\#(buying))\b"#)
    /// Only by itself after a mark: "Follow Paid Search Weekly" is somebody's name.
    private static let saidToBePaid = try? NSRegularExpression(pattern: #"\#(following)(?:\#(mark))(?:pag[oa]|paid)\s*(?:$|[)\],;·•|])"#)
    private static let wayToPay = try? NSRegularExpression(
        pattern: following + #"\b(?:with|com|via|using|usando|por|pelo|pela|through)\s+(?:(?:o|a|um|uma|meu|minha|seu|sua|my|your|the)\s+)*(?:\w+\s?pay|"#
            + SubscriptionButton.waysToPay.union(RiskClassifier.moneyWords).sorted().joined(separator: "|") + #")\b"#)
}
