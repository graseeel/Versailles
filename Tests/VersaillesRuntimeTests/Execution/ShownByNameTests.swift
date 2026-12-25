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

extension ShownByName.Offer {
    /// Of titles alone, wherever they were.
    init(titles: [String]) {
        self.init(items: titles.map { .init(element: Shelf.element("offered", .link, $0, Rect(x: 0, y: 0, width: 9, height: 9)), title: $0, lines: []) })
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
        ("coloque esse vídeo do KamiKit ali", "KamiKit"), ("Coloque esse vídeo do Came Kit ali.", "Came Kit"), ("bota aquele clipe da Marina Sena ali", "Marina Sena"),
        ("toca essa música do Djavan que está aparecendo", "Djavan"), ("coloca o vídeo do KamiKit que tá na tela", "KamiKit"), ("toca esse vídeo ali do KamiKit", "KamiKit"),
        ("coloca o vídeo do gato bem ali embaixo", "gato"), ("coloca o vídeo do KamiKit aqui", "KamiKit"), ("toca aquela do Djavan na tela", "Djavan"),
        ("coloca esse vídeo do KamiKit pra mim ali", "KamiKit"), ("bota aí pra mim esse vídeo do KamiKit", "KamiKit"), ("coloca por favor o vídeo do KamiKit que está aparecendo", "KamiKit"),
        ("play this KamiKit video", "KamiKit"), ("play that one by KamiKit over there", "KamiKit"), ("play the song by Adele that is showing", "Adele"), ("put on this video from KamiKit please", "KamiKit"),
    ])
    func points(_ text: String, _ name: String) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.isPointed == true)
        #expect(play?.page == nil)
    }

    @Test("“that one”, with no place, is known and may not be in view: it is searched for", arguments: [
        ("toca aquela música da Adele", "Adele"), ("coloca aquele vídeo do Porta dos Fundos", "Porta dos Fundos"), ("bota aquele clipe da Marina Sena aí", "Marina Sena"), ("toca aquela do Djavan", "Djavan"),
        ("bota aí pra mim aquele vídeo do KamiKit", "KamiKit"), ("põe aquela música Evidências", "Evidências"), ("toca aquele som do Emicida", "Emicida"), ("toca aquela música estou aqui", "estou aqui"),
        ("play that song by Adele", "Adele"), ("play that KamiKit video", "KamiKit"), ("play that one by KamiKit", "KamiKit"), ("play that new Drake song", "new Drake"), ("play that song wish you were here", "wish you were here"),
    ])
    func known(_ text: String, _ name: String) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.isPointed == false)
        #expect(play?.page != nil)
    }

    @Test("of several things, any will do", arguments: [
        ("toca as músicas da Marília Mendonça", true), ("toca as músicas da Adele", true), ("coloca os vídeos do Porta dos Fundos", true), ("toca aquelas músicas do Djavan", true), ("toca as músicas da adele", true),
        ("play the songs by Adele", true), ("play those videos by KamiKit", true), ("coloca esses vídeos da Marília Mendonça ali", false), ("coloca os vídeos do casamento", false), ("play these videos by KamiKit", false),
    ])
    func several(_ text: String, _ isSearched: Bool) {
        let play = Shelf.play(text)
        #expect(play?.asksWhich == false)
        #expect(play?.isPlural == true)
        #expect((play?.page != nil) == isSearched)
    }

    @Test("a time, once more, another one or a side is no name: nothing is searched", arguments: [
        "coloca o vídeo a partir do minuto 2", "coloca o vídeo desde o minuto 2", "toca a partir do minuto 2", "toca a música a partir de 1:30", "coloca o vídeo do Djavan a partir do minuto 2", "coloca o vídeo a partir da metade",
        "toca Evidências desde o começo", "toca Djavan em 10 minutos", "toca de novo essa música", "toca a música de novo", "coloca de novo esse vídeo", "toca outra vez essa música", "toca essa música novamente", "toca novamente",
        "toca mais uma vez", "coloca o vídeo do canto direito", "toca o vídeo na direita", "toca aqui", "toca o vídeo ali", "toca aquela música que está na tela da Adele",
        "play the video from minute 2", "play from 1:30", "play the song from the start", "play again this song", "play this song again", "play the song once more", "play the other video", "play the other one", "put on the other video",
        "play another video", "play the video on the right", "play the video on the left side", "play the one at the top", "play the video in the middle", "play here",
    ])
    func noNameAtAll(_ text: String) {
        #expect(Shelf.play(text) == nil)
    }

    @Test("names with the same words in them are searched whole", arguments: [
        ("toca a música estou aqui", "estou aqui"), ("toca a música vou estar ali", "vou estar ali"), ("toca a música diz que eu estou aqui", "diz que eu estou aqui"), ("coloca a música Oceano do Djavan aqui", "Oceano do Djavan aqui"),
        ("play the song wish you were here", "wish you were here"), ("play the song hello there", "hello there"), ("play From the Start", "From the Start"), ("play 4 Minutes by Madonna", "4 Minutes by Madonna"),
        ("toca 2 minutos pro fim do mundo", "2 minutos pro fim do mundo"), ("toca 1979", "1979"), ("play One", "One"), ("play On Top", "On Top"), ("toca Mais Uma Vez", "Mais Uma Vez"), ("toca Outra Vez do Roberto Carlos", "Outra Vez do Roberto Carlos"),
        ("toca Começar de Novo", "Começar de Novo"), ("toca de novo Evidências", "Evidências"), ("play Here We Go Again", "Here We Go Again"),
    ])
    func wholeNames(_ text: String, _ name: String) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.isPointed == false)
        #expect(play?.page != nil)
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
        ("play that KamiKit video", "press t0"), ("Coloque esse vídeo do Came Kit ali", "press t0"),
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

    private static let two = Shelf.page([("Infiel", "Marília Mendonça"), ("Supera", "Marília Mendonça"), ("Oceano", "Djavan")])

    @Test("what was heard before and is not in view opens its search, with no question and no model", arguments: [
        "toca aquela música da Adele", "coloca aquele vídeo do Porta dos Fundos", "bota aquele clipe da Marina Lima aí", "põe aquela música Evidências", "play that song by Adele", "play that new Drake song", "toca aquela da Adele",
    ])
    func knownAndNotInView(_ text: String) async throws {
        let jev = Jev(.choice(key: "item_1", scores: ["item_1": 1])), empty = AccessibilitySnapshot(app: Shelf.browser, windowTitle: "Página", elements: [], capturedAt: Date(timeIntervalSince1970: 1))
        #expect(try await outcome(text, jev: jev) == "open")
        #expect(try await outcome(text, on: empty, jev: jev) == "open")
        #expect(await jev.asked.isEmpty)
    }

    @Test("in view, it is pressed there", arguments: [("toca aquela música do Djavan", "press t2"), ("bota aquele vídeo da geladeira aí", "press t0"), ("play that song by Djavan", "press t2"), ("coloca a música Oceano ali", "press t2")])
    func knownAndInView(_ text: String, _ done: String) async throws {
        #expect(try await outcome(text) == done)
    }

    @Test("of several things nobody is asked which", arguments: [
        ("toca as músicas da Marília Mendonça", "open"), ("coloca os vídeos da Marília Mendonça", "open"), ("play the songs by Marília Mendonça", "open"), ("coloca esses vídeos da Marília Mendonça ali", "press t0"),
        ("toca as músicas do Djavan", "press t2"), ("toca as músicas da Adele", "open"),
    ])
    func ofSeveralThings(_ text: String, _ done: String) async throws {
        #expect(try await outcome(text, on: Self.two) == done)
    }

    @Test("a place that ends a name is of the name", arguments: ["toca a música estou aqui", "play the song wish you were here", "toca a música vou estar ali", "toca Estou aqui"])
    func aNameThatEndsInAPlace(_ text: String) async throws {
        let page = Shelf.page([("Estou cansado", "Canal do Zé"), ("Wish you were mine", "Som Bom"), ("Vou estar com você", "Banda Um")])
        #expect(try await outcome(text, on: page) == "open")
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
        ("coloca a música Oceano do Djavan", ScreenNeed.nothing, true), ("coloque esse vídeo do KamiKit ali", .tree, true), ("coloca o vídeo do casamento", .tree, false),
        ("coloca esse vídeo do Astronauta ali", .tree, false),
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

/// One under another: where each is on the page tells which.
private enum Column {
    static let page = Shelf.results([("Gato tenta abrir a geladeira", "KamiKit"), ("Solo de baixo", "Djavan"), ("Tour pela nave do jogo", "Nerd Cabuloso")], title: "VideoTube")
    static let offer = ShownByName.Offer(titles: ["Gato tenta abrir a geladeira", "Solo de baixo", "Tour pela nave do jogo"])
}

extension WhichToPlayTests {
    @Test("by where it is", arguments: [
        ("o de baixo", 2), ("o de cima", 0), ("o do meio", 1), ("O de baixo.", 2), ("pode ser o de baixo", 2), ("quero o de cima", 0), ("toca o de baixo", 2), ("coloca o vídeo do meio", 1), ("a música de baixo", 2),
        ("the bottom one", 2), ("the top one", 0), ("the one in the middle", 1), ("play the bottom one", 2), ("the video at the top", 0),
        ("o Solo de baixo", 1), ("o do Djavan", 1),
    ])
    func byItsPlace(_ answer: String, _ card: Int) {
        #expect(Column.offer.picked(by: answer, on: Column.page)?.element.id.rawValue == "t\(card)")
    }

    @Test("among those offered, or else those in view; when several fit, the model reads the answer", arguments: [
        (["Oceano", "Tour pela nave do jogo"], "o de baixo", 4), (["Oceano", "Tour pela nave do jogo"], "o de cima", 2), (["Oceano", "Tour pela nave do jogo"], "o do meio", nil),
        (Shelf.cards.prefix(3).map { $0.title }, "o do meio", 1), (Shelf.cards.prefix(3).map { $0.title }, "o de baixo", nil), (Shelf.cards.map { $0.title }, "o de baixo", nil), (Shelf.cards.map { $0.title }, "the middle one", nil),
    ] as [([String], String, Int?)])
    func inAGrid(_ titles: [String], _ answer: String, _ card: Int?) {
        #expect(ShownByName.Offer(titles: titles).picked(by: answer, on: Shelf.page())?.element.id.rawValue == card.map { "t\($0)" })
    }

    @Test func theOnlyOneBelowThoseOffered() {
        let page = Shelf.page(Array(Shelf.cards.prefix(4))), offer = ShownByName.Offer(titles: Shelf.cards.prefix(2).map(\.title))
        #expect(offer.picked(by: "o de baixo", on: page)?.element.id.rawValue == "t3")
    }

    @Test("an order of its own, and what may still be the answer", arguments: [
        ("aumenta o volume", true), ("próxima aba", true), ("próxima música", true), ("volta pro começo do vídeo", true), ("volume up", true), ("next tab", true), ("next song", true),
        ("o próximo", false), ("play", false), ("toca esse vídeo", false), ("toca o segundo", false), ("o de baixo", false), ("Oceano", false), ("o do KamiKit", false), ("the top one", false), ("toca o vídeo da nave", false),
    ])
    func anOrderOfItsOwn(_ text: String, _ isOne: Bool) {
        #expect(RecentConversation.isAnotherOrder(said(text), than: offer, with: FastPathEngine()) == isOne)
        // What this Mac said itself orders nothing.
        var played = said(text)
        played.measured = .loudspeaker
        #expect(!RecentConversation.isAnotherOrder(played, than: offer, with: FastPathEngine()))
    }

    @Test("a side is no name, whatever the titles say; nor is a word that only points", arguments: ["o da esquerda", "o da direita", "a da direita", "the one on the left", "the right one", "o do lado", "o outro", "esse aqui", "the other one"])
    func aSideIsTheModels(_ answer: String) {
        let page = Shelf.page([("Mão esquerda no violão", "Aula Boa"), ("Drible pela direita", "Bola na Rede"), ("Left and right", "Outro Lado"), ("Esse cara aqui", "The Other One")])
        #expect(ShownByName.Offer(titles: ShownByName(page).items.map(\.title)).picked(by: answer, on: page) == nil)
    }
}

/// Which of them, by a number.
extension ShownByNameRoutingTests {
    @Test("the number of one is its place in the list in view, and with none it is a name as before", arguments: [
        ("toca a 3", "press t2?"), ("o 2", "press t1?"), ("número 3", "press t2?"), ("coloca a 1", "press t0?"), ("play number 3", "press t2?"), ("the number 2", "press t1?"),
        ("toca o segundo vídeo", "press t1?"), ("coloca o vídeo 3", "press t2?"), ("bota o segundo vídeo", "press t1?"), ("volta pra música 2", "press t1?"), ("put the second video", "press t1?"),
    ])
    func byItsNumber(_ text: String, _ done: String) async throws {
        let (listed, alone) = (try await outcome(text, on: Column.page), try await outcome(text, on: Shelf.page([])))
        #expect(listed == done)
        #expect(!alone.hasPrefix("press"))
        // Side by side, "a 3" is the third as they are read.
        if !text.contains("v") { #expect(try await outcome(text) == done) }
    }

    @Test func aNumberIsANameWithNoListInView() async throws {
        #expect(try await outcome("toca a 3", on: Shelf.page([])) == "open")
        for name in ["toca 1979", "toca 22", "toca 7 Rings", "play 4 Minutes"] { #expect(try await outcome(name) == "open", "\(name)") }
    }

    @Test("an episode by its number is looked for in view, and never searched for by the number alone", arguments: [
        "coloca o episódio 5", "toca o episódio 5", "toca a faixa 7", "play episode 5", "play track 7",
    ])
    func anEpisode(_ text: String) async throws {
        let series = Shelf.page([("Nave Perdida - Episódio 4", "Canal da Nave"), ("Nave Perdida - Episódio 5", "Canal da Nave"), ("Faixa 7 - Mar Aberto", "Banda Um"), ("Lost Ship - Episode 5", "Ship Channel"), ("Track 7 - Open Sea", "Band One")])
        let number = text.contains("7")
        let card = text.hasPrefix("p") ? number ? 4 : 3 : number ? 2 : 1
        let others = Shelf.page([("Nave Perdida - Episódio 4", "Canal da Nave"), ("Faixa 8 - Mar Fechado", "Banda Um"), ("Lost Ship - Episode 6", "Ship Channel"), ("Track 9 - Closed Sea", "Band One")])
        let (found, missing, none) = (try await outcome(text, on: series), try await outcome(text, on: others), try await outcome(text))
        #expect(found == "press t\(card)")
        for done in [missing, none] { #expect(done != "open" && !done.hasPrefix("press"), "\(done)") }
    }

    @Test("a video that may be the person's own, the sound and an hour of the day open no search", arguments: [
        "toca aquele vídeo do casamento", "bota aquele vídeo da formatura", "play that video of the wedding", "coloca o áudio de novo", "put the audio on again", "start the movie at 8:30",
    ])
    func noSearch(_ text: String) async throws {
        let done = try await outcome(text)
        #expect(done != "open" && !done.hasPrefix("press"), "\(done)")
    }
}

/// After "Qual deles?", what is no answer.
extension WhichToPlayTests {
    @Test("louder, lower, up and down are the volume's and the page's", arguments: [
        "mais alto", "mais baixo", "põe mais baixo", "coloca mais alto", "pra baixo", "pra cima", "mais pra baixo", "vai pra baixo", "um pouco mais alto", "louder", "scroll down",
    ])
    func anAmountOrAWay(_ text: String) {
        #expect(Column.offer.picked(by: text, on: Column.page) == nil)
        #expect(!Column.offer.isNamed(by: text))
        #expect(RecentConversation.isAnotherOrder(said(text), than: Column.offer, with: FastPathEngine()), "\(FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil))")
    }

    @Test("where one of them is", arguments: [("o de cima", 0), ("lá em cima", 0), ("em cima", 0), ("embaixo", 2), ("lá embaixo", 2), ("o mais pra baixo", 2), ("the one at the bottom", 2)])
    func whereItIs(_ text: String, _ card: Int) {
        #expect(Column.offer.picked(by: text, on: Column.page)?.element.id.rawValue == "t\(card)")
        #expect(!RecentConversation.isAnotherOrder(said(text), than: Column.offer, with: FastPathEngine()))
    }

    @Test("by its number", arguments: [("a 3", 2), ("o 2", 1), ("número 3", 2), ("toca a 1", 0), ("2", 1), ("the number 2", 1), ("number 3", 2)])
    func byItsNumber(_ text: String, _ card: Int) {
        #expect(Column.offer.picked(by: text, on: Column.page)?.element.id.rawValue == "t\(card)")
        #expect(!RecentConversation.isAnotherOrder(said(text), than: Column.offer, with: FastPathEngine()))
    }

    @Test("a name none of them has is something else to play", arguments: [
        ("Toca Djavan", true), ("toca a música Evidências", true), ("play Hello by Adele", true), ("coloca uma música da Marina Sena", true), ("toca Caetano Veloso", true),
        ("toca Lia", false), ("toca Kami Kit", false), ("toca o da Cozinha da Lia", false), ("toca o mais curto", false), ("toca o vídeo oficial", false), ("toca qualquer um", false), ("toca outro", false),
        ("toca o do Davi", false), ("Djavan", false), ("play the shorter one", false),
    ])
    func somethingElseToPlay(_ text: String, _ isNew: Bool) throws {
        let page = Shelf.page([("Gato tenta abrir a geladeira", "KamiKit"), ("Como fazer pão em casa", "Cozinha da Lia")])
        let play = try #require(Shelf.play("coloca esse vídeo do Astronauta ali")), offer = try #require(ShownByName(page).offer(for: play))
        #expect(RecentConversation.isAnotherOrder(said(text), than: offer, with: FastPathEngine()) == isNew)
    }
}
