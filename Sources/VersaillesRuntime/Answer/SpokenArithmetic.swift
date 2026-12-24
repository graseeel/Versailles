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
    }

    static func answer(_ request: String, locale: String) -> Result? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        var text = folded(request).replacingOccurrences(of: pause, with: "", options: .regularExpression)
        let (isAsked, isClipped) = stripAsking(from: &text)
        let isQuestion = isAsked || isClipped
        // Words taken off the start that ask for nothing say nothing of how the sum was written: "é 10-12" is a range too.
        let written = isAsked ? request : text
        trimEndings(of: &text)
        guard text.contains(where: \.isNumber) || text.contains(" ") else { return nil }
        func read(_ words: String) -> SpokenAmount? {
            SpokenAmount.read(words) { number($0, commaIsDecimal: commaIsDecimal) }
        }
        if let part = part(of: text, isQuestion: isAsked, read: read) {
            return part.amount.flatMap { whole in
                let value = SpokenAmount(value: whole.value * part.top / part.bottom, unit: whole.unit)
                return result("\(part.name) \(commaIsDecimal ? "de" : "of")", [whole], [], value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal)
            }
        }
        for (pattern, sign, isPercentFirst) in ofAnAmount where ["%", "por cento", "percent"].contains(where: text.contains) {
            guard let said = groups(of: pattern, in: text), let base = read(said[isPercentFirst ? 1 : 0]), let percent = read(said[isPercentFirst ? 0 : 1]) else { continue }
            // "10-12%" on its own is from ten to twelve.
            guard isAsked || written.contains(where: \.isLetter) || request.contains("=") || !request.contains(where: "-–".contains) else { return nil }
            return percentage(percent, sign, of: base, shown: base, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal)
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
        guard let value = evaluate(amounts, operators) else { return nil }
        return result("", amounts, operators, value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal)
    }

    private static func result(
        _ opening: String, _ amounts: [SpokenAmount], _ operators: [Character], value: SpokenAmount, isQuestion: Bool, commaIsDecimal: Bool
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
                      keys: isPlain ? keys(amounts.map(\.value), operators, commaIsDecimal: commaIsDecimal) : nil, value: value)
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
        _ percent: SpokenAmount, _ sign: Character, of base: SpokenAmount, shown: SpokenAmount, isQuestion: Bool, commaIsDecimal: Bool
    ) -> Result? {
        // Nothing is sold for less than nothing.
        guard percent.unit == nil, percent.value > 0, sign != "−" || percent.value <= 100 else { return nil }
        let part = base.value * percent.value / 100, amount = formatted(percent, commaIsDecimal: commaIsDecimal), from = formatted(shown, commaIsDecimal: commaIsDecimal)
        let exact = SpokenAmount(value: sign == "%" ? part : sign == "−" ? base.value - part : base.value + part, unit: base.unit)
        guard !exact.value.isNaN, abs(exact.value) < Decimal(string: "1e24") ?? 0 else { return nil }
        let result = SpokenAmount(value: rounded(exact.value, places: places(exact, isPercentage: true)), unit: base.unit)
        guard result.value != 0 || exact.value == 0 else { return nil }
        let sum = sign == "%" ? "\(amount)% \(commaIsDecimal ? "de" : "of") \(from)" : "\(from) \(sign) \(amount)%"
        return Result(text: "\(sum) \(result == exact ? "=" : "≈") \(formatted(result, commaIsDecimal: commaIsDecimal))", isQuestion: isQuestion, keys: nil, value: exact)
    }

    /// The cents of money, and two places of a percentage unless they would show nothing. Nil: the usual ones.
    private static func places(_ value: SpokenAmount, isPercentage: Bool) -> Int? {
        value.unit?.money != nil || isPercentage && rounded(value.value, places: 2) != 0 ? 2 : nil
    }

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

    /// A sum that goes on from the last one ("menos 200", "e com 15% de desconto?", "half of that"), starting at its exact
    /// `base`. The words must be that and nothing else. Nil too for what could be read two ways: "mais 10 vezes 2".
    static func goOn(_ request: String, from base: SpokenAmount, locale: String) -> Result? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        var text = continuation(of: request)
        func read(_ words: String) -> SpokenAmount? {
            SpokenAmount.read(words) { number($0, commaIsDecimal: commaIsDecimal) }
        }
        func matches(_ pattern: String) -> [String]? { groups(of: pattern, in: text) }
        // The value it goes on from is shown rounded and counted exact.
        var shown = base
        shown.value = rounded(base.value, places: base.unit?.money == nil ? nil : 2)
        func told(_ sum: String, _ value: Decimal) -> Result? {
            let exact = SpokenAmount(value: value, unit: base.unit)
            guard !value.isNaN, abs(value) < Decimal(string: "1e24") ?? 0 else { return nil }
            let result = SpokenAmount(value: rounded(value, places: base.unit?.money == nil ? nil : 2), unit: base.unit)
            guard result.value != 0 || value == 0 else { return nil }
            return Result(text: "\(sum) \(result == exact ? "=" : "≈") \(formatted(result, commaIsDecimal: commaIsDecimal))",
                          isQuestion: true, keys: nil, value: exact)
        }
        let from = formatted(shown, commaIsDecimal: commaIsDecimal)
        func split(_ said: String) -> Result? {
            guard let count = read(said), count.unit == nil, count.value >= 2, count.value == rounded(count.value, places: 0) else { return nil }
            return told("\(from) ÷ \(formatted(count, commaIsDecimal: commaIsDecimal))", base.value / count.value)
        }

        // Looked for before the "em" is taken for the "e" that a recognizer writes so.
        var whole = folded(request).replacingOccurrences(of: pause, with: "", options: .regularExpression)
        trimEndings(of: &whole)
        if let said = groups(of: instalments, in: whole)?.first(where: { !$0.isEmpty }), let paid = split(said) { return paid }
        for (pattern, sign, by) in shares where matches(pattern) != nil {
            return told("\(from) \(sign) \(by)", sign == "÷" ? base.value / by : base.value * by)
        }
        if let said = matches(ways)?.first(where: { !$0.isEmpty }), let parts = split(said) { return parts }
        for (pattern, sign) in percentages {
            guard let said = matches(pattern)?.first, let percent = read(said), percent.unit == nil, percent.value > 0 else { continue }
            return percentage(percent, sign, of: base, shown: shown, isQuestion: true, commaIsDecimal: commaIsDecimal)
        }

        if let late = matches(#"(.+) a (mais|menos)"#) { text = "\(late[1]) \(late[0])" }
        text = text.replacingOccurrences(of: reference, with: "", options: .regularExpression)
        // "E por 4?" after a sum: divided by four.
        text = text.replacingOccurrences(of: #"^por (?!cento\b)"#, with: "÷ ", options: .regularExpression)
        for (words, sign) in operations { text = text.replacingOccurrences(of: words, with: sign, options: .regularExpression) }
        text = text.replacingOccurrences(of: #"(÷ \S+) (?:pessoas|people)$"#, with: "$1", options: .regularExpression)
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
        var amounts: [SpokenAmount] = []
        for (sign, said) in zip(operators, words) {
            // Eight digits or more with nothing between them are a phone or a code read out loud.
            guard !said.contains(where: { $0.count >= 8 && $0.allSatisfy(\.isNumber) }) else { return nil }
            var spoken = said.joined(separator: " ")
            // "Menos 1,200" from thousands, where the comma marks the fraction: the thousands of the other language.
            if "+−".contains(sign), abs(base.value) >= 1000,
               spoken.range(of: commaIsDecimal ? #"^[1-9]\d{0,2},\d{3}$"# : #"^[1-9]\d{0,2}\.\d{3}$"#, options: .regularExpression) != nil {
                spoken.removeAll { !$0.isNumber }
            }
            guard var amount = read(spoken) else { return nil }
            // "Menos 20", after reais, is 20 reais.
            if amount.unit == nil, "+−".contains(sign) { amount.unit = base.unit }
            amounts.append(amount)
        }
        // Said one after the other, each counts on what came before; written, × goes first. Only where both agree.
        if let added = operators.firstIndex(where: { "+−".contains($0) }), operators[added...].contains(where: { "×÷".contains($0) }) { return nil }
        guard let value = evaluate([base] + amounts, operators) else { return nil }
        return result("", [shown] + amounts, operators, value: value, isQuestion: true, commaIsDecimal: commaIsDecimal)
    }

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

    /// The words left once the ones that only join it to the last sum, or ask how much, are gone.
    private static func continuation(of request: String) -> String {
        var text = folded(request).replacingOccurrences(of: "%", with: " % ")
            // A short "e" also comes glued to what follows it: "Emais 200", "E+200".
            .replacingOccurrences(of: #"^(e|em)(?=mais\b|menos\b|vezes\b|dividid|[-+−–×÷*/]|x ?\d)"#, with: "$1 ", options: .regularExpression)
            .replacingOccurrences(of: pause, with: "", options: .regularExpression)
            .replacingOccurrences(of: fillers, with: "", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        var isShorter = true
        while isShorter {
            let before = text.count
            _ = strip(joints, from: &text)
            _ = strip(openings, from: &text)
            // Only those of more than one word: "dá mais um" and "fica mais um" are asked of somebody.
            _ = strip(clippedOpenings.filter { $0.contains(" ") }, from: &text)
            trimEndings(of: &text)
            isShorter = text.count < before
        }
        // "É menos de 200?" asks whether it is less, and takes nothing away.
        if request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("é menos de") { return text }
        // "E menos 200" is also written "Em menos de 200". A percentage of something is another sum.
        return text.replacingOccurrences(of: "^menos de (?!.*(?:%|por cento))", with: "menos ", options: .regularExpression)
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
        " quanto sai", " sai quanto", " pra cada um", " para cada um", " cada um", " cada uma", " cada", " how much each", " each",
    ]
    /// A comma that only marks a pause, never the one inside a number.
    private static let pause = ",(?= |$)"
    /// Said, and counting for nothing: "menos uns 200", "bota mais 150", "pode tirar 20". "Bota mais dois" is of things.
    private static let fillers = #"(?<![^ ])(?:(?:uns|umas) |(?:so|tipo|another) (?=\d)|(?:soma|some|adiciona|add) (?=mais |plus )"#
        + #"|(?:bota|poe|coloca|joga|mete|put) (?=(?:mais|plus) \d\d)"#
        + #"|(?:ai|ah|depois|bom|beleza|certo) (?=e |entao |menos|tira|desconta|vezes|dividid|(?:mais|plus) \d\d)"#
        + #"|(?:me|pode|poderia|consegue|can you|could you) (?=(?:tira|soma|desconta|diminui|subtrai|acrescenta|adiciona|divid|multiplica|take|subtract|add|divide|multiply)))"#
    /// "Tira 200 disso": what it is taken from is the last sum.
    private static let reference = " (?:d?isso|d?isto|dai|nisso|a isso|from that|from it|from this|to that|to it|to this|off that|off it)$"
    private static let that = "(?: (?:d?isso|d?isto|d?esse valor|d?esse resultado|o resultado|do resultado|o valor|do valor|o total|do total|that|it|this|the result"
        + "|of that|of it|of the total|from that|from it|from the total))?"
    private static let shares: [(String, String, Decimal)] = [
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
    private static let instalments = "(?:(?:e|mas|agora|entao|se|eu|and|so|ok|ta) )*(?:(?:quanto (?:que )?(?:da|fica|sai|e)|(?:da|fica|sai) quanto) )?(?:(?:for|fosse) )?(?:"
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

    /// "… dá quanto?", "… por favor": takes off what only ends a sum.
    private static func trimEndings(of text: inout String) {
        var isShorter = true
        while isShorter {
            let before = text.count
            _ = strip(endings + continuedEndings, from: &text, atEnd: true)
            text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ,?"))
            isShorter = text.count < before
        }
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
