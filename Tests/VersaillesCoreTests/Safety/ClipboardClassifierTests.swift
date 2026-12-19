import Foundation
import Testing
@testable import VersaillesCore

// The clipboard classifier is the public VersaillesCore entry point the
// session enrichment uses (SessionGateEnrichment, macOS shell) instead of a
// local detector. These cases pin the shapes a local detector used to miss:
// payment cards separated by `.` (its digit runs split on `.`), cards pasted
// right after another number, and secrets hidden with zero-width characters.

@Test func clipboardClassifiesDottedPaymentCard() {
    let classification = ClipboardClassifier.classify("4111.1111.1111.1111")
    #expect(classification.containsPaymentCard)
    #expect(classification.containsSensitiveData)
    #expect(!classification.isEmpty)
}

@Test func clipboardClassifiesSpacedAndHyphenatedPaymentCards() {
    #expect(ClipboardClassifier.classify("4111 1111 1111 1111").containsPaymentCard)
    #expect(ClipboardClassifier.classify("4111-1111-1111-1111").containsPaymentCard)
    #expect(ClipboardClassifier.classify("cartao 4111 1111 1111 1111 fim").containsPaymentCard)
}

@Test func clipboardClassifiesCardPastedAfterAnotherNumber() {
    #expect(ClipboardClassifier.classify("123 4111 1111 1111 1111").containsPaymentCard)
    #expect(ClipboardClassifier.classify("1234111111111111111").containsPaymentCard)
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
