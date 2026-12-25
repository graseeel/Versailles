import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Pages where a count that starts at the cards it knows lands on the wrong one.
enum CountedPage {
    typealias S = Shelf
    /// How the big one over the rows is made, with no length on it.
    enum Highlight: CaseIterable { case picture, centred, drawn, button, box, oneLink, pair, playsAlone }

    /// Six videos in rows, with `over` above them.
    static func grid(_ cover: VideoGrid.Cover = .drawn, timed: Bool = false, under over: [ScreenElement]) -> AccessibilitySnapshot {
        var page = VideoGrid.page(Array(VideoGrid.cards.prefix(6)), cover: cover, timed: timed ? Set(0..<6) : [], top: 740)
        page.elements[0].frame?.size.height = 1_600
        page.elements += over
        return page
    }

    static func highlight(_ made: Highlight, mark: String? = "AO VIVO") -> [ScreenElement] {
        let title = "Especial da oficina: a vitrola que voltou"
        func big(_ index: Int, x: Double, width: Double, role: ElementRole = .link, raw: String? = nil, name: String? = nil, isTitled: Bool = true) -> [ScreenElement] {
            var box = S.element("bp\(index)", role, name, Rect(x: x, y: 150, width: width, height: width * 0.56), raw: raw, parent: "web")
            if made == .playsAlone || made == .drawn { box.actions = [] }
            return [box] + (mark.map { [S.element("bd\(index)", .staticText, nil, Rect(x: x + 12, y: 162, width: 70, height: 16), value: $0, parent: "bp\(index)")] } ?? [])
                + (isTitled ? [S.element("bt\(index)", .link, title + ", parte \(index + 1)", Rect(x: x, y: 160 + width * 0.56, width: width - 20, height: 26), parent: "web")] : [])
        }
        return switch made {
        case .picture: big(0, x: 24, width: 900)
        case .centred: big(0, x: 250, width: 900)
        case .drawn: big(0, x: 24, width: 900, role: .image)
        case .button: big(0, x: 24, width: 900, role: .button, name: title, isTitled: false)
        case .box: big(0, x: 24, width: 900, role: .group, raw: "AXGroup", name: title, isTitled: false)
        case .oneLink: big(0, x: 24, width: 900, name: [mark, title, "Oficina do Beto"].compactMap { $0 }.joined(separator: " "), isTitled: false)
        case .pair: big(0, x: 24, width: 560) + big(1, x: 604, width: 560)
        case .playsAlone: big(0, x: 24, width: 900, role: .group, raw: "AXGroup", name: "Player de vídeo", isTitled: false)
        }
    }

    /// A table of songs, each with its length in a column of its own.
    static func songs(_ count: Int, y: Double, title role: ElementRole = .link, inWords: Bool = false) -> [ScreenElement] {
        (0..<count).flatMap { index -> [ScreenElement] in
            let y = y + Double(index) * 56, name = ["Vou de barco", "Maré mansa", "Farol aceso", "Rede na varanda", "Chuva de janeiro", "Areia fina"][index % 6]
            return [S.element("row\(index)", .row, nil, Rect(x: 180, y: y, width: 900, height: 48), raw: "AXRow", parent: "web"),
                    S.element("n\(index)", role, role == .staticText ? nil : name, Rect(x: 240, y: y + 12, width: 300, height: 22), value: role == .staticText ? name : nil, parent: "row\(index)"),
                    S.element("l\(index)", .staticText, inWords ? "3 minutos e 2\(index) segundos" : nil, Rect(x: 1_000, y: y + 14, width: 40, height: 18), value: "3:2\(index)", parent: "row\(index)")]
        }
    }
}

@Suite("The first is the first on the screen")
struct FirstOnTheScreenTests {
    private func isLeftToTheModel(_ text: String, on page: AccessibilitySnapshot) -> Bool {
        LocalScreenTargets.resolve(text, on: page) == nil && LocalScreenTargets.ordinalCandidates(for: text, on: page) == nil
    }
    private func pressed(_ text: String, on page: AccessibilitySnapshot) -> String? {
        guard case let .click(.element(id), _, _)? = LocalScreenTargets.resolve(text, on: page)?.actions.first else { return nil }
        return id.rawValue
    }

    // MARK: Something bigger over the rows

    static let fromTheTop = ["abre o primeiro vídeo", "abre o segundo vídeo", "toca o terceiro vídeo", "abre o primeiro resultado", "clica no primeiro", "o segundo da lista",
                             "open the first video", "play the second video", "click the first one"]

    @Test("a big one with no length over the rows may be the first: from the top, the model counts", arguments: CountedPage.Highlight.allCases, ["AO VIVO", "Estreia", nil])
    func highlight(_ made: CountedPage.Highlight, _ mark: String?) {
        for (cover, timed) in [(VideoGrid.Cover.drawn, false), (.named, false), (.readOut, false), (.drawn, true)] {
            let page = CountedPage.grid(cover, timed: timed, under: CountedPage.highlight(made, mark: mark))
            for text in Self.fromTheTop { #expect(isLeftToTheModel(text, on: page), "\(text) \(cover) \(timed)") }
            // Nothing over them changes which is the last.
            for text in ["abre o último vídeo", "play the last video"] { #expect(pressed(text, on: page) == "t5", "\(text) \(cover) \(timed)") }
        }
    }

    @Test("nor is it one of the others by its number or by its place", arguments: CountedPage.Highlight.allCases)
    func byNumberOrPlace(_ made: CountedPage.Highlight) async throws {
        let page = CountedPage.grid(under: CountedPage.highlight(made))
        for text in ["a 1", "número 2", "abre o de cima", "toca o vídeo de cima", "number 1", "open the top one"] {
            #expect(try await !routedInFront(text, on: page).hasPrefix("press t"), "\(text)")
        }
        // With one in each row under it, the highest row has one alone.
        var column = VideoGrid.page(Array(VideoGrid.cards.prefix(4)), columns: 1, cover: .drawn, top: 740)
        column.elements[0].frame?.size.height = 2_000
        column.elements += CountedPage.highlight(made)
        for text in ["abre o de cima", "toca o vídeo de cima", "open the top one"] { #expect(try await !routedInFront(text, on: column).hasPrefix("press t"), "\(text)") }
        #expect(try await routedInFront("abre o de baixo", on: column) == "press t3")
    }

    @Test("what heads a page and is no video leaves the first where it is")
    func headsOfPages() async throws {
        typealias S = Shelf
        let heads: [[ScreenElement]] = [
            // A banner, thin or not so thin, and the notice of a plan.
            [S.element("b", .link, "Assine o plano da família com desconto", Rect(x: 24, y: 150, width: 1_200, height: 200), parent: "web")],
            [S.element("b", .link, nil, Rect(x: 24, y: 150, width: 1_160, height: 390), parent: "web")],
            [S.element("b", .button, "Conheça a nova programação", Rect(x: 24, y: 150, width: 900, height: 90), parent: "web")],
            // The cover of a channel, with whose it is.
            [S.element("b", .image, "Capa do canal", Rect(x: 0, y: 90, width: 1_400, height: 260), parent: "web"),
             S.element("a", .image, "Foto do perfil", Rect(x: 24, y: 370, width: 160, height: 160), parent: "web"),
             S.element("n", .link, "Oficina do Beto e da Lia", Rect(x: 200, y: 400, width: 320, height: 40), parent: "web")],
            [S.element("a", .link, "Foto do perfil", Rect(x: 24, y: 150, width: 400, height: 400), parent: "web")],
            // The name of the site, drawn.
            [S.element("b", .link, "Página inicial", Rect(x: 24, y: 90, width: 130, height: 60), parent: "web")],
            [S.element("b", .link, "Vitrola da casa", Rect(x: 24, y: 150, width: 240, height: 150), parent: "web")],
            // A picture that opens nothing.
            [S.element("b", .image, nil, Rect(x: 24, y: 150, width: 900, height: 506), parent: "web")],
            // An ad says so.
            [S.element("b", .link, "Panela que não gruda da Loja da Ana", Rect(x: 24, y: 150, width: 900, height: 506), parent: "web"),
             S.element("m", .staticText, nil, Rect(x: 24, y: 662, width: 90, height: 16), value: "Patrocinado", parent: "web")],
            // What rolls in the header of the site.
            [S.element("top", .group, nil, Rect(x: 0, y: 90, width: 1_400, height: 580), raw: "AXLandmarkBanner", parent: "web"),
             S.element("b", .link, "Novidades da semana", Rect(x: 24, y: 150, width: 900, height: 506), parent: "top")],
            // Under the rows.
            [S.element("b", .link, "Bastidores da oficina em fotos", Rect(x: 24, y: 1_340, width: 640, height: 360), parent: "web")],
        ]
        for (index, head) in heads.enumerated() {
            for (cover, timed) in [(VideoGrid.Cover.drawn, false), (.named, false), (.drawn, true)] {
                let page = CountedPage.grid(cover, timed: timed, under: head)
                for (text, id) in [("abre o primeiro vídeo", "t0"), ("play the second video", "t1"), ("abre o último vídeo", "t5")] {
                    #expect(pressed(text, on: page) == id, "\(text) \(index) \(cover) \(timed)")
                }
            }
            let page = CountedPage.grid(under: head)
            for (text, id) in [("clica no primeiro", "t0"), ("a 2", "t1")] { #expect(try await routedInFront(text, on: page) == "press \(id)", "\(text) \(index)") }
        }
    }

    @Test("a length on it settles that it is the first, whatever is drawn in it or around it")
    func withItsLength() {
        typealias S = Shelf
        let frame = Rect(x: 24, y: 150, width: 900, height: 504)
        let big = CountedPage.highlight(.picture, mark: "48:20").map { element in
            var element = element
            if element.id.rawValue == "bd0" { element.frame = Rect(x: 870, y: 630, width: 42, height: 16) }
            return element
        }
        for extra in [S.element("i", .image, nil, frame, parent: "bp0"), S.element("i", .group, nil, Rect(x: 20, y: 146, width: 908, height: 556), parent: "web")] {
            for (text, id) in [("abre o primeiro vídeo", "bt0"), ("abre o segundo vídeo", "t0")] { #expect(pressed(text, on: CountedPage.grid(under: big + [extra])) == id, "\(text)") }
        }
    }

    @Test("between two rows or beside them, it leaves alone the ones before it")
    func betweenRows() {
        typealias S = Shelf
        var page = VideoGrid.page(Array(VideoGrid.cards.prefix(6)), cover: .drawn)
        page.elements[0].frame?.size.height = 1_600
        page.elements = page.elements.map { element in
            var element = element
            if let number = Int(element.id.rawValue.dropFirst()), number > 2, let frame = element.frame { element.frame = Rect(x: frame.minX, y: frame.minY + 560, width: frame.size.width, height: frame.size.height) }
            return element
        }
        page.elements.append(S.element("b", .link, "AO VIVO Especial da oficina", Rect(x: 24, y: 450, width: 900, height: 504), parent: "web"))
        for (text, id) in [("abre o primeiro vídeo", "t0"), ("open the third video", "t2")] { #expect(pressed(text, on: page) == id, "\(text)") }
        for text in ["abre o quarto vídeo", "abre o quinto vídeo"] { #expect(isLeftToTheModel(text, on: page), "\(text)") }
        // At the left of a column of them: a link may be the first of all. What plays in the page already is not one to open.
        func beside(_ role: ElementRole, _ name: String) -> AccessibilitySnapshot {
            var page = VideoGrid.page(Array(VideoGrid.cards.prefix(5)), columns: 1, cover: .drawn)
            page.elements[0].frame?.size.height = 1_600
            page.elements = page.elements.map { element in
                var element = element
                if element.id.rawValue != "web", let frame = element.frame { element.frame = Rect(x: frame.minX + 950, y: frame.minY, width: frame.size.width, height: frame.size.height) }
                return element
            } + [S.element("b", role, name, Rect(x: 24, y: 150, width: 900, height: 506), parent: "web")]
            return page
        }
        #expect(isLeftToTheModel("abre o primeiro vídeo", on: beside(.link, "AO VIVO Especial da oficina")))
        #expect(pressed("abre o primeiro vídeo", on: beside(.group, "Player de vídeo")) == "t0")
    }

    @Test("scrolled past it, the first is the first in sight")
    func scrolledPast() {
        var page = CountedPage.grid(under: CountedPage.highlight(.picture))
        page.elements = page.elements.map { element in
            var element = element
            if element.id.rawValue != "web", let frame = element.frame { element.frame = Rect(x: frame.minX, y: frame.minY - 640, width: frame.size.width, height: frame.size.height) }
            return element
        }
        #expect(pressed("abre o primeiro vídeo", on: page) == "t0")
    }

    // MARK: An ad among the words of a card

    private static func names(_ second: String, _ place: OneLinkGrid.Place = .end) -> [String] {
        var names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, place) }
        names[1] = second
        return names
    }

    @Test("an ad says so anywhere among the words of a card that is one link", arguments: [
        "Panela que não gruda Loja da Ana Patrocinado", "Panela que não gruda Patrocinado Loja da Ana", "Panela que não gruda Loja da Ana Patrocinado Compre agora",
        "Panela que não gruda Loja da Ana Anúncio Saiba mais", "Panela que não gruda 0:30 Loja da Ana Anúncio Saiba mais", "Panela que não gruda Loja da Ana · Parceria paga · há 2 dias",
        "The pan that never sticks Ana's Store Sponsored", "The pan that never sticks Sponsored Ana's Store Shop now", "The pan that never sticks Ana's Store Ad 0:15 Shop now",
    ])
    func adInTheMiddle(_ name: String) async throws {
        for place in OneLinkGrid.Place.allCases {
            let page = OneLinkGrid.page(Self.names(name, place))
            for text in ["abre o segundo vídeo", "open the second video", "clica no segundo", "abre o terceiro vídeo"] {
                let id = pressed(text, on: page), right = text.contains("terceiro") ? "l3" : "l2"
                #expect(id == right || id == nil && isLeftToTheModel(text, on: page), "\(text): \(id ?? "-")")
            }
            #expect(try await !["press l1"].contains(routedInFront("a 2", on: page)))
            #expect(pressed("abre o primeiro vídeo", on: page) == "l0")
            #expect(pressed("abre o último vídeo", on: page) == "l8")
        }
    }

    @Test("where the mark plainly is one, the ad is out of the count and nothing waits", arguments: [
        "Panela que não gruda Loja da Ana Patrocinado", "0:30 Patrocinado Panela que não gruda Loja da Ana", "Anúncio Panela que não gruda Loja da Ana", "Sponsored The pan that never sticks",
    ])
    func plainAd(_ name: String) {
        let page = OneLinkGrid.page(Self.names(name, name.hasPrefix("0") ? .start : .end))
        for (text, id) in [("abre o segundo vídeo", "l2"), ("abre o terceiro vídeo", "l3")] { #expect(pressed(text, on: page) == id, "\(text)") }
    }

    @Test("a title that is about ads is a title", arguments: [
        "Como fazer um anúncio que vende Escola da Lia", "Vi cem anúncios em um dia só KamiKit", "Como Fazer um Anúncio que Vende Escola da Lia", "O anúncio mais caro do mundo KamiKit",
        "How to make an ad that sells Lia's School", "I watched every ad for a week KamiKit", "Fui promovido e agora? Escola da Lia",
    ])
    func aboutAds(_ title: String) {
        for name in ["\(title) 1,2 mi de visualizações há 3 dias 9:14", "9:14 \(title) 1,2 mi de visualizações há 3 dias"] {
            let page = OneLinkGrid.page(Self.names(name, name.hasPrefix("9") ? .start : .end))
            for (text, id) in [("abre o segundo vídeo", "l1"), ("abre o terceiro vídeo", "l2")] { #expect(pressed(text, on: page) == id, "\(text) \(name)") }
        }
    }

    @Test("a title with the word written as a mark is: nobody can tell, and no other is pressed in its place", arguments: [
        "Google Ads Explicado Escola da Lia", "Tudo Sobre Publicidade Escola da Lia", "Why Every Ad Looks Alike Lia's School",
    ])
    func looksLikeAMark(_ title: String) {
        for (name, place) in [("\(title) 9:14", OneLinkGrid.Place.end), ("9:14 \(title)", .start)] {
            let page = OneLinkGrid.page(Self.names(name, place))
            for text in ["abre o segundo vídeo", "abre o terceiro vídeo", "open the second video"] { #expect(isLeftToTheModel(text, on: page), "\(text) \(name)") }
            #expect(pressed("abre o primeiro vídeo", on: page) == "l0")
        }
    }

    // MARK: Songs beside clips

    @Test("with songs in rows of their own, a song is none of the clips", arguments: [ElementRole.link, .staticText], [false, true])
    func songsAndClips(_ role: ElementRole, _ inWords: Bool) async throws {
        for (songs, clips) in [(150.0, 560.0), (420.0, 150.0)] {
            let page = MixedPage.page(CountedPage.songs(6, y: songs, title: role, inWords: inWords) + MixedPage.videos(4, y: clips))
            for text in ["toca a terceira música", "toca a primeira música", "coloca a segunda música", "toca a última música", "play the third song", "abre a terceira música"] {
                #expect(isLeftToTheModel(text, on: page), "\(text) \(songs)")
                #expect(try await !routedInFront(text, on: page).hasPrefix("press t"), "\(text) \(songs)")
            }
            for (text, id) in [("toca o terceiro vídeo", "t2"), ("play the first video", "t0")] { #expect(VideoGrid.target(text, on: page) == id, "\(text) \(songs)") }
        }
    }

    @Test("rows that are one link each, with the length at the end of the name, are songs too")
    func songsInOneLink() {
        let rows = ["Vou de barco", "Maré mansa", "Farol aceso", "Rede na varanda"].enumerated().map {
            Shelf.element("n\($0.offset)", .link, "\($0.element) KamiKit 3:2\($0.offset)", Rect(x: 180, y: 560 + Double($0.offset) * 56, width: 900, height: 48), parent: "web")
        }
        let page = MixedPage.page(rows + MixedPage.videos(4, y: 150))
        for text in ["toca a terceira música", "clica no terceiro", "play the third song"] { #expect(isLeftToTheModel(text, on: page), "\(text)") }
        #expect(pressed("toca o terceiro vídeo", on: page) == "t2")
    }

    @Test("with no such rows, a song is one of the cards")
    func songsThatAreCards() {
        // What plays at the foot of the page has two times, in one row.
        let bar = ["1:23", "3:45"].enumerated().map { Shelf.element("b\($0.offset)", .staticText, nil, Rect(x: 300 + Double($0.offset) * 500, y: 1_300, width: 40, height: 16), value: $0.element, parent: "web") }
        for page in [VideoGrid.page(), MixedPage.page(MixedPage.videos(4, y: 330) + MixedPage.texts(6, y: 540)), MixedPage.page(MixedPage.videos(4, y: 330) + bar)] {
            for (text, id) in [("toca a segunda música", "t1"), ("play the third song", "t2")] { #expect(pressed(text, on: page) == id, "\(text)") }
        }
    }
}
