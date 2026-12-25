import Foundation
import VersaillesCore

/// A sum said out loud ("50 vezes 62", "quanto é 10% de 87 reais", "half of 37"), worked out here: exact, and with no
/// model to wait for. The whole request must be the sum; anything else in it is somebody else's to understand.
enum SpokenArithmetic {
    struct Result: Equatable {
        /// "50 × 62 = 3.100"
        let text: String
        /// Asked as a question, not only said: "quanto é …".
        let isQuestion: Bool
        /// The sum as typed on a calculator, "90*52=". Nil for a percentage or a share, with units, and for a sum that mixes + and − with
        /// × and ÷: a calculator may work it out in the order typed.
        let keys: String?
        /// Exact, for the sum that goes on from this one.
        let value: SpokenAmount
        /// What it did last, for another number to be said in the place of that one.
        let last: Step
    }

    /// The last thing a sum did, and to what. "E em 12 vezes?", after "em 10 vezes", is said in its place: it starts at the price, as that one
    /// did, and not at one payment of it.
    struct Step: Hashable, Sendable {
        /// "Dividido por 3", "em 3 vezes", "metade", "15% de", "com 15% de desconto", "com 15% de gorjeta", "com 2% de juros",
        /// "vezes 5", and a price that the model told, of one of something.
        enum Kind: Hashable, Sendable { case share, instalment, part, percentage, discount, increase, interest, product, price }
        /// None after a +. More than one when all there is to tell is what the model was asked.
        var kinds: Set<Kind> = []
        /// Nil when the model worked it out, and only told what it came to.
        var from: SpokenAmount?
        /// What was done before it, and has something on top.
        var earlier: Set<Kind> = []
        /// A percentage said with its name, "10% de gorjeta", and not only added, "mais 10%".
        var isNamed = false

        static let divisions: Set<Kind> = [.share, .instalment], percentages: Set<Kind> = [.percentage, .discount, .increase, .interest]
    }

    /// What words that go on with a sum come to.
    enum Next: Equatable {
        case sum(Result)
        /// They go on with it, and there are two ways to read them: the model has the conversation, and tells.
        case inDoubt
    }

    static func answer(_ request: String, locale: String) -> Result? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        var text = folded(request)
        func read(_ words: String) -> SpokenAmount? {
            mayBeThousands(words, commaIsDecimal: commaIsDecimal) ? nil : SpokenAmount.read(words) { number($0, commaIsDecimal: commaIsDecimal) }
        }
        if let said = groups(of: "\(instalments), (.+)", in: text), let count = said.dropLast().first(where: { !$0.isEmpty }).flatMap(read) {
            var amount = said[said.count - 1].replacingOccurrences(of: pause, with: "", options: .regularExpression)
            guard !trimEndings(of: &amount), let whole = read(amount), isACount(count), let value = evaluate([whole, count], ["÷"]) else { return nil }
            return result("", [whole, count], ["÷"], value: value, isQuestion: true, commaIsDecimal: commaIsDecimal, last: Step(kinds: [.instalment], from: whole))
        }
        // With no pause there, "em 3 vezes 900" are three payments of it, or "e 3 vezes 900". Neither is a sum with a pause after its "vezes".
        guard text.range(of: #"(?<![^ ])(?:em|in) .*?(?:vezes|times|\d ?x)\b|(?:\bvezes|\btimes|\d ?x), "#, options: .regularExpression) == nil else { return nil }
        text = text.replacingOccurrences(of: pause, with: "", options: .regularExpression)
        let (isAsked, isClipped) = stripAsking(from: &text)
        let isQuestion = isAsked || isClipped
        // Words taken off the start that ask for nothing say nothing of how the sum was written: "é 10-12" is a range too.
        let written = isAsked ? request : text
        let isForEach = trimEndings(of: &text)
        guard text.contains(where: \.isNumber) || text.contains(" "), text.range(of: ofAClock, options: .regularExpression) == nil,
              isAsked || text.range(of: ofACalendar, options: .regularExpression) == nil else { return nil }
        if let part = part(of: text, isQuestion: isAsked, read: read) {
            return part.amount.flatMap { whole in
                let value = SpokenAmount(value: whole.value * part.top / part.bottom, unit: whole.unit)
                guard !isForEach || part.top < part.bottom else { return nil }
                return result("\(part.name) \(commaIsDecimal ? "de" : "of")", [whole], [], value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal,
                              last: Step(kinds: [.part], from: whole))
            }
        }
        for (pattern, sign, isPercentFirst) in ofAnAmount where ["%", "por cento", "percent"].contains(where: text.contains) {
            guard let said = groups(of: pattern, in: text), let base = read(said[isPercentFirst ? 1 : 0]), let percent = read(said[isPercentFirst ? 0 : 1]) else { continue }
            // "10-12%" on its own is from ten to twelve.
            guard !isForEach, isAsked || written.contains(where: \.isLetter) || request.contains("=") || !request.contains(where: "-–".contains) else { return nil }
            return percentage(percent, sign, of: base, shown: base, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal,
                              last: Step(kinds: [kind(of: sign, in: text)], from: base, isNamed: isNamed(text)))
        }
        // "por cento de" and the like become one sign each; the rest must be amounts and signs, nothing else.
        for (words, sign) in signs { text = text.replacingOccurrences(of: words, with: sign, options: .regularExpression) }
        var amounts: [SpokenAmount] = [], operators: [Character] = [], words: [Substring] = []
        for token in text.split(separator: " ") {
            if token.count == 1, let sign = token.first, "+−×÷%".contains(sign) {
                guard let amount = read(words.joined(separator: " ")) else { return nil }
                amounts.append(amount)
                operators.append(sign)
                words = []
            } else {
                words.append(token)
            }
        }
        guard !operators.isEmpty, operators.count <= 7, let last = read(words.joined(separator: " ")) else { return nil }
        amounts.append(last)
        // "24/7" and "10-12" on their own are not sums.
        let onlyWritten = !written.contains { $0.isLetter } && operators.allSatisfy { "−÷".contains($0) }
        guard isAsked || !onlyWritten || request.contains("=") else { return nil }
        // A percentage of something is said alone, never inside a longer sum.
        guard !operators.contains("%") || operators.count == 1 && amounts[0].unit == nil else { return nil }
        // "50 mais 30 dividido por 2", said, may divide all of it. Written, "50 + 30 / 2" divides only the last.
        if operators.last == "÷", operators.count > 1, operators.dropLast().allSatisfy({ "+−".contains($0) }), request.contains(where: \.isLetter),
           !request.contains(where: "/÷".contains) { return nil }
        // "3 vezes 600 mais 100 pra cada um": a hundred, or a hundred for each.
        guard !isForEach || operators.allSatisfy({ $0 == "÷" }), !leavesAnotherUnit(amounts, operators), let value = evaluate(amounts, operators) else { return nil }
        return result("", amounts, operators, value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal, last: step(of: amounts, operators))
    }

    /// What `operators` leave for another number to be said in the place of the last. Only a ÷ at the end is that, with nothing added before it.
    private static func step(of amounts: [SpokenAmount], _ operators: [Character], after last: Step = Step()) -> Step {
        let earlier = last.earlier.union(last.kinds)
        if operators == ["%"] { return Step(kinds: [.percentage], from: amounts[1], earlier: earlier) }
        guard operators.contains("÷") else { return Step(kinds: operators.contains("×") ? [.product] : [], earlier: earlier) }
        guard operators.last == "÷", amounts.last?.unit == nil, !operators.contains(where: { "+−".contains($0) }), !operators.dropLast().contains("÷"),
              let from = operators.count == 1 ? amounts[0] : evaluate(Array(amounts.dropLast()), operators.dropLast()) else {
            return Step(earlier: earlier.union([.share]))
        }
        return Step(kinds: [.share], from: from, earlier: earlier)
    }

    private static func result(
        _ opening: String, _ amounts: [SpokenAmount], _ operators: [Character], value: SpokenAmount, isQuestion: Bool, commaIsDecimal: Bool, last: Step
    ) -> Result? {
        func shown(_ amount: SpokenAmount) -> String { formatted(amount, commaIsDecimal: commaIsDecimal) }
        let rounded = SpokenAmount(value: rounded(value.value, places: places(value, isPercentage: operators == ["%"])), unit: value.unit)
        // Less than a cent would show as nothing.
        guard rounded.value != 0 || value.value == 0 else { return nil }
        let sum: String
        if operators == ["%"] {
            sum = "\(shown(amounts[0]))% \(commaIsDecimal ? "de" : "of") \(shown(amounts[1]))"
        } else {
            sum = (opening.isEmpty ? "" : opening + " ")
                + zip(operators, amounts.dropFirst()).reduce(shown(amounts[0])) { "\($0) \($1.0) \(shown($1.1))" }
        }
        let isPlain = opening.isEmpty && amounts.allSatisfy { $0.unit == nil }
        return Result(text: "\(sum) \(rounded == value ? "=" : "≈") \(shown(rounded))", isQuestion: isQuestion,
                      keys: isPlain ? keys(amounts.map(\.value), operators, commaIsDecimal: commaIsDecimal) : nil, value: value, last: last)
    }

    // MARK: Percentages

    /// "1250 menos 18%", "1250 com 18% de desconto", "tira 18% de 1250", "aumenta 1250 em 18%", each with the amount and the
    /// percentage in it. "18% de desconto em 1250" may ask for either the discount or the price.
    private static let ofAnAmount: [(pattern: String, sign: Character, isPercentFirst: Bool)] = [
        ("(.+?) ?(?:menos|minus|less|[-−–]) ?\(percent)", "−", false),
        ("(.+?) ?(?:mais|plus|\\+) ?\(percent)", "+", false),
        ("(.+?) (?:com|with) (?:a |an |um )?\(percent) \(discount)", "−", false),
        ("(.+?) (?:com|with) (?:a |an |um )?(?:desconto|abatimento|discount) (?:de|of) \(percent)", "−", false),
        ("(.+?) (?:com|with) (?:a |an |um )?\(percent) \(addition)", "+", false),
        ("(.+?) (?:com|with) (?:a |an |um )?(?:acrescimo|aumento|increase) (?:de|of) \(percent)", "+", false),
        ("(?:tira|tire|tirar|desconta|desconte|descontar|subtrai|subtraia|subtrair|take|take away|subtract) \(percent) (?:de|do|da|away from|from|off of|off|of) (.+)", "−", true),
        ("(?:soma|some|somar|acrescenta|acrescente|acrescentar|adiciona|adicione|adicionar|add) \(percent) (?:a|ao|em|to) (.+)", "+", true),
        ("(?:aumenta|aumente|aumentar|increase|raise) (.+?) (?:em|by) \(percent)", "+", false),
        ("(?:diminui|diminua|diminuir|reduz|reduza|reduzir|decrease|reduce|lower) (.+?) (?:em|by) \(percent)", "−", false),
    ]
    private static let percent = "(.+?) ?(?:%|por cento|percent)"
    private static let discount = "(?:de desconto|de abatimento|a menos|off|less|discount)"
    private static let addition = "(?:de acrescimo|de aumento|de juros|de gorjeta|de imposto|a mais|more|tip|tax|increase|interest)"

    /// "1.250 − 18% = 1.025". `shown`: the amount as it is told, when it goes on from one that was rounded.
    private static func percentage(
        _ percent: SpokenAmount, _ sign: Character, of base: SpokenAmount, shown: SpokenAmount, isQuestion: Bool, commaIsDecimal: Bool, last: Step
    ) -> Result? {
        // Nothing is sold for less than nothing.
        guard percent.unit == nil, percent.value > 0, sign != "−" || percent.value <= 100 else { return nil }
        let part = base.value * percent.value / 100, amount = formatted(percent, commaIsDecimal: commaIsDecimal), from = formatted(shown, commaIsDecimal: commaIsDecimal)
        let exact = SpokenAmount(value: sign == "%" ? part : sign == "−" ? base.value - part : base.value + part, unit: base.unit)
        guard !exact.value.isNaN, abs(exact.value) < Decimal(string: "1e24") ?? 0 else { return nil }
        let result = SpokenAmount(value: rounded(exact.value, places: places(exact, isPercentage: true)), unit: base.unit)
        guard result.value != 0 || exact.value == 0 else { return nil }
        let sum = sign == "%" ? "\(amount)% \(commaIsDecimal ? "de" : "of") \(from)" : "\(from) \(sign) \(amount)%"
        return Result(text: "\(sum) \(result == exact ? "=" : "≈") \(formatted(result, commaIsDecimal: commaIsDecimal))", isQuestion: isQuestion, keys: nil, value: exact, last: last)
    }

    /// The cents of money, and two places of a percentage unless they would show nothing. Nil: the usual ones.
    private static func places(_ value: SpokenAmount, isPercentage: Bool) -> Int? {
        value.unit?.money != nil || isPercentage && rounded(value.value, places: 2) != 0 ? 2 : nil
    }

    /// What a percentage with `sign`, said in `text`, does.
    private static func kind(of sign: Character, in text: String) -> Step.Kind {
        if sign != "+" { return sign == "%" ? .percentage : .discount }
        return text.range(of: interest, options: .regularExpression) != nil ? .interest : .increase
    }

    private static func isNamed(_ text: String) -> Bool { text.range(of: "\\b(?:\(names))\\b", options: .regularExpression) != nil }

    private static let interest = #"\b(?:juros|interest)\b"#
    private static let names = "desconto|abatimento|acrescimo|aumento|juros|gorjeta|imposto|discount|off|tip|tax|increase|interest"

    /// What the groups of `pattern` caught, when it is all of `text`.
    private static func groups(of pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    /// "metade de 37", "três quartos de 2 quilos", "half of 37", "3/4 de 2": the share, and what it is taken of. The amount is nil
    /// when what follows is not one.
    private static func part(
        of text: String, isQuestion: Bool, read: (String) -> SpokenAmount?
    ) -> (name: String, top: Decimal, bottom: Decimal, amount: SpokenAmount?)? {
        for joint in [" de ", " of "] {
            guard let range = text.range(of: joint) else { continue }
            var words = text[..<range.lowerBound].split(separator: " ").map(String.init)
            let amount = read(String(text[range.upperBound...]))
            if words.count == 2, ["a", "o"].contains(words[0]), wholeShares[words[1]] != nil { words.removeFirst() }
            if words.count == 1, let share = wholeShares[words[0]] { return (words[0], share.top, share.bottom, amount) }
            let top: Decimal, bottom: Int
            if words.count == 1 {
                // The amount is nil: whatever it is, it is no sum.
                if StandaloneQuestion.isADate(text.split(separator: " ").map(String.init)) { return (text, 0, 1, nil) }
                let sides = words[0].split(separator: "/").compactMap { Int($0) }
                guard sides.count == 2, words[0].filter({ $0 == "/" }).count == 1, (1...100).contains(sides[0]), (2...100).contains(sides[1]) else { continue }
                (top, bottom) = (Decimal(sides[0]), sides[1])
            } else if words.count == 2, let named = denominators[words[1]],
                      let count = words[0] == "a" ? 1 : SpokenNumber.read([words[0]], number: { Int($0).map { Decimal($0) } }), count > 0 {
                // "Três quartos de 12 metros" may be rooms.
                if ["quarto", "quartos"].contains(words[1]), !isQuestion, ["metro", "m"].contains(amount?.unit?.one) { return (text, 0, 1, nil) }
                (top, bottom) = (count, named)
            } else {
                continue
            }
            return ("\(top)/\(bottom)", top, Decimal(bottom), amount)
        }
        return nil
    }

    private static let wholeShares: [String: (top: Decimal, bottom: Decimal)] = [
        "metade": (1, 2), "half": (1, 2), "dobro": (2, 1), "triplo": (3, 1),
    ]
    private static let denominators: [String: Int] = [
        "terco": 3, "tercos": 3, "quarto": 4, "quartos": 4, "quinto": 5, "quintos": 5, "decimo": 10, "decimos": 10,
        "third": 3, "thirds": 3, "quarter": 4, "quarters": 4, "fourth": 4, "fourths": 4, "fifth": 5, "fifths": 5, "tenth": 10, "tenths": 10,
    ]

    private static func keys(_ numbers: [Decimal], _ operators: [Character], commaIsDecimal: Bool) -> String? {
        let added = operators.contains { "+−".contains($0) }, multiplied = operators.contains { "×÷".contains($0) }
        guard !operators.contains("%"), !(added && multiplied) else { return nil }
        let keyboard: [Character: String] = ["+": "+", "−": "-", "×": "*", "÷": "/"]
        func typed(_ number: Decimal) -> String {
            let plain = NSDecimalNumber(decimal: number).description(withLocale: Locale(identifier: "en_US_POSIX"))
            return commaIsDecimal ? plain.replacingOccurrences(of: ".", with: ",") : plain
        }
        return zip(operators, numbers.dropFirst()).reduce(typed(numbers[0])) {
            $0 + (keyboard[$1.0] ?? "") + typed($1.1)
        } + "="
    }

    // MARK: Going on

    /// A sum that goes on from the last one ("menos 200", "e com 15% de desconto?", "half of that"), starting at its exact `base`, or
    /// another number for what the last one did (`last`). The words must be that and nothing else.
    static func goOn(_ request: String, from base: SpokenAmount, after last: Step = Step(), locale: String) -> Result? {
        if case let .sum(result)? = next(request, from: base, after: last, locale: locale) { result } else { nil }
    }

    /// How a step is said after another of its kind: as what comes next, in the place of that one, or as what may be either.
    private enum Way { case next, instead, either }

    /// Nil when the words are no sum. Those that could be read two ways, as "e dividido por 4?" after a division, are in doubt.
    static func next(_ request: String, from base: SpokenAmount, after last: Step = Step(), locale: String) -> Next? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en"), done = last.kinds.union(last.earlier)
        var (text, isForEach) = continuation(of: request)
        func read(_ words: String) -> SpokenAmount? {
            SpokenAmount.read(words) { number($0, commaIsDecimal: commaIsDecimal) }
        }
        func matches(_ pattern: String) -> [String]? { groups(of: pattern, in: text) }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // Looked for before the "em" is taken for the "e" that a recognizer writes so.
        var whole = folded(request).replacingOccurrences(of: pause, with: "", options: .regularExpression)
        let isJoined = whole.range(of: joined, options: .regularExpression) != nil
        let isAnother = whole.range(of: #"\banother\b"#, options: .regularExpression) != nil, pointsBack = isAnother || has(pointing)
        trimEndings(of: &whole)

        // The value it goes on from is shown rounded and counted exact.
        func shown(_ amount: SpokenAmount) -> SpokenAmount {
            SpokenAmount(value: rounded(amount.value, places: amount.unit?.money == nil ? nil : 2), unit: amount.unit)
        }
        /// Where a step of `kind` starts, and what it leaves: at the result, or where the last one did. Nil when nobody can say which, as with
        /// something `alike` done before.
        func begin(_ kind: Step.Kind, _ way: Way, alike: Set<Step.Kind>) -> (from: SpokenAmount, left: Step)? {
            // "10% do total", after it was split: of all of it, or of one share.
            if has(#"\b(?:total|conta|bill|check)\b"#), !done.isDisjoint(with: Step.divisions) { return nil }
            // Interest is for every month there is to pay: next to a number of payments, nobody can say from here what it comes to.
            if kind == .interest && done.contains(.instalment) || kind == .instalment && done.contains(.interest) { return nil }
            if way == .instead, last.kinds == [kind] { return last.from.map { ($0, Step(kinds: [kind], from: $0, earlier: last.earlier)) } }
            guard way == .next || (way == .instead ? done : last.kinds).isDisjoint(with: alike) else { return nil }
            return (base, Step(kinds: [kind], from: base, earlier: done))
        }
        /// "Mais 5%", after "com 10% de gorjeta" or "15% de 80", is 15% of it and 20% of 80, or 5% of what those came to. One discount comes on
        /// top of the other, and so does "mais 10%" after "mais 10%". "Mais 5%", after a discount, may be more of it, and "menos 5% de desconto", less.
        func mayBeMoreOfTheLast(_ kind: Step.Kind, saysWhat: Bool, isLess: Bool) -> Bool {
            if last.kinds.contains(.percentage) { return true }
            if last.kinds.contains(.discount) { return saysWhat ? kind == .discount && isLess : kind != .discount }
            return last.isNamed && (!saysWhat || last.kinds.contains(kind))
        }
        func told(_ start: (from: SpokenAmount, left: Step), _ sign: Character, by: Decimal) -> Next? {
            guard sign == "×" || start.from.unit?.turns(with: by) != true else { return .inDoubt }
            let exact = SpokenAmount(value: sign == "÷" ? start.from.value / by : start.from.value * by, unit: start.from.unit), result = shown(exact)
            guard !exact.value.isNaN, abs(exact.value) < Decimal(string: "1e24") ?? 0, result.value != 0 || exact.value == 0 else { return nil }
            func written(_ amount: SpokenAmount) -> String { formatted(amount, commaIsDecimal: commaIsDecimal) }
            return .sum(Result(text: "\(written(shown(start.from))) \(sign) \(written(.init(value: by))) \(result == exact ? "=" : "≈") \(written(result))",
                               isQuestion: true, keys: nil, value: exact, last: start.left))
        }
        /// In `said` shares or payments, up to `most` and fewer than what there is to share. Nil when that is no number of them.
        func split(_ said: String, _ kind: Step.Kind, _ way: Way, most: Decimal? = nil) -> Next? {
            guard let count = read(said), isACount(count), most.map({ count.value <= $0 }) != false else { return nil }
            guard let start = begin(kind, way, alike: kind == .share ? Step.divisions.union([.part]) : Step.divisions) else { return .inDoubt }
            return most == nil || count.value < start.from.value ? told(start, "÷", by: count.value) : nil
        }

        if let said = groups(of: instalments, in: whole)?.first(where: { !$0.isEmpty }), let paid = split(said, .instalment, .instead) { return paid }
        // "E em 12?" says no more than another number for the last one.
        if !done.isDisjoint(with: Step.divisions), let said = groups(of: inAsMany, in: whole)?.first,
           let other = split(said, last.kinds == [.instalment] ? .instalment : .share, .instead, most: 100) { return other }
        for (pattern, sign, by) in shares where matches(pattern) != nil {
            // "E o dobro?" is of what the half was taken from; "o dobro disso" and "dobra", of the half.
            let isNamed = matches("(?:(?:a|o|um) )?(?:metade|dobro|triplo)|half|double|twice|triple") != nil
            guard sign == "÷" || !isForEach,
                  let start = begin(.part, isNamed ? .instead : .next, alike: sign == "÷" ? Step.divisions.union([.part]) : [.part]) else { return .inDoubt }
            let share = told(start, sign, by: by)
            // Said again, with nothing else to tell: the same, or twice it.
            if isNamed, last.kinds == [.part], case let .sum(same)? = share, same.value == base { return .inDoubt }
            return share
        }
        // A bill is split once: "racha em 4", after "em 3", is of all of it or of one share.
        let isABill = has(#"^(?:rach\w+|split)\b"#), isAnOrder = has(#"^divid[ae]\b"#)
        let dividing: Way = isABill || isJoined && !pointsBack && !isAnOrder ? .either : .next
        if let said = matches(ways)?.first(where: { !$0.isEmpty }), let parts = split(said, .share, dividing) { return parts }

        for (pattern, sign) in percentages {
            guard let said = matches(pattern)?.first, let percent = read(said), percent.unit == nil, percent.value > 0 else { continue }
            // "Mais 15% de desconto" is one more, and "com 15% de desconto" is another in its place.
            let isAdded = has(adding), saysWhat = has("\(discount)|\(addition)"), kind = kind(of: sign, in: text)
            let isLess = has("^(?:com |with )?(?:menos|minus)\\b"), way: Way
            if isAdded || isAnother, !has(pointing), mayBeMoreOfTheLast(kind, saysWhat: saysWhat, isLess: isLess) {
                way = .either
            } else if isAdded || pointsBack {
                way = isJoined && !saysWhat && !pointsBack ? .either : .next
            } else {
                way = has("^(?:da|poe|bota|coloca) ") ? .either : .instead
            }
            guard !isForEach, var start = begin(kind, way, alike: way == .either ? Step.percentages : [.discount, .increase, .interest]) else { return .inDoubt }
            start.left.isNamed = isNamed(text)
            return percentage(percent, sign, of: start.from, shown: shown(start.from), isQuestion: true, commaIsDecimal: commaIsDecimal, last: start.left).map { .sum($0) }
        }
        // "E com 15%?", "e 20%?": another number for the last percentage, and nothing with none.
        if !done.isDisjoint(with: Step.percentages), let said = matches("(com |with )?(?:(?:a|an|um|uns|o) )?(.+?)( ?(?:%|por cento|percent))?"),
           let percent = read(said[1]), percent.unit == nil, percent.value > 0, !said[0].isEmpty || !said[2].isEmpty {
            guard !isForEach, !said[2].isEmpty, last.kinds.count == 1, let kind = last.kinds.first, Step.percentages.contains(kind), kind != .percentage || said[0].isEmpty,
                  var start = begin(kind, .instead, alike: Step.percentages) else { return .inDoubt }
            start.left.isNamed = last.isNamed
            return percentage(percent, kind == .percentage ? "%" : kind == .discount ? "−" : "+", of: start.from, shown: shown(start.from), isQuestion: true,
                              commaIsDecimal: commaIsDecimal, last: start.left).map { .sum($0) }
        }
        // "E por 4?" after any sum; "e pra 5?" and "and by 4?" only after another number of shares. "E por 4500?" is a price somebody offers.
        let byOthers = last.kinds.contains(.share) ? matches("(?:pra|para|entre|by|between|among|into) (.+?)\(people)") : nil
        if let said = (matches("por (.+?)\(people)") ?? byOthers)?.first, let parts = split(said, .share, .instead, most: 100) {
            // "E por 50?", after "60 reais vezes 5", may be another price, and "e por 4?", after the price of one, four of them.
            return last.kinds.isDisjoint(with: [.product, .price]) || has(" \(sharers)$") ? parts : .inDoubt
        }

        if let late = matches(#"(.+) a (mais|menos)"#) { text = "\(late[1]) \(late[0])" }
        text = text.replacingOccurrences(of: reference, with: "", options: .regularExpression)
        for (words, sign) in operations { text = text.replacingOccurrences(of: words, with: sign, options: .regularExpression) }
        text = text.replacingOccurrences(of: #"(÷ +\S+) (?:pessoas|people)$"#, with: "$1", options: .regularExpression)
        var operators: [Character] = [], words: [[String]] = []
        for token in text.split(separator: " ") {
            if token.count == 1, let sign = token.first, "+−×÷".contains(sign) {
                operators.append(sign)
                words.append([])
            } else if operators.isEmpty {
                return nil
            } else {
                words[words.count - 1].append(String(token))
            }
        }
        guard !operators.isEmpty, operators.count <= 7 else { return nil }
        // "Mais 100 pra cada um" is a hundred for each, however many they are.
        var amounts: [SpokenAmount] = [], isInDoubt = isForEach && operators != ["÷"]
        // "E dividido por 4?", after a division: of the result, or in its place.
        if operators[0] == "÷", dividing == .either, !last.kinds.isDisjoint(with: Step.divisions.union([.part])) { isInDoubt = true }
        // "E vezes 95?", after "20 vezes 90": of 20, or of all of it. A small number is how many times the whole.
        if operators == ["×"], isJoined, last.kinds.contains(.product), let times = read(words[0].joined(separator: " ")), times.value >= 10 { isInDoubt = true }
        for (index, (sign, said)) in zip(operators, words).enumerated() {
            // Eight digits or more with nothing between them are a phone or a code read out loud.
            guard !said.contains(where: { $0.count >= 8 && $0.allSatisfy(\.isNumber) }) else { return nil }
            let spoken = said.joined(separator: " "), isAdded = "+−".contains(sign)
            // "Menos 1,200" from thousands, where the comma marks the fraction: the thousands of the other language.
            let isOfThousands = isAdded && abs(base.value) >= 1000
            guard var amount = SpokenAmount.read(spoken, number: {
                (isOfThousands ? thousands($0, commaIsDecimal: commaIsDecimal) : nil) ?? number($0, commaIsDecimal: commaIsDecimal)
            }) else { return nil }
            if !isOfThousands, mayBeThousands(spoken, commaIsDecimal: commaIsDecimal) { isInDoubt = true }
            if amount.unit == nil, isAdded {
                // "Mais um", after three shares, is one more person as much as one more real; after five of something, one more of them.
                // "Menos 20", after hours, is of minutes.
                let isAfterSoMany = index == 0 ? !last.kinds.isDisjoint(with: Step.divisions.union([.product, .price])) : "×÷".contains(operators[index - 1])
                if isAfterSoMany && amount.value <= 3 || base.unit?.leavesOut(amount.value, of: base.value) == true { isInDoubt = true }
                // "Menos 20", after reais, is 20 reais.
                amount.unit = base.unit
            }
            amounts.append(amount)
        }
        // Said one after the other, each counts on what came before; written, × goes first. Only where both agree.
        if let added = operators.firstIndex(where: { "+−".contains($0) }), operators[added...].contains(where: { "×÷".contains($0) }) { return nil }
        guard let value = evaluate([base] + amounts, operators),
              // "Deu menos de 100" takes nothing away.
              value.value >= 0 || whole.range(of: #"\bmenos de "#, options: .regularExpression) == nil,
              let sum = result("", [shown(base)] + amounts, operators, value: value, isQuestion: true, commaIsDecimal: commaIsDecimal,
                               last: step(of: [base] + amounts, operators, after: last)) else { return nil }
        return isInDoubt || leavesAnotherUnit([base] + amounts, operators) ? .inDoubt : .sum(sum)
    }

    // MARK: What the model was asked

    /// What the model may have done to come to its number, as far as the question says: it only told what is left, and what was there before is
    /// not known. A number next to a ×, a + or a − divided nothing, and neither did one that only names something ("iPhone 17").
    static func step(asked question: String, locale: String) -> Step {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        let said = folded(question).replacingOccurrences(of: ",(?= |$)|(?<=[0-9])(?=[a-z%])|(?<=[$€£])(?=[0-9])", with: " ", options: .regularExpression)
        var kinds: Set<Step.Kind> = []
        if said.range(of: ofAHundred, options: .regularExpression) != nil { kinds.formUnion(Step.percentages.subtracting([.interest])) }
        if said.range(of: interest, options: .regularExpression) != nil { kinds.insert(.interest) }
        let words = said.split(separator: " ").map(String.init), numbers = words.indices.filter { isANumber(words[$0], commaIsDecimal: commaIsDecimal) }
        var isDivided = said.range(of: sharing, options: .regularExpression) != nil, isAPrice = said.range(of: priced, options: .regularExpression) != nil
        if let first = numbers.first, let end = numbers.last {
            let span = words[first...end]
            if span.allSatisfy({ isANumber($0, commaIsDecimal: commaIsDecimal) || ["e", "and"].contains($0) }) {
                if first > 0, countedBy.contains(words[first - 1]) { isDivided = true }
            } else if let sum = answer(span.joined(separator: " "), locale: locale)?.last, sum.kinds.union(sum.earlier).isDisjoint(with: Step.divisions) {
                kinds.formUnion(sum.kinds.intersection([.product]))
                isAPrice = false
            } else {
                isDivided = true
            }
        }
        if isDivided { kinds.formUnion(Step.divisions) } else if isAPrice { kinds.insert(.price) }
        return Step(kinds: kinds)
    }

    /// Whether the model was asked for a sum or a price, which people go on with: "quanto custa", "how much is", or a number with a sign.
    /// "Quanto tempo leva" is neither, and "mais 10 minutos", after its answer, is said to somebody there.
    static func isASumOrAPrice(_ question: String, answered value: SpokenAmount, locale: String) -> Bool {
        if value.unit?.money != nil { return true }
        let said = folded(question).replacingOccurrences(of: #"\b(?:mais ou menos|more or less)\b"#, with: "", options: .regularExpression)
        func has(_ pattern: String) -> Bool { said.range(of: pattern, options: .regularExpression) != nil }
        let hasANumber = said.contains(where: \.isNumber) || said.split(separator: " ").contains { isANumber(String($0), commaIsDecimal: !locale.lowercased().hasPrefix("en")) }
        return hasANumber && has(signed) || value.unit == nil && has(priced)
    }

    /// "Um" and "a" count nothing by themselves.
    private static func isANumber(_ word: String, commaIsDecimal: Bool) -> Bool {
        !["um", "uma", "one", "a"].contains(word) && (word == "mil" || SpokenNumber.read([word], number: { number($0, commaIsDecimal: commaIsDecimal) }) != nil)
    }

    private static let countedBy: Set<String> = [
        "em", "por", "pra", "para", "entre", "com", "a", "in", "by", "for", "between", "among", "with", "over", "into",
    ]
    private static let sharing = #"[÷/]|\b(?:divi\w+|rach\w+|parcel\w+|prestac\w+|mensalidade|metade|terco|cada|meio a meio|split\w*|half|each|per|installments?|instalments?|payments?|monthly"#
        + #"|por (?!favor\b|quanto\b|que\b|ai\b)[a-z]+)\b"#
    private static let ofAHundred = "%|\\bpor cento\\b|\\bpercent\\b|\\b(?:desconto|abatimento|acrescimo|aumento|juros|gorjeta|discount|off|tip|interest)\\b"
    private static let signed = #"[%+*×÷/=]|\d ?x\b|\b(?:mais|menos|vezes|divid\w+|rach\w+|parcel\w+|soma\w*|por cento|metade|dobro|triplo|terco|plus|minus|times|percent|half|double|triple|split|off)\b"#
    private static let priced = #"\b(?:quanto (?:que )?(?:e|esta|ta|custa\w*|custou|sai\w*|fica\w*|ficou|da|daria|deu|vale|cobra\w*|paga\w*|pago|gast\w+|eu \w+)|(?:da|deu|fica|sai|custa|vale) quanto|preco|valor|custo|total"#
        + #"|how much (?:is|are|was|were|does|do|did|would|will|for)|price|cost\w*|fare|fee)\b"#

    /// "Mais dois?": offered to somebody rather than asked for, when nothing else says that it is a sum.
    static func isOffered(_ request: String) -> Bool {
        // "Mais uns dois?" is offered as much as "mais dois?".
        let words = folded(request).replacingOccurrences(of: #"(?<![^ ])(?:uns|umas) "#, with: "", options: .regularExpression).split(separator: " ")
        // "Mais uma" counts things, never numbers.
        if words == ["mais", "uma"] { return true }
        return request.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
            && (["mais", "more", "another"].contains(words.first ?? "") && words.count == 2
                || ["metade", "half"].contains(words.last ?? "") && words.count <= 2)
    }

    /// The words left once the ones that only join it to the last sum, or ask how much, are gone. `isForEach`: they said "pra cada um".
    private static func continuation(of request: String) -> (text: String, isForEach: Bool) {
        var text = folded(request).replacingOccurrences(of: "%", with: " % ")
            // A short "e" also comes glued to what follows it: "Emais 200", "E+200".
            .replacingOccurrences(of: #"^(e|em)(?=mais\b|menos\b|vezes\b|dividid|[-+−–×÷*/]|x ?\d)"#, with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: pause, with: "", options: .regularExpression)
            .replacingOccurrences(of: fillers, with: "", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        var isShorter = true, isForEach = false
        while isShorter {
            let before = text.count
            _ = strip(joints, from: &text)
            _ = strip(openings, from: &text)
            // Only those of more than one word: "dá mais um" and "fica mais um" are asked of somebody.
            _ = strip(clippedOpenings.filter { $0.contains(" ") }, from: &text)
            if trimEndings(of: &text) { isForEach = true }
            isShorter = text.count < before
        }
        // "É menos de 200?" asks whether it is less, and takes nothing away.
        if request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("é menos de") { return (text, isForEach) }
        // "E menos 200" is also written "Em menos de 200". A percentage of something is another sum.
        return (text.replacingOccurrences(of: "^menos de (?!.*(?:%|por cento))", with: "menos ", options: .regularExpression), isForEach)
    }

    /// "Em": how a recognizer writes a short "e" before a number ("Em -200."). Only a sum may follow, so "em Londres" is none.
    private static let joints = [
        "e", "em", "mas", "agora", "entao", "ok", "ta", "e se", "se for", "se fosse", "se eu", "se", "fica quanto", "da quanto",
        "and", "but", "now", "then", "so", "okay", "also", "what about", "how about", "what if", "if", "i", "por favor", "please",
    ]
    /// Also said to somebody in the room ("aí, mais um!"): before a whole sum they count for nothing, and before what goes on
    /// with one only when an operation follows (`fillers`).
    private static let interjections = ["ai", "ah", "depois", "bom", "beleza", "certo"]
    private static let continuedEndings = [
        " fica quanto", " fica em quanto", " quanto fica", " quanto da", " quanto que da", " da quanto", " vai dar quanto", " quanto e", " por favor",
        " how much is that", " how much is it", " what is that", " whats that", " what's that", " please", " agora", " now",
        " entao", " ai", " dai", " ta bom", " ta", " ok", " hein", " ne", " viu", " tambem", " mesmo", " da", " fica", " pra mim", " para mim", " then", " too", " for me",
        " quanto sai", " sai quanto",
    ]
    /// Of a share, and of what comes out of a division. Of anything else they say that it is done to each of them.
    private static let forEach = [
        " pra cada um", " pra cada uma", " para cada um", " para cada uma", " a cada um", " cada um", " cada uma", " pra cada", " para cada", " cada",
        " por pessoa", " por cabeca", " how much each", " for each", " each one", " each", " per person",
    ]
    /// A comma that only marks a pause, never the one inside a number.
    private static let pause = ",(?= |$)"
    /// Said, and counting for nothing: "menos uns 200", "bota mais 150", "pode tirar 20". "Bota mais dois" is of things.
    private static let fillers = #"(?<![^ ])(?:(?:uns|umas) |(?:so|tipo|another) (?=\d)|(?:soma|some|adiciona|add) (?=mais |plus )"#
        + #"|(?:bota|poe|coloca|joga|mete|put) (?=(?:mais|plus) \d\d)"#
        + #"|(?:ai|ah|depois|bom|beleza|certo) (?=e |entao |menos|tira|desconta|vezes|dividid|(?:mais|plus) \d\d)"#
        + #"|(?:me|pode|poderia|consegue|can you|could you) (?=(?:tira|soma|desconta|diminui|subtrai|acrescenta|adiciona|divid|multiplica|take|subtract|add|divide|multiply)))"#
    /// "E…", "e se…", "what about…": what is asked next may be of the result, or of what was there before.
    private static let joined = #"^(?:(?:ok|okay|ta|bom|beleza|certo|ah|ai|entao|agora|so|then|now|mas|but) )*(?:(?:e|em|and|ou|or|se|if|what about|how about|what if) |(?:e|em)(?:[-+−–×÷*/]|mais|menos|vezes|dividid))"#
    /// The result, by a word for it, or one more of what was done to it.
    private static let pointing = #"\b(?:d?isso|d?isto|nisso|dai|(?:d?esse|[do]o) (?:valor|resultado)|that|it|this|the result)\b"#
    private static let adding = #"^(?:com |with )?(?:mais|menos|tir\w+|descont(?:a|ar|ando)|subtrai|som\w+|acrescent\w+|adicion\w+|plus|minus|add|take|knock)\b"#
    /// "E em 12?", "e se for em 6?".
    private static let inAsMany = asked + "(?:em|in) (.+?)(?: (?:partes|parts))?"
    private static let asked = "(?:(?:e|ou|mas|agora|entao|se|eu|and|or|so|ok|ta|what|how|about|if|now|then) )*(?:(?:quanto (?:que )?(?:da|fica|sai|e)|(?:da|fica|sai) quanto) )?(?:(?:for|fosse) )?"
    private static let sharers = "(?:pessoas|people|partes|parts|amigos|friends)"
    private static let people = "(?: \(sharers))?"
    /// "2:30" is of a clock, and "24/12 mais 5", not asked as a sum, of a calendar.
    private static let ofAClock = #"\b(?:[01]?\d|2[0-3]):[0-5]\d\b"#
    private static let ofACalendar = #"^(?:0?[1-9]|[12]\d|3[01])/(?:0?[1-9]|[12]\d|3[01]) (?:[-+−–]|mais|menos|plus|minus) \d+$"#
    /// "Tira 200 disso": what it is taken from is the last sum.
    private static let reference = " (?:d?isso|d?isto|dai|nisso|a isso|from that|from it|from this|to that|to it|to this|off that|off it)$"
    private static let that = "(?: (?:d?isso|d?isto|d?esse valor|d?esse resultado|o resultado|do resultado|o valor|do valor|o total|do total|that|it|this|the result"
        + "|of that|of it|of the total|from that|from it|from the total))?"
    private static let shares: [(String, Character, Decimal)] = [
        ("(?:a )?metade\(that)|(?:half|halve)(?: of)?\(that)|(?:divide|dividir|dividindo|corta)\(that) (?:na|pela|ao|no) (?:metade|meio)|(?:cut|divide|split)\(that) in half", "÷", 2),
        ("(?:o )?dobro\(that)|dobra\(that)|dobrando|(?:double|twice)\(that)", "×", 2),
        ("(?:o )?triplo\(that)|triplica\(that)|triple\(that)", "×", 3),
        // Only with what they are of: "um quarto" alone is a room.
        ("(?:um |a )?terco (?:d?isso|d?isto|d?esse valor)|a third of (?:that|it|this)", "÷", 3),
        ("(?:um )?quarto (?:d?isso|d?isto|d?esse valor)|a quarter of (?:that|it|this)", "÷", 4),
    ]
    /// "Split that three ways", "divide isso em três partes": the number says how many shares.
    private static let ways = "(?:split|divide)\(that)(?: the (?:bill|total|check))? (.+) ways|"
        + "(?:split|divide)\(that)(?: the (?:bill|total|check))? (?:in|into) (.+?)(?: (?:equal )?(?:parts|shares))?|"
        + "(?:split|divide)\(that)(?: the (?:bill|total|check))? (?:between|among|by) (.+?)(?: (?:people|of us))?|"
        + "(?:divide|dividir|divida|dividindo|dividid[oa]|racha|rachar|rachando)\(that)(?: a conta)? (?:em|entre|por) (.+?)(?: (?:partes(?: iguais)?|pessoas))?"
    /// "Em 3 vezes", "parcelado em 12", "em 10x sem juros": what each payment is.
    private static let instalments = asked + "(?:"
        + "(?:parcelad[oa]|parcelando|parcela|parcelar) em (.+?)(?: ?(?:x|vezes|parcelas|prestacoes))?"
        + "|(?:(?:dividid[oa]|dividindo|pag[oa]|pagando|paid|split) )?(?:em|in) (.+?) ?(?:x|vezes|parcelas|prestacoes|installments|instalments|payments)"
        + ")(?: iguais| sem juros| equal)?"
    private static let percentages: [(String, Character)] = [
        ("(?:com |with |da )?(?:a |an )?(?:mais |menos )?\(percent) \(discount)\(that)", "−"),
        ("(?:com |with |da )?(?:a |an |um |o )?(?:desconto|abatimento|discount) (?:de|of) \(percent)\(that)", "−"),
        ("(?:com |with )?(?:menos|tira|tirar|tirando|tire|desconta|descontar|descontando|subtrai|minus|take away|take off|knock off|take|subtract)\(that) \(percent)(?: (?:off|\(discount)))?\(that)", "−"),
        ("(?:com |with |da |poe |bota |coloca )?(?:a |an )?(?:mais )?\(percent) \(addition)\(that)", "+"),
        ("(?:com |with )?(?:a |an |um |o )?(?:acrescimo|aumento|increase|gorjeta|tip) (?:de|of) \(percent)\(that)", "+"),
        ("(?:com |with )?(?:mais|soma|somar|somando|acrescenta|acrescentar|acrescentando|adiciona|adicionando|plus|add)\(that) \(percent)(?: \(addition))?\(that)", "+"),
        ("\(percent) (?:disso|disto|desse valor|desse resultado|do resultado|do valor|do total|of that|of it|of this|of the result|of the total)", "%"),
    ]
    private static let operations: [(String, String)] = [
        ("\\b(?:multiplica(?:r|do|da|ndo)?|multiplique|multipl(?:y|ied))\(that) (?:por|by)\\b|\\bvezes\\b|\\btimes\\b|(?<![^ ])[x*×](?= ?\\d)", " × "),
        ("\\b(?:divid(?:e|ir|ido|ida|indo|a)|divided?)\(that) (?:por|by)\\b|(?<![^ ])[÷/](?= ?\\d)", " ÷ "),
        ("\\b(?:mais|soma(?:r|ndo)?|some|adiciona(?:r|ndo)?|acrescenta(?:r|ndo)?|plus|add(?:ing)?)\\b|\\+", " + "),
        ("\\b(?:menos|tira(?:r|ndo)?|tire|subtrai(?:r|ndo)?|desconta(?:r|ndo)?|minus|subtract(?:ing)?|take away|take off|knock off)\\b|(?<![^ ])[-−–](?= ?\\d)", " − "),
    ]

    // MARK: An answer that is a number

    /// The number an answer came to, for a sum to go on from whoever worked it out: "1.800.", "São R$ 1.800", "20 × 90 =
    /// 1.800". Nil for a sentence that only has a number in it, and for a longer text.
    static func outcome(of answer: String, locale: String) -> SpokenAmount? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        let said = answer.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        // One short sentence: in a longer text a number is a detail of something else.
        guard said.count <= 80, !said.contains(where: \.isNewline), said.range(of: #"[.!?:] "#, options: .regularExpression) == nil else { return nil }
        let words = said.lowercased().replacingOccurrences(of: "=", with: " = ").replacingOccurrences(of: "≈", with: " ≈ ").split(separator: " ").map(String.init)
        // All of it, or what follows the word that gives the result: the longest that reads as an amount.
        for start in [0] + words.indices.filter({ givesTheResult.contains(words[$0]) }).map({ $0 + 1 }) {
            let rest = folded(words[start...].drop(while: hedges.contains).joined(separator: " "))
                .replacingOccurrences(of: #" (?:no total|ao todo|in total|in all)$"#, with: "", options: .regularExpression)
            // Six digits with nothing between them are read out as a code, not as an amount.
            guard !rest.split(separator: " ").contains(where: { $0.count >= 6 && $0.allSatisfy(\.isNumber) }) else { return nil }
            if let amount = SpokenAmount.read(rest, number: { number($0, commaIsDecimal: commaIsDecimal) }) { return amount }
        }
        return nil
    }

    private static let givesTheResult: Set<String> = ["é", "são", "dá", "fica", "seria", "=", "≈", "is", "are", "equals", "it's", "that's", "makes"]
    private static let hedges: Set<String> = [
        "igual", "a", "de", "cerca", "aproximadamente", "quase", "uns", "exatamente", "equal", "to", "about", "around", "approximately", "roughly", "exactly",
    ]

    // MARK: Words

    private static let openings = [
        "quanto que e", "quanto e que e", "quanto e", "quanto da", "quanto fica", "quanto sao", "quanto vale", "qual e o resultado de",
        "qual o resultado de", "me diz quanto e", "faz a conta de", "faca a conta de", "calcule", "calcula", "what is", "what's", "whats", "how much is", "calculate", "compute",
    ]
    /// The ends of `openings` that a microphone that opened late leaves: from a later word of one ("que é", "é"), or from the
    /// middle of a word with another after it ("to é"). A word cut short and alone ("la", "a") may be anything.
    private static let clippedOpenings: [String] = Set(openings.flatMap { opening in
        opening.indices.dropFirst().compactMap { start -> String? in
            let rest = opening[start...]
            guard rest.first != " ", opening[opening.index(before: start)] == " " || rest.contains(" ") else { return nil }
            return String(rest)
        }
    }).sorted { ($0.count, $0) > ($1.count, $1) }
    private static let endings = ["e igual a", "igual a", "da quanto", "e quanto", "equals", "="]
    private static let signs: [(String, String)] = [
        (#"\s*(?:%|\bpor cento\b|\bpercent\b)\s*(?:de|of)\b"#, " % "),
        (#"\bmultiplicad[oa] por\b|\bmultiplied by\b|\bvezes\b|\btimes\b|(?<=\d) ?x ?(?=\d)|[*×]"#, " × "),
        (#"\bdividid[oa] por\b|\bdivided by\b|[÷/:]"#, " ÷ "),
        (#"\bmais\b|\bplus\b|\+"#, " + "),
        (#"\bmenos\b|\bminus\b|(?<=[\d ])[-−–](?=[\d ])"#, " − "),
    ]

    private static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .?!,;").union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Takes the words that ask for a sum off its start, after those that only join it to what came before. `asked`: a whole
    /// opening was there. `clipped`: only the end of one.
    private static func stripAsking(from text: inout String) -> (asked: Bool, clipped: Bool) {
        var asked = false, clipped = false
        while true {
            if strip(openings, from: &text) { asked = true }
            else if strip(clippedOpenings, from: &text) { clipped = true }
            else if !strip(joints + interjections, from: &text) { return (asked, clipped) }
        }
    }

    /// "… dá quanto?", "… por favor": takes off what only ends a sum. Whether "pra cada um" was there (`forEach`).
    @discardableResult private static func trimEndings(of text: inout String) -> Bool {
        var isShorter = true, isForEach = false
        while isShorter {
            let before = text.count
            if strip(forEach, from: &text, atEnd: true) {
                isForEach = true
                _ = strip([" quanto"], from: &text, atEnd: true)
            }
            _ = strip(endings + continuedEndings, from: &text, atEnd: true)
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,?"))
            isShorter = text.count < before
        }
        return isForEach
    }

    private static func strip(_ phrases: [String], from text: inout String, atEnd: Bool = false) -> Bool {
        for phrase in phrases {
            if atEnd, text.hasSuffix(phrase) {
                text = String(text.dropLast(phrase.count)).trimmingCharacters(in: .whitespaces)
                return true
            }
            if !atEnd, text.hasPrefix(phrase + " ") {
                text = String(text.dropFirst(phrase.count + 1))
                return true
            }
        }
        return false
    }

    // MARK: Numbers

    private static func number(_ token: String, commaIsDecimal: Bool) -> Decimal? {
        let decimal: Character = commaIsDecimal ? "," : ".", group: Character = commaIsDecimal ? "." : ","
        guard token.count <= 15, token.first?.isNumber == true, token.last?.isNumber == true,
              token.allSatisfy({ ("0"..."9").contains($0) || $0 == decimal || $0 == group }) else { return nil }
        let parts = token.split(separator: decimal, omittingEmptySubsequences: false)
        // "1,000" where the comma marks the fraction: thousands written the other way, for nobody says three zeros after it,
        // and a number has one fraction only.
        if parts.count > 1, !token.contains(group), (1...3).contains(parts[0].count), parts[0] != "0",
           parts.dropFirst().allSatisfy({ $0.count == 3 }), parts.count > 2 || parts[1] == "000" {
            return Decimal(string: parts.joined(), locale: Locale(identifier: "en_US_POSIX"))
        }
        guard parts.count <= 2 else { return nil }
        let groups = parts[0].split(separator: group, omittingEmptySubsequences: false)
        var whole = groups.joined()
        var fraction = parts.count == 2 ? String(parts[1]) : ""
        guard !fraction.contains(group) else { return nil }
        if groups.count > 1, !(groups[0].count <= 3 && groups.dropFirst().allSatisfy { $0.count == 3 }) {
            // "1.5" where the point only groups thousands: the other way of writing a fraction.
            guard groups.count == 2, fraction.isEmpty else { return nil }
            (whole, fraction) = (String(groups[0]), String(groups[1]))
        }
        return Decimal(string: fraction.isEmpty ? whole : "\(whole).\(fraction)", locale: Locale(identifier: "en_US_POSIX"))
    }

    /// "1,200" where the comma marks the fraction: how a recognizer also writes one thousand two hundred. Nil for any other number, and for
    /// "1,000", which is only that.
    private static func thousands(_ token: String, commaIsDecimal: Bool) -> Decimal? {
        guard token.range(of: commaIsDecimal ? #"^[1-9]\d{0,2},\d{3}$"# : #"^[1-9]\d{0,2}\.\d{3}$"#, options: .regularExpression) != nil, !token.hasSuffix("000") else { return nil }
        return Decimal(string: token.filter(\.isNumber), locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Whether an amount may be thousands written so. Money has two places after the comma; a weight and a length may have three.
    private static func mayBeThousands(_ amount: String, commaIsDecimal: Bool) -> Bool {
        guard let token = amount.split(separator: " ").map({ $0.drop { !$0.isNumber } }).first(where: { thousands(String($0), commaIsDecimal: commaIsDecimal) != nil }),
              let read = SpokenAmount.read(amount.replacingOccurrences(of: token, with: "2"), number: { Decimal(string: $0) }) else { return false }
        return read.unit?.money != nil || read.unit == nil && commaIsDecimal
    }

    /// How many shares or payments: two or more, whole, and of nothing.
    private static func isACount(_ amount: SpokenAmount) -> Bool { amount.unit == nil && amount.value >= 2 && amount.value == rounded(amount.value, places: 0) }

    /// Whether a × or a ÷ by a bare number may leave something else than the unit that is there: "2 quilos vezes 40" may be a price, "8 horas
    /// vezes 50" what somebody earns, and "120 minutos dividido por 60" are hours. A number that is not whole turns it into another: "100 dólares
    /// vezes 5,42" are reais, "542 reais dividido por 5,42" are dollars, and "10 milhas vezes 1,6" are kilometers. Reais times 2,5 are the price
    /// of two kilos and a half.
    private static func leavesAnotherUnit(_ amounts: [SpokenAmount], _ operators: [Character]) -> Bool {
        var unit = amounts[0].unit
        for (index, sign) in operators.enumerated() {
            let (before, after) = (amounts[index], amounts[index + 1])
            guard "×÷".contains(sign) else {
                unit = after.unit
                continue
            }
            if let counted = unit ?? (sign == "×" ? after.unit : nil), unit == nil || after.unit == nil {
                let number = unit == nil ? before.value : after.value
                if number != rounded(number, places: 0), sign == "÷" || counted.money != "R$" { return true }
                if counted.money == nil, sign == "×" && counted.isPaidBy || counted.turns(with: number) { return true }
            }
            unit = unit ?? after.unit
        }
        return false
    }

    /// Nil too when the units do not go together: 5 reais and 3 dólares, 2 metros times 3 metros.
    private static func evaluate(_ amounts: [SpokenAmount], _ operators: [Character]) -> SpokenAmount? {
        var terms = [amounts[0]]
        for (sign, amount) in zip(operators, amounts.dropFirst()) {
            var last = terms[terms.count - 1]
            switch sign {
            case "×", "%":
                guard last.unit == nil || amount.unit == nil else { return nil }
                last.value *= sign == "%" ? amount.value / 100 : amount.value
                last.unit = last.unit ?? amount.unit
                terms[terms.count - 1] = last
            case "÷":
                guard amount.value != 0, amount.unit == nil || amount.unit == last.unit else { return nil }
                last.value /= amount.value
                if amount.unit != nil { last.unit = nil }
                terms[terms.count - 1] = last
            case "−": terms.append(SpokenAmount(value: -amount.value, unit: amount.unit))
            default: terms.append(amount)
            }
        }
        guard terms.allSatisfy({ $0.unit == terms[0].unit }) else { return nil }
        let value = terms.reduce(Decimal(0)) { $0 + $1.value }
        // Past this, Decimal starts to round.
        guard !value.isNaN, abs(value) < Decimal(string: "1e24") ?? 0 else { return nil }
        return SpokenAmount(value: value, unit: terms[0].unit)
    }

    /// Four places after the comma; more only when the number is so small that they would show nothing.
    private static func rounded(_ value: Decimal, places: Int?) -> Decimal {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, places ?? (abs(value) < 1 ? 8 : 4), .plain)
        return result
    }

    /// "R$ 8,70", "1,5 quilo", "1.5 pounds".
    private static func formatted(_ amount: SpokenAmount, commaIsDecimal: Bool) -> String {
        guard let unit = amount.unit else { return formatted(amount.value, commaIsDecimal: commaIsDecimal) }
        let size = abs(amount.value)
        if let sign = unit.money {
            var number = formatted(size, commaIsDecimal: commaIsDecimal)
            let point: Character = commaIsDecimal ? "," : "."
            let cents = number.split(separator: point).dropFirst().first?.count ?? 0
            number += (cents == 0 ? String(point) : "") + String(repeating: "0", count: 2 - min(cents, 2))
            return "\(amount.value < 0 ? "−" : "")\(sign)\(sign.count == 1 && !commaIsDecimal ? "" : " ")\(number)"
        }
        // Portuguese counts from two on as many; English, all but one.
        let isOne = commaIsDecimal ? size < 2 && size != 0 : size == 1
        return "\(formatted(amount.value, commaIsDecimal: commaIsDecimal)) \(isOne ? unit.one : unit.many)"
    }

    private static func formatted(_ value: Decimal, commaIsDecimal: Bool) -> String {
        let plain = NSDecimalNumber(decimal: abs(value)).description(withLocale: Locale(identifier: "en_US_POSIX"))
        let parts = plain.split(separator: ".")
        var whole = ""
        for (index, digit) in parts[0].reversed().enumerated() {
            if index > 0, index % 3 == 0 { whole.append(commaIsDecimal ? "." : ",") }
            whole.append(digit)
        }
        let number = String(whole.reversed()) + (parts.count > 1 ? (commaIsDecimal ? "," : ".") + parts[1] : "")
        return value < 0 ? "−" + number : number
    }
}
