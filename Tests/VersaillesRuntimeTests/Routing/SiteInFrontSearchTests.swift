import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// With a site of the table in front, a search runs on this Mac only when the words say what to look for and that the site has it. The
/// rest is of what is on the screen, or of somebody in the room, and the model tells.
@Suite("A search with a site in front")
struct SiteInFrontSearchTests {
    private struct Outcome: CustomStringConvertible {
        var actions: [Action]
        var isLocal: Bool
        var modelCalls: Int
        var page: URL? {
            guard case let .openURL(url)? = actions.first, actions.count == 1 else { return nil }
            return url
        }
        /// What was looked for, wherever the site writes it.
        var query: String? {
            guard let page, let parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
            return parts.queryItems?.first?.value ?? page.lastPathComponent.replacingOccurrences(of: "-", with: " ")
        }
        var isTheModels: Bool { !isLocal && page == nil && modelCalls >= 1 }
        var description: String { "\(page?.absoluteString ?? "\(actions)") local=\(isLocal) model=\(modelCalls)" }
    }

    private static let shop = ("Fone de ouvido sem fio | Mercado Livre", "mercadolivre.com.br/fone-de-ouvido/p/X1")
    private static let amazon = ("Fone de ouvido em oferta", "amazon.com.br/dp/X1")
    private static let youTube = ("Início - YouTube", "youtube.com")
    private static let gitHub = ("exemplo/projeto: um exemplo", "github.com/exemplo/projeto")
    private static let wikipedia = ("Vulcão – Wikipédia, a enciclopédia livre", "pt.wikipedia.org/wiki/Vulcão")
    private static let news = ("Notícias de hoje", "example.com/noticias")
    private static let maps = ("Google Maps", "google.com/maps/@-8.05,-34.9,15z")

    private static func route(
        _ said: String, on page: (title: String, address: String), field: String? = nil, opened: String? = nil,
        heard: (Transcript) -> Transcript = { $0 }
    ) async throws -> Outcome {
        var elements = [OrdinalFixtures.element("u", .textField, "Endereço", x: 300, y: 10, width: 600, rawRole: "AXTextField", value: page.address),
                        OrdinalFixtures.element("t1", .staticText, "Um texto qualquer", x: 20, y: 200)]
        if let field {
            elements.append(OrdinalFixtures.element("s9", .textField, nil, x: 300, y: 100, width: 300, rawRole: "AXSearchField",
                                                    placeholder: "Pesquisar", value: field.isEmpty ? nil : field))
        }
        let front = AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 77), windowTitle: page.title,
                                          elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
        var context = RouterSessionContext(sessionOpen: true, snapshotGeneration: 1)
        if let opened { context.earlier = [RecentConversation.Exchange(said: "abre o site", outcome: .did(["open-url \(opened)"]))] }
        let decider = FakeDecisionProvider(answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])])
        let writer = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let decision = try await TurnRouterEngine(decisionProvider: decider, generator: writer, plannerSpeculationEnabled: false).route(
            transcript: heard(OrdinalFixtures.transcript(said)), snapshot: front, screenImage: nil, context: context, speculated: nil)
        var (actions, isLocal): ([Action], Bool) = ([], false)
        switch decision {
        case let .steps(steps, _, .local): (actions, isLocal) = (steps.map(\.action), true)
        case let .planned(stream, _): for try await _ in stream {}
        default: break
        }
        return Outcome(actions: actions, isLocal: isLocal, modelCalls: await decider.recordedRequests().count + writer.recordedRequests().count)
    }

    // MARK: - Which one, and no thing

    @Test("Words that only say which one are of what is in front", arguments: [
        "Procura um mais barato", "busca um azul", "procura um igual a esse", "procura um mais em conta", "busca uma maior", "procura um bem menor",
        "busca um parecido", "procura um de couro", "procura uns mais novos", "procura um que tenha frete grátis", "busca uma preta", "busca um com desconto",
        "procura outro parecido", "busca outra mais barata", "procura algo mais barato", "procura um por menos de cem reais", "busca um usado",
        "procura uma capa pra esse celular", "find a cheaper one", "find a red one", "find one in blue", "find another one", "find something cheaper",
        "find a smaller one with free shipping", "find one like this", "find cheaper ones", "find one that fits",
    ])
    func whichOne(_ said: String) async throws {
        for site in [Self.shop, Self.amazon] {
            // With the field of the site in view, nothing is typed in it either.
            for field in [nil, ""] {
                let outcome = try await Self.route(said, on: site, field: field)
                #expect(outcome.isTheModels, "\(said): \(outcome)")
            }
        }
    }

    @Test("An order to search is one, whatever it is for", arguments: ["pesquisa capa pra esse celular", "pesquisa a música desse filme"])
    func aCaseForThisPhone(_ said: String) async throws {
        for field in [nil, ""] {
            let outcome = try await Self.route(said, on: Self.amazon, field: field)
            #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said): \(outcome)")
        }
    }

    @Test("An order to search that goes on after which one says what to look for, on any page", arguments: [
        "pesquisa os melhores do ano", "pesquisa algo pra dor de cabeça", "pesquisa alguma coisa pra fazer em Santos", "pesquisa maior de idade",
        "pesquisa o mais rápido do mundo", "Pesquisar as piores de 2026", "googla os maiores do mundo", "pesquisa na internet os melhores do ano",
        "procura na internet algo pra dor de cabeça", "pesquisa os melhores desta semana", "search for bigger than us", "search for something to eat in Porto",
        "google the best of the year", "look up the fastest in the world",
    ])
    func whichOnesOfWhat(_ said: String) async throws {
        for page in [Self.news, Self.amazon, Self.youTube] {
            for field in [nil, ""] {
                let outcome = try await Self.route(said, on: page, field: field)
                #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said) on \(page.1): \(outcome)")
            }
        }
    }

    @Test("One that stops there, or that only points at something, is still of what is in front", arguments: [
        "pesquisa um mais barato", "pesquisa outro", "pesquisa os mais novos", "pesquisa um igual a esse", "pesquisa um parecido com esse",
        "pesquisa um igual a esse celular", "pesquisa um mais barato que esse aí",
        "search for a cheaper one", "search for something cheaper", "search for something like this one", "search for one like that",
    ])
    func whichOneAlone(_ said: String) async throws {
        for page in [Self.news, Self.amazon] {
            for field in [nil, ""] {
                let outcome = try await Self.route(said, on: page, field: field)
                #expect(outcome.isTheModels, "\(said) on \(page.1): \(outcome)")
            }
        }
    }

    /// "Pesquisa sobre o Arthur Morgan": the article is of the sentence. In an encyclopedia the name alone opens its page.
    @Test("The name goes without the article of the sentence, and with its own", arguments: [
        ("pesquisa sobre o Arthur Morgan", "Arthur Morgan"), ("Pesquisa sobre a Marie Curie.", "Marie Curie"), ("search about the Beatles", "Beatles"),
        ("pesquisa O Senhor dos Anéis", "O Senhor dos Anéis"), ("pesquisa sobre O Globo", "O Globo"), ("search for The Last of Us", "The Last of Us"),
    ])
    func withoutTheArticle(_ said: String, _ name: String) async throws {
        for page in [Self.wikipedia, Self.news, Self.youTube] {
            for field in [nil, "", "vulcão"] {
                let outcome = try await Self.route(said, on: page, field: field)
                #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said) on \(page.1): \(outcome)")
                if outcome.page == nil {
                    #expect(outcome.actions.contains { if case .setValue(_, name) = $0 { true } else if case .typeText(name, _) = $0 { true } else { false } }, "\(said) on \(page.1): \(outcome)")
                } else {
                    #expect(outcome.query == name, "\(said) on \(page.1): \(outcome)")
                }
            }
        }
    }

    /// Written as it was heard, "o cortiço" may be the book: a list of what there is does less harm than the page of something else.
    @Test("What may be a name in lowercase keeps the article it was said with, in an encyclopedia too", arguments: [
        ("pesquisa sobre o cortiço", "o cortiço"), ("pesquisa sobre a fazenda", "a fazenda"), ("pesquisa o clone", "o clone"), ("search about the solar system", "the solar system"),
        ("pesquisa sobre a fotossíntese", "a fotossíntese"), ("pesquisa the Office", "the Office"), ("search for the Office", "Office"),
        ("pesquisa o que é fotossíntese", "o que é fotossíntese"), ("pesquisa sobre A Fazenda", "A Fazenda"),
    ])
    func commonThings(_ said: String, _ name: String) async throws {
        for field in [nil, ""] {
            let outcome = try await Self.route(said, on: Self.wikipedia, field: field)
            #expect(outcome.modelCalls == 0 && (outcome.query == name || outcome.actions.first == .typeText(text: name, into: .element(ElementID(rawValue: "s9")))), "\(said): \(outcome)")
        }
    }

    @Test("What a page has of what it shows is not looked for in the site", arguments: [
        "procura uma avaliação ruim", "busca um pedido de novembro", "procura um comentário sobre a bateria", "busca um vendedor melhor",
        "procura um tamanho maior", "procura um tamanho 42", "procura uma boa avaliação", "find a review about the battery", "find a bad review",
        "find a bigger size", "find a comment about the sound", "find an order from November", "find a better seller",
    ])
    func ofThePage(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.shop)
        #expect(outcome.isTheModels, "\(said): \(outcome)")
    }

    @Test("In a shop, with no article too", arguments: ["procura avaliações ruins", "busca comentários sobre a bateria", "find reviews about the battery"])
    func ofThePageWithNoArticle(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.amazon)
        #expect(outcome.isTheModels, "\(said): \(outcome)")
    }

    @Test("A thing to look for is looked for, whatever is said of it", arguments: [
        ("procura um fone", "um fone"), ("busca uma cadeira azul", "uma cadeira azul"), ("find a red chair", "a red chair"),
        ("procura um fone mais barato", "um fone mais barato"), ("busca uma mesa de madeira", "uma mesa de madeira"), ("procura uma boa cadeira", "uma boa cadeira"),
        ("procura um carregador", "um carregador"), ("procura uma laranja lima", "uma laranja lima"), ("find a printer", "a printer"),
        ("find a phone charger", "a phone charger"), ("find a size 10 shoe", "a size 10 shoe"), ("procura uma mesa de tamanho médio", "uma mesa de tamanho médio"),
        ("procura um suporte para comentários", "um suporte para comentários"),
        ("busca fone azul", "fone azul"), ("procura um Galaxy", "um Galaxy"), ("find a Bigger Bang", "a Bigger Bang"),
        ("search for One Piece", "One Piece"), ("search for Something by the Beatles", "Something by the Beatles"),
        ("find something about jazz", "something about jazz"), ("procura jogos desta semana", "jogos desta semana"),
    ])
    func aThing(_ said: String, _ query: String) async throws {
        let outcome = try await Self.route(said, on: Self.amazon)
        #expect(outcome.isLocal && outcome.modelCalls == 0 && outcome.page?.host() == "www.amazon.com.br" && outcome.query == query, "\(said): \(outcome)")
    }

    // MARK: - What no site has

    @Test("One word in the middle does not take the search from the site", arguments: [
        ("procura capa de telefone da Samsung", "mercadolivre"), ("pesquisa placa de endereço", "mercadolivre"), ("pesquisa telefone da Samsung", "mercadolivre"),
        ("pesquisa quadro com horário de funcionamento", "mercadolivre"),
        ("search for weather station", "amazon"), ("search Google Pixel case", "amazon"), ("search for phone number stickers", "amazon"),
        ("search for Where Is My Mind", "youtube"), ("search for Weather Report", "youtube"), ("pesquisa extreme weather", "youtube"),
        ("search for a weather API repository", "github"),
    ])
    func theSiteKeepsIt(_ said: String, _ site: String) async throws {
        let page = [Self.shop, Self.amazon, Self.youTube, Self.gitHub].first { $0.1.hasPrefix(site) }!
        let outcome = try await Self.route(said, on: page)
        #expect(outcome.isLocal && outcome.modelCalls == 0 && outcome.page?.host()?.contains(site) == true, "\(said): \(outcome)")
    }

    @Test("How to get somewhere inside something else is for the model to tell", arguments: [
        "pesquisa como chegar no End no Minecraft", "search for how to get to the End in Minecraft",
    ])
    func aPlaceInAGame(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.youTube)
        #expect(outcome.isTheModels, "\(said): \(outcome)")
    }

    @Test("What no site has still goes to the web", arguments: [
        "pesquisa telefone da farmácia", "pesquisa qual o telefone da farmácia", "pesquisa como chegar em Olinda", "pesquisa a previsão do tempo em Recife",
        "pesquisa se vai chover amanhã", "pesquisa farmácia perto de mim", "pesquisa Detran horário de funcionamento", "search for weather in Porto",
        "search for the weather tomorrow", "search for Porto weather", "search for coffee near me", "search for the library opening hours", "search for where is Bariloche",
    ])
    func theWeb(_ said: String) async throws {
        for site in [Self.youTube, Self.wikipedia] {
            let outcome = try await Self.route(said, on: site)
            #expect(outcome.isLocal && outcome.page?.host() == "www.google.com", "\(said): \(outcome)")
        }
    }

    @Test("And from a shop go the weather, the way and what is near", arguments: [
        "pesquisa previsão do tempo em Recife", "pesquisa farmácia perto de mim", "pesquisa como chegar em Olinda", "search for the weather in Porto",
    ])
    func theWebFromAShop(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.shop)
        #expect(outcome.isLocal && outcome.page?.host() == "www.google.com", "\(said): \(outcome)")
    }

    // MARK: - Google's other pages, and other countries

    @Test("Google's maps are not its search", arguments: [
        "procura uma farmácia", "find a pharmacy", "busca posto de gasolina", "pesquisa farmácia", "search for gas stations",
    ])
    func maps(_ said: String) async throws {
        for (page, field) in [(Self.maps, "praia"), (Self.maps, ""), (Self.maps, nil), (("farmácia - Google Maps", "www.google.com/maps/search/x"), "farmácia")] {
            let outcome = try await Self.route(said, on: page, field: field)
            #expect(outcome.isTheModels, "\(said) \(field ?? "-"): \(outcome)")
        }
    }

    @Test("Its home page and its results are", arguments: ["procura uma farmácia", "find a pharmacy", "busca posto de gasolina", "pesquisa farmácia"])
    func itsSearch(_ said: String) async throws {
        for address in ["google.com", "https://www.google.com/", "google.com/search?q=praia", "www.google.com.br/search?q=x&tbm=isch", "google.com/webhp?hl=pt"] {
            let outcome = try await Self.route(said, on: ("praia - Pesquisa Google", address))
            #expect(outcome.isLocal && outcome.modelCalls == 0 && outcome.page?.path() == "/search", "\(said) \(address): \(outcome)")
        }
        let web = try await Self.route("pesquisa farmácia na internet", on: Self.maps)
        #expect(web.isLocal && web.page?.host() == "www.google.com", "\(web)")
    }

    @Test("The search goes out where the site is", arguments: [
        ("amazon.com/dp/X1", "https://www.amazon.com/s?k="), ("https://www.amazon.com/", "https://www.amazon.com/s?k="),
        ("www.amazon.co.uk/dp/X1", "https://www.amazon.co.uk/s?k="), ("amazon.es", "https://www.amazon.es/s?k="),
        ("amazon.com.br/dp/X1", "https://www.amazon.com.br/s?k="),
        ("en.wikipedia.org/wiki/Volcano", "https://en.wikipedia.org/w/index.php?search="), ("https://es.wikipedia.org/wiki/X", "https://es.wikipedia.org/w/index.php?search="),
        ("pt.wikipedia.org", "https://pt.wikipedia.org/w/index.php?search="), ("wikipedia.org", "https://pt.wikipedia.org/w/index.php?search="),
        ("www.wikipedia.org", "https://pt.wikipedia.org/w/index.php?search="),
    ])
    func whereItIs(_ address: String, _ search: String) async throws {
        for said in ["pesquisa camera", "procura um camera", "search for camera"] {
            let outcome = try await Self.route(said, on: ("Uma página", address), field: "velho")
            #expect(outcome.page?.absoluteString.hasPrefix(search) == true, "\(said) \(address): \(outcome)")
        }
    }

    // MARK: - GitHub

    @Test("One loose word does not make it GitHub's", arguments: [
        ("pesquisa código do banco Nubank", "código do banco Nubank"), ("pesquisa código de rastreio dos Correios", "código de rastreio dos Correios"),
        ("search for promo code for Nike", "promo code for Nike"), ("pesquisa projeto de lei 1234", "projeto de lei 1234"),
        ("search for the latest issue of the magazine", "the latest issue of the magazine"), ("search for science project ideas", "science project ideas"),
    ])
    func looseWords(_ said: String, _ query: String) async throws {
        let outcome = try await Self.route(said, on: Self.gitHub)
        #expect(outcome.isLocal && outcome.page?.host() == "www.google.com" && outcome.query == query, "\(said): \(outcome)")
    }

    @Test("What is said to be of a repository is", arguments: [
        ("pesquisa o repositório swift-testing", "swift-testing"), ("search for the swift-testing repo", "swift-testing"),
        ("pesquisa o código-fonte do Doom", "Doom"), ("search for the source code of Doom", "Doom"), ("search for Doom source code", "Doom"),
        ("search for pull requests about parsing", "pull requests about parsing"),
    ])
    func ofARepository(_ said: String, _ query: String) async throws {
        let outcome = try await Self.route(said, on: Self.gitHub)
        #expect(outcome.isLocal && outcome.page?.host() == "github.com" && outcome.query == query, "\(said): \(outcome)")
    }

    @Test("Just opened by request, it takes any search, with its words whole", arguments: [
        ("pesquisa projeto de lei 1234", "projeto de lei 1234"), ("pesquisa código de conduta", "código de conduta"), ("pesquisa o projeto swift-testing", "swift-testing"),
        ("procura o projeto de um compilador", "um compilador"), ("pesquisa o código do Doom", "Doom"),
    ])
    func justOpened(_ said: String, _ query: String) async throws {
        let outcome = try await Self.route(said, on: ("GitHub", "github.com"), opened: "https://github.com")
        #expect(outcome.isLocal && outcome.page?.host() == "github.com" && outcome.query == query, "\(said): \(outcome)")
    }

    // MARK: - Said to somebody in the room

    private static let toSomebody = ["Busca o Pedro na natação", "busca a Marina às seis", "procura um lugar pra estacionar", "find a seat", "procura uma cadeira pra sua avó"]

    private static func overheard(_ transcript: Transcript, isJudged: Bool = true, conversation: ConversationSound? = nil) -> Transcript {
        var transcript = transcript
        (transcript.providerID, transcript.origin, transcript.conversation) = ("apple-speech", .openMicrophone, conversation)
        (transcript.isJudgedRequest, transcript.soundWhileSaid) = (isJudged, conversation == .playing)
        return transcript
    }

    @Test("With nobody called, an open microphone opens no search by itself", arguments: toSomebody)
    func inTheRoom(_ said: String) async throws {
        for site in [Self.youTube, Self.shop, ("Google", "google.com")] {
            for heard in [{ Self.overheard($0) }, { Self.overheard($0, isJudged: false) }, { Self.overheard($0, conversation: .playing) }] as [(Transcript) -> Transcript] {
                let outcome = try await Self.route(said, on: site, heard: heard)
                #expect(outcome.page == nil && !outcome.isLocal, "\(said): \(outcome)")
            }
        }
    }

    @Test("Called by name, by the shortcut or in a conversation they opened, it does", arguments: ["procura um fone", "find a red chair"])
    func called(_ said: String) async throws {
        for origin in [RequestOrigin.typed, .shortcut, .wakePhrase] {
            let outcome = try await Self.route(said, on: Self.amazon) { heard in
                var heard = heard
                (heard.providerID, heard.origin) = ("apple-speech", origin)
                return heard
            }
            #expect(outcome.isLocal && outcome.page?.host() == "www.amazon.com.br", "\(origin) \(said): \(outcome)")
        }
        for isJudged in [true, false] {
            let open = try await Self.route(said, on: Self.amazon) { Self.overheard($0, isJudged: isJudged, conversation: .silence) }
            #expect(open.isLocal && open.page?.host() == "www.amazon.com.br", "\(said): \(open)")
        }
        let byName = try await Self.route("Versailles, " + said, on: Self.amazon) { Self.overheard($0, isJudged: false) }
        #expect(byName.isLocal && byName.page?.host() == "www.amazon.com.br", "\(said): \(byName)")
    }

    @Test("After the first words of a conversation, a name with its article may be of somebody in the room", arguments: [
        "Busca o Pedro na natação", "busca a Marina Lopes", "Procura o Rafael", "Procura a Dona Célia pra mim",
    ])
    func namedInAConversation(_ said: String) async throws {
        for site in [Self.youTube, Self.shop] {
            for field in [nil, ""] {
                let later = try await Self.route(said, on: site, field: field) { Self.overheard($0, conversation: .silence) }
                #expect(later.isTheModels, "\(said): \(later)")
            }
            // Its first words, and the ones with the name, are said to the assistant.
            let first = try await Self.route(said, on: site) { Self.overheard($0, isJudged: false, conversation: .silence) }
            #expect(first.isLocal && first.page != nil, "\(said): \(first)")
            let byName = try await Self.route("Versailles, " + said, on: site) { Self.overheard($0, conversation: .silence) }
            #expect(byName.isLocal && byName.page != nil, "\(said): \(byName)")
        }
    }

    @Test("There, a thing is still looked for at once", arguments: ["procura um fone", "busca uma cadeira azul", "pesquisa o Pedro Álvares Cabral", "find a red chair"])
    func thingInAConversation(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.amazon) { Self.overheard($0, conversation: .silence) }
        #expect(outcome.isLocal && outcome.modelCalls == 0, "\(said): \(outcome)")
    }

    @Test("A search that has no article is as it was", arguments: ["pesquisa fone sem fio", "procura fone sem fio", "search for wireless headphones"])
    func withNoArticle(_ said: String) async throws {
        let outcome = try await Self.route(said, on: Self.amazon) { Self.overheard($0) }
        #expect(outcome.isLocal && outcome.page?.host() == "www.amazon.com.br", "\(said): \(outcome)")
    }
}
