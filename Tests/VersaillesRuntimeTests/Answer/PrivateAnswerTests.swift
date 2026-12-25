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
        "Chegou e-mail novo?", "que horas a Ana combinou comigo?", "que horas é a minha reunião mesmo?", "quem me ligou hoje", "o que eu tenho amanhã", "tô livre na sexta",
        "que dia a gente marcou o jantar", "quando ficou marcada a reunião", "cadê a foto do Beto", "onde eu salvei o contrato", "did Sam write back", "am I free on Friday",
        "what time is my flight again", "what do I have tomorrow", "where did I save the budget",
    ])
    func isNeverSearchedFor(_ request: String) { #expect(UncertainAnswer.searchPage(for: request) == nil) }

    @Test(arguments: [
        "quem ganhou o jogo do Palmeiras ontem", "qual a previsão do tempo para amanhã", "qual a nota de corte do Enem", "que documentos preciso para tirar passaporte",
        "como escrever um contrato de aluguel", "quanto custa uma agenda", "how do I write a formal email", "what documents do I need for a visa",
        "qual a cotação do dólar", "o que é um contrato social", "who won the game last night", "qual a nota do filme Duna",
        "que dia ficou marcado o jogo do Flamengo", "tem voo pra Lisboa amanhã", "tem jogo hoje", "chegou o iPhone novo", "quem mandou a carta de Natal do Papa",
        "do I need a visa for Japan", "is there a pharmacy nearby",
    ])
    func aQuestionForTheWebStillIs(_ request: String) { #expect(UncertainAnswer.searchPage(for: request)?.host == "www.google.com") }

    private func steps(_ request: String, _ texts: [String]) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        let stream = makePlannedStream(texts.map { .answering(PlannerAnswer(text: $0)) } + [.control(.answer(PlannerAnswer(text: texts.last ?? "")))])
        for try await step in UncertainAnswer.searched(stream, for: request, generation: 1) { steps.append(step) }
        return steps
    }

    private static func search(_ words: String, on page: String = "https://www.google.com/search") throws -> PlannedStep {
        var parts = try #require(URLComponents(string: page))
        parts.queryItems = [URLQueryItem(name: "q", value: words)]
        return .action(LoopTestFixtures.step(.openURL(try #require(parts.url)), origin: .planner))
    }

    private func told(_ request: String, _ planned: [PlannedStep]) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        for try await step in UncertainAnswer.searched(makePlannedStream(planned), for: request, generation: 1) { steps.append(step) }
        return steps
    }

    /// The model searches the web for them of its own: who they meet and when is told to nobody.
    @Test("What only the person has is not searched for by the model either", arguments: [
        "que horas a Ana combinou comigo?", "que horas é a minha reunião mesmo?", "Chegou e-mail novo?", "procura o e-mail da Ana", "cadê a planilha de gastos", "o que eu marquei pra sexta",
        "did Sam write back?", "when is my next flight?", "what do I have tomorrow", "find the email from Sam", "where did I save the budget",
    ])
    func theModelDoesNotSearchForIt(_ request: String) async throws {
        for page in ["https://www.google.com/search", "https://google.com/search"] {
            let said = try await told(request, [try Self.search(request, on: page), .control(.done)])
            #expect(said == [.control(.answer(PlannerAnswer(text: SpokenMessages.notFoundOnTheScreen()))), .control(.done)])
        }
        // The app that keeps them is opened, and so is their mail on the web.
        let mail = PlannedStep.action(LoopTestFixtures.step(.openURL(try #require(URL(string: "https://mail.google.com/mail/u/0/#search/ana"))), origin: .planner))
        let calendar = PlannedStep.action(LoopTestFixtures.step(.openApplication(name: "Calendar"), origin: .planner))
        #expect(try await told(request, [calendar, mail]) == [calendar, mail])
    }

    @Test("What anybody may know, or is asked of the web by name, is searched for as it always was", arguments: [
        "quem ganhou o jogo ontem", "quando está marcado o jogo do Flamengo", "como recuperar arquivos apagados", "como organizar minhas fotos", "qual o melhor app pra minhas fotos",
        "por que minhas mensagens não chegam", "procura na internet a foto da Lua", "pesquisa no google a agenda do Lula", "procura uma receita de bolo", "tem jogo hoje",
        "how to recover deleted photos", "best app for my photos", "find a recipe for bread", "what's on TV tonight", "who won the game last night",
        "quando foi marcada a prova do Enem", "a visita do Papa está marcada pra quando", "quantos gols a gente marcou ontem", "o que diz a nota do Banco Central", "tem WhatsApp pra iPad",
        "tenho que fazer exame de sangue em jejum", "qual a previsão do tempo pra minha viagem", "how many goals did Messi get today", "who did the president call today",
        "procura os documentos necessários pra tirar visto", "busca os documentos exigidos pra casar no civil", "como tá o meu voo LA 3040", "find the documents I need for a visa",
        "is there a free email service", "any good email apps", "do I have to pay taxes", "anota nas minhas notas quem leva o bolo", "write in my notes who brings the cake",
    ])
    func theModelSearchesForTheRest(_ request: String) async throws {
        #expect(!UncertainAnswer.isOfThePerson(request))
        let search = try Self.search("palavras do pedido")
        #expect(try await told(request, [search]).contains(search))
    }

    @Test("A page opened for words nobody said is not opened in the middle of a message", arguments: [
        "faz um e-mail pro Caio avisando que a reunião mudou pra sexta", "escreve um e-mail pra Ana sobre o orçamento", "me lembra de comprar pilha", "renomeia o contrato pra proposta",
        "make an email for Paula saying I'll be late",
    ])
    func nothingSaidIsSearchedFor(_ request: String) async throws {
        let click = PlannedStep.action(LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.fieldE2.id), button: .left, count: 1), origin: .planner))
        #expect(try await told(request, [try Self.search("TERMS"), click]) == [click])
        #expect(try await told(request, [try Self.search("placeholder"), click]) == [click])
    }

    /// Told that it was not found, somebody who asked for a reminder would be left with none.
    @Test(arguments: ["me avisa às nove que eu tenho consulta", "remind me tomorrow that I have a meeting"])
    func aReminderOfThemIsNoQuestion(_ request: String) { #expect(!UncertainAnswer.isOfThePerson(request)) }

    @Test func whatAMessageIsAboutMayBeSearchedFor() async throws {
        for (request, words) in [("escreve um e-mail pra Ana com a cotação do dólar", "cotação dólar hoje"), ("send an email to Sam with the weather for tomorrow", "weather tomorrow"),
                                 // What "isso" is may have been said before.
                                 ("escreve um e-mail pra Ana sobre isso", "final da Copa"), ("quem ganhou o Oscar", "melhor filme academia")] {
            let search = try Self.search(words)
            #expect(try await told(request, [search]) == [search], "\(request)")
        }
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
        // The same of what is theirs and in front: only the search is left out.
        let mine = try await steps("o que diz o meu último e-mail", ["Não consigo ver o fim do e-mail."])
        #expect(mine.last == .control(.answer(PlannerAnswer(text: "Não consigo ver o fim do e-mail."))))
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
