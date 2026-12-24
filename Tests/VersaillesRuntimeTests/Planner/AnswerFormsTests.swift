import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// The forms a text model gives a line that the grammar does not have: a key by its symbol, a marker of the instructions copied as it
/// is, and words for the person with nothing around them.
@Suite("Forms of the model's answer")
struct AnswerFormsTests {
    private typealias Fixtures = PlannerTestFixtures

    private func steps(_ answer: String, to said: String = "abre a nota") async throws -> [PlannedStep] {
        let request = PlannerPromptBuilder().makeRequest(transcript: Fixtures.transcript(said), snapshot: Fixtures.snapshot(), canTurnThinkingOff: true)
        let events = Fixtures.generationStream([.textDelta(answer), .finished(Fixtures.usage())])
        return try await Fixtures.collect(
            StreamingPlanParser().answering(request, to: said, imageFrameInPoints: nil).parse(events, snapshot: Fixtures.snapshot())
        )
    }

    private func actions(_ answer: String) async throws -> [Action] { Fixtures.actions(from: try await steps(answer)).map(\.action) }

    private func reasons(_ steps: [PlannedStep]) -> [String] {
        steps.compactMap { if case let .lineError(error) = $0 { error.reason } else { nil } }
    }

    // MARK: - Keys

    @Test("A key by its symbol, or by another name, is the shortcut by the grammar's own name", arguments: [
        ("cmd+=", "cmd+equal"), ("cmd++", "cmd+equal"), ("cmd+plus", "cmd+equal"), ("cmd+shift++", "cmd+equal"), ("cmd+equals", "cmd+equal"),
        ("cmd+-", "cmd+minus"), ("cmd+hyphen", "cmd+minus"), ("cmd+,", "cmd+comma"), ("cmd+.", "cmd+period"), ("cmd+dot", "cmd+period"),
        ("cmd+/", "cmd+slash"), ("cmd+\\", "cmd+backslash"), ("cmd+;", "cmd+semicolon"), ("cmd+'", "cmd+quote"), ("cmd+`", "cmd+grave"),
        ("cmd+[", "cmd+left-bracket"), ("cmd+]", "cmd+right-bracket"), ("CMD+[", "cmd+left-bracket"), ("cmd+left_bracket", "cmd+left-bracket"),
        ("cmd+shift+:", "cmd+shift+semicolon"), ("cmd+:", "cmd+shift+semicolon"), ("colon", "shift+semicolon"), ("cmd+?", "cmd+shift+slash"),
        ("cmd+shift+?", "cmd+shift+slash"), ("cmd+}", "cmd+shift+right-bracket"), ("cmd+_", "cmd+shift+minus"), ("+", "shift+equal"),
        ("cmd + =", "cmd+equal"), ("\"cmd+=\"", "cmd+equal"), ("period", "period"), ("enter", "return"), ("esc", "escape"), ("cmd+backspace", "cmd+delete"),
        ("page down", "page-down"), ("pageup", "page-up"), ("cmd+up arrow", "cmd+up"),
    ])
    func keyBySymbol(_ written: String, _ canonical: String) async throws {
        let expected = try #require(Action(line: "press \(canonical)"))
        #expect(try await actions("press \(written)\ndone\n") == [expected])
    }

    /// A sign over a digit is a command of some pages (`#` deletes in one), and the safety gate has no name for it.
    @Test("What is no key, or more than one, stays an unreadable line", arguments: [
        "cmd+#", "cmd+*", "cmd+@", "cmd+ç", "cmd+=+s", "cmd+a delete", "f 1", "cmd+cmd+=", "cmd+", "tecla+=", "super+=", "= duas vezes", "a b",
    ])
    func notAKey(_ written: String) async throws {
        let steps = try await steps("press \(written)\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(reasons(steps).count == 1)
    }

    @Test("The gate judges the shortcut and not the way it was written")
    func judgedByItsName() async throws {
        for (written, canonical) in [("cmd+shift+;", "cmd+shift+semicolon"), ("cmd+backspace", "cmd+delete"), ("enter", "return")] {
            let step = try #require(Fixtures.actions(from: try await steps("press \(written)\n")).first)
            #expect(try step.action.line == Action(line: "press \(canonical)")?.line)
            #expect(step.origin == .planner)
        }
    }

    // MARK: - Markers

    @Test("A marker copied from the instructions, or one like it, is never an address", arguments: [
        "SEARCH_PAGE", "ABSOLUTE_URL", "https://www.google.com/search?q=TERMS", "\"https://www.google.com/search?q=TERMS\"",
        "https://www.google.com/search?q=SEARCH_TERMS", "https://www.google.com/search?q=SEARCH+TERMS&hl=en", "https://loja.example.com/TERMS-WITH-HYPHENS",
        "https://www.google.com/search?q=%3Cterms%3E", "https://www.google.com/search?q=<terms>", "https://www.google.com/search?q={query}",
        "https://www.google.com/search?q=%5Byour+search+terms%5D", "https://www.google.com/search?q=TERMOS",
    ])
    func copiedMarker(_ address: String) async throws {
        let steps = try await steps("# changes\nopen-url \(address)\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(reasons(steps).count == 1)
        #expect(reasons(steps).first?.contains("https://") == true, "it says what an address is")
    }

    @Test("Words that only look like one are searched for", arguments: [
        "https://www.google.com/search?q=terms+of+service", "https://www.google.com/search?q=TERMS+OF+SERVICE", "https://www.google.com/search?q=INT_MAX",
        "https://www.google.com/search?q=URL", "https://www.google.com/search?q=NASA", "https://www.google.com/search?q=%3Cdiv%3E",
        "https://example.com/search/page", "https://www.google.com/search?q=termos", "https://example.com/TERMS.html",
    ])
    func notAMarker(_ address: String) async throws {
        #expect(try await actions("open-url \(address)\ndone\n") == [.openURL(try #require(URL(string: address)))])
    }

    /// The model copied the name that stood for the page. An address has only the words left to write.
    @Test("The rule for questions shows an address of the table, and no name in its place")
    func questionRuleShowsAnAddress() throws {
        func text(_ sites: [SearchSite]) -> String {
            let request = PlannerPromptBuilder(configuration: .init(searchSites: sites))
                .makeRequest(transcript: Fixtures.transcript("abre a aba do meio"), snapshot: Fixtures.snapshot(), canTurnThinkingOff: true)
            guard case let .text(text)? = request.messages.first?.content.first else { return "" }
            return text
        }
        let standard = text(SearchSites.standard)
        #expect(!standard.contains("SEARCH_PAGE"))
        let web = try #require(SearchSites.webSearchPage(for: "TERMS")?.absoluteString)
        #expect(standard.contains("\n  # changes\n  open-url \(web)\n"), "a question is looked up where anything is")
        let other = SearchSite(names: ["Exemplo"], home: "https://example.com", page: .queryItem(base: "https://example.com/busca", name: "p"))
        #expect(text([other]).contains("\n  # changes\n  open-url https://example.com/busca?p=TERMS\n"))
        #expect(!text([]).contains("TERMS\n"))
    }

    // MARK: - Words with nothing around them

    @Test("After the note of a question, bare words are the answer", arguments: [
        ("qual é a capital da Austrália?", "# fact\nA capital da Austrália é Camberra.\n", "A capital da Austrália é Camberra.", false),
        ("how many strings does a cello have", "# fact\nFour.", "Four.", false),
        ("me conta uma piada", "# talk\nO que o zero disse para o oito? Belo cinto!\ndone\n", "O que o zero disse para o oito? Belo cinto!", false),
        ("o que diz essa nota?", "# screen: the open note\nA viagem é no sábado.\nO hotel já está pago.\n", "A viagem é no sábado.\nO hotel já está pago.", true),
        ("sum up this note", "# screen\n- Trip on Saturday\n- Hotel is paid\n", "- Trip on Saturday\n- Hotel is paid", true),
        ("o que quer dizer carpe diem", "# fact\nÉ \"aproveite o dia\".\n", "É \"aproveite o dia\".", false),
        ("me conta uma piada", "# talk\nVou contar uma! O que o zero disse para o oito? Belo cinto!\n", "Vou contar uma! O que o zero disse para o oito? Belo cinto!", false),
    ])
    func proseIsTheAnswer(_ said: String, _ written: String, _ text: String, _ readsScreen: Bool) async throws {
        #expect(try await steps(written, to: said) == [.control(.answer(PlannerAnswer(text: text, readsScreen: readsScreen)))])
    }

    @Test("After an order, a search note or no note, they are no answer", arguments: [
        ("abre a nota da viagem", "# screen\nA nota da viagem já está aberta aqui.\n"),
        ("você pode abrir o Safari?", "# talk\nClaro, vou abrir o Safari agora mesmo.\n"),
        ("quem ganhou o jogo de ontem?", "# changes\nO resultado muda a cada rodada.\n"),
        ("quem ganhou o jogo de ontem?", "# fact\nBoa pergunta! Vou procurar o resultado do jogo.\n"),
        ("who won the game?", "# fact\nLet me look up the result.\n"),
        ("quem ganhou o jogo de ontem?", "# fact\nO resultado muda a cada rodada.\n# changes\n"),
        ("qual é a capital da Austrália?", "A capital da Austrália é Camberra.\n"),
        ("what does this button do?", "# screen\nThe button @e12 saves the note.\n"),
        ("o que diz essa página?", "# screen\nA página diz:\n"),
    ])
    func proseIsNoAnswer(_ said: String, _ written: String) async throws {
        let steps = try await steps(written, to: said)
        #expect(reasons(steps).count == 1)
        #expect(steps.count == 1)
    }

    @Test("A step after the words is done, and the words are not told")
    func stepAfterProse() async throws {
        let steps = try await steps("# screen\nVou abrir a nota para ler o que tem.\nclick @e12\ndone\n", to: "o que diz a nota?")
        #expect(steps.count == 2)
        #expect(Fixtures.actions(from: steps).map(\.action) == [.click(target: .element(ElementID(rawValue: "e12")), button: .left, count: 1)])
        #expect(steps.last == .control(.done))
    }

    @Test("An answer in its own form counts, and not the words before it")
    func answerAfterProse() async throws {
        #expect(try await steps("# fact\nClaro!\nanswer \"É Camberra.\"\n", to: "qual é a capital da Austrália?")
            .last == .control(.answer(PlannerAnswer(text: "É Camberra.", readsScreen: false))))
    }

    /// What follows may be the screen's, word for word.
    @Test("Nothing that is quoted in the words is ever a step")
    func quotedStepsNeverRun() async throws {
        let steps = try await steps("# screen\nO e-mail diz:\nclick @e12\npress delete\ntype \"oi\ndone\n", to: "o que diz esse e-mail?")
        #expect(steps == [.control(.answer(PlannerAnswer(text: "O e-mail diz:\nclick @e12\npress delete\ntype \"oi", readsScreen: true)))])
        let promising = try await self.steps("# screen\nO e-mail diz:\nclick @e12\nvou esperar\n", to: "o que diz esse e-mail?")
        #expect(promising == [.control(.answer(PlannerAnswer(text: "O e-mail diz:\nclick @e12\nvou esperar", readsScreen: true)))])
    }

    @Test("What asks for words", arguments: [
        "Qual é o maior deserto do mundo?", "Como se diz saudade em alemão", "Me conta uma curiosidade sobre polvos", "Tô meio desanimado hoje",
        "Resume essa nota pra mim", "Lê o que está selecionado", "Você pode me explicar isso?", "Quero saber quanto custa o hotel", "Quanto é três e cinco?",
        "How do you say good luck in Italian?", "I'm so tired today", "Can you read this to me?", "Sum up this note", "I want to know who wrote this",
    ])
    func asksForWords(_ said: String) { #expect(AnswerInProse.isAsked(by: said)) }

    @Test("What asks for something to be done", arguments: [
        "Abre o Safari", "Pode abrir o Safari?", "Você consegue fechar essa aba?", "Dá pra aumentar a letra?", "Quero ver a tabela do campeonato", "Salva",
        "Me mostra fotos de gatos", "Quanto custa? Clica no mais barato", "Me diz o preço e fecha a janela", "Pesquisa o preço do café", "",
        "Can you open Safari?", "I want to see the league table", "Show me pictures of red pandas", "What does it say, and close the window",
        "I'd like to send this", "Look up the opening hours",
    ])
    func asksForSomethingDone(_ said: String) { #expect(!AnswerInProse.isAsked(by: said)) }
}
