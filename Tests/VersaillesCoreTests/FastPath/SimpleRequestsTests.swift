import Foundation
import Testing
@testable import VersaillesCore

private let browser = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 7)
private let files = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 8)

/// Safari, Notas, Mensageiro (also a site); the history knows "x" and "mensageiro".
private struct Catalog: FastPathApplicationResolving {
    var running: Set<String> = ["app.safari", "app.notas"]
    private static let apps = ["safari": "Safari", "notas": "Notas", "mensageiro": "Mensageiro"]
    func resolveApplication(named name: String) -> FastPathApplication? {
        Self.apps[TextNormalizer.normalize(name)].map { FastPathApplication(displayName: $0, bundleID: "app." + $0.lowercased()) }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { running.contains(bundleID) }
    func knownSite(named name: String) -> URL? {
        ["x": "https://x.com", "mensageiro": "https://web.mensageiro.com"][name].flatMap { URL(string: $0) }
    }
}

private func screen(_ title: String?, app: AppRef = browser, address: String? = nil) -> AccessibilitySnapshot {
    let field = address.map {
        [ScreenElement(id: ElementID(rawValue: "a"), role: .textField, rawRole: "AXTextField", value: $0, depth: 1)]
    } ?? []
    return AccessibilitySnapshot(app: app, windowTitle: title, elements: field, capturedAt: Date())
}

private func evaluate(_ text: String, _ front: AccessibilitySnapshot? = nil, typed: Bool = true, apps: Catalog = Catalog())
    -> FastPathDecision {
    FastPathEngine(appResolver: apps).evaluate(
        transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                               providerID: typed ? FastPathEngine.typedProviderID : "voice"),
        sessionOpen: true, snapshot: front, lastActionLine: nil)
}

private func lines(_ decision: FastPathDecision) -> [String] { decision.actions.compactMap { try? $0.line } }

private func close(_ decision: FastPathDecision) -> NamedClose? {
    if case let .close(asked)? = decision.intent { return asked }
    return nil
}

@Suite("Simple requests that asked or went to a model")
struct SimpleRequestsTests {
    // MARK: 1. the question mark

    @Test("the mark a recognizer adds changes nothing in an order", arguments: [
        "fecha a aba", "rola pra baixo", "abre o Safari", "fecha o Notas", "close the tab", "scroll down", "open Safari",
        "vai pra aba do YouTube", "pausa o vídeo", "fecha o X", "abre o X", "Abreu o Safari",
    ])
    func markOfAnOrder(text: String) {
        let plain = evaluate(text, screen("Home / X - Google Chrome")), marked = evaluate(text + "?", screen("Home / X - Google Chrome"))
        #expect(plain.route == .local, "\(text): \(plain.route)")
        #expect(marked.route == .local && marked.actions == plain.actions && marked.intent == plain.intent, "\(text): \(marked)")
    }

    @Test("asking whether it can is asking for it", arguments: [
        "Você pode fechar o Safari?", "Pode fechar o Safari?", "Você poderia fechar o Safari?", "Could you close Safari?", "Can you close Safari?",
    ])
    func politeQuestion(text: String) {
        #expect(lines(evaluate(text)).last == "press cmd+q", "\(text): \(evaluate(text))")
    }

    @Test("a question stays a question", arguments: ["O que é o X?", "fecha que horas?", "Que horas fecha o mercado?", "What is X?", "Abriu a loja?"])
    func question(text: String) {
        let decision = evaluate(text, screen("Home / X - Google Chrome"))
        #expect(decision.actions.isEmpty && decision.intent == nil && decision.clarification == nil, "\(text): \(decision)")
    }

    /// The open microphone lets the same orders through, and still leaves talk alone.
    @Test("an order with a mark is for the assistant, in an open conversation too", arguments: [
        ("Fecha o X?", true), ("Fecha o X", true), ("Você pode fechar o Safari?", true), ("Agora vai abre o Safari", true),
        ("Can you close Safari?", true), ("mãe, fecha a porta?", false),
    ])
    func openMicrophone(text: String, isForIt: Bool) {
        let route = evaluate(text, typed: false).route
        #expect(OpenMicrophoneFilter.isForTheAssistant(text, route: route) == isForIt, "\(text): \(route)")
    }

    // MARK: 2. close by name

    @Test("a name that is no running app is looked for on the screen", arguments: ["Fecha o X?", "Fecha o X.", "feche o x", "Close X", "fecha o site do X"])
    func closeByName(text: String) {
        let asked = close(evaluate(text, screen("Home / X - Google Chrome")))
        #expect(asked?.words == ["x"] && asked?.isName == true && asked?.site?.host() == "x.com", "\(text)")
    }

    @Test("the page in front wins over an app of the same name; the app wins when it is not the page")
    func bothNames() {
        var apps = Catalog()
        apps.running.insert("app.mensageiro")
        #expect(close(evaluate("fecha o Mensageiro", screen("(2) Mensageiro - Google Chrome"), apps: apps)) != nil)
        #expect(lines(evaluate("fecha o Mensageiro", screen("Notícias - Google Chrome"), apps: apps)).last == "press cmd+q")
        // Not read yet: the screen says which.
        #expect(close(evaluate("fecha o Mensageiro", apps: apps)) != nil)
        // The browser itself, whatever the page is called.
        #expect(lines(evaluate("fecha o Safari", screen("Safari", app: AppRef(bundleID: "app.safari", name: "Safari", pid: 9)))).last == "press cmd+q")
    }

    /// What this Mac plays may have said it, with nobody calling the assistant.
    @Test("closing by name is not for whoever speaks over sound", arguments: [
        "fecha o X", "Fecha o X?", "agora vai fecha o X", "close X", "fecha a aba do X",
    ])
    func overSound(text: String) {
        #expect(!evaluate(text, typed: false).onlyMovesTheScreen(saying: text), "\(text)")
    }

    @Test("what only moves or plays still is", arguments: ["pausa o vídeo", "rola pra baixo", "agora rola pra baixo", "vai pra aba do X", "para"])
    func movingOverSound(text: String) {
        #expect(evaluate(text, typed: false).onlyMovesTheScreen(saying: text), "\(text)")
    }

    @Test("when nobody can tell who spoke, what exists still opens and closes by its name", arguments: [
        ("fecha o X", true), ("Fecha o X?", true), ("fecha a aba do X", true), ("fecha o Notas", true), ("abre o Safari", true),
        ("abre o X", true), ("open Safari", true), ("fecha a janela", false), ("fecha a aba", false), ("close the window", false),
        ("fecha o carrinho", false), ("abre o link", false), ("abre a porta", false), ("abre o Safari e pesquisa pão", false),
        ("manda para a Ana", false), ("clica no botão", false), ("crie uma nota", false), ("para", false),
    ])
    func byNameOverSound(text: String, passes: Bool) {
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "voice")
        #expect(FastPathEngine(appResolver: Catalog()).opensOrClosesByName(evaluate(text, typed: false), in: heard) == passes)
    }

    @Test("a common noun is no name, and things of the screen are read as before")
    func notNames() {
        #expect(close(evaluate("fecha o carrinho", screen("Loja - Google Chrome")))?.isName == false)
        #expect(close(evaluate("Fecha o Quadro.", screen("Loja - Google Chrome")))?.isName == true)
        for text in ["fecha o aviso", "fecha isso", "fecha o primeiro vídeo", "fecha a página", "fecha a mensagem"] {
            #expect(evaluate(text, screen("Loja - Google Chrome")).route == .decision, "\(text)")
        }
        // Several things, or one pointed at: the models' as before, never a name.
        for text in ["fecha todas as abas", "fecha as outras abas", "close them all", "fecha ele"] {
            let decision = evaluate(text, screen("Loja - Google Chrome"))
            #expect([.decision, .planner].contains(decision.route) && decision.intent == nil && decision.actions.isEmpty, "\(text): \(decision)")
        }
        #expect(lines(evaluate("fecha a aba", screen("Loja - Google Chrome"))) == ["press cmd+w"])
    }

    @Test("whose title a name is", arguments: [
        ("Home / X", "x", true, true), ("(3) X", "x", true, true), ("Cats - YouTube", "youtube", true, true),
        ("Cats - YouTube - Audio playing", "youtube", true, true), ("Cats - You Tube", "youtube", true, true),
        ("YouTube – Wikipédia", "youtube", true, false), ("Malcolm X biography", "x", true, false), ("X Factor", "x", true, false),
        ("Relatório - Documentos", "relatorio", false, true), ("Como fazer um relatório", "relatorio", false, false),
    ])
    func titles(title: String, name: String, isSite: Bool, named: Bool) {
        #expect(PageName.isNamed(title, [name], isSite: isSite) == named, "\(title)")
    }

    @Test func theAddressNamesThePageWhenTheTitleDoesNot() {
        let site = URL(string: "https://x.com")
        #expect(PageName.isInFront(["x"], site: site, on: screen("Someone says hi - Google Chrome", address: "x.com/someone/1")))
        #expect(PageName.isInFront(["x"], site: nil, on: screen("Someone says hi - Google Chrome", address: "https://www.x.com/")))
        #expect(!PageName.isInFront(["x"], site: site, on: screen("Someone says hi - Google Chrome", address: "ads.x.com")))
        #expect(!PageName.isInFront(["x"], site: site, on: screen("Home / X", app: files)))
    }

    // MARK: 3. words before the order

    @Test("what opens the talk is dropped before a whole order", arguments: [
        ("Agora vai abre o Safari", "abre o Safari"), ("Então, fecha a aba", "fecha a aba"), ("Beleza, agora rola pra baixo", "rola pra baixo"),
        ("tá, vai pra aba do YouTube", "vai pra aba do YouTube"), ("Certo. Abre o X", "abre o X"), ("Aí abre o Safari", "abre o Safari"),
        ("okay so close the tab", "close the tab"), ("now open Safari", "open Safari"), ("Alright, scroll down", "scroll down"),
        ("Agora vai fecha o X?", "fecha o X"), ("agora vai pra baixo", "vai pra baixo"),
    ])
    func leadWords(text: String, order: String) {
        for typed in [true, false] {
            let said = evaluate(text, screen("Home / X - Google Chrome"), typed: typed), plain = evaluate(order, screen("Home / X - Google Chrome"), typed: typed)
            #expect(said.route == plain.route && said.actions == plain.actions && said.intent == plain.intent, "\(text): \(said) | \(plain)")
        }
        #expect(evaluate(text, screen("Home / X - Google Chrome")).route == .local || order == "vai pra baixo")
    }

    @Test("they stay where what is left is no whole order, and a denied one is never done", arguments: [
        "então, o que você acha?", "beleza", "tá bom", "agora", "agora não abre o Safari", "beleza, manda um e-mail pra Ana", "certo, e o Safari?",
    ])
    func leadWordsAlone(text: String) {
        let decision = evaluate(text)
        #expect(decision.actions.isEmpty && decision.intent == nil, "\(text): \(decision)")
    }

    @Test func aTabByNameKeepsItsVerb() {
        guard case .tab(.named("youtube", _))? = evaluate("vai pra aba do YouTube").intent else {
            Issue.record("\(evaluate("vai pra aba do YouTube"))")
            return
        }
    }
}
