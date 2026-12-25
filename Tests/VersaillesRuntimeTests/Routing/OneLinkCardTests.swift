import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A page of videos in which a card is one thing to press, with all of its words in one name: the title, whose it is, how many saw it,
/// when, and the length wherever the site writes it.
enum OneLinkGrid {
    typealias S = Shelf
    enum Place: CaseIterable { case start, middle, end }

    /// What the page says after whose it is, on each card.
    static let counts = ["1,2 mi de visualizações há 3 dias", "845 mil visualizações há 2 semanas", "12 mil visualizações há 5 horas", "3,4 mi de visualizações há 1 ano",
                         "998 visualizações há 20 minutos", "77 mil visualizações há 4 meses", "6 mil visualizações há 1 dia", "2 mi de visualizações há 2 anos", "310 mil visualizações há 6 dias"]

    static func name(_ index: Int, _ place: Place, inWords: Bool = false, counted: Bool = true) -> String {
        let card = VideoGrid.cards[index], length = inWords ? card.words : card.length, count = counted ? " " + counts[index] : ""
        return switch place {
        case .start: "\(length) \(card.title) \(card.owner)\(count)"
        case .middle: "\(card.title) \(length) \(card.owner)\(count)"
        case .end: "\(card.title) \(card.owner)\(count) \(length)"
        }
    }

    static func page(
        _ names: [String], columns: Int = 3, role: ElementRole = .link, raw: String? = nil, height: Double = 280, extra: [ScreenElement] = []
    ) -> AccessibilitySnapshot {
        var elements = [S.element("web", .other, nil, Rect(x: 0, y: 80, width: 1_400, height: 1_100), raw: "AXWebArea")]
        for (index, name) in names.enumerated() {
            let frame = Rect(x: 24 + Double(index % columns) * 382, y: 150 + Double(index / columns) * 300, width: 360, height: height)
            elements.append(S.element("l\(index)", role, name.isEmpty ? nil : name, frame, raw: raw, parent: "web"))
        }
        return AccessibilitySnapshot(app: S.browser, windowTitle: "Início · Vídeos", elements: elements + extra, capturedAt: Date(timeIntervalSince1970: 1_000))
    }

    static func page(_ place: Place, inWords: Bool = false, counted: Bool = true) -> AccessibilitySnapshot {
        page(VideoGrid.cards.indices.map { name($0, place, inWords: inWords, counted: counted) })
    }

    /// The texts drawn inside each card, one under another, as a browser lists them under the link.
    static func parts(_ index: Int, columns: Int = 3, of card: String = "l") -> [ScreenElement] {
        let x = 24 + Double(index % columns) * 382, y = 150 + Double(index / columns) * 300, video = VideoGrid.cards[index]
        return [(video.length, Rect(x: x + 310, y: y + 178, width: 42, height: 16)), (video.title, Rect(x: x, y: y + 206, width: 330, height: 22)),
                (video.owner, Rect(x: x, y: y + 232, width: 110, height: 18)), (counts[index], Rect(x: x, y: y + 254, width: 240, height: 18))]
            .enumerated().map { S.element("x\(index)\($0.offset)", .staticText, nil, $0.element.1, value: $0.element.0, parent: "\(card)\(index)") }
    }
}

@Suite("A card that is one link, with its length in the name")
struct OneLinkCardTests {
    private static let titles = VideoGrid.cards.map { "\($0.title) \($0.owner)" }
    private func titles(_ page: AccessibilitySnapshot) -> [String] { ShownByName(page).items.map(\.title) }
    private func second(_ page: AccessibilitySnapshot) -> String? { VideoGrid.target("abre o segundo vídeo", on: page) }

    @Test("wherever the length is, all of them are videos, and it is no part of the title", arguments: OneLinkGrid.Place.allCases, [false, true])
    func theLength(_ place: OneLinkGrid.Place, _ inWords: Bool) {
        for counted in [false, true] {
            let page = OneLinkGrid.page(place, inWords: inWords, counted: counted)
            #expect(titles(page) == Self.titles, "\(place) \(inWords) \(counted)")
            for (text, id) in [("abre o segundo vídeo", "l1"), ("abre o primeiro vídeo", "l0"), ("play the last video", "l8")] {
                #expect(VideoGrid.target(text, on: page) == id, "\(text)")
            }
        }
    }

    @Test("whose it is, at the end of the same words, is found as it was said and as it was heard", arguments: OneLinkGrid.Place.allCases)
    func names(_ place: OneLinkGrid.Place) {
        for counted in [false, true] {
            let page = OneLinkGrid.page(place, counted: counted)
            for (text, card) in [
                ("coloca o vídeo do KamiKit", 0), ("coloca esse vídeo do came kit ali", 0), ("toca kamikiche ali", 0), ("coloca o vídeo do kamikite", 0), ("play that KamiKit video", 0),
                ("toca o vídeo da Cozinha da Lia", 1), ("toca Astro Rafa", 2), ("toca esse vídeo do telescópio caseiro", 2), ("play the video by Débora Lima", 3), ("toca esse vídeo da ciencia de bolso", 8),
            ] {
                #expect(Shelf.found(text, on: page) == card, "\(place) \(counted): \(text)")
            }
            for text in ["toca Djavan", "toca o vídeo da Marina Sena", "toca visualizações", "toca a música Dez Dias"] {
                #expect(Shelf.found(text, on: page) == nil, "\(place) \(counted): \(text)")
            }
        }
    }

    @Test("asked for in many ways, the one meant is pressed with no model", arguments: [
        ("coloca aí pra mim o vídeo da Cozinha da Lia", 1), ("bota o terceiro da lista aí", 2), ("toca o último da página, por favor", 8),
        ("põe esse vídeo do came kit que tá aparecendo", 0),
        ("abre o quinto", 4), ("toca a 3", 2), ("coloca o vídeo do Bigodes TV", 5), ("play the third one on the list", 2), ("please play the video by Astro Rafa", 2), ("put on that KamiKit video", 0),
        ("play this video about the blue sky", nil), ("toca Djavan", nil), ("coloca uma música da Adele", nil),
    ] as [(String, Int?)])
    func ways(_ text: String, _ card: Int?) async throws {
        for place in OneLinkGrid.Place.allCases {
            let done = try await routedInFront(text, on: OneLinkGrid.page(place))
            if let card { #expect(done == "press l\(card)", "\(place)") } else { #expect(!done.hasPrefix("press"), "\(place)") }
        }
    }

    @Test("two that fit are asked about by their titles, with no length and no count")
    func twoAlike() {
        for place in OneLinkGrid.Place.allCases {
            var names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, place) }
            names[3] = names[3].replacingOccurrences(of: "Débora Lima", with: "KamiKit")
            let page = OneLinkGrid.page(names), play = Shelf.play("coloca esse vídeo do KamiKit ali")
            #expect(play.flatMap { ShownByName(page).offer(for: $0)?.titles } == ["Gato astronauta aprende a miar em órbita KamiKit", "O jardim que cresce na janela KamiKit"])
        }
    }

    @Test("the texts drawn inside the link tell its title from whose it is")
    func parts() {
        let names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, .start) }
        let page = OneLinkGrid.page(names, extra: names.indices.flatMap { OneLinkGrid.parts($0) })
        #expect(titles(page) == VideoGrid.cards.map(\.title))
        #expect(second(page) == "l1")
        for (text, card) in [("toca KamiKit", 0), ("toca kamikiche ali", 0), ("coloca o vídeo da Cozinha da Lia", 1)] { #expect(Shelf.found(text, on: page) == card, "\(text)") }
    }

    @Test("what the time is called goes with it, and an ad says so at the end of the same words")
    func labels() {
        for label in ["Duração: ", "Tempo: "] {
            #expect(titles(OneLinkGrid.page(VideoGrid.cards.map { "\($0.title) \($0.owner) \(label)\($0.length)" })) == Self.titles)
            #expect(titles(OneLinkGrid.page(VideoGrid.cards.map { "\(label)\($0.length) \($0.title) \($0.owner)" })) == Self.titles)
        }
        var names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, .end) }
        names[1] = "Panela que não gruda Loja da Ana Patrocinado 0:30"
        #expect(second(OneLinkGrid.page(names)) == "l2")
        #expect(titles(OneLinkGrid.page(names)) == Self.titles.enumerated().filter { $0.offset != 1 }.map(\.element))
    }

    @Test("a number that is of the title stays in it")
    func numbers() {
        let names = zip(["9:41", "4:10", "12:31", "8:05", "15:02", "3:20"], 0..<6).map { "\($0) Curso de violão, aula \($1 + 1) KamiKit \(OneLinkGrid.counts[$1])" }
        let page = OneLinkGrid.page(names)
        #expect(titles(page) == (0..<6).map { "Curso de violão, aula \($0 + 1) KamiKit" })
        #expect(Shelf.found("toca o vídeo da aula 5 do curso de violão", on: page) == 4)
        #expect(titles(OneLinkGrid.page((0..<6).map { "Série da lua episódio \($0 + 1) completo 2\($0):10" })) == (0..<6).map { "Série da lua episódio \($0 + 1) completo" })
        #expect(titles(OneLinkGrid.page((0..<6).map { "\(6 - $0 % 4):1\($0) De volta à oficina, parte \($0 + 1) 1.\($0)M views \($0 + 2) days ago" })) == (0..<6).map { "De volta à oficina, parte \($0 + 1)" })
    }

    @Test("a live one has no length and is one of them")
    func live() {
        var names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, .start) }
        names[1] = "AO VIVO Pão de ervas sem sovar Cozinha da Lia 310 assistindo"
        let page = OneLinkGrid.page(names)
        #expect(ShownByName(page).items.count == 9)
        #expect(second(page) == "l1")
        #expect(VideoGrid.target("abre o terceiro vídeo", on: page) == "l2")
    }

    @Test("a time in one name, a score, when it was, an hour or how long it takes to read is no length", arguments: [
        ["O trem das 10:30", "Encontro na praça 10:30", "Sol e chuva na serra", "Time vira para 2:1 no fim", "Como montar um telescópio caseiro", "O jardim que cresce na janela", "Dez dobraduras fáceis de papel"],
        ["Prefeitura anuncia obras há 2 horas", "Chuva fecha a serra há 5 horas", "Time vence o clássico há 20 minutos", "Feira de livros começa há 3 horas"],
        ["City announces roadworks 2 hours ago", "Rain closes the mountain road 5 hours ago", "Local team wins the final 20 minutes ago", "Book fair opens 3 hours ago"],
        ["Prefeitura anuncia obras hoje às 14:30", "Chuva fecha a serra hoje às 13:10", "Time vence o clássico hoje às 11:45", "Feira de livros começa hoje às 09:05"],
        ["24/12/2026 14:32 Prefeitura anuncia obras", "24/12/2026 13:10 Chuva fecha a serra", "23/12/2026 22:45 Time vence o clássico", "23/12/2026 20:05 Feira de livros começa"],
        ["Como guardar tomates 5 minutos de leitura", "O café que não amarga 8 minutos de leitura", "Plantas para sombra 4 minutos de leitura", "Um balcão de madeira 6 minutos de leitura"],
        ["14:32 Prefeitura anuncia obras", "14:10 Chuva fecha a serra", "13:55 Time vence o clássico", "13:20 Feira de livros começa", "12:47 Trem volta a circular"],
        ["20:00 Jornal da noite", "20:45 Novela das oito e meia", "21:30 Cinema em casa", "22:15 Conversa na varanda", "23:40 Filme da madrugada", "23:55 Notícias da noite"],
        ["Flamingos vencem Tucanos 2:1", "Garças empatam com Tucanos 1:1", "Sabiás perdem para Garças 0:3", "Tucanos vencem Sabiás 4:2"],
    ])
    func noLength(_ names: [String]) {
        for columns in [1, 2] {
            let page = OneLinkGrid.page(names, columns: columns)
            #expect(titles(page) == [], "\(names[0])")
            #expect(second(page) == nil, "\(names[0])")
        }
    }
}

@Suite("Other makes of card")
struct CardMakeTests {
    private func titles(_ page: AccessibilitySnapshot) -> [String] { ShownByName(page).items.map(\.title) }

    @Test("a link on the picture alone, with the title drawn under it")
    func pictureAlone() {
        for isNamed in [false, true] {
            let names = VideoGrid.cards.map { isNamed ? $0.length : "" }
            let page = OneLinkGrid.page(names, height: 202, extra: names.indices.flatMap { index in
                OneLinkGrid.parts(index).filter { !isNamed || !$0.id.rawValue.hasSuffix("0") }.map { part in
                    var part = part
                    if !part.id.rawValue.hasSuffix("0") { part.parent = ElementID(rawValue: "web") }
                    return part
                }
            })
            #expect(titles(page) == VideoGrid.cards.map(\.title))
            #expect(VideoGrid.target("abre o segundo vídeo", on: page) == "l1")
            #expect(Shelf.found("coloca esse vídeo do kamikiche ali", on: page) == 0)
        }
    }

    @Test("a card to press that is no link", arguments: [ElementRole.button, .group])
    func noLink(_ role: ElementRole) {
        let names = VideoGrid.cards.indices.map { OneLinkGrid.name($0, .end) }, unnamed = OneLinkGrid.page(names.map { _ in "" }, role: role, extra: names.indices.flatMap { OneLinkGrid.parts($0) })
        for page in [OneLinkGrid.page(names, role: role), unnamed] {
            #expect(ShownByName(page).items.count == 9)
            #expect(VideoGrid.target("abre o segundo vídeo", on: page) == "l1")
            #expect(Shelf.found("coloca o vídeo do KamiKit", on: page) == 0)
        }
        #expect(ShownByName(OneLinkGrid.page(VideoGrid.cards.map(\.title), role: role)).items.isEmpty)
    }
}
