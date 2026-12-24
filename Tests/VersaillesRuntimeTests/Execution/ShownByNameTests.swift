import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

private func said(_ text: String) -> Transcript {
    let now = Date(timeIntervalSince1970: 1)
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
}

/// A page of videos in rows of three, as the home of a video site draws them: the title is a link in a heading that ends with its
/// length, and under it the channel and a line with how many saw it.
enum Shelf {
    typealias Card = (title: String, owner: String)

    static let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
    static let cards: [Card] = [
        ("Gato tenta abrir a geladeira", "KamiKit"), ("Como fazer pão em casa", "Cozinha da Lia"), ("Oceano", "Djavan"),
        ("Por Supuesto (Clipe Oficial)", "Marina Sena"), ("Tour pela nave do jogo", "Nerd Cabuloso"), ("Treino de pernas sem sair de casa", "Força Total"),
    ]

    static func element(
        _ id: String, _ role: ElementRole, _ label: String?, _ frame: Rect, raw: String? = nil, value: String? = nil, parent: String? = nil
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw ?? "AX\(role.rawValue.prefix(1).uppercased())\(role.rawValue.dropFirst())",
                      label: label, value: value, frame: frame, isEnabled: true, actions: ["AXPress"], parent: parent.map { ElementID(rawValue: $0) }, app: browser)
    }

    static func page(_ cards: [Card] = cards, title: String = "VideoTube", ads: Set<Int> = [], extra: [ScreenElement] = []) -> AccessibilitySnapshot {
        var elements = [element("web", .other, nil, Rect(x: 0, y: 80, width: 1_400, height: 850), raw: "AXWebArea")]
        for (index, card) in cards.enumerated() {
            let x = 200 + Double(index % 3) * 360, y = 100 + Double(index / 3) * 330
            elements.append(element("p\(index)", .link, nil, Rect(x: x, y: y, width: 340, height: 190), parent: "web"))
            elements.append(element("h\(index)", .other, nil, Rect(x: x + 48, y: y + 200, width: 290, height: 40), raw: "AXHeading", parent: "web"))
            elements.append(element("t\(index)", .link, card.title + " \(index + 3) minutos e 21 segundos", Rect(x: x + 48, y: y + 200, width: 290, height: 40), parent: "h\(index)"))
            elements.append(element("v\(index)", .link, card.owner, Rect(x: x, y: y + 202, width: 36, height: 36), parent: "web"))
            elements.append(element("c\(index)", .link, card.owner, Rect(x: x + 48, y: y + 244, width: 120, height: 18), parent: "web"))
            elements.append(element("s\(index)", .staticText, nil, Rect(x: x + 48, y: y + 264, width: 200, height: 18), value: ads.contains(index) ? "Patrocinado" : "12 mil visualizações", parent: "web"))
        }
        return AccessibilitySnapshot(app: browser, windowTitle: title, elements: elements + extra, capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    /// The page a search opens: one result under another.
    static func results(_ cards: [Card], title: String) -> AccessibilitySnapshot {
        let elements = cards.enumerated().flatMap { index, card in
            let y = 217 + Double(index) * 267
            return [
                element("h\(index)", .other, nil, Rect(x: 690, y: y, width: 280, height: 24), raw: "AXHeading"),
                element("t\(index)", .link, card.title + " \(index + 3) minutos", Rect(x: 690, y: y, width: 280, height: 24), parent: "h\(index)"),
                element("c\(index)", .link, card.owner, Rect(x: 722, y: y + 54, width: 120, height: 18)),
            ]
        }
        return AccessibilitySnapshot(app: browser, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    static func play(_ text: String, on page: AccessibilitySnapshot? = nil) -> PlayByName? {
        PlayByName.read(said(text), front: browser, windowTitle: page?.windowTitle)
    }

    /// The card found for `text`, by its number; nil when none or more than one is.
    static func found(_ text: String, on page: AccessibilitySnapshot = page()) -> Int? {
        guard let play = play(text, on: page), case let .one(item) = ShownByName(page).find(play) else { return nil }
        return Int(item.element.id.rawValue.dropFirst())
    }
}

@Suite("What the page already lists: found by name")
struct ShownByNameTests {
    @Test("by its title or by whose it is, pointed at or not, in many ways of asking", arguments: [
        ("coloque esse vídeo do KamiKit ali", 0), ("coloca o vídeo do KamiKit", 0), ("toca KamiKit", 0),
        ("coloca esse vídeo do gato que tá aparecendo na tela", 0), ("bota aquele vídeo da geladeira aí", 0),
        ("por favor coloque aquele vídeo da Cozinha da Lia", 1), ("toca esse vídeo do pão em casa ali em cima", 1),
        ("toca Djavan", 2), ("toca uma música do Djavan", 2), ("toca Oceano do Djavan aí pra mim", 2), ("toca aquele som do Djavan", 2), ("toca do Djavan aí", 2),
        ("toca essa aí do Djavan", 2), ("põe a música Por Supuesto da Marina Sena", 3), ("toca esse vídeo da nave que eu estou vendo", 4),
        ("toca o treino de pernas", 5), ("coloca o vídeo da geladeira", 0), ("bota aí aquele vídeo da geladeira", 0), ("coloca pra mim o vídeo do KamiKit", 0), ("play that KamiKit video", 0), ("play this video by KamiKit", 0),
        ("play that one by Djavan over there", 2), ("please play this song by Marina Sena", 3), ("play the video from Nerd Cabuloso right here", 4),
    ])
    func byTitleOrOwner(_ text: String, _ card: Int) {
        #expect(Shelf.found(text) == card)
    }

    @Test("a name heard as other words that sound like it", arguments: [
        ("Coloque esse vídeo do Came Kit ali.", 0), ("coloca o vídeo do Kami Kite", 0), ("toca Kami Kit", 0), ("coloque esse vídeo do Kit Games ali", 0),
        ("toca Kit Games", 0), ("play that Cammy Kit video", 0), ("toca esse vídeo do Came Kit da geladeira", 0), ("toca De Javan", 2), ("toca DJ Avan", 2),
        ("toca a música Por Su Posto da Marina Cena", 3), ("play this one by Marina Senna", 3), ("coloca esse vídeo da Cosinha da Lia", 1),
    ])
    func byItsSound(_ text: String, _ card: Int) {
        #expect(Shelf.found(text) == card)
    }

    @Test("another name, a short word or a part of the name is nobody there", arguments: [
        "toca Caetano Veloso", "coloca o vídeo do rato", "toca Marina Lima", "toca pão", "toca casa", "toca Nave Mãe", "coloca esse vídeo do Marcelo ali",
        "toca a música Pernambuco", "coloque esse vídeo do pato", "toca Lia", "toca 12 mil", "play Cat Stevens", "play that Mariah Carey video", "toca 21 segundos", "coloca esse vídeo do Nerd Cabeludo",
        "toca Geladeira", "coloca a música Pernas", "play Nave",
    ])
    func nobodyThere(_ text: String) {
        #expect(Shelf.found(text) == nil)
        #expect(Shelf.play(text).map { ShownByName(Shelf.page()).find($0) } == ShownByName.Finding.none)
    }

    @Test("only a list of things to play: the same words in a page of news, a title or a message are none", arguments: ["toca Djavan", "coloca esse vídeo do Djavan ali"])
    func aPageWithTheWordIsNoList(_ text: String) throws {
        let news = OrdinalFixtures.chrome() + (0..<4).map { index in
            OrdinalFixtures.element("n\(index)x", .link, ["Djavan anuncia nova turnê pelo país", "Prefeitura muda trânsito no centro", "Chuva forte chega na sexta-feira", "Time vence fora de casa"][index],
                                    x: 200, y: 200 + Double(index) * 120)
        }
        let page = AccessibilitySnapshot(app: Shelf.browser, windowTitle: "Notícias", elements: news, capturedAt: Date(timeIntervalSince1970: 1))
        #expect(ShownByName(page).items.isEmpty)
        #expect(ShownByName(page).find(try #require(Shelf.play(text))) == ShownByName.Finding.none)
    }

    @Test func pictures() {
        // A page that reads out no length: the pictures with one drawn on them, and the channel beside.
        #expect(ShownByName(Cards.page()).items.map(\.element.id.rawValue) == ["t1", "t2", "t3"])
        #expect(ShownByName(Cards.page(duration: false)).items.isEmpty)
        #expect(ShownByName(Cards.photos(columns: 3)).items.isEmpty)
    }

    @Test func anAdIsNotTakenNorWhatIsBelowTheFold() {
        #expect(Shelf.found("toca Djavan", on: Shelf.page(ads: [2])) == nil)
        let long = Shelf.cards + [("Aula de violão", "Djavanear"), ("Quintal", "Zeca Pagodinho"), ("Panela velha", "Sérgio Reis")]
        #expect(Shelf.found("toca Zeca Pagodinho", on: Shelf.page(long)) == nil)
    }

    @Test("two that sound as close are a doubt; one written as it was said is not")
    func twoAlike() throws {
        let page = Shelf.page([("Gato dorme", "KamiKit"), ("Pão de queijo", "Kami Kitte"), ("Oceano", "Djavan")])
        let heard = try #require(Shelf.play("coloque esse vídeo do Came Kit ali"))
        guard case let .several(items) = ShownByName(page).find(heard) else { Issue.record("a doubt was settled"); return }
        #expect(items.map(\.title) == ["Gato dorme", "Pão de queijo"])
        #expect(Shelf.found("coloque esse vídeo do KamiKit ali", on: page) == 0)
    }

    @Test func aNameThatEndsInAnotherVowelIsAnotherPerson() {
        let page = Shelf.page([("Aula de violão", "Marcela"), ("Aula de canto", "Fernando Luz"), ("Oceano", "Djavan"), ("Oceano", "Djavan")])
        #expect(Shelf.found("coloca esse vídeo da Marcela ali", on: page) == 0)
        #expect(Shelf.found("coloca esse vídeo do Marcelo ali", on: page) == nil)
        #expect(Shelf.found("toca Fernanda Luz", on: page) == nil)
        // The same thing listed twice is no doubt.
        #expect(Shelf.found("coloca o vídeo do Djavan", on: page) == 2)
    }

    @Test("several by the same person: the thing itself said, any of them is it; only whose it is, the person says which")
    func severalByOne() throws {
        let page = Shelf.page([("Adele - Hello", "Adele"), ("Adele - Easy On Me (Oficial)", "Adele"), ("Adele - Easy On Me karaokê", "Canta Junto"), ("Easy On Me - Adele", "Som Bom")])
        #expect(Shelf.found("coloca a música Easy On Me da Adele", on: page) == 1)
        let whose = try #require(Shelf.play("coloca o vídeo da Adele"))
        guard case .several = ShownByName(page).find(whose) else { Issue.record("one of many was taken"); return }
        #expect(ShownByName(page).offer(for: whose) != nil)
        // "Toca Adele" takes any: its search opens, as ever, and nothing is asked.
        #expect(ShownByName(page).offer(for: try #require(Shelf.play("toca Adele"))) == nil)
    }
}

extension ShownByNameTests {
    @Test("a karaoke, a cover or a live take is not the song named; it is what was pointed at, or the only one by that person", arguments: [
        ("coloca a música Evidências do Chitãozinho", nil), ("toca Oceano do Djavan", nil), ("coloca esse vídeo de Evidências ali", 0), ("toca o karaokê de Evidências", 0),
        ("coloca o vídeo do Djavan", 1), ("toca Djavan", 1), ("play Yesterday", 2), ("toca Beatles", 2),
    ] as [(String, Int?)])
    func otherVersions(_ text: String, _ card: Int?) {
        let page = Shelf.page([("Evidências - Chitãozinho (karaokê)", "Canta Junto"), ("Djavan - Oceano (Ao Vivo)", "Djavan"), ("The Beatles - Yesterday [Remastered]", "Discoteca")])
        #expect(Shelf.found(text, on: page) == card)
    }
}

@Suite("Play by name: what points at the screen")
struct PointedPlayTests {
    @Test("the name without the words that point", arguments: [
        ("coloque esse vídeo do KamiKit ali", "KamiKit"), ("Coloque esse vídeo do Came Kit ali.", "Came Kit"), ("bota aquele clipe da Marina Sena aí", "Marina Sena"),
        ("toca essa música do Djavan que está aparecendo", "Djavan"), ("coloca o vídeo do KamiKit que tá na tela", "KamiKit"), ("toca esse vídeo ali do KamiKit", "KamiKit"),
        ("coloca o vídeo do gato bem ali embaixo", "gato"), ("coloca o vídeo do KamiKit aqui", "KamiKit"), ("toca aquela do Djavan", "Djavan"),
        ("coloca esse vídeo do KamiKit pra mim ali", "KamiKit"), ("bota aí pra mim aquele vídeo do KamiKit", "KamiKit"), ("coloca por favor o vídeo do KamiKit que está aparecendo", "KamiKit"),
        ("play that KamiKit video", "KamiKit"), ("play that one by KamiKit", "KamiKit"), ("play the song by Adele that is showing", "Adele"), ("put on this video from KamiKit please", "KamiKit"),
    ])
    func points(_ text: String, _ name: String) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.isPointed == true)
        #expect(play?.page == nil)
    }

    @Test("names that only look as if they pointed are searched whole", arguments: [
        ("toca Esse Cara Sou Eu", "Esse Cara Sou Eu"), ("toca Estou Aqui", "Estou Aqui"), ("play Wish You Were Here", "Wish You Were Here"), ("play wish you were here", "wish you were here"),
        ("coloca o vídeo da luta do Muhammad Ali", "luta do Muhammad Ali"), ("toca Aquele Abraço do Gilberto Gil", "Aquele Abraço do Gilberto Gil"), ("play This Is America", "This Is America"),
        ("toca Djavan aí", "Djavan"), ("toca a música Que País É Esse", "Que País É Esse"),
        ("toca por supuesto", "por supuesto"), ("toca Agora Só Falta Você", "Agora Só Falta Você"), ("coloca aí a música Oceano do Djavan", "Oceano do Djavan"),
    ])
    func names(_ text: String, _ name: String) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.isPointed == false)
        #expect(play?.page != nil)
    }

    @Test("with no name it is the model's, as ever", arguments: [
        "coloca essa música", "toca esse vídeo ali", "coloca o vídeo que está aparecendo", "toca o da esquerda", "toca a de cima", "play that one", "play this video",
    ])
    func noName(_ text: String) {
        #expect(Shelf.play(text) == nil)
    }

    @Test func oneWordOfWhoseItIsIsSearchedNowhere() {
        let play = Shelf.play("coloca o vídeo do casamento")
        #expect(play?.query == "casamento")
        #expect(play?.page == nil)
        #expect(play?.isPointed == false)
        #expect(Shelf.play("coloca o vídeo do Caetano Veloso")?.page != nil)
    }
}

/// The picture of the screen and what was asked about it.
private actor Jev: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "jev"), kind = ProviderKind.decision, displayName = "Jev"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)
    private let answer: DecisionAnswer?
    private(set) var asked: [DecisionRequest] = []

    init(_ answer: DecisionAnswer?) { self.answer = answer }

    func warmUp() async {}
    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        asked.append(request)
        guard let answer else { throw CocoaError(.fileNoSuchFile) }
        return DecisionResponse(answers: [DecisionBatchBuilder.QuestionKey.pointedItem: answer], usage: DecisionUsage(model: "jev", latency: .zero))
    }
}

@Suite("What the page already lists: through the router")
struct ShownByNameRoutingTests {
    /// "open", "press <id>", the question asked, or "model".
    private func outcome(_ text: String, on page: AccessibilitySnapshot = Shelf.page(), jev: Jev? = nil, image: Bool = true) async throws -> String {
        let engine = TurnRouterEngine(decisionProvider: jev)
        let route = try await engine.route(
            transcript: said(text), snapshot: page,
            screenImage: image ? ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10) : nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil)
        switch route {
        case let .steps(steps, _, _):
            return steps.map { step in
                switch step.action {
                case .openURL: "open"
                case let .click(.element(id), _, _): "press " + id.rawValue + (step.rationale == PlayByName.shownRationale && step.origin == .planner ? "" : "?")
                default: "other"
                }
            }.joined(separator: ", ")
        case let .unableToDecide(message, _): return message
        default: return "model"
        }
    }

    private static let which = SpokenMessages.whichToPlay(Shelf.cards.map(\.title), naming: 3)

    @Test("the one in view is pressed, with no search and no model", arguments: [
        ("coloque esse vídeo do Came Kit ali", "press t0"), ("coloca o vídeo do KamiKit", "press t0"), ("toca Djavan", "press t2"), ("coloca a música Por Supuesto da Marina Sena", "press t3"),
        ("play that KamiKit video", "press t0"),
    ])
    func pressed(_ text: String, _ done: String) async throws {
        let jev = Jev(nil)
        #expect(try await outcome(text, jev: jev) == done)
        #expect(await jev.asked.isEmpty)
    }

    @Test("not in view and not pointed at: its search opens, and nobody is asked", arguments: ["toca Caetano Veloso", "coloca a música Evidências", "toca Marina Lima", "play Hello by Adele"])
    func searched(_ text: String) async throws {
        let jev = Jev(.choice(key: "item_1", scores: ["item_1": 1]))
        #expect(try await outcome(text, jev: jev) == "open")
        #expect(await jev.asked.isEmpty)
    }

    @Test func pointedAtAndNotFoundTheDecisionModelLooksOnce() async throws {
        let jev = Jev(.choice(key: "item_5", scores: ["item_5": 0.95]))
        #expect(try await outcome("coloca esse vídeo do Astronauta ali", jev: jev) == "press t4")
        let asked = try #require(await jev.asked.first)
        #expect(await jev.asked.count == 1)
        #expect(asked.questions.keys.sorted() == [DecisionBatchBuilder.QuestionKey.pointedItem])
        #expect(asked.evidence.map(\.key) == [DecisionBatchBuilder.EvidenceKey.utterance, DecisionBatchBuilder.EvidenceKey.screenImage])
        guard case let .choice(options, allowNone)? = asked.questions.values.first?.kind else { Issue.record("no choice"); return }
        #expect(allowNone)
        #expect(options.map(\.key) == (1...6).map { "item_\($0)" })
        #expect(options[4].label.hasPrefix("Tour pela nave do jogo | Nerd Cabuloso"))
    }

    @Test("not sure, none of them, no answer or no decision model: the person says which, and no search opens", arguments: [
        .choice(key: "item_5", scores: ["item_5": 0.6, "item_1": 0.4]), .choice(key: "none", scores: ["none": 0.99]), .choice(key: nil, scores: [:]), .choice(key: "item_9", scores: ["item_9": 1]), nil,
    ] as [DecisionAnswer?])
    func inDoubt(_ answer: DecisionAnswer?) async throws {
        #expect(try await outcome("coloca esse vídeo do Astronauta ali", jev: Jev(answer)) == Self.which)
        #expect(try await outcome("coloca esse vídeo do Astronauta ali", image: false) == Self.which)
    }

    @Test func twoAlikeAreAskedAboutWithNoModel() async throws {
        let page = Shelf.page([("Gato dorme", "KamiKit"), ("Gato acorda", "KamiKit"), ("Oceano", "Djavan")]), jev = Jev(.choice(key: "item_1", scores: ["item_1": 1]))
        #expect(try await outcome("coloca esse vídeo do KamiKit ali", on: page, jev: jev) == SpokenMessages.whichToPlay(["Gato dorme", "Gato acorda"], naming: 3))
        #expect(await jev.asked.isEmpty)
        // "Toca KamiKit" takes any: it goes on as before, and nothing is asked or guessed.
        #expect(try await outcome("toca KamiKit", on: page, jev: jev).hasPrefix("press") == false)
        #expect(try await outcome("toca KamiKit", on: page).hasPrefix("Qual") == false)
    }

    @Test("the site named is the one in front, or it is searched there")
    func theSiteNamed() async throws {
        #expect(try await outcome("coloca a música Oceano do Djavan no YouTube", on: Shelf.page(title: "(3) YouTube")) == "press t2")
        #expect(try await outcome("coloca a música Oceano do Djavan no YouTube", on: Shelf.page(title: "Outro site")) == "open")
    }

    @Test("a page with no list: what is pointed at is not searched for")
    func pointedWithNoList() async throws {
        let page = AccessibilitySnapshot(app: Shelf.browser, windowTitle: "Página", elements: [], capturedAt: Date(timeIntervalSince1970: 1))
        #expect(try await outcome("coloca esse vídeo do KamiKit ali", on: page) != "open")
        #expect(try await outcome("coloca a música Oceano do Djavan", on: page) == "open")
    }

    @Test("what is read of the screen", arguments: [
        ("coloca a música Oceano do Djavan", ScreenNeed.nothing, true), ("coloque esse vídeo do KamiKit ali", .wholeScreen, true), ("coloca o vídeo do casamento", .wholeScreen, false),
        ("coloca esse vídeo do Astronauta ali", .wholeScreen, false),
    ])
    func reading(_ text: String, _ need: ScreenNeed, _ settled: Bool) {
        let engine = TurnRouterEngine(), context = RoutingContext(sessionOpen: true)
        #expect(engine.screenNeed(said(text), context: context) == need)
        #expect(engine.needsNoModel(said(text), on: Shelf.page(), context: context) == settled)
        #expect(engine.needsNoModel(said(text), on: Shelf.page([]), context: context) == (need == .nothing))
    }
}

extension ShownByNameRoutingTests {
    @Test("no model is asked ahead for what its search or the page settles; for what is only looked for in view, one is", arguments: [
        ("coloca a música Oceano do Djavan", false), ("coloca esse vídeo do Djavan ali", false), ("coloca o vídeo do casamento", true),
    ])
    func askedAhead(_ text: String, _ isAsked: Bool) async {
        let events = SpeculationEvents(), context = RoutingContext(snapshot: Shelf.page(), sessionOpen: true, snapshotGeneration: 7)
        var engine = TurnRouterEngine(generator: FakeGeneratorProvider(events: [], latency: .zero), plannerSpeculationEnabled: true)
        engine.onSpeculation = { events.append($0) }
        _ = await engine.speculate(transcript: RoutingFixtures.transcript(text, final: false).paused, context: context)
        if isAsked { #expect(await events.waitFor { !$0.isEmpty }) }
        // Why none was asked is said when the request ends.
        _ = try? await engine.route(transcript: RoutingFixtures.transcript(text), context: context, preparedRoute: nil)
        #expect(events.all.first == (isAsked ? .started(draft: 1, characters: TextNormalizer.normalize(text).count) : .skipped(.localRoute)))
    }
}

@Suite("Which one: the question and its answer")
struct WhichToPlayTests {
    private let offer = ShownByName.Offer(titles: Shelf.cards.map(\.title))

    @Test func inBothLanguages() {
        #expect(offer.question(preferredLanguages: ["pt-BR"]) == "Qual deles: “Gato tenta abrir a geladeira”, “Como fazer pão em casa”, “Oceano” ou outro?")
        #expect(offer.question(preferredLanguages: ["en-US"]) == "Which one: “Gato tenta abrir a geladeira”, “Como fazer pão em casa”, “Oceano” or another one?")
        #expect(ShownByName.Offer(titles: ["A", "B"]).question(preferredLanguages: ["pt-BR"]) == "Qual deles: “A” ou “B”?")
        #expect(ShownByName.Offer(titles: ["A", "A"]).question(preferredLanguages: ["pt-BR"]) == "Qual deles?")
        #expect(SpokenMessages.searchOpenedWhichOne(preferredLanguages: ["pt-BR"]) == "Abri a pesquisa. Qual deles?")
        #expect(SpokenMessages.searchOpenedWhichOne(preferredLanguages: ["en-US"]) == "I opened the search. Which one?")
    }

    @Test("a short answer needs no model", arguments: [
        ("o segundo", 1), ("O primeiro.", 0), ("o terceiro vídeo", 2), ("the second one", 1), ("o do KamiKit", 0), ("esse da geladeira", 0), ("o da Marina Sena aí", 3), ("Djavan", 2),
        ("the one by Nerd Cabuloso", 4), ("Kami Kite", 0), ("coloca o do Djavan", 2),
        ("o último", nil), ("nenhum desses", nil), ("o de cima", nil), ("o décimo", nil), ("pesquisa outro", nil),
    ] as [(String, Int?)])
    func answered(_ answer: String, _ card: Int?) {
        #expect(offer.picked(by: answer, on: Shelf.page())?.element.id.rawValue == card.map { "t\($0)" })
    }

    @Test func thePlaceIsAmongThoseOffered() {
        let two = ShownByName.Offer(titles: ["Oceano", "Tour pela nave do jogo"])
        #expect(two.picked(by: "o segundo", on: Shelf.page())?.element.id.rawValue == "t4")
        #expect(two.picked(by: "o último", on: Shelf.page())?.element.id.rawValue == "t4")
        #expect(two.picked(by: "o do KamiKit", on: Shelf.page()) == nil)
        // The page moved on: what was offered is not there to be pressed.
        #expect(two.picked(by: "o segundo", on: Shelf.page(Array(Shelf.cards.prefix(3)))) == nil)
    }
}
