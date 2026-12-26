import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A page of videos in rows of three, each a picture with its length on it, the title under it and then the channel. One title ends
/// in words that read like a length, and the one of a video is not read out by the page.
enum VideoGrid {
    enum Cover: CaseIterable {
        /// The picture is a link that is named by the length on it.
        case named
        /// The length is a text of its own over the picture, as it is drawn.
        case drawn
        /// The same, read out in words.
        case readOut
    }

    typealias Card = (title: String, owner: String, length: String, words: String)
    static let cards: [Card] = [
        ("Gato astronauta aprende a miar em órbita", "KamiKit", "10:32", "10 minutos e 32 segundos"),
        ("Pão de ervas sem sovar em vinte minutos", "Cozinha da Lia", "8:05", "8 minutos e 5 segundos"),
        ("Como montar um telescópio caseiro", "Astro Rafa", "21:47", "21 minutos e 47 segundos"),
        ("O jardim que cresce na janela", "Débora Lima", "6:18", "6 minutos e 18 segundos"),
        ("Trilha na serra com chuva fina", "Praia e Vento", "1:02:11", "1 hora, 2 minutos e 11 segundos"),
        ("Gatos que odeiam segunda-feira", "Bigodes TV", "12:40", "12 minutos e 40 segundos"),
        ("Consertei uma vitrola de 1970", "Oficina do Beto", "33:09", "33 minutos e 9 segundos"),
        ("Dez dobraduras fáceis de papel", "Lia Moura", "4:55", "4 minutos e 55 segundos"),
        ("Por que o céu é azul?", "Ciência de Bolso", "15:00", "15 minutos"),
    ]

    /// `timed`: the cards whose title is read out with the length at its end. `live`: those with no length anywhere.
    static func page(
        _ cards: [Card] = cards, columns: Int = 3, cover: Cover = .named, timed: Set<Int> = [], live: Set<Int> = [], ads: Set<Int> = [],
        lists: Set<Int> = [], lengths: Bool = true, top: Double = 150, beside: Int = 0,
        headlines: [String] = [], namesPictures: Bool = false, label: String = "", line: String = "12 mil visualizações"
    ) -> AccessibilitySnapshot {
        typealias S = Shelf
        var elements = [S.element("web", .other, nil, Rect(x: 0, y: 80, width: 1_400, height: 1_000), raw: "AXWebArea")]
        for (index, card) in cards.enumerated() {
            let x = 24 + Double(index % columns) * 382, y = top + Double(index / columns) * 300
            let hasLength = lengths && !live.contains(index)
            elements.append(S.element("p\(index)", .link, cover == .named && hasLength ? card.words : namesPictures ? card.title : nil, Rect(x: x, y: y, width: 360, height: 202), parent: "web"))
            if hasLength, cover != .named {
                elements.append(S.element("d\(index)", .staticText, cover == .readOut ? label + card.words : nil, Rect(x: x + 310, y: y + 178, width: 42, height: 16),
                                          value: label + card.length, parent: "p\(index)"))
            }
            elements.append(S.element("h\(index)", .other, nil, Rect(x: x, y: y + 212, width: 360, height: 22), raw: "AXHeading", parent: "web"))
            elements.append(S.element("t\(index)", .link, card.title + (timed.contains(index) ? " " + card.words : ""),
                                      Rect(x: x, y: y + 212, width: 330, height: 22), parent: "h\(index)"))
            elements.append(S.element("c\(index)", .link, card.owner, Rect(x: x, y: y + 238, width: 110, height: 18), parent: "web"))
            elements.append(S.element("s\(index)", .staticText, nil, Rect(x: x, y: y + 258, width: 200, height: 18),
                                      value: ads.contains(index) ? "Patrocinado" : lists.contains(index) ? "Playlist" : line, parent: "web"))
        }
        for (index, text) in headlines.enumerated() {
            let frame = Rect(x: 1_230, y: 900 + Double(index) * 30, width: 160, height: 20)
            elements.append(S.element("lh\(index)", .other, nil, frame, raw: "AXHeading", parent: "web"))
            elements.append(S.element("l\(index)", .link, text, frame, parent: "lh\(index)"))
        }
        // A list of small cards at the side.
        for index in 0..<beside {
            let y = 150 + Double(index) * 100
            elements.append(S.element("sp\(index)", .link, nil, Rect(x: 1_180, y: y, width: 160, height: 90), parent: "web"))
            elements.append(S.element("sd\(index)", .staticText, nil, Rect(x: 1_300, y: y + 70, width: 36, height: 16), value: "3:0\(index % 10)", parent: "sp\(index)"))
            elements.append(S.element("st\(index)", .link, "Bastidores da oficina, parte \(index + 1)", Rect(x: 1_348, y: y, width: 50, height: 40), parent: "web"))
        }
        return AccessibilitySnapshot(app: S.browser, windowTitle: "Início · Vídeos", elements: elements, capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    static func target(_ text: String, on page: AccessibilitySnapshot) -> String? {
        guard let reference = OrdinalReference.parse(text), case let .target(id) = OrdinalTargeting().resolve(reference, on: page) else { return nil }
        return id.rawValue
    }
}

@Suite("The list of videos is the whole list")
struct WholeVideoListTests {
    @Test("a title that ends in a time hides none of the others", arguments: VideoGrid.Cover.allCases)
    func theNth(_ cover: VideoGrid.Cover) {
        let page = VideoGrid.page(cover: cover)
        #expect(ShownByName(page).items.map(\.title) == VideoGrid.cards.map(\.title))
        for (text, id) in [("abre o segundo vídeo", "t1"), ("abre o primeiro vídeo", "t0"), ("toca o quarto vídeo", "t3"), ("play the last video", "t8"), ("coloca o vídeo 5", "t4")] {
            #expect(VideoGrid.target(text, on: page) == id, "\(text)")
        }
    }

    @Test("the words heard in the place of a channel's name find it", arguments: [
        "coloque esse vídeo do kamikiche ali.", "coloque esse vídeo do Kami Kite ali.", "coloca o vídeo do kamikite.",
    ])
    func byName(_ text: String) {
        #expect(Shelf.found(text, on: VideoGrid.page()) == 0)
    }

    @Test("the place is no part of the name, pointed at or not", arguments: [
        ("coloque esse vídeo do kamikiche ali.", "kamikiche", nil), ("toca kamikiche ali", "kamikiche ali", "kamikiche"), ("coloca o vídeo kamikiche ali", "kamikiche", nil),
    ] as [(String, String, String?)])
    func thePlace(_ text: String, _ name: String, _ before: String?) {
        let play = Shelf.play(text)
        #expect(play?.query == name)
        #expect(play?.nameBeforeThePlace == before)
        #expect(Shelf.found(text, on: Shelf.page()) == 0, "with a list that is whole")
    }
}

/// What the router does with a request in front of the page, with no model to ask.
func routedInFront(_ text: String, on page: AccessibilitySnapshot) async throws -> String {
    let jev = FakeDecisionProvider(answers: [:])
    let engine = TurnRouterEngine(fastPath: FastPathEngine(system: .mac), decisionProvider: jev, generator: nil, plannerSpeculationEnabled: false)
    let decision = try await engine.route(
        transcript: OrdinalFixtures.transcript(text), snapshot: page, screenImage: nil, screenImageFrameInPoints: nil,
        context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1), speculated: nil)
    guard await jev.recordedRequests().isEmpty else { return "model" }
    switch decision {
    case let .steps(steps, _, .local):
        guard steps.count == 1 else { return "\(steps.count) steps" }
        if case let .click(.element(id), _, _) = steps[0].action { return "press \(id.rawValue)" }
        if case .openURL = steps[0].action { return "open" }
        return "\(steps[0].action)"
    // With no text model connected, that is what is said in its place.
    case let .unableToDecide(message, _): return message.hasSuffix("?") ? message : "model"
    default: return "model"
    }
}

private func routed(_ text: String, on page: AccessibilitySnapshot) async throws -> String { try await routedInFront(text, on: page) }

private func which(_ cards: Range<Int>) -> String { SpokenMessages.whichToPlay(VideoGrid.cards[cards].map(\.title), naming: 3) }

@Suite("The list of videos in front: a position and a place, with no model")
struct VideoPositionTests {
    @Test("with nothing named, a position is of the videos in front", arguments: [
        ("abre o segundo vídeo", 1), ("o segundo vídeo da lista", 1), ("abre o último", 8), ("o último", 8), ("abre o terceiro da lista", 2), ("o terceiro da lista", 2),
        ("toca o segundo", 1), ("abre o último da página", 8), ("coloca o último vídeo", 8), ("abre o segundo resultado", 1), ("abre o quarto vídeo por favor", 3), ("o 5º vídeo", 4), ("abre o segundo vídeo ali", 1), ("toca o terceiro vídeo que está aparecendo", 2), ("abre o segundo vídeo na tela", 1),
        ("open the third one", 2), ("play the last one on the page", 8), ("the second one in the list", 1), ("open the second video over there", 1), ("watch the sixth video", 5),
    ])
    func positions(_ text: String, _ card: Int) async throws {
        #expect(try await routed(text, on: VideoGrid.page()) == "press t\(card)")
    }

    @Test("a place is the one there, or a question of which of those side by side there")
    func places() async throws {
        let column = VideoGrid.page(Array(VideoGrid.cards.prefix(3)), columns: 1), short = VideoGrid.page(Array(VideoGrid.cards.prefix(4)))
        for (text, id) in [("abre o de baixo", "t2"), ("o de baixo, por favor", "t2"), ("toca o vídeo de cima", "t0"), ("clica no do meio", "t1"), ("open the bottom one", "t2"), ("play the video at the top", "t0")] {
            #expect(try await routed(text, on: column) == "press \(id)", "\(text)")
        }
        #expect(try await routed("abre o de baixo", on: short) == "press t3")
        #expect(try await routed("abre o de baixo", on: VideoGrid.page()) == which(6..<9))
        #expect(try await routed("toca o vídeo de cima", on: VideoGrid.page()) == which(0..<3))
    }

    @Test("how loud, which way, where to put a thing and a name are no place", arguments: [
        "toca baixo", "toca mais baixo", "põe mais baixo", "coloca lá em cima", "abre lá embaixo", "vai pra baixo", "play On Top", "play the other video", "abaixa o de baixo",
    ])
    func noPlace(_ text: String) {
        #expect(ShownByName.Offer.place(askedFor: text) == nil)
    }

    @Test("a page with no list of videos has none of it", arguments: ["abre o último", "o terceiro da lista", "abre o de baixo", "abre o segundo vídeo"])
    func otherPages(_ text: String) async throws {
        #expect(try await routed(text, on: VideoGrid.page(lengths: false)) == "model")
    }

    @Test("a name heard wrong is pressed where it is shown, with no model", arguments: [
        ("Coloque esse vídeo do kamikiche ali.", 0), ("toca kamikiche ali", 0), ("coloca o vídeo do kamikite", 0), ("bota aquele vídeo do Kami Kite aí", 0), ("põe o vídeo Kami Kite ali", 0),
        ("coloca aí pra mim esse vídeo da cosinha da Lia", 1), ("coloca o vídeo do telescopio caseiro", 2), ("play that video by Kami Kite over there", 0), ("toca esse vídeo do pão de ervas que está aparecendo", 1),
        ("coloca o vídeo gato astronauta ali", 0), ("toca esse vídeo da trilha na serra lá embaixo", 4), ("coloca esse vídeo da ciencia de bolso aqui", 8),
    ])
    func misheard(_ text: String, _ card: Int) async throws {
        #expect(try await routed(text, on: VideoGrid.page()) == "press t\(card)")
    }

    @Test("the screen is read without its picture for a position and a place", arguments: ["abre o último", "o terceiro da lista", "abre o segundo vídeo", "abre o de baixo", "clica no de cima", "open the bottom one"])
    func need(_ text: String) {
        let engine = TurnRouterEngine(fastPath: FastPathEngine(system: .mac), decisionProvider: nil, generator: nil, plannerSpeculationEnabled: false)
        #expect(engine.screenNeed(OrdinalFixtures.transcript(text), context: RoutingContext(sessionOpen: true)) == .tree)
    }

    @Test("two that fit are asked about by their whole names")
    func twoAlike() async throws {
        var cards = VideoGrid.cards
        cards[3] = ("Arroz soltinho em 10 minutos", "KamiKit", "6:18", "6 minutos e 18 segundos")
        #expect(try await routed("coloca esse vídeo do kamikite ali", on: VideoGrid.page(cards)) == SpokenMessages.whichToPlay([cards[0].title, cards[3].title], naming: 3))
    }
}

extension WholeVideoListTests {
    private func second(_ page: AccessibilitySnapshot) -> String? { VideoGrid.target("abre o segundo vídeo", on: page) }
    private func titles(_ page: AccessibilitySnapshot) -> [String] { ShownByName(page).items.map(\.title) }
    private var all: [String] { VideoGrid.cards.map(\.title) }

    @Test("lengths read after some titles and drawn on the others are one list")
    func bothProofs() {
        #expect(titles(VideoGrid.page(cover: .drawn, timed: [0, 1, 2, 4, 6])) == all)
        #expect(titles(VideoGrid.page(cover: .drawn, timed: [1, 5])) .count == 9)
        #expect(VideoGrid.target("toca o último vídeo", on: VideoGrid.page(cover: .drawn, timed: [0, 1, 2, 4, 6])) == "t8")
    }

    @Test("a live one has no length and is one of them; an ad, a channel's playlist and the neighbour of either are not")
    func whatCounts() {
        for cover in VideoGrid.Cover.allCases {
            #expect(second(VideoGrid.page(cover: cover, live: [1])) == "t1")
            #expect(second(VideoGrid.page(cover: cover, ads: [1])) == "t2")
            #expect(second(VideoGrid.page(cover: cover, live: [1], lists: [1])) == "t2")
            #expect(titles(VideoGrid.page(cover: cover, live: [3], ads: [1], lists: [3])) == all.enumerated().filter { ![1, 3].contains($0.offset) }.map(\.element))
        }
    }

    @Test("few with a length among many made alike: none is hidden, and only what is pointed at is taken for a video")
    func fewProofs() {
        let page = VideoGrid.page(live: [0, 1, 3, 4, 6, 7, 8])
        #expect(titles(page) == all)
        #expect(second(page) == nil)
        #expect(Shelf.found("coloca esse vídeo da Cozinha da Lia ali", on: page) == 1)
        #expect(Shelf.found("toca Cozinha da Lia", on: page) == nil)
        #expect(Shelf.found("toca Astro Rafa", on: page) == 2)
        #expect(second(VideoGrid.page(columns: 1, live: [0, 1, 3, 4, 6, 7, 8], namesPictures: true)) == nil)
    }

    @Test("articles, one of them with a time at the end of its title, are no videos", arguments: ["em vinte minutos", "in 5 minutes", "de 1 hora e 30 minutos"])
    func articles(_ end: String) {
        var cards = VideoGrid.cards
        cards[4].title = "Pão de ervas sem sovar " + end
        for (columns, isNamed) in [(1, false), (3, false), (1, true), (3, true)] {
            let page = VideoGrid.page(cards, columns: columns, lengths: false, namesPictures: isNamed)
            #expect(titles(page) == [])
            #expect(second(page) == nil)
            #expect(Shelf.found("toca pão de ervas", on: page) == nil)
        }
    }

    @Test("a label on the picture may say that it is the length; a time in a line under the title says when")
    func labels() {
        for label in ["Duração: ", "Duração total "] {
            // Not by the text alone: it is where it is that tells.
            #expect(!OrdinalTargeting.isALength(label + "10:32") && !OrdinalTargeting.isALength(label + "10 minutos e 32 segundos"))
            for cover in [VideoGrid.Cover.drawn, .readOut] {
                #expect(titles(VideoGrid.page(cover: cover, label: label)) == all)
                #expect(second(VideoGrid.page(cover: cover, label: label)) == "t1")
            }
        }
        for line in ["Hoje às 14:30", "Atualizado há 5 minutos", "Leitura de 5 minutos"] { #expect(titles(VideoGrid.page(lengths: false, line: line)) == []) }
    }

    @Test("two headlines at the side that end in a time do not hide the videos")
    func headlines() {
        let page = VideoGrid.page(headlines: ["Arroz soltinho em 10 minutos", "Bolo de caneca em 5 minutos"])
        #expect(second(page) == "t1")
        #expect(titles(page) == all)
    }

    @Test("a live one in the only row, or in a column, is counted where it is")
    func live() {
        #expect(second(VideoGrid.page(Array(VideoGrid.cards[2..<5]), cover: .drawn, timed: [0, 2], live: [1])) == "t1")
        #expect(second(VideoGrid.page(Array(VideoGrid.cards.prefix(4)), columns: 1, cover: .drawn, live: [1])) == "t1")
    }

    @Test("a reading cut after the asked one settles it, and not the last")
    func cut() {
        var page = VideoGrid.page()
        page.truncated = true
        #expect(second(page) == "t1")
        #expect(VideoGrid.target("toca o último vídeo", on: page) == nil)
    }

    @Test("scrolled part of the way, the first is the first in sight")
    func scrolled() {
        #expect(VideoGrid.target("abre o primeiro vídeo", on: VideoGrid.page(top: -250)) == "t3")
    }

    @Test("a few small cards at the side change nothing; as many as the others leave a doubt")
    func beside() {
        #expect(second(VideoGrid.page(beside: 3)) == "t1")
        #expect(second(VideoGrid.page(beside: 9)) == nil)
        #expect(ShownByName(VideoGrid.page(beside: 3)).items.count == 12)
        #expect(ShownByName(VideoGrid.page(timed: Set(0..<9), beside: 3)).items.count == 12)
    }

    @Test("side by side, a mark is of the card it is under, not of a neighbour whose title is longer")
    func marksOfNeighbours() {
        func title(_ index: Int, _ text: String, height: Double) -> [ScreenElement] {
            let frame = Rect(x: 24 + Double(index) * 382, y: 300, width: 350, height: height)
            return [Shelf.element("h\(index)", .other, nil, frame, raw: "AXHeading"), Shelf.element("t\(index)", .link, text, frame, parent: "h\(index)")]
        }
        let elements = title(0, "Gato astronauta aprende a miar em órbita 10 minutos", height: 60) + title(1, "Panela que não gruda 1 minuto", height: 22)
            + [Shelf.element("s", .staticText, nil, Rect(x: 406, y: 362, width: 90, height: 16), value: "Patrocinado")]
        let page = AccessibilitySnapshot(app: Shelf.browser, windowTitle: "Vídeos", elements: elements, capturedAt: Date(timeIntervalSince1970: 1))
        #expect(titles(page) == ["Gato astronauta aprende a miar em órbita"])
    }
}
