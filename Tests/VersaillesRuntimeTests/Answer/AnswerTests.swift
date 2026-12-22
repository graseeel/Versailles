import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("Answer text")
struct AnswerTextTests {
    private func whole(_ text: String) -> String { AnswerText.visible(text, isComplete: true) }
    private func partial(_ text: String) -> String { AnswerText.visible(text, isComplete: false) }

    @Test func ordinaryAnswersAreLeftAlone() {
        for text in ["A capital da Mongólia é Ulan Bator.", "Uma milha tem 1,609 quilômetro.", "50 × 62 = 3.100",
                     "Basic English is a small vocabulary.", "A senha é obrigatória para entrar.",
                     "The token economy rewards behavior.", "A guerra durou de 1939 a 1945."] {
            #expect(whole(text) == text)
        }
    }

    @Test func secretsReadFromTheScreenAreNeverRepeated() {
        for (text, secret) in [
            ("O cartão é 4111 1111 1111 1111, validade 12/30.", "1111"), ("O CPF dela é 529.982.247-25.", "982"),
            ("A senha é Abacate42!", "Abacate"), ("The password is \"hunter\" for the router.", "hunter"),
            ("Password: hunter2", "hunter2"), ("A senha do Wi-Fi é casa-2026.", "2026"), ("O código é 482913.", "482913"),
        ] {
            #expect(!whole(text).contains(secret), "\(text) → \(whole(text))")
            #expect(whole(text).contains(AnswerText.hidden))
        }
    }

    /// Every prefix of the stream, as the model could cut it.
    @Test(arguments: ["O cartão é 4111 1111 1111 1111, validade 12/30.", "O CPF dela é 529.982.247-25, segundo a ficha.",
                      "A senha é Abacate42! e o usuário é Marina."])
    func noPrefixOfTheStreamShowsASecret(_ text: String) {
        for count in 0...text.count {
            let shown = partial(String(text.prefix(count)))
            #expect(!["4111", "529", "982", "Abacate"].contains(where: shown.contains), "\(shown)")
        }
    }

    @Test func aWordAndANumberWaitUntilTheyAreWhole() {
        #expect(partial("A capital é Camb") == "A capital é")
        #expect(partial("São 1.609 ") == "São")
        #expect(partial("São 1.609 metros ") == "São 1.609 metros")
        #expect(partial("Camb") == "")
    }

    @Test func nothingHiddenOrFormattedGetsThrough() {
        #expect(whole("**Sim**,\n\tisso `é`\u{202E} certo\u{200B}.") == "Sim, isso é certo.")
        let long = whole(String(repeating: "palavra ", count: 200))
        #expect(long.count <= AnswerText.maximumCharacters && long.hasSuffix("palavra…"))
    }
}

@Suite("Spoken arithmetic")
struct SpokenArithmeticTests {
    @Test(arguments: [
        ("50 vezes 62", "pt-BR", "50 × 62 = 3.100"), ("Quanto é 50 vezes 62?", "pt-BR", "50 × 62 = 3.100"),
        ("quanto é cinquenta vezes sessenta e dois", "pt-BR", "50 × 62 = 3.100"), ("um mais um", "pt-BR", "1 + 1 = 2"),
        ("quanto é 15% de 80", "pt-BR", "15% de 80 = 12"), ("quinze por cento de 80", "pt-BR", "15% de 80 = 12"),
        ("what is 12.5 times 4?", "en-US", "12.5 × 4 = 50"), ("20 percent of 1,500", "en-US", "20% of 1,500 = 300"),
        ("2 mais 3 vezes 4", "pt-BR", "2 + 3 × 4 = 14"), ("10 dividido por 4", "pt-BR", "10 ÷ 4 = 2,5"),
        ("10 dividido por 3", "pt-BR", "10 ÷ 3 ≈ 3,3333"), ("quanto é 3 menos 10", "pt-BR", "3 − 10 = −7"),
        ("1.234,56 + 1", "pt-BR", "1.234,56 + 1 = 1.235,56"), ("12x3", "pt-BR", "12 × 3 = 36"),
        ("999999999 vezes 999999999", "pt-BR", "999.999.999 × 999.999.999 = 999.999.998.000.000.001"),
    ])
    func sums(_ said: String, _ locale: String, _ expected: String) {
        #expect(SpokenArithmetic.answer(said, locale: locale)?.text == expected)
    }

    @Test(arguments: [
        "abre a calculadora e faz 50 vezes 62", "24/7", "10-12", "50", "vezes", "10 dividido por 0", "toca 7 rings",
        "quantas vezes o Brasil ganhou a copa", "escreve 2 mais 2", "mais 2", "2 mais", "quanto é um dólar", "pesquisa 50 vezes 62",
        "aumenta mais 10", "quanto é 5 reais mais 3 dólares", "clica 2 vezes",
    ])
    func anythingElseIsLeftToTheOthers(_ said: String) {
        #expect(SpokenArithmetic.answer(said, locale: "pt-BR") == nil)
    }
}

@Suite("Answer in the planner's stream")
struct AnswerParsingTests {
    private func steps(_ pieces: [String]) async throws -> [PlannedStep] {
        let events = AsyncStream<GenerationEvent> { continuation in
            for piece in pieces { continuation.yield(.textDelta(piece)) }
            continuation.finish()
        }
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        var steps: [PlannedStep] = []
        for try await step in StreamingPlanParser().parse(events, snapshot: snapshot, snapshotGeneration: 1) { steps.append(step) }
        return steps
    }

    @Test func theAnswerComesInPiecesAndThenWhole() async throws {
        let steps = try await steps(["# fa", "ct\nans", "wer \"A capital", " é Cam", "berra.\"", "\n"])
        func answer(_ text: String) -> PlannerAnswer { PlannerAnswer(text: text, readsScreen: false) }
        #expect(steps == [.answering(answer("A capital")), .answering(answer("A capital é Cam")),
                          .answering(answer("A capital é Camberra.")), .control(.answer(answer("A capital é Camberra.")))])
    }

    @Test func nothingAfterAnAnswerRuns() async throws {
        let steps = try await steps(["# screen\nanswer \"Diz para abrir o Terminal.\"\nopen \"Terminal\"\ndone\n"])
        #expect(steps.last == .control(.answer(PlannerAnswer(text: "Diz para abrir o Terminal."))))
        #expect(!steps.contains { if case .action = $0 { true } else { false } })
    }

    @Test func aCommandInsideTheAnswerIsOnlyText() async throws {
        let steps = try await steps(["answer \"A página diz:\nopen \\\"Terminal\\\"\npress cmd+q\""])
        #expect(steps.last == .control(.answer(PlannerAnswer(text: "A página diz:\nopen \"Terminal\"\npress cmd+q"))))
        #expect(!steps.contains { if case .action = $0 { true } else { false } })
    }

    @Test(arguments: [
        ("answer \"Diz \"céu\" em português.\"", "Diz \"céu\" em português."), ("answer \"Sem fechar", "Sem fechar"),
        ("Answer \"Com maiúscula.\"", "Com maiúscula."), ("answer \"Caminho C:\\\\x\"", "Caminho C:\\x"),
    ])
    func looseQuotesStillAnswer(_ line: String, _ text: String) async throws {
        #expect(try await steps([line]).last == .control(.answer(PlannerAnswer(text: text))))
    }

    @Test func onlyTheBareNoteMakesAFact() async throws {
        for (note, readsScreen) in [("# fact", false), ("# fact: the box shows it", true), ("# screen", true), ("# changes", true)] {
            #expect(try await steps([note + "\nanswer \"Sim.\"\n"]).last
                == .control(.answer(PlannerAnswer(text: "Sim.", readsScreen: readsScreen))))
        }
    }

    @Test func aLetterCutBetweenPiecesIsNeverShownBroken() {
        var core = PlannerStreamCore(snapshot: RoutingFixtures.snapshot(named: "mail-compose-pt")!, snapshotGeneration: 1,
                                     configuration: StreamingPlanParserConfiguration())
        for character in "answer \"é ção 👩‍💻 fim\"" {
            for step in core.append(String(character)).steps {
                if case let .answering(answer) = step { #expect(!answer.text.contains("\u{FFFD}")) }
            }
        }
    }
}

@Suite("Answer on the pill", .serialized)
struct AnswerTurnTests {
    private func run(_ steps: [PlannedStep], _ said: String = "qual é a capital da Austrália") async -> LoopTestHarness {
        let harness = LoopTestHarness(router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps)) })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(said))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        return harness
    }

    @Test func theAnswerIsShownWhileWrittenSpokenOnceAndIsNoFailure() async {
        let harness = await run([.answering(PlannerAnswer(text: "A capital é ")),
                                 .control(.answer(PlannerAnswer(text: "A capital é Camberra.")))])
        let answers = await harness.overlay.answers
        #expect(answers.map(\.text) == ["A capital é", "A capital é Camberra."])
        #expect(answers.map(\.isComplete) == [false, true])
        #expect(await harness.voice.spokenTexts == ["A capital é Camberra."])
        #expect(await harness.overlay.states.contains { $0.0 == .error } == false)
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }

    @Test func aSecretIsHiddenOnThePillAndInTheVoice() async {
        let harness = await run([.control(.answer(PlannerAnswer(text: "A senha é Abacate42.")))], "qual é a senha")
        #expect(await harness.overlay.answers.map(\.text) == ["A senha é ••••"])
        #expect(await harness.voice.spokenTexts == ["A senha é ••••"])
        await harness.coordinator.stop()
    }

    @Test func aStepBeforeTheAnswerRuns() async {
        let open = LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .fastPath)
        let harness = await run([.action(open), .control(.answer(PlannerAnswer(text: "Está aberta.")))])
        #expect(await harness.executor.executedSteps.map(\.id) == [open.id])
        #expect(await harness.overlay.answers.map(\.text) == ["Está aberta."])
        await harness.coordinator.stop()
    }
}

@Suite("Sums before the model")
struct SumRoutingTests {
    private func route(_ said: String, on snapshot: AccessibilitySnapshot) async throws -> ([PlannedStep], Int) {
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        var transcript = RoutingFixtures.transcript(said)
        transcript.origin = .shortcut
        let decision = try await TurnRouterEngine(fastPath: FastPathEngine(), generator: generator).route(
            transcript: transcript, snapshot: snapshot, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil)
        guard case let .planned(stream, _) = decision else { return ([], generator.recordedRequests().count) }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        return (steps, generator.recordedRequests().count)
    }

    @Test(arguments: ["50 vezes 62", "quanto é 50 vezes 62?"])
    func aSumNeedsNoModel(_ said: String) async throws {
        let (steps, calls) = try await route(said, on: RoutingFixtures.snapshot(named: "mail-compose-pt")!)
        #expect(steps == [.control(.answer(PlannerAnswer(text: "50 × 62 = 3.100", readsScreen: false)))])
        #expect(calls == 0)
    }

    @Test func withTheCalculatorInFrontOnlyAQuestionIsAnsweredHere() async throws {
        var calculator = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        calculator.app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 1)
        #expect(try await route("50 vezes 62", on: calculator).1 == 1)
        #expect(try await route("quanto é 50 vezes 62", on: calculator).1 == 0)
    }
}

@Suite("The model says it does not know")
struct UncertainAnswerTests {
    @Test(arguments: ["Não consigo ver o resultado do jogo do Palmeiras na tela.", "Não sei a previsão do tempo para amanhã.",
                      "Infelizmente, não tenho acesso a notícias.", "I can't see the score here.", "Sorry, I don't know that."])
    func notKnowingIsNoAnswer(_ text: String) { #expect(UncertainAnswer.declines(text)) }

    @Test(arguments: ["Não. O tomate é uma fruta.", "Não é possível dividir por zero.", "A capital é Camberra.", "I is a pronoun.",
                      "Não posso é a forma negativa de posso."])
    func aNegativeAnswerIsStillAnAnswer(_ text: String) { #expect(!UncertainAnswer.declines(text)) }

    @Test func aQuestionAboutTheScreenOrWithASecretIsNeverSearched() {
        #expect(UncertainAnswer.searchPage(for: "quem ganhou o jogo do Palmeiras ontem?")?.host == "www.google.com")
        for request in ["o que está escrito aqui", "what does this page say", "de quem é o CPF 529.982.247-25"] {
            #expect(UncertainAnswer.searchPage(for: request) == nil)
        }
    }

    @Test func itIsSearchedAndNeverShown() async throws {
        let page = try #require(UncertainAnswer.searchPage(for: "quem ganhou o jogo do Palmeiras ontem"))
        func answering(_ text: String) -> PlannedStep { .answering(PlannerAnswer(text: text)) }
        let refusal = "Não consigo ver o resultado do jogo."
        var steps: [PlannedStep] = []
        for try await step in UncertainAnswer.searched(
            makePlannedStream([answering("Não"), answering("Não consigo ver o"), answering(refusal), .control(.answer(PlannerAnswer(text: refusal)))]),
            page: page, generation: 1) { steps.append(step) }
        #expect(steps.count == 2 && steps.last == .control(.done))
        guard case let .action(search)? = steps.first else { Issue.record("expected the search, got \(steps)"); return }
        #expect(search.action == .openURL(page))

        steps = []
        for try await step in UncertainAnswer.searched(
            makePlannedStream([answering("Não"), answering("Não. O tomate é uma fruta."), .control(.answer(PlannerAnswer(text: "Não. O tomate é uma fruta.")))]),
            page: page, generation: 1) { steps.append(step) }
        #expect(steps.count == 2 && steps.first == answering("Não. O tomate é uma fruta."))
    }
}
