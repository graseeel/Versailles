import Foundation
import Testing
@testable import VersaillesCore

/// Card number, security code, card expiry and CPF are an absolute block, even when the
/// person dictated them, with every confirmation category off. Both ways: what must block, and what must not.
@Suite("PaymentAndIdentityData block")
struct PaymentAndIdentityDataBlockTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 701)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 702)

    private func field(_ label: String? = nil, placeholder: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "eF"), role: .textField, rawRole: "AXTextField", title: nil, label: label,
                      placeholder: placeholder, frame: Rect(x: 0, y: 0, width: 200, height: 30), isEnabled: true,
                      isFocused: true, actions: [], app: app)
    }

    private func context(_ element: ScreenElement?, app: AppRef, flows: Set<SensitiveFlow> = [],
                         clipboard: ClipboardAssessment? = nil) -> SafetyContext {
        SafetyContext(target: TargetContext(app: app, element: element, sensitiveFlows: flows), clipboard: clipboard,
                      now: now)
    }

    private func evaluate(_ action: Action, _ context: SafetyContext, origin: ActionOrigin = .user,
                          request: String? = nil) -> SafetyEvaluation {
        gate.evaluate(step: ActionStep(id: UUID(), action: action, origin: origin), context: context, taint: .clean,
                      asksBefore: [], requestText: request)
    }

    private func typing(_ text: String) -> Action { .typeText(text: text, into: nil) }

    // MARK: Values, in any field, in any app

    @Test(arguments: [
        "4111111111111111", "4111 1111 1111 1111", "4111-1111-1111-1111", "5555.5555.5555.4444",
        "meu cartão é 4111 1111 1111 1111", "4111\u{200B}1111\u{200B}1111\u{200B}1111",
        "\u{FF14}\u{FF11}\u{FF11}\u{FF11}111111111111",
        "123.456.789-09", "12345678909", "CPF: 529.982.247-25",
        "CVV 123", "cvc: 4321", "código de segurança 123", "security code 987",
        "validade 12/28", "vencimento do cartão 03/2029", "exp 1/28", "valid thru 12-27",
    ])
    func blockedValues(_ text: String) {
        for (element, app) in [(field("Observações", app: notes), notes), (field("Mensagem", app: safari), safari)] {
            let result = evaluate(typing(text), context(element, app: app), request: "digita \(text)")
            #expect(result.verdict == .block, "\(text) in \(app.name)")
            #expect(result.reasons.contains(.paymentOrIdentityData))
            let set = evaluate(.setValue(element.id, value: text), context(element, app: app))
            #expect(set.verdict == .block, "setValue \(text)")
        }
    }

    @Test(arguments: [
        "4111111111111112",          // fails Luhn
        "12345678901",               // eleven digits, wrong CPF check digits
        "111.111.111-11",            // equal digits are not issued
        "(11) 98765-4321",           // phone
        "pedido 123456",
        "reunião 12/28 às 10h",      // a date without an expiry word
        "o código é 123",            // "código" alone is not a security code
        "meu CPF fica com você",     // the word, no number
        "validade da CNH",           // the word, no date
    ])
    func valuesThatDoNotBlock(_ text: String) {
        let result = evaluate(typing(text), context(field("Observações", app: notes), app: notes))
        #expect(result.verdict != .block, "\(text): \(result.reasons)")
        #expect(!result.reasons.contains(.paymentOrIdentityData))
    }

    // MARK: Fields: digits into them block, whatever the value

    static let blockedFields: [(String?, String?)] = [
        ("Número do cartão", nil), ("Card number", nil), (nil, "1234 5678 9012 3456 (card number)"),
        ("CPF", nil), ("CPF/CNPJ", nil), (nil, "MM/AA"), ("Expiry date", nil), ("Validade do cartão", nil),
        ("CVV", nil), ("Código de segurança", nil),
    ]

    @Test(arguments: blockedFields)
    func digitsIntoACardOrCPFFieldBlock(_ label: String?, _ placeholder: String?) {
        let element = field(label, placeholder: placeholder, app: safari)
        let partial = evaluate(typing("4111"), context(element, app: safari))
        #expect(partial.verdict == .block, "\(label ?? placeholder ?? "")")
        #expect(partial.reasons.contains(.paymentOrIdentityData))
        let key = evaluate(.press(try! KeyCombo(key: "4")), context(element, app: safari))
        #expect(key.verdict == .block)
        // A name on the card has no digit: still typed, as any text in a checkout.
        let name = evaluate(typing("Ana Souza"), context(element, app: safari))
        #expect(!name.reasons.contains(.paymentOrIdentityData))
    }

    @Test func bareValidityLabelsCountOnlyInAPaymentFlow() {
        let validity = field("Validade", app: safari)
        #expect(evaluate(typing("12/28"), context(validity, app: safari, flows: [.checkout])).verdict == .block)
        #expect(evaluate(typing("12/28"), context(validity, app: safari, flows: [.banking])).verdict == .block)
        // A document or product validity outside a payment flow is a plain date.
        #expect(!evaluate(typing("12/28"), context(validity, app: safari)).reasons.contains(.paymentOrIdentityData))
    }

    // MARK: Paste

    @Test func pastingCardOrCPFBlocks() throws {
        let note = field("Observações", app: notes)
        let carded = ClipboardAssessment(isEmpty: false, textLength: 19, containsSensitiveData: true,
                                         containsPaymentOrIdentityData: true)
        let paste = Action.press(try KeyCombo(key: "v", modifiers: [.command]))
        let result = evaluate(paste, context(note, app: notes, clipboard: carded))
        #expect(result.verdict == .block)
        #expect(result.reasons.contains(.paymentOrIdentityData))
        // Into a card field nothing is pasted, even an unreadable or plain clipboard.
        let cardField = field("Número do cartão", app: safari)
        #expect(evaluate(paste, context(cardField, app: safari)).verdict == .block)
        #expect(evaluate(paste, context(cardField, app: safari,
                                        clipboard: ClipboardAssessment(isEmpty: false, textLength: 5))).verdict == .block)
        // A plain clipboard into a plain note is still a plain paste.
        let plain = evaluate(paste, context(note, app: notes, clipboard: ClipboardAssessment(isEmpty: false, textLength: 5)))
        #expect(!plain.reasons.contains(.paymentOrIdentityData))
    }

    // MARK: Nothing releases it

    @Test func noOriginNoPreferenceNoDictationReleasesIt() {
        let element = field("Observações", app: safari)
        for origin in [ActionOrigin.user, .fastPath, .planner, .untrusted] {
            let result = gate.evaluate(
                step: ActionStep(id: UUID(), action: typing("4111 1111 1111 1111"), origin: origin),
                context: context(element, app: safari), taint: .clean, applicationNameFromUserRequest: true,
                asksBefore: [], requestText: "digita meu cartão 4111 1111 1111 1111")
            #expect(result.verdict == .block, "\(origin)")
            #expect(!result.voiceConfirmationAllowed)
            #expect(!result.sessionRememberAllowed)
        }
        // Without preferences (the documented vectors' path) too.
        let legacy = gate.evaluate(step: ActionStep(id: UUID(), action: typing("123.456.789-09"), origin: .user),
                                   context: context(element, app: safari), taint: .clean)
        #expect(legacy.verdict == .block)
    }

    // MARK: What the person hears

    @Test func theSpokenMessageSaysItSimply() {
        let step = ActionStep(id: UUID(), action: typing("4111 1111 1111 1111"), origin: .user)
        let result = gate.evaluate(step: step, context: context(field("CVV", app: safari), app: safari), taint: .clean)
        let message = SafetyBlockMessage.message(for: result, step: step)
        #expect(message == SafetyBlockMessage.paymentOrIdentityDataRefusal)
        #expect(message.contains(localizedText("cartão", "card")) && message.contains("CPF")
            && message.contains(localizedText("por segurança", "For your security")))
        #expect(!message.contains(localizedText("senha", "password")))
    }

    // MARK: Recognizer

    @Test func cpfCheckDigits() {
        #expect(PaymentAndIdentityData.isValidCPF("52998224725"))
        #expect(PaymentAndIdentityData.isValidCPF("12345678909"))
        #expect(!PaymentAndIdentityData.isValidCPF("52998224724"))
        #expect(!PaymentAndIdentityData.isValidCPF("00000000000"))
        #expect(!PaymentAndIdentityData.containsCPF("1234567890912"))   // longer run: not a CPF
    }
}
