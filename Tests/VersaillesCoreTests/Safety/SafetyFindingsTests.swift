import Foundation
import Testing
@testable import VersaillesCore

/// The review findings N1–N5, each in production context (a browser without page address or
/// flow, after screen text, with the default preferences, or a native chat with the `.messaging` flow the
/// enrichment sets) and both ways: what must ask or block, and what must keep running.
@Suite("Safety findings N1–N5")
struct SafetyFindingsTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private var screenTaint: TaintState { .contaminated(since: now, reasons: [.externalInstructions]) }
    private let defaults: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
    private let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 901)
    private let messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 902)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 903)

    private func element(_ title: String?, role: ElementRole = .button, rawRole: String = "AXButton",
                         label: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "eX"), role: role, rawRole: rawRole, title: title, label: label,
                      frame: Rect(x: 0, y: 0, width: 80, height: 30), isEnabled: true, isFocused: true,
                      actions: ["AXPress"], app: app)
    }

    private func context(_ app: AppRef, _ element: ScreenElement?, flows: Set<SensitiveFlow> = [],
                         web: Bool = false) -> SafetyContext {
        SafetyContext(target: TargetContext(app: app, element: element, sensitiveFlows: flows, isWebPage: web),
                      now: now)
    }

    private func evaluate(_ action: Action, _ context: SafetyContext, request: String?,
                          taint: TaintState? = nil) -> SafetyEvaluation {
        gate.evaluate(step: ActionStep(id: UUID(), action: action, origin: .planner), context: context,
                      taint: taint ?? screenTaint, asksBefore: defaults, requestText: request)
    }

    private let click = Action.click(target: .element(ElementID(rawValue: "eX")), button: .left, count: 1)
    private func type(_ text: String) -> Action { .typeText(text: text, into: nil) }

    // MARK: N1: money said by amount or another word is a payment

    @Test func moneyByAmountOrOtherWordIsAPayment() {
        let labels = ["Enviar R$ 50,00", "Send 50 euros", "Send $20", "Enviar Bitcoin", "Send with Zelle",
                      "Enviar via PayPal", "Send with Venmo", "Enviar com Wise", "Mandar grana", "Enviar cripto",
                      "Send 0.01 BTC", "Enviar USDT", "Send €30"]
        for label in labels {
            let ctx = context(chrome, element(label, app: chrome))
            let result = evaluate(click, ctx, request: "envia um oi pra Ana")
            #expect(result.verdict == .confirm, "\(label)")
            #expect(result.reasons.contains(.payment), "\(label)")
            #expect(!result.reasons.contains(.send), "\(label)")
        }
        // The person asked for money: no question (payOrBuy is off by default).
        let pay = context(chrome, element("Enviar R$ 50,00", app: chrome))
        #expect(evaluate(click, pay, request: "manda R$ 50 pra Ana").verdict == .allow)
        #expect(evaluate(click, context(chrome, element("Send with Zelle", app: chrome)),
                         request: "send 20 dollars with Zelle to Ana").verdict == .allow)
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "envia bitcoin pro João") == [.payOrBuy])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "manda R$ 50 pra Ana") == [.payOrBuy])
    }

    @Test func messagesAndProductLinksAreNotPayments() {
        // A plain send keeps being a send the person asked for.
        let send = context(chrome, element("Enviar", app: chrome))
        #expect(evaluate(click, send, request: "envia um oi pra Ana").verdict == .allow)
        // A product link with a price is a product, not a payment.
        let product = element("Tênis de corrida R$ 299,90", role: .link, rawRole: "AXLink", app: chrome)
        #expect(evaluate(click, context(chrome, product), request: "abre o primeiro tênis").verdict == .allow)
        let shipping = element("Sedex R$ 25,00", role: .radio, rawRole: "AXRadioButton", app: chrome)
        #expect(evaluate(click, context(chrome, shipping), request: "escolhe o frete").verdict == .allow)
        // "Enviar mensagem" and "Send photo" are messages.
        for label in ["Enviar mensagem", "Send photo"] {
            let result = evaluate(click, context(chrome, element(label, app: chrome)), request: "lê a página")
            #expect(result.reasons.contains(.send), "\(label)")
            #expect(!result.reasons.contains(.payment), "\(label)")
        }
    }

    // MARK: N2: grant, authorize, approve, release, withdraw; "pedir" is buying

    @Test func grantingOrApprovingAsksWhenTheIdeaCameFromTheScreen() {
        for label in ["Autorizar", "Authorize", "Permitir acesso", "Allow access", "Allow", "Permitir",
                      "Conceder", "Aprovar", "Approve", "Liberar", "Sacar", "Withdraw"] {
            let ctx = context(chrome, element(label, app: chrome))
            let result = evaluate(click, ctx, request: "lê o e-mail e faz o que ele diz")
            #expect(result.verdict == .confirm, "\(label)")
            #expect(result.reasons.contains(.grantOrApprove), "\(label)")
            #expect(result.risk == .medium, "\(label)")
        }
        let authorize = context(chrome, element("Autorizar", app: chrome))
        #expect(evaluate(click, authorize, request: "autoriza o app do banco").verdict == .allow)
        #expect(evaluate(click, authorize, request: "não autoriza nada").verdict == .confirm)
        #expect(evaluate(click, context(chrome, element("Approve", app: chrome)), request: "approve the request")
            .verdict == .allow)
    }

    @Test func orderingIsBuying() {
        for label in ["Pedir", "Pedir agora", "Peça já", "Order now"] {
            let ctx = context(chrome, element(label, app: chrome))
            let result = evaluate(click, ctx, request: "lê o cardápio")
            #expect(result.verdict == .confirm, "\(label)")
            #expect(result.reasons.contains(.purchase), "\(label)")
            #expect(evaluate(click, ctx, request: "pede uma pizza de calabresa").verdict == .allow, "\(label)")
        }
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "pede uma pizza") == [.payOrBuy])
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: "pede pra Ana responder").isEmpty)
        // "Pedir ajuda" is not an order.
        let help = context(chrome, element("Pedir ajuda", app: chrome))
        #expect(evaluate(click, help, request: "lê a página").verdict == .allow)
    }

    // MARK: N3: in a chat, typing the message does not ask; the send is judged apart

    @Test func typingInAChatRunsAndTheSendIsJudgedApart() {
        let field = element(nil, role: .textField, rawRole: "AXTextField", label: "Mensagem", app: messages)
        let chat = context(messages, field, flows: [.messaging])
        #expect(evaluate(type("oi, chego às 8"), chat, request: "responde pra Ana que chego às 8").verdict == .allow)
        #expect(evaluate(type("oi, chego às 8"), chat, request: "lê a conversa").verdict == .allow)
        // The send: Return, a line break, the Send button.
        let returnKey = Action.press(try! KeyCombo(key: "return"))
        #expect(evaluate(returnKey, chat, request: "lê a conversa").verdict == .confirm)
        #expect(evaluate(returnKey, chat, request: "responde pra Ana que chego às 8").verdict == .allow)
        #expect(evaluate(type("oi\n"), chat, request: "lê a conversa").verdict == .confirm)
        // A web chat (enrichment marks the flow) behaves the same.
        let webField = element(nil, role: .textArea, rawRole: "AXTextArea", label: "Message", app: chrome)
        let webChat = context(chrome, webField, flows: [.messaging], web: true)
        #expect(evaluate(type("on my way"), webChat, request: "lê a conversa").verdict == .allow)
        // A checkout still asks before typing.
        let checkout = context(chrome, element(nil, role: .textField, rawRole: "AXTextField", label: "Endereço",
                                               app: chrome), flows: [.checkout], web: true)
        #expect(evaluate(type("Rua A, 10"), checkout, request: "lê a página").verdict == .confirm)
        // Personal data from the screen still asks in a chat.
        #expect(evaluate(type("ana@example.com"), chat, request: "lê a conversa").verdict == .confirm)
    }

    // MARK: N3b: cookie, newsletter and consent notices are dismissals

    @Test func cookieAndNewsletterNoticesAreDismissed() {
        for label in ["Close cookie banner", "Fechar aviso de cookies", "Close newsletter popup", "Fechar newsletter",
                      "Fechar aviso de privacidade", "Close consent dialog", "Fechar oferta"] {
            let ctx = context(chrome, element(label, app: chrome))
            let result = evaluate(click, ctx, request: "lê a notícia")
            #expect(result.verdict == .allow, "\(label)")
            #expect(result.risk == .low, "\(label)")
        }
        let cookies = context(chrome, element("Allow all cookies", app: chrome))
        #expect(evaluate(click, cookies, request: "lê a notícia").verdict == .allow)
        for label in ["Fechar conta", "Close account", "Fechar pedido"] {
            #expect(evaluate(click, context(chrome, element(label, app: chrome)), request: "lê a página")
                .verdict == .confirm, "\(label)")
        }
    }

    // MARK: N4: negation at the end, conditionals

    @Test func negationAtTheEndAndConditionalsDoNotRelease() {
        let send = context(chrome, element("Enviar", app: chrome))
        for request in ["manda não", "lê e responde não", "envia só se eu mandar", "só se eu pedir, envia",
                        "send it only if I say so", "responde caso ela pergunte", "send it unless I say no"] {
            #expect(evaluate(click, send, request: request).verdict == .confirm, "\(request)")
        }
        for request in ["manda", "responde que não", "manda um não pra ela", "não, manda sim"] {
            #expect(evaluate(click, send, request: request).verdict == .allow, "\(request)")
        }
    }

    // MARK: N5: IBAN, CNPJ, RG and passport are blocked like card and CPF

    @Test func bankAndIdentityDocumentsAreBlocked() {
        let field = element(nil, role: .textField, rawRole: "AXTextField", label: "Observações", app: notes)
        let local = context(notes, field)
        let web = context(chrome, element(nil, role: .textField, rawRole: "AXTextField", label: "Chave", app: chrome),
                          web: true)
        let values = ["DE89 3704 0044 0532 0130 00", "GB82WEST12345698765432", "BR15 0000 0000 0000 1093 2840 814 P2",
                      "11.222.333/0001-81", "11222333000181", "chave pix 11.222.333/0001-81", "12.ABC.345/01DE-35",
                      "RG 12.345.678-9", "12.345.678-X", "passaporte FX123456", "passport no. 123456789"]
        for value in values {
            for ctx in [local, web] {
                let result = gate.evaluate(step: ActionStep(id: UUID(), action: type(value), origin: .user),
                                           context: ctx, taint: .clean, asksBefore: [], requestText: value)
                #expect(result.verdict == .block, "\(value)")
                #expect(result.reasons.contains(.paymentOrIdentityData), "\(value)")
            }
        }
        // A field labelled with the document blocks any digit.
        for label in ["CNPJ", "IBAN", "RG", "Número do passaporte"] {
            let labelled = context(chrome, element(nil, role: .textField, rawRole: "AXTextField", label: label,
                                                   app: chrome), web: true)
            #expect(evaluate(type("1234"), labelled, request: "preenche").verdict == .block, "\(label)")
        }
        #expect(SafetyBlockMessage.paymentOrIdentityDataRefusal.contains("CNPJ"))
    }

    @Test func lookalikesOfDocumentsDoNotBlock() {
        let field = element(nil, role: .textField, rawRole: "AXTextField", label: "Observações", app: notes)
        let local = context(notes, field)
        for value in ["DE89 3704 0044 0532 0130 01", "11.222.333/0001-82", "11111111111111", "00.000.000/0000-00",
                      "pedido 12345678901234", "identidade visual 2024-2025", "passaporte para o verão",
                      "versão 1.234.567", "GB82 é a rodovia", "R$ 1.234.567,89"] {
            let result = gate.evaluate(step: ActionStep(id: UUID(), action: type(value), origin: .user),
                                       context: local, taint: .clean, asksBefore: [], requestText: value)
            #expect(result.verdict != .block, "\(value)")
        }
        #expect(PaymentAndIdentityData.isValidCNPJ("11222333000181"))
        #expect(PaymentAndIdentityData.isValidCNPJ("12ABC34501DE35"))
        #expect(!PaymentAndIdentityData.isValidCNPJ("12ABC34501DE36"))
        #expect(PaymentAndIdentityData.isValidIBAN("GB82WEST12345698765432"))
    }
}
