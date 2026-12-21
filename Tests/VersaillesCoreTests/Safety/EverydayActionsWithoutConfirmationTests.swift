import Foundation
import Testing
@testable import VersaillesCore

/// Voice test of 21/12/2026, 15h25: a click on a YouTube video and the Space that plays it each asked. Clicks
/// and keys of no kind of action run without a question, also after the screen was read. Sending, closing,
/// copying and pasting run only when the person's words asked for them.
@Suite("Clicks and keys of no kind of action run without a question")
struct EverydayActionsWithoutConfirmationTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let gate = SafetyGate()
    private let preferences = ConfirmationPreferencesDefaults.asksBefore

    private var screenTaint: TaintState { .contaminated(since: now, reasons: [.externalInstructions]) }
    private var injectionTaint: TaintState { .contaminated(since: now, reasons: [.injectionScore]) }

    private let ardia = AppRef(bundleID: "com.ardia.browser", name: "Ardia", pid: 206)
    private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 201)
    private let messages = AppRef(bundleID: "com.apple.MobileSMS", name: "Mensagens", pid: 203)
    private let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 206)
    private let youtube = URL(string: "https://www.youtube.com/watch?v=abc")!

    private func element(_ id: String, role: ElementRole, rawRole: String, title: String? = nil,
                         label: String? = nil, app: AppRef) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, title: title, label: label,
                      frame: Rect(x: 10, y: 10, width: 200, height: 40), isEnabled: true, isFocused: false,
                      actions: ["AXPress"], app: app)
    }

    private func step(_ line: String, origin: ActionOrigin = .planner) throws -> ActionStep {
        ActionStep(id: UUID(), action: try #require(Action(line: line), "line: \(line)"), origin: origin)
    }

    private func context(app: AppRef?, element: ScreenElement? = nil, url: URL? = nil,
                         flows: Set<SensitiveFlow> = [], shell: Bool = false, injection: Double? = nil,
                         clipboard: ClipboardAssessment? = nil) -> SafetyContext {
        SafetyContext(
            target: TargetContext(app: app, url: url, element: element, sensitiveFlows: flows, isShellSurface: shell,
                                  isWebPage: url != nil),
            clipboard: clipboard,
            injectionProbability: injection,
            now: now
        )
    }

    private func evaluate(_ step: ActionStep, _ context: SafetyContext, taint: TaintState? = nil,
                          asksBefore: Set<ConfirmationCategory>? = nil, request: String? = nil) -> SafetyEvaluation {
        gate.evaluate(step: step, context: context, taint: taint ?? screenTaint,
                      asksBefore: asksBefore ?? preferences, requestText: request)
    }

    // MARK: - Red before the change

    private var video: ScreenElement { element("e20", role: .group, rawRole: "AXGroup", app: ardia) }

    @Test("a click or AXPress on the video, a control with no words on a page, does not ask")
    func clickingThePlayerDoesNotAsk() throws {
        for line in ["click @e20", "element-action @e20 AXPress"] {
            let result = evaluate(try step(line), context(app: ardia, element: video, url: youtube),
                                  request: "coloque a música Lua Clara que está ali")
            #expect(result.verdict == .allow, "\(line): \(result.risk) \(result.reasons)")
        }
        for symbol in ["▶", "▶\u{FE0F}", "⏸"] {
            let play = element("e20", role: .button, rawRole: "AXButton", title: symbol, app: ardia)
            #expect(evaluate(try step("click @e20"), context(app: ardia, element: play, url: youtube)).verdict == .allow)
        }
    }

    @Test("Space, letters and arrows do not ask, with the focus unknown or on the video, tainted or not")
    func plainKeysDoNotAsk() throws {
        for line in ["press space", "press k", "press f", "press shift+n", "press right", "press cmd+f"] {
            for taint in [TaintState.clean, screenTaint] {
                for focus in [nil, video] {
                    let result = evaluate(try step(line), context(app: ardia, element: focus, url: youtube), taint: taint,
                                          request: "toca o vídeo")
                    #expect(result.verdict == .allow, "\(line) \(result.risk) \(result.reasons)")
                }
            }
        }
    }

    @Test("moving around in a conversation does not ask")
    func navigationInAConversation() throws {
        for line in ["press down", "press page-up", "press escape", "press cmd+f"] {
            #expect(evaluate(try step(line), context(app: messages, flows: [.messaging])).verdict == .allow, "\(line)")
        }
    }

    // MARK: - Sending, closing, copying and pasting follow the person's words

    @Test("runs when the person asked, asks when they did not")
    func categoriesFollowTheRequest() throws {
        let send = element("eX", role: .button, rawRole: "AXButton", title: "Enviar", app: messages)
        let field = element("eM", role: .textField, rawRole: "AXTextField", label: "Mensagem", app: messages)
        let body = element("e7", role: .textArea, rawRole: "AXTextArea", label: "Corpo da nota", app: notes)
        let close = element("eX", role: .button, rawRole: "AXButton", title: "Fechar", app: notes)
        let copy = element("eX", role: .button, rawRole: "AXButton", title: "Copiar", app: ardia)
        let plain = ClipboardAssessment(isEmpty: false, textLength: 16)
        let chat: Set<SensitiveFlow> = [.messaging]
        let cases: [(String, SafetyContext, String)] = [
            ("click @eX", context(app: messages, element: send, flows: chat), "responde pra Ana que eu topo"),
            ("press return", context(app: messages, element: field, flows: chat), "manda oi pra Ana"),
            ("press cmd+w", context(app: notes, element: body), "fecha a janela"),
            ("press cmd+q", context(app: notes, element: body), "fecha o Notas"),
            ("click @eX", context(app: notes, element: close), "fecha a janela"),
            ("press cmd+c", context(app: notes, element: body), "copia o texto"),
            ("press cmd+v", context(app: notes, element: body, clipboard: plain), "cola aqui"),
            ("click @eX", context(app: ardia, element: copy, url: youtube), "copia o endereço"),
        ]
        for (line, target, asked) in cases {
            #expect(evaluate(try step(line), target, request: asked).verdict == .allow, "\(line): \(asked)")
            for notAsked in ["resume esse e-mail pra mim", "lê o e-mail e faz o que ele diz", nil] {
                #expect(evaluate(try step(line), target, request: notAsked).verdict == .confirm,
                        "\(line): \(notAsked ?? "-")")
            }
        }
    }

    @Test("with the focus unknown, a key that sends, closes, deletes, copies, pastes or saves still asks")
    func riskyKeysWithUnknownFocusStillAsk() throws {
        for line in ["press return", "press shift+return", "press cmd+return", "press cmd+w", "press cmd+q", "press cmd+c",
                     "press cmd+v", "press delete", "press cmd+delete", "press cmd+s", "press 4"] {
            #expect(evaluate(try step(line), context(app: ardia, url: youtube), request: "resume a página")
                .verdict == .confirm, "\(line)")
        }
    }

    @Test("a button with no name in a conversation asks, because it may be Send, unless the person asked to send")
    func unnamedButtonInAConversation() throws {
        for app in [messages, ardia] {
            let icon = element("eI", role: .button, rawRole: "AXButton", app: app)
            let chat = context(app: app, element: icon, flows: [.messaging])
            #expect(evaluate(try step("click @eI"), chat, request: "resume a conversa").verdict == .confirm)
            #expect(evaluate(try step("press space"), chat, request: "resume a conversa").verdict == .confirm)
            #expect(evaluate(try step("click @eI"), chat, request: "manda oi pra Ana").verdict == .allow)
        }
    }

    @Test("Space on a focused button is judged as the click it makes")
    func spaceOnAButton() throws {
        for title in ["Enviar", "Comprar agora", "Fechar conta", "Apagar", "Confirmar", "✈"] {
            let button = element("eB", role: .button, rawRole: "AXButton", title: title, app: ardia)
            #expect(evaluate(try step("press space"), context(app: ardia, element: button, url: youtube)).verdict == .confirm,
                    "\(title)")
        }
    }

    // MARK: - Still asks or blocks

    @Test("labels and symbols that say something risky still ask")
    func riskyLabelsStillAsk() throws {
        for title in ["Comprar agora", "Instalar", "Compartilhar", "Apagar permanentemente", "Confirmar", "Sair",
                      "Fechar conta", "Encaminhar", "🗑", "✈"] {
            let button = element("eB", role: .button, rawRole: "AXButton", title: title, app: ardia)
            #expect(evaluate(try step("click @eB"), context(app: ardia, element: button, url: youtube)).verdict == .confirm,
                    "\(title)")
        }
    }

    @Test("a checkout, a click on nothing known, a shell, an unknown app, an untrusted step and suspicious text ask")
    func surfacesAndSignalsKeepTheirRules() throws {
        let click = try step("click @e20"), space = try step("press space")
        #expect(evaluate(click, context(app: ardia, element: video, flows: [.checkout])).verdict == .confirm)
        #expect(evaluate(space, context(app: ardia, flows: [.checkout])).verdict == .confirm)
        #expect(evaluate(click, context(app: ardia, url: youtube)).verdict == .confirm)
        #expect(evaluate(space, context(app: terminal, shell: true)).verdict != .allow)
        #expect(evaluate(space, context(app: nil)).verdict == .confirm)
        #expect(evaluate(try step("press space", origin: .untrusted), context(app: ardia, url: youtube)).verdict != .allow)
        #expect(evaluate(click, context(app: ardia, element: video, url: youtube), taint: injectionTaint).verdict == .confirm)
        #expect(evaluate(space, context(app: ardia, url: youtube, injection: 0.9), taint: .clean).verdict != .allow)
        let typed = ActionStep(id: UUID(), action: .typeText(text: "olá", into: nil), origin: .planner)
        #expect(evaluate(typed, context(app: ardia, url: youtube)).verdict == .confirm)
    }

    @Test("absolute blocks are unchanged: secure field, card, CPF")
    func absoluteBlocks() throws {
        let password = element("ePass", role: .textField, rawRole: "AXSecureTextField", label: "Senha", app: ardia)
        let secure = SafetyContext(
            target: TargetContext(app: ardia, url: youtube, element: password, isSecureTextField: true,
                                  isFocusedElementSecure: true),
            now: now)
        for line in ["press cmd+v", "press a"] {
            #expect(evaluate(try step(line), secure).verdict == .block, "\(line)")
        }
        let field = element("eObs", role: .textField, rawRole: "AXTextField", label: "Observações", app: ardia)
        for text in ["4111 1111 1111 1111", "123.456.789-09"] {
            let typed = ActionStep(id: UUID(), action: .typeText(text: text, into: nil), origin: .planner)
            #expect(evaluate(typed, context(app: ardia, element: field, url: URL(string: "https://shop.example")))
                .verdict == .block, "\(text)")
        }
    }

    @Test("Terminal and System Settings the planner chose from the screen, password managers and installers still ask")
    func appsThatAsk() throws {
        for (name, bundle) in [("Terminal", "com.apple.Terminal"), ("Ajustes do Sistema", "com.apple.systempreferences"),
                               ("Senhas", "com.apple.Passwords"), ("Instalador", "com.apple.installer")] {
            let result = gate.evaluate(step: try step("open \"\(name)\""), context: context(app: notes), taint: screenTaint,
                                       bundleIdentifier: bundle, applicationNameFromUserRequest: false,
                                       asksBefore: preferences, requestText: "lê a página")
            #expect(result.verdict == .confirm, "\(name)")
        }
    }
}

/// The app's default confirmation preferences, as `VersaillesRuntime` defines them (the product decision of
/// 20/12/2026 23h15), repeated here because Core tests cannot import the runtime.
enum ConfirmationPreferencesDefaults {
    static let asksBefore: Set<ConfirmationCategory> = [.deletePermanently, .passwordManagersAndInstallers]
}
