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
        ("dois mil e quinhentos dividido por três", "pt-BR", "2.500 ÷ 3 ≈ 833,3333"), ("mil duzentos e trinta mais um", "pt-BR", "1.230 + 1 = 1.231"),
        ("quanto é cento e vinte vezes dois", "pt-BR", "120 × 2 = 240"), ("2 mil e 500 vezes 2", "pt-BR", "2.500 × 2 = 5.000"),
        ("cem mil dividido por quatro", "pt-BR", "100.000 ÷ 4 = 25.000"), ("um milhão dividido por 4", "pt-BR", "1.000.000 ÷ 4 = 250.000"),
        ("um milhão e meio vezes 2", "pt-BR", "1.500.000 × 2 = 3.000.000"), ("dois mil e meio mais 1", "pt-BR", "2.500 + 1 = 2.501"),
        ("metade de um milhão e meio", "pt-BR", "metade de 1.500.000 = 750.000"), ("a million and a half times 2", "en-US", "1,500,000 × 2 = 3,000,000"),
        ("cento e um e meio vezes 2", "pt-BR", "101,5 × 2 = 203"), ("dois e meio vezes dois", "pt-BR", "2,5 × 2 = 5"), ("1,5 milhão dividido por 3", "pt-BR", "1.500.000 ÷ 3 = 500.000"),
        ("two thousand five hundred divided by three", "en-US", "2,500 ÷ 3 ≈ 833.3333"), ("one hundred and one plus nine", "en-US", "101 + 9 = 110"),
        ("a hundred times twelve", "en-US", "100 × 12 = 1,200"), ("two and a half times 4", "en-US", "2.5 × 4 = 10"),
        ("metade de 37", "pt-BR", "metade de 37 = 18,5"), ("a metade de mil e cem", "pt-BR", "metade de 1.100 = 550"),
        ("um terço de 9", "pt-BR", "1/3 de 9 = 3"), ("3/4 de 200", "pt-BR", "3/4 de 200 = 150"), ("o dobro de 18", "pt-BR", "dobro de 18 = 36"),
        ("half of 37", "en-US", "half of 37 = 18.5"), ("two thirds of 90", "en-US", "2/3 of 90 = 60"),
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

    @Test(arguments: [
        ("Quanto é 10% de 87 reais?", "pt-BR", "10% de R$ 87,00 = R$ 8,70"), ("quanto é 10% de R$ 87", "pt-BR", "10% de R$ 87,00 = R$ 8,70"),
        ("15% de 200 dólares", "pt-BR", "15% de US$ 200,00 = US$ 30,00"), ("15% of 200 dollars", "en-US", "15% of US$ 200.00 = US$ 30.00"),
        ("what is $30 plus $12.50", "en-US", "$30.00 + $12.50 = $42.50"), ("três quartos de 2 quilos", "pt-BR", "3/4 de 2 quilos = 1,5 quilo"),
        ("three quarters of 2 pounds", "en-US", "3/4 of 2 pounds = 1.5 pounds"), ("half of 2 miles", "en-US", "half of 2 miles = 1 mile"),
        ("metade de 3 kg", "pt-BR", "metade de 3 kg = 1,5 kg"), ("metade de 5kg", "pt-BR", "metade de 5 kg = 2,5 kg"),
        ("R$ 87 mais R$ 10", "pt-BR", "R$ 87,00 + R$ 10,00 = R$ 97,00"), ("100 reais dividido por 3", "pt-BR", "R$ 100,00 ÷ 3 ≈ R$ 33,33"),
        ("3 vezes 12,50 reais", "pt-BR", "3 × R$ 12,50 = R$ 37,50"), ("100 reais dividido por 20 reais", "pt-BR", "R$ 100,00 ÷ R$ 20,00 = 5"),
        ("5 reais menos 8 reais", "pt-BR", "R$ 5,00 − R$ 8,00 = −R$ 3,00"), ("87 reais e 50 centavos vezes 2", "pt-BR", "R$ 87,50 × 2 = R$ 175,00"),
        ("10% de dois mil e quinhentos reais", "pt-BR", "10% de R$ 2.500,00 = R$ 250,00"), ("20% de 2 milhões de reais", "pt-BR", "20% de R$ 2.000.000,00 = R$ 400.000,00"),
        ("quanto é 3 litros mais 2 litros", "pt-BR", "3 litros + 2 litros = 5 litros"), ("metade de 7 metros", "pt-BR", "metade de 7 metros = 3,5 metros"),
        ("quanto é 20% de 50 euros", "pt-BR", "20% de € 50,00 = € 10,00"), ("quanto é um quarto de 12 metros", "pt-BR", "1/4 de 12 metros = 3 metros"),
    ])
    func sumsWithUnits(_ said: String, _ locale: String, _ expected: String) {
        let answer = SpokenArithmetic.answer(said, locale: locale)
        #expect(answer?.text == expected)
        #expect(answer?.keys == nil, "a calculator knows no units")
    }

    /// A percentage more, less or of an amount, in digits and in words.
    @Test(arguments: [
        ("Quanto é 1250 menos 18 por cento?", "pt-BR", "1.250 − 18% = 1.025"), ("mil duzentos e cinquenta menos dezoito por cento", "pt-BR", "1.250 − 18% = 1.025"),
        ("1250 - 18% =", "pt-BR", "1.250 − 18% = 1.025"), ("what is 1,250 minus 18 percent?", "en-US", "1,250 − 18% = 1,025"),
        ("Quanto é 80 mais 15 por cento?", "pt-BR", "80 + 15% = 92"), ("80 plus fifteen percent", "en-US", "80 + 15% = 92"), ("80 + 15%", "en-US", "80 + 15% = 92"),
        ("18 por cento de 1250", "pt-BR", "18% de 1.250 = 225"), ("eighteen percent of 1,250", "en-US", "18% of 1,250 = 225"),
        ("quanto fica 1250 com 18 por cento de desconto", "pt-BR", "1.250 − 18% = 1.025"), ("250 with a 20 percent discount", "en-US", "250 − 20% = 200"),
        ("how much is 250 with 20% off?", "en-US", "250 − 20% = 200"), ("250 com um desconto de 20%", "pt-BR", "250 − 20% = 200"),
        ("50 com 10% de gorjeta", "pt-BR", "50 + 10% = 55"), ("50 dollars with a 10 percent tip", "en-US", "US$ 50.00 + 10% = US$ 55.00"),
        ("200 com um aumento de 5%", "pt-BR", "200 + 5% = 210"),
        ("tira 18 por cento de 1250", "pt-BR", "1.250 − 18% = 1.025"), ("take 18 percent off 1,250", "en-US", "1,250 − 18% = 1,025"),
        ("take 20 percent off of 80", "en-US", "80 − 20% = 64"), ("take 20 percent away from 80", "en-US", "80 − 20% = 64"),
        ("aumenta 1250 em 18 por cento", "pt-BR", "1.250 + 18% = 1.475"), ("increase 1,250 by 18 percent", "en-US", "1,250 + 18% = 1,475"),
        ("diminui 200 em 5%", "pt-BR", "200 − 5% = 190"), ("reduce 200 by five percent", "en-US", "200 − 5% = 190"),
        ("acrescenta 5% a 200", "pt-BR", "200 + 5% = 210"), ("add 5 percent to 200", "en-US", "200 + 5% = 210"),
        ("87 reais menos 10%", "pt-BR", "R$ 87,00 − 10% = R$ 78,30"), ("100 reais mais 10%", "pt-BR", "R$ 100,00 + 10% = R$ 110,00"),
        ("40 menos 100%", "pt-BR", "40 − 100% = 0"),
        // Two places are enough here, unless they would show nothing.
        ("33,33 menos 7,5%", "pt-BR", "33,33 − 7,5% ≈ 30,83"), ("33.33 minus 7.5%", "en-US", "33.33 − 7.5% ≈ 30.83"), ("7,5% de 33,33", "pt-BR", "7,5% de 33,33 ≈ 2,5"),
        ("0,1% de 2", "pt-BR", "0,1% de 2 = 0,002"),
    ])
    func percentages(_ said: String, _ locale: String, _ expected: String) {
        let answer = SpokenArithmetic.answer(said, locale: locale)
        #expect(answer?.text == expected)
        #expect(answer?.keys == nil, "a calculator may take the percentage of something else")
    }

    /// Whole, it is no sum, or not a sure one.
    @Test(arguments: [
        ("10-12%", "pt-BR"), ("quanto é 1250 menos 18 por cento e quem paga", "pt-BR"), ("quanto é 1250 menos 18% mais 30", "pt-BR"), ("100 mais 50 menos 10%", "pt-BR"),
        ("1250 menos 18 por cento de 300", "pt-BR"), ("1250 menos 150%", "pt-BR"), ("1250 com 18%", "pt-BR"), ("a bateria menos 10%", "pt-BR"),
        ("aumenta o volume em 10 por cento", "pt-BR"), ("tira 10 por cento do brilho", "pt-BR"), ("aumenta 10%", "pt-BR"), ("18% off 1,250", "en-US"),
        ("increase the volume by 10 percent", "en-US"), ("take 10 percent off the price", "en-US"), ("1,250 minus 18 percent for Ana", "en-US"),
        ("10 menos 5 reais por cento", "pt-BR"),
    ])
    func aPercentageOfSomethingElseIsNot(_ said: String, _ locale: String) { #expect(SpokenArithmetic.answer(said, locale: locale) == nil) }

    @Test("anything in doubt is the model's", arguments: [
        "quanto é 10 reais em dólares", "quanto é 2 quilos em gramas", "quanto é 2 quilos mais 300 gramas", "quanto é 5 reais mais 3",
        "quanto é 2 metros vezes 3 metros", "quanto é 10 dividido por 2 reais", "10% de 87 reais mais 5",
        "metade de 37 mais 3", "metade de 5 reais em dólares", "metade da turma", "metade de 3 é minha", "um quarto de 12 metros", "um quarto de hotel",
        "vinte vinte e cinco menos 5", "cinco seis mais 2", "dez cinco vezes 2", "dois mil mil vezes 2", "10% de desconto em 87 reais",
        "15% de 200 pessoas", "dois reais e cinquenta vezes 2", "0,1% de 1 real", "1/0 de 5", "10% de 5,899 reais", "R$ 5 dólares mais 1 dólar",
        "três quartos e dois banheiros", "cinco reais", "2 mil", "dois e meio", "1/2 de 2024", "quanto é 1/2 de 2024",
    ])
    func doubtsAreLeftToTheModel(_ said: String) {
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

    /// A poem may be asked for in a note next. On the pill it is one paragraph.
    @Test func theLinesOfAnAnswerAreKept() async throws {
        let steps = try await steps(["answer \"O mar\\nacorda", "\\tcedo\\r\\n\\ne chama\""])
        #expect(steps.last == .control(.answer(PlannerAnswer(text: "O mar\nacorda cedo \n\ne chama"))))
        #expect(AnswerText.visible("O mar\nacorda cedo \n\ne chama", isComplete: true) == "O mar acorda cedo e chama")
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

    @Test(arguments: ["Quanto é 10% de 87 reais?", "metade de 37", "três quartos de 2 quilos", "dois mil e quinhentos dividido por três",
                      "Quanto é 1250 menos 18 por cento?", "Tira 18 por cento de 1250.", "Aumenta 1250 em 18 por cento.", "Take 18 percent off 1250.",
                      "Increase 1250 by 18 percent."])
    func aSumWithUnitsOrInWordsNeedsNoModel(_ said: String) async throws {
        let (steps, calls) = try await route(said, on: RoutingFixtures.snapshot(named: "mail-compose-pt")!)
        #expect(steps.count == 1)
        #expect(calls == 0)
    }

    @Test(arguments: ["com.apple.calculator", #"C:\Windows\System32\win32calc.exe"#])
    func withTheCalculatorInFrontOnlyAQuestionIsAnsweredHere(_ program: String) async throws {
        var calculator = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        calculator.app = AppRef(bundleID: program, name: "Calculadora", pid: 1)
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

    @Test(arguments: [
        "Essa pergunta sobre a população de Camberra não é algo que eu consiga responder com certeza agora.", "Não é algo que eu consiga confirmar.",
        "Isso não é algo que eu possa dizer com certeza.", "Não tenho certeza da população de Camberra.", "Infelizmente, não tenho certeza.",
        "Não tenho dados sobre isso.", "Não faço ideia.", "Desculpe. Não sei a resposta.", "Não tenho certeza, mas você pode pesquisar.",
        "I'm not sure.", "I\u{2019}m not sure about the population of Canberra.", "Sorry, I am not certain.", "That's not something I can answer right now.",
        "That is not something I can reliably confirm.", "The population of Canberra isn't something I can verify.",
    ])
    func notBeingSureIsNoAnswer(_ text: String) { #expect(UncertainAnswer.declines(text)) }

    @Test(arguments: [
        "Não, a capital é Camberra.", "Não tem como somar isso.", "I'm not a person.", "Não tenho certeza, mas são cerca de 450 mil.",
        "I'm not sure, but it is about 450,000.", "Cerca de 450 mil.", "A capital é Camberra. A população não é algo que eu saiba dizer.",
        "Voar não é algo que eu possa fazer.", "That's not a planet.", "Não estou na tela.", "The Sun is not something you can look at.",
        "Certeza é a convicção de que algo é verdade.",
    ])
    func anAnswerWithANoInItStays(_ text: String) { #expect(!UncertainAnswer.declines(text)) }

    /// Nothing of a refusal is on the pill, whatever of it has come.
    @Test(arguments: [
        "Essa pergunta sobre a população de Camberra não é algo que eu consiga responder com certeza agora.", "Isso não é algo que eu possa dizer com certeza.",
        "Não tenho certeza da população.", "That's not something I can answer right now.", "I'm not sure about the population.",
    ])
    func aRefusalIsHeldFromItsFirstWord(_ refusal: String) {
        let words = refusal.split(separator: " ")
        for count in 1...words.count {
            let shown = words.prefix(count).joined(separator: " ")
            #expect(UncertainAnswer.mayDecline(shown) || UncertainAnswer.declines(shown), "\(shown)")
        }
    }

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

@Suite("Searching for a question that goes on with the one before")
struct SearchThatGoesOnTests {
    private typealias Exchange = RecentConversation.Exchange
    private static let capital = Exchange(said: "Qual é a capital da Austrália?", outcome: .answered("A capital da Austrália é Camberra."))
    private static let english = Exchange(said: "What is the capital of Canada?", outcome: .answered("The capital of Canada is Ottawa."))
    private static let author = Exchange(said: "Quem escreveu Dom Casmurro?", outcome: .answered("Machado de Assis."))

    private func query(_ request: String, _ earlier: [Exchange]) -> String? {
        Self.query(of: UncertainAnswer.searchPage(for: request, after: earlier))
    }
    private static func query(of page: URL?) -> String? {
        page.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value }
    }

    @Test(arguments: [
        ("E qual é a moeda de lá?", "capital da Austrália moeda"), ("E quantos habitantes ela tem?", "capital da Austrália quantos habitantes tem"),
        ("E quantos habitantes ela tem.", "capital da Austrália quantos habitantes tem"), ("E a população?", "capital da Austrália a população"),
        ("e qual é a população?", "capital da Austrália população"), ("Quantos anos ela tem?", "capital da Austrália Quantos anos tem"),
    ])
    func thePersonsWordsOfBothAreSearchedFor(_ request: String, _ expected: String) {
        #expect(query(request, [Self.capital]) == expected)
        // What came in between only went on with it as well.
        let between = Exchange(said: "E onde ela fica?", outcome: .answered("No sudeste do país."))
        #expect(query(request, [Self.capital, between]) == expected)
    }

    @Test(arguments: [
        ("And how many people live there?", "capital of Canada how many people live"), ("And what currency do they use?", "capital of Canada what currency do use"),
        ("How far is it from Boston?", "capital of Canada How far is from Boston"), ("and what is its population?", "capital of Canada population"),
    ])
    func inEnglishToo(_ request: String, _ expected: String) { #expect(query(request, [Self.english]) == expected) }

    @Test func neverWithWhatTheModelAnswered() {
        for request in ["E onde ele nasceu?", "E quantos livros ele escreveu?"] {
            let words = query(request, [Self.author]) ?? ""
            #expect(words.contains("Dom Casmurro") && !words.contains("Machado"))
        }
    }

    /// A question that says all of it is searched for by itself.
    @Test(arguments: [
        ("E quem ganhou o jogo do Palmeiras ontem?", "quem ganhou o jogo do Palmeiras ontem"), ("e qual é a moeda do Japão?", "qual é a moeda do Japão"),
        ("quem ganhou o jogo do Palmeiras ontem?", "quem ganhou o jogo do Palmeiras ontem"), ("And who won the game last night?", "who won the game last night"),
        ("How many people are there in Peru?", "How many people are there in Peru"), ("É verdade que vai chover amanhã?", "É verdade que vai chover amanhã"),
    ])
    func aWholeQuestionIsAlone(_ request: String, _ expected: String) {
        #expect(query(request, [Self.capital]) == expected)
        #expect(query(request, []) == expected)
    }

    @Test func somethingDoneInBetweenIsAnotherSubject() {
        for done in ["abre o YouTube", "apaga ela"] {
            #expect(query("E qual é a moeda de lá?", [Self.capital, Exchange(said: done, outcome: .did(["click \"X\""]))]) == nil, "\(done)")
        }
    }

    @Test func looseWordsAreNeverSearchedFor() {
        for request in ["E qual é a moeda de lá?", "quantos habitantes ela tem?", "And how many people live there?", "e em Londres?"] {
            #expect(query(request, []) == nil, "\(request)")
            #expect(query(request, [Exchange(said: "abre o YouTube", outcome: .did(["open-url https://www.youtube.com/"]))]) == nil, "\(request)")
            #expect(query(request, [Self.capital, Exchange(said: "Quanto é 20 vezes 30?", outcome: .answered("20 × 30 = 600"), thread: SpokenArithmetic.answer("Quanto é 20 vezes 30?", locale: "pt-BR").map { .sum($0.value) })]) == nil)
        }
        for past in [[], [Self.english]] {
            #expect(query("is it raining in Paris?", past) == "is it raining in Paris")
            #expect(query("what time is it in Paris?", past) == "what time is it in Paris")
        }
        // With nothing before, "it" may be anything: as it always was.
        #expect(query("How far is it from Boston?", []) == "How far is it from Boston")
    }

    @Test(arguments: [
        ("E quantas páginas ele tem?", "o que diz o contrato da Acme?"), ("E quem escreveu ele?", "o que está escrito aqui?"),
        ("E onde ela mora?", "de quem é o CPF 529.982.247-25?"), ("E o que tem na planilha dele?", "Quem escreveu Dom Casmurro?"), ("e quem fez isso?", "Quem escreveu Dom Casmurro?"),
    ])
    func whatIsThePersonsStaysHere(_ request: String, _ before: String) {
        #expect(UncertainAnswer.searchPage(for: request, after: [Exchange(said: before, outcome: .answered("Texto inventado."))]) == nil)
    }

    private func steps(_ request: String, _ planned: [PlannedStep], _ earlier: [Exchange] = [capital]) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        for try await step in UncertainAnswer.searched(makePlannedStream(planned), for: request, earlier: earlier, generation: 1) { steps.append(step) }
        return steps
    }
    private func search(_ query: String) throws -> PlannedStep {
        .action(ActionStep(id: UUID(), action: .openURL(try #require(SearchSites.webSearchPage(for: query))), origin: .planner,
                           provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1)))
    }
    private func opened(_ steps: [PlannedStep]) -> [String?] {
        steps.compactMap { if case let .action(step) = $0, case let .openURL(page) = step.action { Self.query(of: page) } else { nil } }
    }

    @Test func aRefusalBecomesASearchThatMakesSense() async throws {
        let refusal = "Essa pergunta sobre a população de Camberra não é algo que eu consiga responder com certeza agora."
        let done = try await steps("E quantos habitantes ela tem?", [.answering(PlannerAnswer(text: "Essa pergunta")), .control(.answer(PlannerAnswer(text: refusal)))])
        #expect(opened(done) == ["capital da Austrália quantos habitantes tem"] && done.count == 2 && done.last == .control(.done))
    }

    @Test func theModelsOwnSearchIsKeptUnlessItCopiedTheWords() async throws {
        for copied in ["E qual é a moeda de lá", "qual é a moeda de lá", "moeda de lá"] {
            #expect(opened(try await steps("E qual é a moeda de lá?", [try search(copied)])) == ["capital da Austrália moeda"], "\(copied)")
        }
        for named in ["moeda da Austrália", "população de Camberra"] {
            #expect(opened(try await steps("E qual é a moeda de lá?", [try search(named)])) == [named])
        }
        #expect(opened(try await steps("quem ganhou o jogo ontem?", [try search("quem ganhou o jogo ontem")])) == ["quem ganhou o jogo ontem"])
        let site = PlannedStep.action(ActionStep(id: UUID(), action: .openURL(URL(string: "https://www.example.com/?q=moeda+de+l%C3%A1")!), origin: .planner,
                                                 provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false, snapshotGeneration: 1)))
        #expect(try await steps("E qual é a moeda de lá?", [site]) == [site])
    }

    /// After a refusal or a search, the next question still goes on with the subject.
    @Test func theBlockNeverShowsARefusal() throws {
        let builder = PlannerPromptBuilder()
        let refused = Exchange(said: "E quantos habitantes ela tem?", outcome: .answered("Não é algo que eu consiga responder."))
        let block = try #require(builder.earlierBlock([Self.capital, refused], for: "E qual é a moeda de lá?"))
        #expect(block.contains("not answered") && !block.contains("consiga"))
        let answered = try #require(builder.earlierBlock([Self.capital], for: "E qual é a moeda de lá?"))
        func closing(_ block: String) -> String? { block.components(separatedBy: "</earlier>").last }
        let searched = Exchange(said: "E quantos habitantes ela tem?", outcome: .did(["open-url https://www.google.com/search?q=a"]))
        #expect(closing(try #require(builder.earlierBlock([Self.capital, searched], for: "E qual é a moeda de lá?"))) == closing(answered))
        let opened = Exchange(said: "abre o YouTube", outcome: .did(["open-url https://www.youtube.com/"]))
        #expect(closing(try #require(builder.earlierBlock([opened], for: "procura gatos lá"))) != closing(answered))
        // The three last exchanges fit, with answers as long as one sentence is.
        let long = String(repeating: "palavra ", count: 9), three = (1...3).map { Exchange(said: "Pergunta \($0)?", outcome: .answered(long)) }
        let full = try #require(builder.earlierBlock(three, for: "E onde fica?"))
        #expect(full.utf8.count <= PlannerPromptBuilder.earlierByteBudget && (1...3).allSatisfy { full.contains("Pergunta \($0)?") })
        // A name in the closing line was once taken for the subject.
        #expect(closing(answered)?.contains("Paris") == false)
    }
}
