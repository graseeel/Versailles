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
    }

    static func answer(_ request: String, locale: String) -> Result? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        var text = folded(request)
        let isQuestion = strip(openings, from: &text)
        _ = strip(endings, from: &text, atEnd: true)
        guard text.contains(where: \.isNumber) || text.contains(" ") else { return nil }
        func read(_ words: String) -> SpokenAmount? {
            SpokenAmount.read(words) { number($0, commaIsDecimal: commaIsDecimal) }
        }
        if let part = part(of: text, isQuestion: isQuestion, read: read) {
            return part.amount.flatMap { whole in
                let value = SpokenAmount(value: whole.value * part.top / part.bottom, unit: whole.unit)
                return result("\(part.name) \(commaIsDecimal ? "de" : "of")", [whole], [], value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal)
            }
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
        let onlyWritten = !request.contains { $0.isLetter } && operators.allSatisfy { "−÷".contains($0) }
        guard isQuestion || !onlyWritten || request.contains("=") else { return nil }
        // A percentage of something is said alone, never inside a longer sum.
        guard !operators.contains("%") || operators.count == 1 && amounts[0].unit == nil else { return nil }
        guard let value = evaluate(amounts, operators) else { return nil }
        return result("", amounts, operators, value: value, isQuestion: isQuestion, commaIsDecimal: commaIsDecimal)
    }

    private static func result(
        _ opening: String, _ amounts: [SpokenAmount], _ operators: [Character], value: SpokenAmount, isQuestion: Bool, commaIsDecimal: Bool
    ) -> Result? {
        func shown(_ amount: SpokenAmount) -> String { formatted(amount, commaIsDecimal: commaIsDecimal) }
        let rounded = SpokenAmount(value: rounded(value.value, places: value.unit?.money == nil ? nil : 2), unit: value.unit)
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
                      keys: isPlain ? keys(amounts.map(\.value), operators, commaIsDecimal: commaIsDecimal) : nil)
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

    // MARK: Words

    private static let openings = [
        "quanto que e", "quanto e que e", "quanto e", "quanto da", "quanto fica", "quanto sao", "quanto vale", "qual e o resultado de",
        "qual o resultado de", "me diz quanto e", "faz a conta de", "faca a conta de", "calcule", "calcula", "what is", "what's", "whats", "how much is", "calculate", "compute",
    ]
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
