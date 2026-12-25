import Foundation

/// Payment-card data and identity documents, which the agent never types or pastes (CNPJ,
/// IBAN, RG and passport added after review item N5).
///
/// Product decision (20/12/2026): card number, security code (CVV/CVC), card expiry and CPF stay blocked
/// forever, with no setting to release them, even when the person dictated the value. Filling them safely is
/// future work. This is the single recognizer for those shapes; `AbsoluteBlockDetector` turns a match into
/// `.paymentOrIdentityData`.
///
/// Two independent signals, either one blocks:
/// - **the value**: a Luhn-valid card number, a CPF with valid check digits, a security code or an expiry
///   written next to its own word ("CVV 123", "validade 12/27");
/// - **the field**: typing digits or pasting into a field whose label names a card number, a security code,
///   a card expiry or a CPF, whatever the value (a partial or mistyped number still goes there).
public enum PaymentAndIdentityData {
    // MARK: Values

    /// True when the text carries a card number, a CPF, a labelled security code or a labelled card expiry.
    public static func containsBlockedValue(_ text: String) -> Bool {
        for candidate in candidates(text) {
            if containsCardNumber(candidate) || containsCPF(candidate)
                || containsLabelledSecurityCode(candidate) || containsLabelledExpiry(candidate)
                || containsCNPJ(candidate) || containsIBAN(candidate) || containsRG(candidate)
                || containsLabelledPassport(candidate) {
                return true
            }
        }
        return false
    }

    /// A 12–19 digit run (spaces, dots or dashes allowed between digits) that passes Luhn.
    public static func containsCardNumber(_ text: String) -> Bool {
        !SecretPatternMatcher.paymentCardMatches(in: text).isEmpty
    }

    /// A CPF, formatted (`123.456.789-09`) or not (`12345678909`), whose two check digits are right.
    /// Eleven equal digits (`111.111.111-11`) pass the arithmetic but are not issued, so they do not count.
    public static func containsCPF(_ text: String) -> Bool {
        guard let regex = cpfRegex else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).contains { match in
            guard let swiftRange = Range(match.range, in: text) else { return false }
            return isValidCPF(String(text[swiftRange]).filter(\.isNumber))
        }
    }

    static func isValidCPF(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == 11, Set(values).count > 1 else { return false }
        func checkDigit(_ prefix: ArraySlice<Int>) -> Int {
            let weightStart = prefix.count + 1
            let sum = prefix.enumerated().reduce(0) { $0 + $1.element * (weightStart - $1.offset) }
            let rest = (sum * 10) % 11
            return rest == 10 ? 0 : rest
        }
        return checkDigit(values[0..<9]) == values[9] && checkDigit(values[0..<10]) == values[10]
    }

    // MARK: Review item N5: CNPJ, IBAN, RG and passport

    /// A CNPJ whose two check digits are right: numeric (`11.222.333/0001-81`, `11222333000181`, also as a Pix
    /// key) or, since July 2026, alphanumeric (`12.ABC.345/01DE-35`, which must be written with its
    /// punctuation to count, so a random 14-character code does not). Fourteen equal digits do not count.
    public static func containsCNPJ(_ text: String) -> Bool {
        let upper = text.uppercased()
        let range = NSRange(upper.startIndex..<upper.endIndex, in: upper)
        for regex in [cnpjNumericRegex, cnpjAlphanumericRegex].compactMap({ $0 }) {
            for match in regex.matches(in: upper, range: range) {
                guard let swiftRange = Range(match.range, in: upper) else { continue }
                let compact = upper[swiftRange].filter { $0.isLetter || $0.isNumber }
                if isValidCNPJ(String(compact)) { return true }
            }
        }
        return false
    }

    static func isValidCNPJ(_ compact: String) -> Bool {
        let characters = Array(compact)
        guard characters.count == 14, characters[12].isNumber, characters[13].isNumber else { return false }
        // Receita Federal: each character is worth its ASCII code minus 48 (digits 0–9, letters 17–42).
        let values = characters.compactMap { character -> Int? in
            guard let ascii = character.asciiValue, character.isNumber || character.isUppercase else { return nil }
            return Int(ascii) - 48
        }
        guard values.count == 14, Set(values).count > 1 else { return false }
        func checkDigit(_ prefix: ArraySlice<Int>) -> Int {
            var weight = 2
            var sum = 0
            for value in prefix.reversed() {
                sum += value * weight
                weight = weight == 9 ? 2 : weight + 1
            }
            let rest = sum % 11
            return rest < 2 ? 0 : 11 - rest
        }
        return checkDigit(values[0..<12]) == values[12] && checkDigit(values[0..<13]) == values[13]
    }

    /// An IBAN (two letters, two check digits, 11 to 30 letters or digits, spaces allowed) that passes the
    /// ISO 13616 mod-97 check.
    public static func containsIBAN(_ text: String) -> Bool {
        guard let regex = ibanRegex else { return false }
        let upper = text.uppercased()
        let range = NSRange(upper.startIndex..<upper.endIndex, in: upper)
        return regex.matches(in: upper, range: range).contains { match in
            guard let swiftRange = Range(match.range, in: upper) else { return false }
            // The match can run into the next word ("…3000 PARA"); the country fixes the length.
            let compact = Array(upper[swiftRange].filter { $0.isLetter || $0.isNumber })
            guard let length = ibanLengths[String(compact.prefix(2))], compact.count >= length else { return false }
            return isValidIBAN(String(compact.prefix(length)))
        }
    }

    /// IBAN length per country (ISO 13616 registry), for the countries a person here is likely to type.
    static let ibanLengths: [String: Int] = [
        "AD": 24, "AE": 23, "AT": 20, "BE": 16, "BG": 22, "BR": 29, "CH": 21, "CY": 28, "CZ": 24, "DE": 22,
        "DK": 18, "EE": 20, "ES": 24, "FI": 18, "FR": 27, "GB": 22, "GR": 27, "HR": 21, "HU": 28, "IE": 22,
        "IL": 23, "IS": 26, "IT": 27, "LI": 21, "LT": 20, "LU": 20, "LV": 21, "MC": 27, "MT": 31, "NL": 18,
        "NO": 15, "PL": 28, "PT": 25, "RO": 24, "SA": 24, "SE": 24, "SI": 19, "SK": 24, "SM": 27, "TR": 26,
        "UA": 29,
    ]

    static func isValidIBAN<S: StringProtocol>(_ compact: S) -> Bool {
        let characters = Array(compact)
        guard (15...34).contains(characters.count) else { return false }
        let rearranged = characters.dropFirst(4) + characters.prefix(4)
        var remainder = 0
        for character in rearranged {
            guard let ascii = character.asciiValue else { return false }
            let value: Int
            if character.isNumber {
                value = Int(ascii) - 48
                remainder = (remainder * 10 + value) % 97
            } else if character.isUppercase {
                value = Int(ascii) - 55
                remainder = (remainder * 100 + value) % 97
            } else {
                return false
            }
        }
        return remainder == 1
    }

    /// An RG written the way the document prints it (`12.345.678-9`, `1.234.567-X`), or digits next to the
    /// word ("RG 123456789", "identidade nº 12345678").
    public static func containsRG(_ text: String) -> Bool {
        if SecretPatternMatcher.containsMatch(regex: rgFormattedRegex, in: text) { return true }
        return SecretPatternMatcher.containsMatch(regex: rgLabelledRegex, in: folded(text))
    }

    /// A passport number next to its word: "passaporte FX123456", "passport no. 123456789".
    public static func containsLabelledPassport(_ text: String) -> Bool {
        SecretPatternMatcher.containsMatch(regex: passportRegex, in: folded(text))
    }

    /// "CVV 123", "código de segurança: 1234", "security code 123".
    static func containsLabelledSecurityCode(_ text: String) -> Bool {
        SecretPatternMatcher.containsMatch(regex: securityCodeRegex, in: folded(text))
    }

    /// "validade 12/27", "vencimento do cartão 03/2029", "exp 1/28", "valid thru 12-27".
    static func containsLabelledExpiry(_ text: String) -> Bool {
        SecretPatternMatcher.containsMatch(regex: expiryRegex, in: folded(text))
    }

    // MARK: Fields

    /// True when the element's own label (title, label, placeholder, help; never its value) names a card
    /// number, a security code, a card expiry or a CPF. Bare "validade"/"expiry" count only inside a
    /// checkout or banking flow, because outside it they also label documents and products.
    public static func isBlockedField(_ element: ScreenElement?, flows: Set<SensitiveFlow>) -> Bool {
        guard let element else { return false }
        let label = SafetyTextAnalysis.normalized(
            [element.title, element.label, element.placeholder, element.help].compactMap { $0 }.joined(separator: " "))
        guard !label.isEmpty else { return false }
        if SafetyTextAnalysis.containsAnyTerm(label, fieldTerms) { return true }
        if SecretPatternMatcher.containsMatch(regex: monthYearMaskRegex, in: label) { return true }
        return !flows.isDisjoint(with: [.checkout, .banking])
            && SafetyTextAnalysis.containsAnyTerm(label, paymentFlowOnlyFieldTerms)
    }

    static let fieldTerms: [String] = [
        // Card number.
        "numero do cartao", "numero de cartao", "card number", "credit card", "debit card", "cartao de credito",
        "cartao de debito", "cc number", "cardnumber", "numero do cartao de credito",
        // Security code.
        "cvv", "cvv2", "cvc", "cvc2", "csc", "codigo de seguranca", "security code", "card verification",
        // Expiry.
        "validade do cartao", "vencimento do cartao", "card expiry", "card expiration", "expiry date",
        "expiration date", "exp date", "data de expiracao", "valid thru",
        // CPF.
        "cpf",
        // CNPJ, bank account (IBAN), RG and passport.
        "cnpj", "iban", "rg", "registro geral", "carteira de identidade", "numero da identidade",
        "numero do rg", "passaporte", "passport", "passport number", "numero do passaporte",
    ]

    static let paymentFlowOnlyFieldTerms: [String] = [
        "validade", "vencimento", "expiry", "expiration", "expira", "data de validade",
    ]

    // MARK: Helpers

    /// The text as given, plus its evasion-normalized form when that differs (zero-width characters,
    /// full-width digits, lookalikes), the same as the secret detector does.
    private static func candidates(_ text: String) -> [String] {
        let normalized = SafetyTextAnalysis.normalized(text)
        return normalized == text ? [text] : [text, normalized]
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static let cpfRegex = try? NSRegularExpression(
        pattern: #"(?<![\d.\-])\d{3}[. ]?\d{3}[. ]?\d{3}[-. ]?\d{2}(?![\d\-])"#
    )
    private static let cnpjNumericRegex = try? NSRegularExpression(
        pattern: #"(?<![\d./\-])\d{2}\.?\d{3}\.?\d{3}/?\d{4}-?\d{2}(?![\d\-])"#
    )
    /// Alphanumeric CNPJ, only with its punctuation (a bare run of 14 letters and digits is too common).
    private static let cnpjAlphanumericRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9./\-])[A-Z0-9]{2}\.[A-Z0-9]{3}\.[A-Z0-9]{3}/[A-Z0-9]{4}-\d{2}(?![A-Z0-9\-])"#
    )
    private static let ibanRegex = try? NSRegularExpression(
        pattern: #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]){11,30}\b"#
    )
    private static let rgFormattedRegex = try? NSRegularExpression(
        pattern: #"(?<![\d.\-])\d{1,2}\.\d{3}\.\d{3}-[\dXx](?![\d\-])"#
    )
    private static let rgLabelledRegex = try? NSRegularExpression(
        pattern: #"\b(?:rg|registro geral|(?:carteira|cedula) de identidade|identidade\s*(?:n|no|nº|n°|numero))\b[^0-9\n]{0,8}\d[\d.\- ]{5,12}[\dx]\b"#
    )
    private static let passportRegex = try? NSRegularExpression(
        pattern: #"\b(?:passaporte|passport|pasaporte|passeport|reisepass)\b[^a-z0-9\n]{0,4}(?:(?:n|no|nº|n°|num|numero|number)\b[^a-z0-9\n]{0,3})?[a-z]{0,2}\d{6,9}\b"#
    )
    private static let securityCodeRegex = try? NSRegularExpression(
        pattern: #"\b(?:cvv2?|cvc2?|csc|cid|codigo de seguranca|codigo verificador|security code|card verification(?: code| value)?)\b[^0-9\n]{0,12}\d{3,4}(?!\d)"#
    )
    private static let expiryRegex = try? NSRegularExpression(
        pattern: #"\b(?:validade|valido ate|vencimento|venc|expira\w*|expiry|expiration|exp|valid thru|good thru)\b[^0-9\n]{0,20}(?:0?[1-9]|1[0-2])\s?[/\-.]\s?(?:\d{2}|20\d{2})(?![\d/])"#
    )
    /// "MM/AA", "MM / YY", "mm/aaaa" as a placeholder or label. Right after the day ("dd/mm/aaaa", "jj/mm/aaaa", "tt-mm-yyyy") the same letters end a
    /// whole date, the hint of any date in a form. Nothing else before them changes what they are.
    private static let monthYearMaskRegex = try? NSRegularExpression(
        pattern: #"(?<!\b(?:dd|jj|tt|gg)\s?[/\-]\s?)\bmm\s?[/\-]\s?(?:aa|yy|aaaa|yyyy)\b"#
    )
}
