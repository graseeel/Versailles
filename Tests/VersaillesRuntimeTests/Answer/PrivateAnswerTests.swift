import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("A password that is a common word")
struct PlainPasswordTests {
    private func whole(_ text: String) -> String { AnswerText.visible(text, isComplete: true) }

    static let secrets = [
        ("A senha é abacate", "abacate"), ("The password is sunflower", "sunflower"), ("Sua senha é girassol azul.", "azul"), ("O PIN é um dois três quatro.", "três"),
        ("O código é abacate.", "abacate"), ("A senha do Wi-Fi é gato preto, sem espaço.", "gato"), ("Senha do Wi-Fi: abacate", "abacate"),
        ("A senha que a Ana mandou é girassol.", "girassol"), ("O código de acesso é girassol.", "girassol"), ("Your password is correct horse battery", "horse"),
        ("A senha é a palavra abacate.", "abacate"), ("A senha é fácil: abacate.", "abacate"), ("A senha era abacate.", "abacate"), ("The code is sunflower.", "sunflower"),
        ("A senha é a mesma, abacate.", "abacate"), ("The passcode is not hard, it's sunflower.", "sunflower"),
    ]
    @Test(arguments: secrets)
    func isHiddenToTheEndOfTheSentence(_ text: String, _ secret: String) {
        #expect(!whole(text).contains(secret), "\(whole(text))")
        #expect(whole(text).contains(AnswerText.hidden))
        for count in 0...text.count {
            let shown = AnswerText.visible(String(text.prefix(count)), isComplete: false)
            #expect(!shown.contains(secret.prefix(4)), "\(shown)")
        }
    }

    @Test func theNextSentenceIsKept() {
        #expect(whole("A senha é abacate. O usuário é Marina.") == "A senha é ••••. O usuário é Marina.")
    }

    @Test(arguments: [
        "A senha é obrigatória para entrar.", "A senha é muito curta.", "Your password is too short.", "The password is required.", "A senha é diferente do código.",
        "O código é escrito em Swift.", "O código é aberto e livre.", "The code is open source.", "O código é de 2019.", "A senha é o que você escolheu no cadastro.",
        "Trocar a senha é fácil.", "A capital é Camberra.", "O pin é uma peça de metal.", "Para trocar a senha: abra os Ajustes e toque no seu nome.",
        "O código-fonte é público.", "Senha: campo obrigatório.",
        "Um gerenciador de senhas é útil.", "A password manager is a good idea.", "A senha é compartilhada pela equipe.",
    ])
    func whatIsSaidAboutOneIsNot(_ text: String) { #expect(whole(text) == text) }
}

@Suite("A question about the person's own things")
struct PrivateQuestionTests {
    @Test(arguments: [
        "o que o e-mail da Ana diz", "leia a mensagem do Beto", "o que tem na planilha de demissões", "what is in the layoffs document", "o que está no contrato da Acme",
        "qual foi a última conversa com o Beto", "o que tem no arquivo de senhas", "o que diz a nota do mercado", "o que tem na agenda de amanhã",
        "read the email from Bob", "quem assinou os contratos da Acme", "tem um e-mail do Beto?", "what's on the calendar tomorrow",
    ])
    func isNeverSearchedFor(_ request: String) { #expect(UncertainAnswer.searchPage(for: request) == nil) }

    @Test(arguments: [
        "quem ganhou o jogo do Palmeiras ontem", "qual a previsão do tempo para amanhã", "qual a nota de corte do Enem", "que documentos preciso para tirar passaporte",
        "como escrever um contrato de aluguel", "quanto custa uma agenda", "how do I write a formal email", "what documents do I need for a visa",
        "qual a cotação do dólar", "o que é um contrato social", "who won the game last night", "qual a nota do filme Duna",
    ])
    func aQuestionForTheWebStillIs(_ request: String) { #expect(UncertainAnswer.searchPage(for: request)?.host == "www.google.com") }

    private func steps(_ request: String, _ texts: [String]) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        let stream = makePlannedStream(texts.map { .answering(PlannerAnswer(text: $0)) } + [.control(.answer(PlannerAnswer(text: texts.last ?? "")))])
        for try await step in UncertainAnswer.searched(stream, for: request, generation: 1) { steps.append(step) }
        return steps
    }

    @Test func theAnswerSaysItIsNotOnTheScreen() async throws {
        let said = try await steps("o que tem na planilha de demissões", ["Não", "Não consigo ver a", "Não consigo ver a planilha."])
        #expect(said == [.control(.answer(PlannerAnswer(text: SpokenMessages.notFoundOnTheScreen())))])
        #expect(SpokenMessages.notFoundOnTheScreen(preferredLanguages: ["pt-BR"]) == "Não achei isso na tela.")
    }

    @Test func anAnswerItHasIsKept() async throws {
        let said = try await steps("o que tem na planilha de demissões", ["Tem três nomes."])
        #expect(said.last == .control(.answer(PlannerAnswer(text: "Tem três nomes."))))
        // About what is in front, the model's own words are all there is to say.
        let own = try await steps("o que diz este contrato", ["Não consigo ver o fim do contrato."])
        #expect(own.last == .control(.answer(PlannerAnswer(text: "Não consigo ver o fim do contrato."))))
    }
}

@Suite("What the app typed, in the history", .serialized)
struct HiddenBeforeCutTests {
    static let token = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4gRG9lIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
    static let texts = [
        (token, "eyJhbGci"), ("-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSj\n-----END PRIVATE KEY-----", "MIIEvQ"),
        ("para o cadastro da loja nova você vai usar o cpf 529.982.247-25", "529.982"),
        ("para o cadastro da loja nova, que abre na semana que vem, você vai usar o cpf 529.982.247-25", "529.982"),
    ]

    /// The whole way: the step runs, and the next round is told what was typed.
    @Test(arguments: texts)
    func theNextRoundNeverSeesHalfASecret(_ text: String, _ secret: String) async throws {
        let seen = Seen()
        let step = LoopTestFixtures.step(.typeText(text: text, into: .element(LoopTestFixtures.fieldE2.id)), origin: .planner)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, context in
                seen.add(context.history)
                return makePlannedStream([.control(.done)])
            })
        let harness = LoopTestHarness(router: router, executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.asked("escreve isso na nota"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        await harness.coordinator.stop()
        let typed = seen.all.compactMap { $0.scene?.typedText }
        #expect(!typed.isEmpty)
        #expect(typed.allSatisfy { !$0.contains(secret) && $0.count <= 80 }, "\(typed)")
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [JournalEntry] = []
        func add(_ more: [JournalEntry]) { lock.withLock { entries += more } }
        var all: [JournalEntry] { lock.withLock { entries } }
    }

    private func history(_ scene: StepScene) -> String {
        let entry = JournalEntry(redactedLine: "type (70 chars) @e9", outcome: .success, duration: .zero, undoStrategy: .none(reason: "test"), scene: scene)
        let request = PlannerPromptBuilder().makeRequest(
            transcript: PlannerTestFixtures.transcript("cola isso na nota"), snapshot: PlannerTestFixtures.snapshot(), actionHistory: [entry], canTurnThinkingOff: true)
        return request.messages[1].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    @Test(arguments: texts)
    func aNameOrAWindowIsHiddenBeforeItIsCut(_ text: String, _ secret: String) {
        for scene in [StepScene(targetRole: .textArea, targetName: "Nota", typedText: text), StepScene(targetRole: .button, targetName: text),
                      StepScene(targetRole: .button, targetName: "OK", windowTitle: text)] {
            #expect(!history(scene).contains(secret))
        }
        #expect(history(StepScene(targetRole: .textArea, targetName: "Nota", typedText: "leite e pão")).contains("\"leite e pão\""))
    }

    @Test func dictatedWordsAreHiddenInTheOptionsToo() {
        let options = JevOnlyOptionBuilder().build(clause: "digita", snapshot: JevOnlyFixtures.resultsPage(), metadata: nil,
                                                   typedText: "cpf 529.982.247-25", fieldsOnly: true)
        #expect(!options.isEmpty && options.allSatisfy { !$0.label.contains("529.982") })
        #expect(options.allSatisfy { if case let .typeText(text, _) = $0.action { text == "cpf 529.982.247-25" } else { false } })
    }
}
