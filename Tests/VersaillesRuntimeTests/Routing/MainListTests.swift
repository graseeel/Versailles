import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Pages with videos among other things: results, headlines, a menu, a bigger card over the rest.
enum MixedPage {
    typealias S = Shelf

    static func page(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        let web = S.element("web", .other, nil, Rect(x: 0, y: 80, width: 1_400, height: 1_400), raw: "AXWebArea")
        return AccessibilitySnapshot(app: S.browser, windowTitle: "bolo de fubá", elements: [web] + elements, capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    /// One row of videos: the picture with its length on it, and the title under it.
    static func videos(_ count: Int, y: Double, width: Double = 200) -> [ScreenElement] {
        (0..<count).flatMap { index -> [ScreenElement] in
            let x = 180 + Double(index) * (width + 16), card = VideoGrid.cards[index]
            return [S.element("p\(index)", .link, nil, Rect(x: x, y: y, width: width, height: 113), parent: "web"),
                    S.element("d\(index)", .staticText, nil, Rect(x: x + width - 46, y: y + 92, width: 40, height: 16), value: card.length, parent: "p\(index)"),
                    S.element("t\(index)", .link, card.title, Rect(x: x, y: y + 120, width: width - 10, height: 40), parent: "web")]
        }
    }

    /// Results or headlines: a title, the site and two lines of text each.
    static func texts(_ count: Int, y: Double, from first: Int = 0) -> [ScreenElement] {
        (0..<count).flatMap { index -> [ScreenElement] in
            let y = y + Double(index) * 140, title = OrdinalFixtures.titles[(first + index) % OrdinalFixtures.titles.count] + " \(["da casa", "do sítio", "da feira"][(first + index) % 3])"
            return [S.element("r\(first + index)", .link, title, Rect(x: 180, y: y, width: 520, height: 28), parent: "web"),
                    S.element("q\(first + index)", .staticText, nil, Rect(x: 180, y: y + 34, width: 560, height: 40), value: "Massa leve, que assa em pouco tempo e rende uma forma média.", parent: "web")]
        }
    }

    static func menu(_ role: ElementRole = .menu, _ raw: String = "AXMenu", item: ElementRole = .menuItem, x: Double = 600, y: Double = 200, width: Double = 220) -> [ScreenElement] {
        [S.element("m", role, nil, Rect(x: x, y: y, width: width, height: 160), raw: raw, parent: "web")] + ["Salvar para ver depois", "Compartilhar", "Não tenho interesse"].enumerated().map {
            S.element("m\($0.offset)", item, $0.element, Rect(x: x, y: y + 10 + Double($0.offset) * 44, width: width, height: 40), parent: "m")
        }
    }

    /// The field being written in, with what the page suggests hanging from it.
    static func suggestions(x: Double, width: Double) -> [ScreenElement] {
        var field = S.element("s", .comboBox, "Pesquisar", Rect(x: x, y: 90, width: width, height: 36), parent: "web")
        field.isFocused = true
        return [field] + menu(.list, "AXList", item: .button, x: x, y: 130, width: width)
    }
}

@Suite("Videos are what is counted only where they are the page's list")
struct MainListTests {
    private static let bare = ["abre o primeiro resultado", "abre a primeira notícia", "clica no primeiro", "clica no último", "abre o segundo item", "o terceiro da lista", "toca o último da página", "click the first one", "open the second article"]

    private static func byPlace(_ text: String, on page: AccessibilitySnapshot) -> ShownByName.Finding {
        guard let play = Shelf.play(text, on: page) else { return .none }
        return ShownByName(page).find(play)
    }

    @Test("a row of videos among results or headlines is not them", arguments: [
        MixedPage.page(MixedPage.texts(1, y: 150) + MixedPage.videos(4, y: 330) + MixedPage.texts(6, y: 540, from: 1)),
        MixedPage.page(MixedPage.texts(1, y: 150) + MixedPage.videos(4, y: 330) + MixedPage.texts(2, y: 540, from: 1)),
        MixedPage.page(MixedPage.texts(8, y: 150) + MixedPage.videos(3, y: 1_290)),
        MixedPage.page(MixedPage.videos(3, y: 150) + MixedPage.texts(8, y: 360)),
    ])
    func amongOthers(_ page: AccessibilitySnapshot) async throws {
        for text in Self.bare {
            #expect(LocalScreenTargets.resolve(text, on: page) == nil, "\(text)")
            #expect(LocalScreenTargets.ordinalCandidates(for: text, on: page) == nil, "the model reads the whole page: \(text)")
            #expect(LocalScreenTargets.ordinalClickAreas(for: text, on: page) == nil, "\(text)")
        }
        for text in ["clica no de baixo", "abre o de cima", "open the bottom one"] {
            #expect(Self.byPlace(text, on: page) == ShownByName.Finding.none, "\(text)")
        }
        #expect(VideoGrid.target("abre o primeiro vídeo", on: page) == "t0")
        #expect(VideoGrid.target("toca o último vídeo", on: page) != nil)
        // "Música" says of what, as "vídeo" does.
        #expect(LocalScreenTargets.resolve("toca a segunda música", on: page)?.actions == [.click(target: .element(ElementID(rawValue: "t1")), button: .left, count: 1)])
        // The same choice, made as the page of a search arrives.
        let search = try #require(URL(string: "https://www.google.com/search?q=bolo+de+fub%C3%A1"))
        let request = try #require(SearchThenOrder(page: search, request: "pesquisa bolo de fubá no Google e clica no primeiro")), pick = try #require(request.pick)
        var results = page, watch = SearchThenOrder.Watch(request, pick.reference)
        results.windowTitle = "bolo de fubá - Pesquisa Google"
        for _ in 0..<SearchThenOrder.settledReadings {
            if case .chosen = watch.read(results) { Issue.record("a video was chosen for the first result") }
        }
    }

    @Test("a page read only in part: one result over the videos may be the first of many")
    func readInPart() {
        var page = MixedPage.page(MixedPage.texts(1, y: 150) + MixedPage.videos(4, y: 330))
        #expect(LocalScreenTargets.resolve("abre o primeiro resultado", on: page) != nil)
        page.offscreenLeftOut = true
        #expect(LocalScreenTargets.resolve("abre o primeiro resultado", on: page) == nil)
        #expect(VideoGrid.target("abre o primeiro vídeo", on: page) == "t0")
    }

    @Test("the open microphone still takes a position for one in front, as far as something is there to count")
    func openMicrophone() async {
        struct NoApps: FastPathApplicationResolving {
            func resolveApplication(named name: String) -> FastPathApplication? { nil }
            func resolveExactApplication(named name: String) -> FastPathApplication? { nil }
            func isApplicationRunning(bundleID: String) -> Bool? { false }
        }
        let page = MixedPage.page(MixedPage.texts(1, y: 150) + MixedPage.videos(4, y: 330) + MixedPage.texts(6, y: 540, from: 1))
        let here = TargetHere(applications: NoApps(), reader: FakeAccessibilityReader(snapshots: [page])), words = FastPathEngine(appResolver: NoApps())
        for (text, isHere) in [("clica no segundo resultado", true), ("abre o último", true), ("clica no nono resultado", false)] {
            #expect(await here.isHere(for: text, measured: .partly, fastPath: words, locale: "pt-BR") == isHere, "\(text)")
            #expect(await !here.isHere(for: text, measured: .loudspeaker, fastPath: words, locale: "pt-BR"), "\(text)")
        }
    }

    @Test("with a menu, a notice or a list of suggestions open, only what says video is of the videos")
    func somethingOpen() {
        // Over the cards, beside them, and as wide as the page.
        let open = [MixedPage.menu(), MixedPage.menu(x: 1_170, width: 200), MixedPage.menu(.list, "AXList", item: .staticText),
                    MixedPage.suggestions(x: 400, width: 500), MixedPage.suggestions(x: 24, width: 1_200), [ScreenElement(
            id: ElementID(rawValue: "m"), role: .group, rawRole: "AXGroup", subrole: "AXApplicationDialog", label: "Aviso", frame: Rect(x: 400, y: 300, width: 500, height: 200), actions: [])]]
        for extra in open {
            var page = VideoGrid.page()
            page.elements += extra
            for text in Self.bare { #expect(LocalScreenTargets.resolve(text, on: page) == nil && LocalScreenTargets.ordinalCandidates(for: text, on: page) == nil, "\(text) \(extra[0])") }
        }
        var page = VideoGrid.page()
        page.elements += MixedPage.menu()
        #expect(Self.byPlace("clica no de baixo", on: page) == ShownByName.Finding.none)
    }

    @Test("a place said of a video is one of the videos, whatever else the page has")
    func placeOfAVideo() {
        var page = VideoGrid.page()
        page.elements += MixedPage.texts(10, y: 1_200)
        func shown(_ text: String) -> [String]? { Shelf.play(text, on: page).flatMap { ShownByName(page).offer(for: $0)?.titles } }
        for text in ["abre o vídeo de baixo", "toca o vídeo de baixo", "play the bottom video"] { #expect(shown(text) == VideoGrid.cards.suffix(3).map(\.title), "\(text)") }
        for text in ["abre o de baixo", "toca o de baixo", "click the bottom one"] { #expect(shown(text) == nil, "\(text)") }
    }

    @Test("alone on their page, with a few other links around, they are")
    func alone() {
        var page = VideoGrid.page()
        page.elements += [Shelf.element("o", .link, "Conheça o canal da oficina", Rect(x: 24, y: 100, width: 300, height: 20), parent: "web"),
                          Shelf.element("o2", .link, "Termos de uso e privacidade", Rect(x: 24, y: 1_060, width: 200, height: 16), parent: "web")]
        // When each comment was written, and one link at the top that heads nothing.
        page.elements += (0..<12).map { Shelf.element("w\($0)", .link, "há \($0 + 2) semanas", Rect(x: 700, y: 1_100 + Double($0) * 60, width: 80, height: 16), parent: "web") }
        page.elements.append(Shelf.element("o3", .link, "oficina.example e mais 3 links", Rect(x: 24, y: 40, width: 200, height: 18), parent: "web"))
        for (text, id) in [("abre o segundo resultado", "t1"), ("clica no primeiro", "t0"), ("toca o terceiro da lista", "t2"), ("abre o último", "t8")] {
            #expect(LocalScreenTargets.resolve(text, on: page)?.actions == [.click(target: .element(ElementID(rawValue: id)), button: .left, count: 1)], "\(text)")
        }
    }

    // MARK: The first of all

    @Test("a big one over the rows, with its own length, is the first")
    func highlight() {
        func big(_ index: Int, x: Double, width: Double) -> [ScreenElement] {
            [Shelf.element("bp\(index)", .link, nil, Rect(x: x, y: 150, width: width, height: width * 0.56), parent: "web"),
             Shelf.element("bd\(index)", .staticText, nil, Rect(x: x + width - 50, y: 120 + width * 0.56, width: 42, height: 16), value: "48:20", parent: "bp\(index)"),
             Shelf.element("bt\(index)", .link, "Especial da oficina: a vitrola que voltou, parte \(index + 1)", Rect(x: x, y: 160 + width * 0.56, width: width - 20, height: 26), parent: "web")]
        }
        func page(_ elements: [ScreenElement], top: Double) -> AccessibilitySnapshot {
            var page = VideoGrid.page(Array(VideoGrid.cards.prefix(6)), top: top)
            page.elements[0].frame?.size.height = 1_600
            page.elements += elements
            return page
        }
        let one = page(big(0, x: 24, width: 900), top: 740)
        for (text, id) in [("abre o primeiro vídeo", "bt0"), ("abre o segundo vídeo", "t0"), ("abre o quarto vídeo", "t2"), ("play the last video", "t5"), ("abre o segundo resultado", "t0")] {
            #expect(VideoGrid.target(text, on: one) == id, "\(text)")
        }
        #expect(ShownByName(one).items.map(\.element.id.rawValue) == ["bt0"] + (0..<6).map { "t\($0)" })
        let two = page(big(0, x: 24, width: 560) + big(1, x: 604, width: 560), top: 560)
        for (text, id) in [("abre o primeiro vídeo", "bt0"), ("abre o segundo vídeo", "bt1"), ("abre o terceiro vídeo", "t0")] { #expect(VideoGrid.target(text, on: two) == id, "\(text)") }
        // Beside the rows, nobody can tell which comes first.
        var beside = VideoGrid.page(Array(VideoGrid.cards.prefix(6)), top: 150)
        beside.elements = beside.elements.map { element in
            var element = element
            if element.id.rawValue != "web", let frame = element.frame { element.frame = Rect(x: frame.minX + 950, y: frame.minY, width: frame.size.width, height: frame.size.height) }
            return element
        } + big(0, x: 24, width: 900)
        #expect(VideoGrid.target("abre o primeiro vídeo", on: beside) == nil)
    }

    @Test("a row with more cards than there are columns is another list")
    func anotherRow() {
        var page = VideoGrid.page(cover: .drawn, timed: Set(0..<9))
        page.elements[0].frame?.size.height = 1_600
        page.elements = page.elements.map { element in
            var element = element
            if let number = Int(element.id.rawValue.dropFirst()), number > 2, let frame = element.frame {
                element.frame = Rect(x: frame.minX, y: frame.minY + 420, width: frame.size.width, height: frame.size.height)
            }
            return element
        }
        for index in 0..<6 {
            let frame = Rect(x: 24 + Double(index) * 191, y: 820, width: 170, height: 22)
            page.elements += [Shelf.element("sp\(index)", .link, nil, Rect(x: frame.minX, y: 480, width: 180, height: 330), parent: "web"),
                              Shelf.element("sh\(index)", .other, nil, frame, raw: "AXHeading", parent: "web"),
                              Shelf.element("st\(index)", .link, "Bastidores da oficina em um corte rápido, parte \(index + 1)", frame, parent: "sh\(index)")]
        }
        #expect(ShownByName(page).items.map(\.element.id.rawValue) == (0..<9).map { "t\($0)" })
        for (text, id) in [("abre o terceiro vídeo", "t2"), ("abre o quarto vídeo", "t3"), ("abre o sexto vídeo", "t5"), ("play the last video", "t8")] { #expect(VideoGrid.target(text, on: page) == id, "\(text)") }
    }

    // MARK: By its number, by its place

    @Test("one of the list by its place, whatever the verb", arguments: [
        ("toca o terceiro da lista", 3), ("toca o último da página", -1), ("coloca o terceiro da lista", 3), ("bota o último da lista", -1), ("põe a segunda dessa lista", 2), ("roda o primeiro da página", 1),
        ("assiste o quarto da busca", 4), ("play the third in the list", 3), ("put on the last one on this page", -1), ("watch the second on the screen", 2), ("toca o segundo aí da tela", 2), ("abre o terceiro que está aparecendo", 3),
    ])
    func whateverTheVerb(_ text: String, _ position: Int) {
        #expect(OrdinalReference.position(inTheList: text) == position)
        #expect(Shelf.play(text) == nil, "it is no name to search for")
        let page = VideoGrid.page()
        #expect(LocalScreenTargets.resolve(text, on: page)?.actions == [.click(target: .element(ElementID(rawValue: "t\(position < 0 ? 8 : position - 1)")), button: .left, count: 1)])
    }

    @Test("a name that starts as a position does is a name", arguments: ["toca Último Romance", "toca O Terceiro Homem", "toca Primeiros Erros", "play First Day of My Life", "coloca a música Segunda Pele", "toca a música Segundo Sol"])
    func names(_ text: String) {
        #expect(OrdinalReference.position(inTheList: text) == nil)
        #expect(Shelf.play(text) != nil)
    }

    @Test("a number is of cards that are known to be videos")
    func byNumber() {
        let engine = TurnRouterEngine(decisionProvider: nil, generator: nil, plannerSpeculationEnabled: false)
        let among = MixedPage.page(MixedPage.texts(1, y: 150) + MixedPage.videos(4, y: 330) + MixedPage.texts(6, y: 540, from: 1))
        for (page, isVideos) in [(VideoGrid.page(), true), (VideoGrid.page(live: [0, 1, 3, 4, 6, 7, 8]), false), (among, false)] {
            for text in ["toca a 3", "número 2", "play number 3"] {
                #expect((engine.numberedStep(OrdinalFixtures.transcript(text), on: page, generation: 1) != nil) == isVideos, "\(text)")
            }
        }
    }

    @Test("the lists of one reading are worked out once, and again for another reading")
    func once() {
        let page = VideoGrid.page()
        var other = page
        other.elements = page.elements.map { element in
            var element = element
            if element.id.rawValue == "t4" { element.label = "Outro título que não estava ali" }
            return element
        }
        // A memory of its own: the app's keeps two readings, and the tests running beside this one push it out.
        let memory = ScreenLists.Last()
        #expect(ScreenLists.of(page, in: memory) === ScreenLists.of(page, in: memory))
        var times = 0
        for _ in 0..<2 { _ = ScreenLists.of(page, in: memory).once(.titles) { times += 1; return times } }
        #expect(times == 1)
        for _ in 0..<2 {
            #expect(ShownByName(page).items.map(\.title) == VideoGrid.cards.map(\.title))
            #expect(ShownByName(other).items[4].title == "Outro título que não estava ali")
        }
    }
}
