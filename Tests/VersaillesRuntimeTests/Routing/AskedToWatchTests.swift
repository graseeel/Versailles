import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

/// What the router does with a request, as the session hands it over: without what is only courtesy.
private func routed(_ text: String, on page: AccessibilitySnapshot) async throws -> String {
    try await routedInFront(FastPathEngine().withoutCourtesy(FastPathEngine().restored(OrdinalFixtures.transcript(text))).text, on: page)
}

@Suite("Other ways to ask for the video in sight")
struct AskedToWatchTests {
    static let byPlace: [(String, Int)] = [
        ("quero ver o segundo vídeo", 1), ("eu quero assistir o segundo vídeo", 1), ("queria ver o último vídeo", 8), ("quero o segundo vídeo", 1), ("deixa eu ver o terceiro vídeo", 2),
        ("roda o segundo vídeo", 1), ("solta o primeiro vídeo aí", 0), ("dá play no segundo", 1), ("dá um play no segundo vídeo", 1), ("dá o play no último", 8), ("aperta o play no terceiro", 2),
        ("mete play no segundo vídeo", 1), ("assiste o primeiro", 0), ("vê o segundo vídeo", 1), ("bora ver o último vídeo", 8), ("vamos assistir o quarto vídeo", 3), ("dá pra tocar o segundo vídeo?", 1),
        ("você pode rodar o segundo vídeo?", 1), ("tu pode botar o segundo vídeo", 1), ("bota o primeiro aí", 0), ("coloca o segundo aí pra mim", 1),
        ("quero assistir ao segundo vídeo", 1), ("gostaria de ver o segundo vídeo", 1), ("toca aí o segundo vídeo", 1),
        ("play the third one", 2), ("I want to watch the last one", 8), ("I wanna watch the second video", 1), ("let me see the second video", 1), ("can you play the second one", 1), ("let's watch the last video", 8),
        ("hit play on the second one", 1), ("I'd like to watch the third video", 2), ("could you play the first video?", 0), ("watch the second one", 1), ("start the second video", 1), ("run the third video", 2),
    ]
    static let byName: [(String, Int)] = [
        ("quero ver o vídeo do KamiKit", 0), ("deixa eu ver o do KamiKit", 0), ("roda o vídeo da Cozinha da Lia", 1), ("roda o vídeo da trilha na serra", 4), ("roda o vídeo da vitrola", 6),
        ("dá um play no do KamiKit", 0), ("assiste o vídeo do telescópio caseiro", 2), ("abre o vídeo do KamiKit", 0), ("abre o vídeo da Débora Lima", 3), ("coloca o do KamiKit", 0), ("coloca a do Bigodes TV", 5),
        ("queria assistir aquele vídeo da trilha na serra", 4), ("solta o vídeo do Bigodes TV", 5), ("bora ver o da vitrola", 6), ("tu pode botar o vídeo da vitrola", 6), ("vê o vídeo do jardim que cresce na janela", 3),
        ("I want to watch the KamiKit video", 0), ("let me watch the one by KamiKit", 0), ("play the one by Bigodes TV", 5), ("open the KamiKit video", 0), ("can I see the video by Astro Rafa?", 2),
    ]
    private static let pages: [(AccessibilitySnapshot, String)] = [(VideoGrid.page(), "t")] + OneLinkGrid.Place.allCases.map { (OneLinkGrid.page($0), "l") }

    @Test("by its place, it is the one 'toca …' presses", arguments: byPlace)
    func places(_ text: String, _ card: Int) async throws {
        for (page, id) in Self.pages { #expect(try await routed(text, on: page) == "press \(id)\(card)", "\(text)") }
    }

    @Test("by its name, it is the one 'toca …' presses", arguments: byName)
    func names(_ text: String, _ card: Int) async throws {
        for (page, id) in Self.pages { #expect(try await routed(text, on: page) == "press \(id)\(card)", "\(text)") }
    }

    @Test("courtesy at the start or at the end changes nothing of it", arguments: [
        "por favor", "por gentileza", "faz favor", "fazendo o favor", "se puder", "quando puder", "se não for incômodo", "obrigado", "valeu", "please", "if you can", "if you don't mind", "thanks", "thank you so much",
    ])
    func courtesy(_ words: String) async throws {
        for (page, id) in Self.pages.prefix(2) {
            for (text, card) in [("toca o segundo vídeo", 1), ("toque o vídeo da Débora Lima", 3), ("quero ver o segundo vídeo", 1), ("dá play no segundo", 1), ("play the last one", 8), ("abre o segundo vídeo", 1), ("o segundo", 1)] {
                // "O segundo, obrigado" may only tell something.
                if text == "o segundo", ["obrigado", "valeu", "thanks", "thank you so much"].contains(words) { continue }
                for said in ["\(text), \(words)", "\(text) \(words)", "\(words), \(text)", "\(words) \(text)."] {
                    #expect(try await routed(said, on: page) == "press \(id)\(card)", "\(said)")
                }
            }
        }
    }

    @Test("'deixa eu ver' is over when it plays, and not when it only opened", arguments: [true, false])
    func untilItPlays(_ playsAtOnce: Bool) async {
        let answers = [[SilentPages.click("e12")], [SilentPages.click("e31")], [SilentPages.click("e31")]]
        let turn = await SilentPages.run("deixa eu ver o segundo vídeo", on: .list, .init(playsAtOnce: playsAtOnce), answers: answers)
        #expect(turn.executed == (playsAtOnce ? ["click"] : ["click", "click"]))
        #expect(turn.rounds == (playsAtOnce ? 0 : 1))
        #expect(turn.errors.isEmpty)
    }

    @Test("what may be a video talking is heard as it always was: no other courtesy makes it an order", arguments: ["por gentileza", "se puder", "quando der", "if you don't mind", "thank you so much"])
    func inTheRoom(_ courtesy: String) {
        func item(_ text: String) -> OrdinalReference? {
            let now = Date()
            let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .openMicrophone, soundWhileSaid: true)
            guard case let .item(item)? = TargetHere.target(of: heard, fastPath: FastPathEngine()) else { return nil }
            return item
        }
        #expect(item("abre o segundo vídeo") != nil)
        #expect(item("abre o segundo vídeo, \(courtesy)") == nil)
    }

    @Test("what is not in sight is searched for nowhere", arguments: ["quero ver o vídeo do Pato Zen", "roda o vídeo do Pato Zen", "abre o vídeo do Pato Zen", "dá play no do Pato Zen", "let me watch the Pato Zen video"])
    func notThere(_ text: String) async throws {
        for (page, _) in Self.pages { #expect(try await routed(text, on: page) == "model", "\(text)") }
    }

    @Test("what was searched for still is", arguments: ["pode tocar a música Oceano do Djavan", "você pode tocar a música Oceano do Djavan?", "coloca o vídeo do Pato Zen, por gentileza", "tu pode botar a música Oceano do Djavan"])
    func searched(_ text: String) async throws {
        #expect(try await routed(text, on: VideoGrid.page()) == "open")
    }

    @Test("with no list of videos, or asking for something else, it is the model's", arguments: [
        "quero ver o segundo", "quero ver se chove", "quero ver como faz pão", "quero ver quanto custa", "quero ver isso", "roda o programa", "roda os testes", "deixa eu ver uma coisa", "coloca o da Ana na lista", "quero ver um filme",
        "assiste comigo", "I want to see if it rains", "let me see what it says", "run the tests", "abre o do KamiKit",
    ])
    func somethingElse(_ text: String) async throws {
        let results = OrdinalFixtures.resultList()
        #expect(try await routed(text, on: results) != "open", "\(text)")
        for (page, _) in Self.pages where text != "quero ver o segundo" && text != "abre o do KamiKit" { #expect(try await routed(text, on: page) == "model", "\(text)") }
    }

    @Test("only what asks for one thing is read so", arguments: [
        "dá play", "toca", "play", "quero ver", "quero ver se chove", "quero ver o que tem aí", "deixa eu ver como ficou", "roda", "abre o Safari", "abre o Djavan", "coloca o da Ana na lista", "coloca o fone no carrinho", "coloca o vídeo do KamiKit",
        "roda o programa", "roda os testes", "run the tests", "start the timer", "quero ver a previsão do tempo", "vê o preço", "quero ver o preço do Gol", "quero o fone", "quero o segundo", "abre o segundo",
        "quero ouvir uma música", "quero ouvir o que ele disse", "let me hear what it says",
        "toca o segundo vídeo", "play the last one", "quero ver um filme", "I want to see if it works", "open the door", "open it",
    ])
    func notRead(_ text: String) {
        #expect(AskedToWatch.plain(text) == nil)
    }
}
