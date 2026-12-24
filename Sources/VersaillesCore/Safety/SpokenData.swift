import Foundation

/// An e-mail address or a phone number as people say it aloud: "ana ponto lima arroba exemplo ponto com", "onze, nove oito sete meia cinco…".
///
/// The value has to be all of one stretch of what was said, word by word, and never pieces taken from several places.
enum SpokenData {
    /// Whether `text` is an address or a phone number that the person has just said, typed in the field for it.
    static func isSaid(_ text: String, for field: ScreenElement?, in request: String) -> Bool {
        guard let field, !ConfirmationCategoryPolicy.isPaymentDetail(field), !PaymentAndIdentityData.containsBlockedValue(text) else { return false }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let names = SafetyTextAnalysis.normalized([field.title, field.label, field.placeholder].compactMap { $0 }.joined(separator: " "))
        if SafetyTextAnalysis.containsAnyTerm(names, addressFields), text.contains("@"), !text.contains(where: \.isWhitespace) {
            return says(text, in: request, reading: address)
        }
        guard SafetyTextAnalysis.containsAnyTerm(names, phoneFields), !SafetyTextAnalysis.containsAnyTerm(names, documentFields),
              text.allSatisfy({ $0.isNumber || $0.isWhitespace || "+()-.".contains($0) }) else { return false }
        let digits = text.filter(\.isNumber)
        return (8...13).contains(digits.count) && says(digits, in: request, reading: number)
    }

    private static let addressFields = ["e-mail", "email", "e mail", "mail"]
    private static let phoneFields = ["telefone", "celular", "fone", "whatsapp", "phone", "mobile", "cell", "tel"]
    private static let documentFields = ["cpf", "rg", "cnpj", "documento", "document", "ssn", "cartao", "card", "conta", "account"]

    /// One word of the request, or two or three of a number, and what it may stand for in the value.
    private typealias Reading = (text: String, words: Int)

    private static func says(_ value: String, in request: String, reading: ([String], Int) -> [Reading]) -> Bool {
        let said = words(request), isNumber = value.allSatisfy(\.isNumber)
        /// Whether what comes next, or came before, is more of the same number or address: a longer one is another.
        func goesOn(from index: Int, by step: Int) -> Bool {
            var index = index
            while said.indices.contains(index) {
                if !isNumber { return joining.contains(said[index]) }
                let read = reading(said, index)
                if read.contains(where: { !$0.text.isEmpty }) { return true }
                if read.isEmpty { return false }
                index += step
            }
            return false
        }
        func matches(_ rest: Substring, from index: Int) -> Bool {
            if rest.isEmpty { return !goesOn(from: index, by: 1) }
            guard index < said.count else { return false }
            return reading(said, index).contains { rest.hasPrefix($0.text) && matches(rest.dropFirst($0.text.count), from: index + $0.words) }
        }
        return said.indices.contains { start in
            let opens = reading(said, start).contains { !$0.text.isEmpty }
            return opens && !goesOn(from: start - 1, by: -1) && !isDenied(said, before: start) && matches(value[...], from: start)
        }
    }

    /// Without the marks around them; "," alone is where a clause ends.
    private static func words(_ request: String) -> [String] {
        SafetyTextAnalysis.normalized(request).split(whereSeparator: \.isWhitespace).flatMap { piece -> [String] in
            let word = piece.trimmingCharacters(in: CharacterSet(charactersIn: ",;:!?.\"'()\u{201C}\u{201D}"))
            let ends = piece.last.map { ",;:!?.".contains($0) } == true
            return (word.isEmpty ? [] : [word]) + (ends ? [","] : [])
        }
    }

    /// "Não usa ana ponto lima…" is no address to type.
    private static func isDenied(_ said: [String], before start: Int) -> Bool {
        said[..<start].reversed().prefix { $0 != "," }.contains { ["nao", "sem", "nunca", "not", "never", "without", "don't", "dont"].contains($0) }
    }

    private static func address(_ said: [String], _ index: Int) -> [Reading] {
        let word = said[index]
        guard word != "," else { return [] }
        return [(word, 1)] + [signs[word], digits[word]].compactMap { $0.map { ($0, 1) } } + numbers(said, index)
    }
    private static let signs: [String: String] = [
        "arroba": "@", "at": "@", "ponto": ".", "dot": ".", "traco": "-", "tracinho": "-", "hifen": "-", "dash": "-", "hyphen": "-", "underline": "_",
        "underscore": "_", "sublinhado": "_", "mais": "+", "plus": "+",
    ]

    /// What an address does not end nor start with. "At" and "mais" are said of other things too.
    private static let joining = Set(signs.keys).subtracting(["at", "mais", "plus"])

    private static func number(_ said: [String], _ index: Int) -> [Reading] {
        let word = said[index]
        // Between two parts of the same number.
        if [",", "traco", "tracinho", "hifen", "dash", "hyphen"].contains(word) { return [("", 1)] }
        if word.contains(where: \.isNumber) {
            return word.allSatisfy { $0.isNumber || "+()-.".contains($0) } ? [(word.filter(\.isNumber), 1)] : []
        }
        return (digits[word].map { [($0, 1)] } ?? []) + numbers(said, index)
    }

    /// "Onze", "vinte e um", "twenty one".
    private static func numbers(_ said: [String], _ index: Int) -> [Reading] {
        if let teen = teens[said[index]] { return [(teen, 1)] }
        guard let ten = tens[said[index]] else { return [] }
        let isJoined = index + 2 < said.count && said[index + 1] == "e"
        let unit = isJoined ? index + 2 : index + 1
        guard unit < said.count, let digit = digits[said[unit]], digit != "0" else { return [(ten + "0", 1)] }
        return [(ten + digit, unit - index + 1), (ten + "0", 1)]
    }

    private static let digits: [String: String] = [
        "zero": "0", "um": "1", "uma": "1", "dois": "2", "duas": "2", "tres": "3", "quatro": "4", "cinco": "5", "seis": "6", "meia": "6", "sete": "7",
        "oito": "8", "nove": "9", "oh": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9",
    ]
    private static let teens: [String: String] = [
        "dez": "10", "onze": "11", "doze": "12", "treze": "13", "catorze": "14", "quatorze": "14", "quinze": "15", "dezesseis": "16", "dezessete": "17",
        "dezoito": "18", "dezenove": "19", "ten": "10", "eleven": "11", "twelve": "12", "thirteen": "13", "fourteen": "14", "fifteen": "15", "sixteen": "16",
        "seventeen": "17", "eighteen": "18", "nineteen": "19",
    ]
    private static let tens: [String: String] = [
        "vinte": "2", "trinta": "3", "quarenta": "4", "cinquenta": "5", "sessenta": "6", "setenta": "7", "oitenta": "8", "noventa": "9", "twenty": "2",
        "thirty": "3", "forty": "4", "fifty": "5", "sixty": "6", "seventy": "7", "eighty": "8", "ninety": "9",
    ]
}
