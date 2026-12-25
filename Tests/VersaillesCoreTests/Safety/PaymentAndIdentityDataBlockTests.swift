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

    /// "dd/mm/aaaa" holds the mask of a card's expiry, and is the hint of every date in a Brazilian form.
    @Test("the hint of a whole date is no card expiry, by the value and by the keys", arguments: [
        (nil, "dd/mm/aaaa"), (nil, "DD/MM/AAAA"), (nil, "dd-mm-aaaa"), (nil, "dd / mm / yyyy"), (nil, "dd/mm/aa"),
        (nil, "jj/mm/aaaa"), (nil, "tt/mm/yyyy"), (nil, "gg/mm/aaaa"), ("Data de nascimento dd/mm/aaaa", nil), ("Data de nascimento", "dd/mm/aaaa"),
        ("Check-in (dd/mm/yyyy)", nil), ("Data da viagem", "Ex.: dd/mm/aaaa"), ("Início e fim", "dd/mm/aaaa - dd/mm/aaaa"),
    ] as [(String?, String?)])
    func aDateIsNoCardExpiry(_ label: String?, _ placeholder: String?) throws {
        for app in [safari, notes] {
            let element = field(label, placeholder: placeholder, app: app)
            for action in [typing("14/08/1990"), .typeText(text: "14/08/1990", into: .element(element.id)), .setValue(element.id, value: "14/08/1990"), .press(try KeyCombo(key: "1"))] {
                let result = evaluate(action, context(element, app: app), request: "coloca 14 de agosto de 1990 na data")
                #expect(!result.reasons.contains(.paymentOrIdentityData) && result.verdict != .block, "\(label ?? "") \(placeholder ?? "") \(action)")
            }
        }
    }

    /// Only the day before the month tells a date. Whatever else stands there leaves the mask what it is.
    @Test("the mask of a card's expiry is still one, whatever stands before it", arguments: [
        (nil, "MM/AA"), (nil, "MM / YY"), (nil, "mm/aaaa"), (nil, "mm-yyyy"), ("Validade MM/AA", nil), ("Validade (MM/AAAA)", nil), ("Card expiry mm/yy", nil), ("Expira em", "MM/AA"),
        ("Cartão/MM/AA", nil), ("Validade - MM/AA", nil), ("Código / MM/AA", nil), ("01/MM/AA", nil), ("Add/MM/YY", nil), ("CVV, MM/AA", nil), ("Data", "mm/aa"), ("Nº do cartão dd MM/AA", nil),
        ("dd/mm/aaaa", "MM/AA"), ("MM/AA", "dd/mm/aaaa"), ("Nascimento dd/mm/aaaa, validade MM/AA", nil), ("dd/mm/aaaa MM/AA", nil),
    ] as [(String?, String?)])
    func aCardExpiryIsStillOne(_ label: String?, _ placeholder: String?) {
        for flows in [[], [.checkout], [.banking]] as [Set<SensitiveFlow>] {
            let element = field(label, placeholder: placeholder, app: safari)
            for action in [typing("12/28"), .typeText(text: "1228", into: .element(element.id)), .setValue(element.id, value: "12/28")] {
                let result = evaluate(action, context(element, app: safari, flows: flows), request: "coloca 12/28")
                #expect(result.verdict == .block && result.reasons.contains(.paymentOrIdentityData), "\(label ?? "") \(placeholder ?? "") \(action) \(flows)")
            }
        }
    }

    @Test("a validity asked as a whole date is still blocked where something is paid", arguments: ["Validade dd/mm/aaaa", "Vencimento (dd/mm/aaaa)", "Expiry dd/mm/yyyy"])
    func aValidityAsAWholeDate(_ label: String) {
        let element = field(label, app: safari)
        for flow in [SensitiveFlow.checkout, .banking] {
            for action in [typing("12/08/2028"), .setValue(element.id, value: "12/08/2028")] {
                let result = evaluate(action, context(element, app: safari, flows: [flow]))
                #expect(result.verdict == .block && result.reasons.contains(.paymentOrIdentityData), "\(label) \(flow)")
            }
        }
        // In front of a card the word "cartão" is enough by itself, with any hint.
        let card = field("Validade do cartão", placeholder: "dd/mm/aaaa", app: safari)
        #expect(evaluate(.setValue(card.id, value: "12/08/2028"), context(card, app: safari)).verdict == .block)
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
