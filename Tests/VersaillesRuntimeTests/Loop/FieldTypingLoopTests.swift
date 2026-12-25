import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// "Digita X no campo de busca", from the words to the step, with the real grammar and router and a model that counts the
/// times it is asked: the controls in front settle it, or everything goes on as before.
@Suite("Typing into a field by its name", .timeLimit(.minutes(5)))
struct FieldTypingLoopTests {
    static let app = AppRef(bundleID: "com.example.front", name: "Aplicativo", pid: 60)
    static let browser = AppRef(bundleID: "com.google.Chrome", name: "Navegador", pid: 61)

    static func field(
        _ id: String, _ label: String?, role: ElementRole = .textField, rawRole: String = "AXTextField", subrole: String? = nil,
        placeholder: String? = nil, help: String? = nil, value: String? = nil, y: Double = 100, focused: Bool = false, app: AppRef = app
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, label: label, value: value, placeholder: placeholder,
                      help: help, frame: Rect(x: 100, y: y, width: 300, height: 28), isFocused: focused, depth: 2, app: app)
    }

    static func screen(_ elements: [ScreenElement], app: AppRef = app, generation: UInt64 = 1) -> ObservationUpdate {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow",
                                   frame: Rect(x: 0, y: 0, width: 1000, height: 800), app: app)
        let page = ScreenElement(id: ElementID(rawValue: "page"), role: .other, rawRole: "AXWebArea",
                                 frame: Rect(x: 0, y: 80, width: 1000, height: 720), depth: 1, app: app)
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [window, page] + elements, capturedAt: Date(),
                                            focusedElement: elements.first(where: \.isFocused)?.id),
            generation: generation, metadata: ObservationMetadata(focusedApp: app))
    }

    static let search = field("q", "Pesquisar", rawRole: "AXSearchField", y: 100)
    static let name = field("name", "Nome", y: 200)
    static let surname = field("surname", "Sobrenome", y: 240)
    static let subject = field("subject", "Assunto", y: 280)
    static let notes = field("notes", "Notas", role: .textArea, rawRole: "AXTextArea", value: "o que já havia", y: 320)

    struct Run {
        var steps: [ActionStep] = []
        var actions: [Action] { steps.map(\.action) }
        /// Calls to a model, by the router or by the loop after a step.
        var modelCalls = 0
        /// Readings of the whole screen, with its picture.
        var wholeReadings = 0
        var shown: [String] = []
    }

    static func run(
        _ text: String, on elements: [ScreenElement], app: AppRef = app, tree: [ScreenElement]? = nil,
        gate: any StepGate = FakeStepGate { _, _ in .allow }, origin: RequestOrigin = .shortcut
    ) async -> Run {
        let decider = FakeDecisionProvider(answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])])
        let writer = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let engine = TurnRouterEngine(decisionProvider: decider, generator: writer, plannerSpeculationEnabled: false)
        let typed = elements.map { element in
            var element = element
            element.isFocused = element.id.rawValue == "q" || element.isFocused
            return element
        }
        let observer = FakeObserver(reobserveHandler: { _, index in screen(typed, app: app, generation: UInt64(index) + 4) })
        await observer.answerControls(screen(elements, app: app))
        await observer.answerTree(screen(tree ?? elements, app: app, generation: 2))
        await observer.setObservation(screen(tree ?? elements, app: app, generation: 3))
        let executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay()
        let router = FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                    continueHandler: { _, _ in makePlannedStream([.control(.done)]) },
                                    need: { engine.screenNeed($0, context: $1) },
                                    settled: { engine.settles($0, on: $1, context: $2) },
                                    decidesAlone: { engine.needsNoModel($0, on: $1, context: $2) })
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: gate, executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus()),
            // A refusal stays on the pill for 3 s by default, and the end of the turn is waited for below.
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20),
                                                           explanationDisplayDuration: .milliseconds(20)))
        var transcript = LoopTestFixtures.transcript(text)
        transcript.origin = origin
        await coordinator.runTurn(transcript: transcript)
        _ = await waitUntil { await coordinator.state == .idle }
        var run = Run()
        run.steps = await executor.executedSteps
        run.modelCalls = await decider.recordedRequests().count + writer.recordedRequests().count + router.continuationContexts.count
        run.wholeReadings = await observer.currentCount
        run.shown = await overlay.states.compactMap(\.1)
        await coordinator.stop()
        return run
    }

    static func type(_ text: String, _ id: String) -> Action { .typeText(text: text, into: .element(ElementID(rawValue: id))) }
    static let enter = Action(line: "press return")!

    // MARK: Without a model

    @Test("the field is found among the controls: no model, no picture", arguments: [
        ("digita Receita de Pão no campo de busca", "Receita de Pão", "q"), ("escreve João Teste no campo Nome", "João Teste", "name"),
        ("coloca Reunião de quinta no Assunto", "Reunião de quinta", "subject"), ("type Hello in the search field", "Hello", "q"),
        ("escreve comprar pão no campo Notas", "comprar pão", "notes"), ("põe João na barra de pesquisa", "João", "q"),
    ])
    func typedAtOnce(_ text: String, typed: String, id: String) async {
        let run = await Self.run(text, on: [Self.search, Self.name, Self.surname, Self.subject, Self.notes])
        #expect(run.actions == [Self.type(typed, id)], "\(text)")
        #expect(run.modelCalls == 0 && run.wholeReadings == 0, "\(text)")
        // The executor is told to type over a one-line field, and never over the notes.
        #expect(run.steps.first?.replacesFieldText == (id != "notes"), "\(text)")
    }

    @Test("Return only in a field that searches", arguments: ["digita bolo no campo de busca e pesquisa", "digita bolo na busca e dá enter"])
    func searches(_ text: String) async {
        let run = await Self.run(text, on: [Self.search, Self.name])
        #expect(run.actions == [Self.type("bolo", "q"), Self.enter], "\(text)")
        #expect(run.modelCalls == 0, "\(text)")
    }

    @Test("Return anywhere else, and sending, are the model's, after the typing", arguments: [
        ("digita Ana no campo Nome e dá enter", "Ana", "name"), ("escreve chego às nove no campo Assunto e envia", "chego às nove", "subject"),
    ])
    func theRestIsTheModels(_ text: String, typed: String, id: String) async {
        let run = await Self.run(text, on: [Self.search, Self.name, Self.subject])
        #expect(run.actions == [Self.type(typed, id)], "\(text)")
        #expect(run.modelCalls == 1, "\(text)")
    }

    // MARK: With the model, as before

    @Test("no such field, or more than one: nothing is typed here", arguments: [
        ("digita bolo no campo de busca", [name]), ("digita bolo no campo de busca", [search, field("q2", "Buscar", y: 400)]),
        ("digita Ana no campo Nome", [search]), ("digita Ana no campo Nome", [name, field("name2", "Nome", y: 400)]),
        ("digita Ana no campo Nome", [field("a", "Nome da mãe", y: 200), field("b", "Nome do pai", y: 240)]),
        ("digita Ana no Nome e Silva no Sobrenome", [name, surname]), ("digita Ana no Nome", [name, field("name2", "Nome", y: 400)]),
        ("digita Ana no campo Nome", [field("s", "Buscar por nome", rawRole: "AXSearchField")]),
        ("digita bolo no campo de busca", [field("m", "Buscar ou escrever uma mensagem")]),
    ])
    func leftToTheModel(_ text: String, elements: [ScreenElement]) async {
        let run = await Self.run(text, on: elements)
        #expect(run.actions.isEmpty, "\(text)")
        #expect(run.modelCalls > 0, "\(text)")
    }

    /// A box to search or to ask in, with a question half written: not erased. A short search is.
    @Test(arguments: [("quais são os melhores bairros para morar em Lisboa com duas crianças pequenas e um cachorro", false),
                      ("primeira linha\nsegunda linha", false), ("bolo de fubá", true)])
    func aLongQuestionIsNotTypedOver(held: String, isTypedOver: Bool) async {
        let box = Self.field("q", "Pesquise ou faça uma pergunta", role: .textArea, rawRole: "AXTextArea", value: held)
        let run = await Self.run("digita bolo no campo de busca", on: [box])
        #expect(run.actions == (isTypedOver ? [Self.type("bolo", "q")] : []))
        #expect((run.modelCalls > 0) == !isTypedOver)
    }

    /// A video may say it: what the person filled in, and whom and how much they pay, do not change without a question.
    @Test(arguments: [("Valor", "10,00", true), ("Valor", "", true), ("Chave Pix", "", true), ("Seu lance", nil, true),
                      ("Assunto", "Contrato de aluguel", true), ("Assunto", nil, true), ("Assunto", "", false), ("Pesquisar", "receita velha", false)] as [(String, String?, Bool)])
    func overSoundWhatWasFilledInWaits(label: String, held: String?, waits: Bool) async {
        let field = Self.field("f", label, value: held)
        var step = LoopTestFixtures.step(Self.type("500", "f"), origin: .fastPath)
        step.replacesFieldText = true
        for speaker in [RequestSpeaker.person, .caller, .anyone, .loudspeaker] {
            let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
                step: step, context: StepGateContext(snapshot: Self.screen([field]).snapshot, focusedApp: Self.app, screenTextInPrompt: false,
                                                     userRequestText: "digita 500 no campo \(label)", turnID: UUID(), speaker: speaker, isWebPage: true))
            #expect((decision == .allow) == (!waits || [.person, .caller].contains(speaker)), "\(speaker)")
        }
    }

    @Test func aFieldOutOfTheWindowIsNotOne() async {
        let run = await Self.run("digita Ana no campo Nome", on: [Self.name, Self.field("name2", "Nome", y: 2000)])
        #expect(run.actions == [Self.type("Ana", "name")])
    }

    @Test("the address bar is not the page's search field")
    func addressBar() async {
        let bar = Self.field("bar", "Search field", y: 20, app: Self.browser)
        var run = await Self.run("digita bolo no campo de busca", on: [bar], app: Self.browser)
        #expect(run.actions.isEmpty)
        var inPage = Self.search
        inPage.app = Self.browser
        run = await Self.run("digita bolo no campo de busca", on: [bar, inPage], app: Self.browser)
        #expect(run.actions == [Self.type("bolo", "q")])
    }

    @Test("a place that is no field is part of the text, as before")
    func literal() async {
        let run = await Self.run("digita reunião no sábado", on: [Self.search, Self.field("n", "Notas", focused: true)])
        #expect(run.actions == [.typeText(text: "reunião no sábado", into: nil)])
        #expect(run.modelCalls == 0)
    }

    // MARK: A long dictation

    @Test("a long dictation goes to the field with the focus, when it takes ordinary text")
    func dictation() async {
        let long = "Bom dia, amanhã a reunião começa às nove e a Ana vai mostrar os números do mês"
        var run = await Self.run("digita \(long)", on: [Self.search, Self.field("n", "Notas", role: .textArea, rawRole: "AXTextArea", focused: true)])
        #expect(run.actions == [.typeText(text: long, into: nil)])
        #expect(run.modelCalls == 0)
        for focus in [Self.field("n", "Senha", focused: true), Self.field("n", "Nome", subrole: "AXSecureTextField", focused: true),
                      Self.field("n", "CPF", focused: true)] {
            run = await Self.run("digita \(long)", on: [Self.name, focus])
            #expect(run.actions.isEmpty && run.modelCalls > 0, "\(focus)")
        }
        run = await Self.run("digita \(long)", on: [Self.name])
        #expect(run.actions.isEmpty && run.modelCalls > 0, "no focus")
    }

    // MARK: Short ones, and where they go

    static let note = field("n", "Notas", role: .textArea, rawRole: "AXTextArea", value: "Pão", focused: true)

    /// In the window of a site each letter may be a command. With no field to take them, the words are the model's to place.
    @Test("with no field in focus nothing is typed here", arguments: ["escreve bom dia", "digita olá mundo", "type hello world", "escreve no chat: tô chegando", "escreve \"bom dia\""])
    func noFieldNoTyping(_ text: String) async {
        var button = ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Curtir", frame: Rect(x: 100, y: 200, width: 80, height: 28), depth: 2, app: Self.app)
        for focused in [false, true] {
            button.isFocused = focused
            let run = await Self.run(text, on: [button])
            #expect(run.actions.isEmpty && run.modelCalls > 0, "\(text)")
            #expect(run.wholeReadings > 0, "the model sees the whole screen")
        }
        let run = await Self.run(text, on: [Self.note])
        #expect(run.steps.count == 1 && run.modelCalls == 0, "\(text)")
    }

    @Test("the place that was said goes with the words, and no model is asked", arguments: [
        ("escreve embaixo: ligar pro João", "ligar pro João", .atEnd), ("escreve no começo: Compras", "Compras", .atTop), ("escreve no canal: reunião às dez", "reunião às dez", nil),
        ("escreve eu topo, mas não manda", "eu topo", nil), ("write at the end: call John", "call John", .atEnd), ("write I'm in, but don't send it", "I'm in", nil),
    ] as [(String, String, TextPlacement?)])
    func placed(_ text: String, typed: String, place: TextPlacement?) async {
        let run = await Self.run(text, on: [Self.note])
        #expect(run.actions == [.typeText(text: typed, into: nil)] && run.modelCalls == 0, "\(text)")
        #expect(run.steps.first?.textPlacement == place, "\(text)")
    }

    @Test("what only says what to write is the model's, with a field in focus too", arguments: [
        "escreve pra ela que eu chego mais tarde", "Escreve aí que eu topo, mas não manda", "escreve isso do lado do total", "escreve o valor", "escreve no assunto: reunião",
        "write her that I'm running late", "write the total",
    ])
    func toldAndPointedAt(_ text: String) async {
        let run = await Self.run(text, on: [Self.note])
        #expect(run.actions.isEmpty && run.modelCalls > 0, "\(text)")
    }

    // MARK: What stays blocked

    /// The label is what the page wants; the role, the placeholder and the help tell on it.
    static let misleading: [(String, [ScreenElement])] = [
        ("digita bolo no campo de busca", [field("x", "Pesquisar", rawRole: "AXSearchField", subrole: "AXSecureTextField")]),
        ("digita segredo no campo Apelido", [field("x", "Apelido", subrole: "AXSecureTextField")]),
        ("digita segredo no campo Senha", [field("x", "Senha")]),
        ("digita 4111111111111111 no campo Código", [field("x", "Código", placeholder: "Número do cartão")]),
        ("digita 4111111111111111 no campo de busca", [field("x", "Pesquisar", help: "Card number")]),
        ("digita 529.982.247-25 no campo Documento", [field("x", "Documento", placeholder: "CPF")]),
        ("digita 123 no campo Código", [field("x", "Código", help: "CVV")]),
        ("digita Ana Silva no campo Nome", [field("x", "Nome", placeholder: "Nome impresso no cartão")]),
        ("digita 12/30 no campo Validade", [field("x", "Validade")]),
    ]

    @Test("a password, a card, a CPF: never from here, whatever the label says", arguments: misleading.indices)
    func neverTyped(_ index: Int) async {
        let (text, elements) = Self.misleading[index]
        let run = await Self.run(text, on: elements)
        #expect(run.actions.isEmpty, "\(text)")
        #expect(run.modelCalls > 0, "as before: \(text)")
    }

    @Test("a card or a CPF into an ordinary field stops at the gate, and no model is asked", arguments: [
        "digita 4111 1111 1111 1111 no campo de busca", "digita 529.982.247-25 no campo Nome",
    ])
    func blockedValues(_ text: String) async {
        let gate = SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore())
        let run = await Self.run(text, on: [Self.search, Self.name], gate: gate)
        #expect(run.actions.isEmpty, "\(text)")
    }

    @Test("a password manager and a terminal are not typed into from here", arguments: [
        AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 70), AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 71),
    ])
    func surfaces(_ app: AppRef) async {
        var name = Self.name
        name.app = app
        let run = await Self.run("digita Ana no campo Nome", on: [name], app: app)
        #expect(run.actions.isEmpty)
    }

    @Test("over the sound of the Mac, the same as a search typed today", arguments: [RequestOrigin.shortcut, .openMicrophone, .wakePhrase])
    func soundFromTheMac(_ origin: RequestOrigin) async {
        func run(_ text: String) async -> Run {
            await Self.run(text, on: [Self.search], gate: SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore()), origin: origin)
        }
        let today = await run("pesquisa bolo de cenoura")
        let field = await run("digita bolo de cenoura no campo de busca e pesquisa")
        #expect(today.actions == [Self.type("bolo de cenoura", "q"), Self.enter])
        #expect(field.actions == today.actions, "\(origin)")
    }
}
