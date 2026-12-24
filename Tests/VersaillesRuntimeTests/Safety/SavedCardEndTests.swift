import Testing
import VersaillesCore

/// Sites write the end of a saved card in many ways. One that is not known makes the last button of a payment look like the
/// way to a page of plans.
@Suite("The end of a saved card, however it is written")
struct SavedCardEndTests {
    @Test(arguments: [
        "Visa ....4242", "Visa … 4242", "Mastercard xxxx 4242", "XXXX-XXXX-XXXX-4242", "Visa •••• 4242", "Visa ...4242", "Visa …4242", "Cartão xx4242", "XXXX XXXX XXXX 4242",
        "****-****-****-4242", "•••• •••• •••• 4242",
    ])
    func tellsOfAPayment(_ text: String) {
        #expect(SubscriptionButton.tellsOfAPayment(text))
    }

    @Test(arguments: [
        "Fundado em 2026", "Sala 4242", "R$ 29 por mês", "Mais de 1000 pessoas usam", "Aulas novas. 2026 vem aí", "De 10 h às 18 h... todo dia", "Mais de… 10000 pessoas", "Mais de ... 1.234 aulas", "Maxx 2026", "Modelo X 2026", "1,5x mais rápido",
    ])
    func anotherNumberDoesNot(_ text: String) {
        #expect(!SubscriptionButton.tellsOfAPayment(text))
    }

    @Test(arguments: [("Pix", true), ("Cartão de crédito", true), ("Pay with card", true), ("PayPal", true), ("Aceitamos Pix, boleto e cartão", false), ("Escolher outro plano", false)])
    func aWayToPayByItself(_ text: String, _ isOne: Bool) { #expect(SubscriptionButton.isOnlyAWayToPay(text) == isOne) }
}
