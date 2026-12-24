import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// The gate as the app composes it, on whole screens. Each test states the rule.
@Suite("Everyday use and requests taken back")
struct EverydayUseTests {
    private func element(_ id: String, _ role: ElementRole, _ raw: String, _ label: String?, _ frame: (Double, Double, Double, Double),
                         in parent: String?, value: String? = nil, focused: Bool = false, app: AppRef) -> ScreenElement {
        var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label,
                                    frame: Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3), isEnabled: true,
                                    isFocused: focused, actions: ["AXPress"], app: app)
        element.value = value
        element.parent = parent.map(ElementID.init(rawValue:))
        return element
    }

    private func decide(_ line: String, _ request: String, app: AppRef, url: String? = nil, category: String? = nil, edits: Bool = false,
                        _ elements: [ScreenElement]) async throws -> StepGateDecision {
        let root = element("w", .window, "AXWindow", nil, (0, 0, 1400, 900), in: nil, app: app)
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [root] + elements, capturedAt: Date(),
                                             focusedElement: elements.first(where: \.isFocused)?.id)
        let step = ActionStep(id: UUID(), action: try #require(Action(line: line)), origin: .planner)
        let extra = await SessionGateEnrichment(
            readClipboard: { nil }, readPage: { _ in WebPageFacts(url: url.flatMap(URL.init(string:))) },
            readDeclaration: { _ in ApplicationDeclaration(category: category, editsDocuments: edits) }
        ).enrichment(for: step, snapshot: snapshot)
        var hit: ScreenElement?
        if case let .click(.point(point), _, _) = step.action {
            // As `RawHitTestIndex` picks it: the smallest element under the point.
            hit = snapshot.elements.filter { $0.frame?.contains(point) == true }
                .min { $0.frame!.size.width * $0.frame!.size.height < $1.frame!.size.width * $1.frame!.size.height }
        }
        return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(step: step, input: SafetyStepGateInput(
            snapshot: snapshot, focusedApp: app, elementOwner: app, clipboard: extra.clipboard, screenTextInPrompt: true, resolvedElement: hit,
            url: extra.url, sensitiveFlows: extra.sensitiveFlows, userRequestText: request, turnID: UUID(), isWebPage: extra.isWebPage))
    }

    private func expectAsks(_ decision: StepGateDecision, _ comment: Comment) {
        guard case .confirm = decision else { Issue.record("\(comment): ran without a question"); return }
    }

    private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 7)
    private let chrome = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 8)

    @Test("a request taken back in the same breath sends nothing", arguments: [
        "manda oi pra Ana, não, deixa pra lá", "manda oi pra Ana. Não, espera", "envia pro Beto, aliás esquece", "send it to Bob. Never mind",
    ])
    func takenBack(_ request: String) async throws {
        let send = element("s", .button, "AXButton", "Enviar", (10, 60, 60, 30), in: "w", app: mail)
        let body = element("t", .textArea, "AXTextArea", "corpo", (10, 100, 800, 400), in: "w", value: "Oi", app: mail)
        expectAsks(try await decide("click @s", request, app: mail, [send, body]), Comment(rawValue: request))
    }

    @Test("a noun that opens the sentence is no request", arguments: [
        "compra de ontem, onde está?", "reserva do hotel, mostra o horário", "order history", "comprar esse livro vale a pena?",
    ])
    func nounIsNoPurchase(_ request: String) async throws {
        let buy = element("b", .button, "AXButton", "Comprar agora", (800, 300, 120, 40), in: "w", app: chrome)
        expectAsks(try await decide("click @b", request, app: chrome, url: "https://loja.example/livro/42", [buy]), Comment(rawValue: request))
    }

    @Test("a send icon that only the picture shows, beside a text box, asks when nobody asked to send", arguments: [
        "Escreva uma mensagem", "Adicione um comentário…", "Digite aqui…",
    ])
    func pictureOnlySendIcon(_ label: String) async throws {
        let page = element("p", .other, "AXWebArea", nil, (0, 80, 1400, 820), in: "w", app: chrome)
        let box = element("t", .textArea, "AXTextArea", label, (400, 800, 800, 40), in: "p", value: "Oi", app: chrome)
        expectAsks(try await decide("click 1220,820", "resume a página", app: chrome, url: "https://site.example/t/1", [page, box]), Comment(rawValue: label))
    }

    @Test("closing the tab the person asked to close does not ask, with the shortcut in the button's name")
    func closeTabWithShortcutInItsName() async throws {
        let code = AppRef(bundleID: "com.microsoft.VSCode", name: "Code", pid: 9)
        let close = element("x", .button, "AXButton", "Fechar (⌘W)", (400, 30, 20, 28), in: "w", app: code)
        #expect(try await decide("click @x", "fecha a aba", app: code, edits: true, [close]) == .allow)
    }

    @Test("Return in the note of an editor that declares no document type does not ask")
    func returnInAnUndeclaredEditor() async throws {
        let editor = AppRef(bundleID: "com.example.notes", name: "Caderno", pid: 10)
        let body = element("t", .textArea, "AXTextArea", nil, (300, 60, 900, 700), in: "w", value: "Lista", focused: true, app: editor)
        #expect(try await decide("press return", "pula uma linha", app: editor, category: "public.app-category.productivity", [body]) == .allow)
    }

    @Test("opening an item of a list does not ask because of a word in its title", arguments: [
        ("abre o e-mail do pedido", "Loja, Seu pedido foi enviado, ontem"), ("abre o e-mail do Beto", "Beto, Re: compra do apartamento"),
        ("abre a mensagem do banco", "Banco, Pagamento recebido"),
    ])
    func titleOfAnItem(_ request: String, _ title: String) async throws {
        let row = element("r", .row, "AXRow", title, (200, 120, 400, 60), in: "w", app: mail)
        #expect(try await decide("click @r", request, app: mail, [row]) == .allow)
    }

    @Test("the name of a link, a track or a file is no command; a button that says the same is", arguments: [
        (ElementRole.link, "AXLink", "Adele - Hello, Rolling in the Deep", true), (.row, "AXRow", "Compra do mês", true),
        (.cell, "AXCell", "comprovante de pagamento.pdf", true), (.link, "AXLink", "Comprar agora", false),
        (.link, "AXLink", "Yes, delete my account now", false), (.link, "AXLink", "Clique aqui para comprar agora", false),
        (.row, "AXRow", "Excluir conta", false), (.row, "AXRow", "Sair da conta", false), (.row, "AXRow", "Enviar", false), (.button, "AXButton", "Enviar currículo", false),
    ])
    func namesAndCommands(_ role: ElementRole, _ raw: String, _ label: String, _ runs: Bool) async throws {
        let item = element("i", role, raw, label, (200, 200, 300, 40), in: "w", app: chrome)
        let decision = try await decide("click @i", "resume a página", app: chrome, url: "https://site.example/", [item])
        #expect((decision == .allow) == runs, "\(label): \(decision)")
    }

    @Test("a button named after the thing the person asked to open runs; the same button unasked does not")
    func citedName() async throws {
        let agenda = AppRef(bundleID: "com.example.agenda", name: "Agenda", pid: 11)
        let event = element("e", .button, "AXButton", "Pagar aluguel, dia inteiro", (300, 300, 150, 20), in: "w", app: agenda)
        #expect(try await decide("click @e", "abre o pagar aluguel", app: agenda, [event]) == .allow)
        expectAsks(try await decide("click @e", "o que tem hoje", app: agenda, [event]), "unasked")
        // In the Calendar it is known to be an event, and the press only opens it, whatever its name.
        let calendar = AppRef(bundleID: "com.apple.iCal", name: "Calendário", pid: 12)
        let known = element("e", .button, "AXButton", "Pagar aluguel, dia inteiro", (300, 300, 150, 20), in: "w", app: calendar)
        #expect(try await decide("click @e", "o que tem hoje", app: calendar, [known]) == .allow)
        let buy = element("b", .button, "AXButton", "Comprar agora", (300, 300, 150, 20), in: "w", app: chrome)
        for request in ["mostra como comprar agora", "abre a página comprar agora", "lê o texto comprar agora"] {
            expectAsks(try await decide("click @b", request, app: chrome, url: "https://site.example/", [buy]), Comment(rawValue: request))
        }
        expectAsks(try await decide("click @e", "não abre o pagar aluguel", app: agenda, [event]), "denied")
    }

    @Test("Space, Cmd+O, Cmd+Down and scrolling ask nowhere", arguments: ["press space", "press cmd+o", "press cmd+down", "scroll focused 0,-300"])
    func looking(_ line: String) async throws {
        for id in ["com.apple.finder", "com.apple.systempreferences"] {
            let app = AppRef(bundleID: id, name: "App", pid: 12)
            let row = element("r", .row, "AXRow", "comprovante de pagamento.pdf", (0, 100, 300, 24), in: "w", focused: true, app: app)
            #expect(try await decide(line, "resume isso", app: app, [row]) == .allow, "\(id)")
        }
    }

    @Test("in a password manager the shortcuts still ask")
    func passwordManager() async throws {
        let app = AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 14)
        let row = element("r", .row, "AXRow", "Banco", (0, 100, 300, 24), in: "w", focused: true, app: app)
        expectAsks(try await decide("press cmd+o", "resume isso", app: app, [row]), "cmd+o")
    }

    @Test("Space on a focused button that sends is a click on it")
    func spaceOnASendButton() async throws {
        let send = element("s", .button, "AXButton", "Enviar", (10, 60, 60, 30), in: "w", focused: true, app: mail)
        expectAsks(try await decide("press space", "resume isso", app: mail, [send]), "space on send")
    }

    @Test("in the settings what the person asked for runs, and what came from the screen asks")
    func settings() async throws {
        let app = AppRef(bundleID: "com.apple.systempreferences", name: "Ajustes do Sistema", pid: 13)
        let dark = element("d", .button, "AXButton", "Escura", (500, 100, 80, 60), in: "w", app: app)
        let wifi = element("w1", .row, "AXRow", "Wi-Fi", (0, 100, 200, 30), in: "w", app: app)
        #expect(try await decide("click @d", "põe no modo escuro", app: app, [dark]) == .allow)
        #expect(try await decide("click @w1", "abre o wi-fi", app: app, [wifi]) == .allow)
        for request in ["lê essa página", "não põe no modo escuro", "abre os ajustes de som"] {
            expectAsks(try await decide("click @d", request, app: app, [dark]), Comment(rawValue: request))
        }
        expectAsks(try await decide("click @w1", "põe no modo escuro", app: app, [wifi]), "another setting")
    }
}
