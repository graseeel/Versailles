import Foundation
import VersaillesCore

/// A sum said out loud ("50 vezes 62", "quanto é 15% de 80", "what is 12 plus 7"), worked out here: exact, and with no
/// model to wait for. The whole request must be the sum; anything else in it is somebody else's to understand.
enum SpokenArithmetic {
    struct Result: Equatable {
        /// "50 × 62 = 3.100"
        let text: String
        /// Asked as a question, not only said: "quanto é …".
        let isQuestion: Bool
        /// The sum as typed on a calculator, "90*52=". Nil for a percentage, and for a sum that mixes + and − with
        /// × and ÷: a calculator may work it out in the order typed.
        let keys: String?
    }

    static func answer(_ request: String, locale: String) -> Result? {
        let commaIsDecimal = !locale.lowercased().hasPrefix("en")
        var text = folded(request)
        let isQuestion = strip(openings, from: &text)
        _ = strip(endings, from: &text, atEnd: true)
        guard text.contains(where: \.isNumber) || text.contains(" ") else { return nil }
        // "por cento de" and the like become one sign each; the rest must be numbers and signs, nothing else.
        for (words, sign) in signs { text = text.replacingOccurrences(of: words, with: sign, options: .regularExpression) }
        text = TextNumbers.digits(in: text)
        let tokens = text.split(separator: " ").map(String.init)
        guard tokens.count >= 3, tokens.count <= 15, tokens.count % 2 == 1 else { return nil }
        var numbers: [Decimal] = [], operators: [Character] = []
        for (index, token) in tokens.enumerated() {
            if index % 2 == 0 {
                guard let number = number(token, commaIsDecimal: commaIsDecimal) else { return nil }
                numbers.append(number)
            } else {
                guard token.count == 1, let sign = token.first, "+−×÷%".contains(sign) else { return nil }
                operators.append(sign)
            }
        }
        // "24/7" and "10-12" on their own are not sums.
        let onlyWritten = !request.contains { $0.isLetter } && operators.allSatisfy { "−÷".contains($0) }
        guard isQuestion || !onlyWritten || request.contains("=") else { return nil }
        // A percentage of something is said alone, never inside a longer sum.
        guard !operators.contains("%") || operators.count == 1 else { return nil }
        guard let value = evaluate(numbers, operators) else { return nil }

        func shown(_ value: Decimal) -> String { formatted(value, commaIsDecimal: commaIsDecimal) }
        let rounded = Self.rounded(value)
        let sum: String
        if operators == ["%"] {
            sum = "\(shown(numbers[0]))% \(commaIsDecimal ? "de" : "of") \(shown(numbers[1]))"
        } else {
            sum = zip(operators, numbers.dropFirst()).reduce(shown(numbers[0])) { "\($0) \($1.0) \(shown($1.1))" }
        }
        return Result(text: "\(sum) \(rounded == value ? "=" : "≈") \(shown(rounded))", isQuestion: isQuestion,
                      keys: keys(numbers, operators, commaIsDecimal: commaIsDecimal))
    }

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

    private static func evaluate(_ numbers: [Decimal], _ operators: [Character]) -> Decimal? {
        var terms = [numbers[0]]
        for (sign, number) in zip(operators, numbers.dropFirst()) {
            let last = terms[terms.count - 1]
            switch sign {
            case "×": terms[terms.count - 1] = last * number
            case "%": terms[terms.count - 1] = last * number / 100
            case "÷":
                guard number != 0 else { return nil }
                terms[terms.count - 1] = last / number
            case "−": terms.append(-number)
            default: terms.append(number)
            }
        }
        let value = terms.reduce(0, +)
        // Past this, Decimal starts to round.
        guard !value.isNaN, abs(value) < Decimal(string: "1e24") ?? 0 else { return nil }
        return value
    }

    /// Four places after the comma; more only when the number is so small that they would show nothing.
    private static func rounded(_ value: Decimal) -> Decimal {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, abs(value) < 1 ? 8 : 4, .plain)
        return result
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

/// Number words around the signs of a sum, as digits.
private enum TextNumbers {
    static func digits(in text: String) -> String {
        let words = text.split(separator: " ").map { ["um", "uma"].contains($0) ? "1" : String($0) }
        // The normalizer works on words alone: each side of a sign goes through it on its own.
        var pieces: [String] = [], current: [String] = []
        func close() {
            guard !current.isEmpty else { return }
            pieces.append(current.contains { $0.contains(where: \.isNumber) && Int($0) == nil }
                ? current.joined(separator: " ") : TextNormalizer.normalizeNumberWords(current.joined(separator: " ")))
            current = []
        }
        for word in words {
            if word.count == 1, "+−×÷%".contains(word) {
                close()
                pieces.append(word)
            } else {
                current.append(word)
            }
        }
        close()
        return pieces.joined(separator: " ")
    }
}
