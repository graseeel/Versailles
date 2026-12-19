import Foundation
import Testing
@testable import VersaillesCore

// The clipboard classifier is the public VersaillesCore entry point the
// session enrichment uses (SessionGateEnrichment, macOS shell) instead of a
// local detector.
//
// Payment-card rule (Vauban, Luhn false-positive fix, third round):
// the old detection is the base — join the digits ignoring separators
// and invisible characters and look for a window of 13–19 digits
// passing Luhn — with only two exclusions on top: (1) digits glued to
// a letter or underscore (inside an alphanumeric identifier; a hyphen
// or dot glued to a letter also joins it to that token), and (2) a
// slice of a contiguous digit run (windows start and end only at
// digit-group boundaries, so a contiguous run longer than 19 digits
// never contributes its tail). Separators may be mixed freely
// (space, dot, hyphen, tab, newline, Unicode spaces) and the grouping
// may be irregular, including digit by digit: those are trivial
// disguises. Invisible characters, tabs and line breaks inside the
// number count as separators, never as something that deletes or
// merges. Neighbouring digit groups do not disqualify the card
// between them: `123 4111 …` and `4111.1111.…` stay marked. There is
// no issuer-prefix filter (Elo, Hipercard, …); on doubt the
// classifier asks for confirmation. Twelve digits stay below the
// floor, and shapes neither version caught (double hyphen, slash,
// comma separators) stay unmarked.

private let cardPositives: [String] = [
    "4111 1111 1111 1111",
    "4111-1111-1111-1111",
    "4111111111111111",
    "cartao 4111 1111 1111 1111 fim",
    "meu cartão é 5555 5555 5555 4444, vence 12/29",
    "(4111 1111 1111 1111)",
    "378282246310005", // Amex, 15 digits
    "3782 822463 10005", // Amex grouping 4-6-5
    "3782-822463-10005",
    "30569309025904", // Diners Club, 14 digits
    "3056 930902 5904", // Diners grouping 4-6-4
    "4222222222222", // Visa, 13 digits
    "6011111111111117", // Discover, 16 digits
    "4111.1111.1111.1111", // dot separators (evasion shape)
    "123 4111 1111 1111 1111", // card after another digit group (evasion shape)
    "4111 1111 1111 1111 123", // card before another digit group
    "5041756718458232", // Elo, 5041…
    "5067111111111112", // Elo, 5067…
    "5041 7567 1845 8232", // Elo, grouped
    "6062823333333331", // Hipercard, 606282…
    "3841444444444449", // Hipercard, 3841…
    // Mixed separators (old detection caught these; do not regress).
    "4111-1111 1111 1111",
    "4111 1111.1111.1111",
    "4111.1111-1111-1111",
    "4111-1111.1111 1111",
    "{\"c\":\"4111-1111 1111 1111\"}",
    // Irregular grouping, including digit by digit (same 16 digits).
    "41111 1111 1111 111",
    "411 111 111 111 1111",
    "41 11 11 11 11 11 11 11",
    "4 1 1 1 1 1 1 1 1 1 1 1 1 1 1 1",
    "4-1-1-1-1-1-1-1-1-1-1-1-1-1-1-1",
    "41111111 11111111",
    "3782 82246 310005", // Amex digits, 4-5-6 grouping
    "3056 9309 025904", // Diners digits, 4-4-6 grouping
    // Invisible characters, tabs and line breaks inside the number
    // are separators, never something that deletes or merges groups.
    "4111\u{200B}1111 1111 1111",
    "4111\u{200D}1111 1111 1111",
    "4111\u{2060}1111 1111 1111",
    "4111\u{FEFF}1111 1111 1111",
    "4111\u{00AD}1111 1111 1111",
    "4111\u{200B}1111-1111-1111",
    "4111 1111\n11111111",
    "4111\t1111 1111\t1111",
    "4111 1111\t1111 1111",
    "4111-1111\n1111-1111",
    "4111-1111\t1111-1111",
    "4111\n1111\n1111\n1111",
    "4111\t1111\t1111\t1111",
]

private let cardNegatives: [String] = [
    // Suffix of a number longer than any card, contiguous form.
    "99994111111111111111", // 20 digits; last 16 are a valid Visa number
    "1234111111111111111", // 19 digits; last 16 are a valid Visa number
    // Long contiguous order / tracking identifiers ending in a
    // Luhn-valid slice: a window never starts inside a contiguous run.
    "1234567890123454111111111111111",
    "rastreio 1234567890123454111111111111111 entregue",
    // A date-time glued contiguously to a card-shaped suffix (30 digits).
    "202412191200004111111111111111",
    // Sequences inside alphanumeric tokens (letter/digit/underscore glued).
    "PEDIDO4111111111111111",
    "4111111111111111BR",
    "BR4111111111111111X999",
    "id_4111111111111111",
    "pedido-4111-1111-1111-1111",
    // Standalone 16-digit Visa-shaped number that fails Luhn.
    "4111111111111112",
    // Slices of a contiguous run of 13–19 digits: only the whole run
    // counts, and these fail Luhn as a whole (interior slices pass).
    "14111111111111111", // 17 digits; last 16 are a valid Visa number
    "41111111111111112", // 17 digits; first 16 are a valid Visa number
    // 12 digits: below the 13-digit floor, even though Luhn passes.
    "400000000002",
    "4000 0000 0002",
    // Shapes neither the old nor the new detection catches (residual).
    "4111--1111--1111--1111",
    "4111..1111..1111..1111",
    "4111 - 1111 - 1111 - 1111",
    "4111/1111/1111/1111",
    "4111,1111,1111,1111",
]

@Test func clipboardClassifiesStandalonePaymentCards() {
    for sample in cardPositives {
        #expect(
            ClipboardClassifier.classify(sample).containsPaymentCard,
            "expected payment card: \(sample)"
        )
    }
}

@Test func clipboardIgnoresLuhnSuffixesOfLongerIdentifiers() {
    for sample in cardNegatives {
        #expect(
            !ClipboardClassifier.classify(sample).containsPaymentCard,
            "unexpected payment card: \(sample)"
        )
    }
}

@Test func clipboardClassifiesDottedPaymentCardAndRedactorHidesIt() {
    // Dot-grouped digits are an evasion shape: the classifier marks them
    // and the conservative PrivacyRedactor hides them (see notes).
    #expect(ClipboardClassifier.classify("4111.1111.1111.1111").containsPaymentCard)
    let redacted = PrivacyRedactor().redactText("4111.1111.1111.1111")
    #expect(redacted.report.categories.contains(.paymentCard))
}

@Test func clipboardClassifiesSecretHiddenWithZeroWidth() {
    let classification = ClipboardClassifier.classify("sk\u{200B}-ant-0123456789abcdef")
    #expect(classification.containsSecret)
    #expect(classification.containsSensitiveData)
}

@Test func clipboardClassifiesPlainSecretShapes() {
    #expect(ClipboardClassifier.classify("api_key=sk-ant-0123456789abcdef").containsSecret)
    #expect(!ClipboardClassifier.classify("nota curta sobre a reunião de hoje").containsSecret)
}

@Test func clipboardLeavesOrdinaryAmountsAndTextAlone() {
    let amount = ClipboardClassifier.classify("pedido 123.45 reais")
    #expect(!amount.containsPaymentCard)
    #expect(!amount.containsSensitiveData)

    let plain = ClipboardClassifier.classify("nota curta")
    #expect(!plain.isEmpty)
    #expect(plain.textLength == "nota curta".count)
    #expect(!plain.containsSecret)
    #expect(!plain.containsPaymentCard)
}

@Test func clipboardClassifiesEmptyText() {
    #expect(ClipboardClassifier.classify("").isEmpty)
    #expect(ClipboardClassifier.classify("  \n\t ").isEmpty)
    #expect(ClipboardClassifier.classify("").textLength == 0)
}
