import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

@Suite("What was asked is on the screen it was said on")
struct AskedHereTests {
    private func screen(_ page: SilentPages.Page) -> AccessibilitySnapshot { SilentPages(page, time: ManualTimeSource()).reading().snapshot }

    private func isHere(_ request: String, _ page: SilentPages.Page) -> Bool {
        let screen = screen(page)
        return AskedHere(LoopTestFixtures.transcript(request), on: screen)?.isOn(screen) == true
    }

    @Test("said by its place, pointed at or by a name that is there", arguments: [
        "abre o segundo vídeo.", "Abre aí o segundo vídeo pra mim, por favor", "meu filho, abre esse vídeo aí de cima", "cê pode abrir esse vídeo aqui?",
        "clica no terceiro vídeo", "toca o último vídeo da lista", "bota esse aí pra tocar", "assiste o primeiro vídeo", "dá o play no segundo vídeo",
        "quero ver o vídeo do KamiKit", "toca o vídeo da Cozinha da Lia", "coloca o vídeo do came kit", "abre o vídeo do telescópio caseiro", "roda esse vídeo ali",
        "clica no Pão de ervas", "moço, toca o vídeo", "Abra, por gentileza, o quarto vídeo",
        "open the second video", "click the third one", "play this one", "can you play the last video?", "hey, open that video over there",
        "play the Astro Rafa video", "open the video by Débora Lima", "just click on this", "watch the first video on the page",
    ])
    func isThere(_ request: String) { #expect(isHere(request, .list)) }

    @Test("the author of a post with a video", arguments: ["toca o vídeo do Caio", "play Caio's video", "coloca o vídeo da Lia Moura", "clica no nome do Caio Prado"])
    func isInAPost(_ request: String) { #expect(isHere(request, .posts)) }

    @Test("it may be somewhere else", arguments: [
        "toca Queen no YouTube", "toca Djavan", "coloca a música Oceano", "abre o primeiro vídeo da Adele", "abre o segundo vídeo numa aba nova",
        "toca o vídeo do KamiKit e abre o Notas", "abre o primeiro vídeo e depois pausa", "abre o YouTube", "abre o Notas", "abre o segundo e-mail",
        "abre um vídeo de receita", "pesquisa vídeos de gato", "abre o site do KamiKit", "não abre o segundo vídeo", "como abre o segundo vídeo?",
        "aumenta o volume desse vídeo", "toca Esse Cara Sou Eu", "toca uma música", "toca música", "abre as fotos", "coloca o vídeo na pasta Viagem",
        "play Queen on Spotify", "play some jazz", "open a new tab", "open Notes", "open a cooking video", "play a song by Adele", "put the video in the Trip folder",
        "play Someone Like You", "open the fifth message", "entra nessa reunião", "abre o segundo vídeo e baixa a legenda", "join this meeting",
    ])
    func mayBeElsewhere(_ request: String) { #expect(!isHere(request, .list)) }

    @Test("what was talked about before is on no screen with nothing to play", arguments: ["toca essa música", "bota esse vídeo aí", "play this song"])
    func isOfTheConversation(_ request: String) { #expect(!isHere(request, .tab)) }

    /// The cards of a site: the picture with its length, the title, the channel and the numbers, each by itself.
    private func cards() -> AccessibilitySnapshot {
        let videos = [("a", "Gato astronauta aprende a miar em órbita", "KamiKit", "10 minutos e 32 segundos", "10:32"),
                      ("b", "Pão de ervas sem sovar em vinte minutos", "Cozinha da Lia", "8 minutos e 5 segundos", "8:05"),
                      ("c", "Como montar um telescópio caseiro", "Astro Rafa", "21 minutos e 40 segundos", "21:40"),
                      ("d", "O jardim que cresce na janela", "Débora Lima", "6 minutos e 31 segundos", "6:31")]
        func element(_ id: String, _ role: ElementRole, _ raw: String, _ text: String?, _ frame: Rect, in parent: String?) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: role == .staticText ? nil : text, value: role == .staticText ? text : nil,
                          frame: frame, isEnabled: true, actions: role == .link ? ["AXPress"] : [], parent: parent.map(ElementID.init(rawValue:)), app: SilentPages.app)
        }
        var elements = [element("w", .group, "AXWebArea", nil, Rect(x: 0, y: 80, width: 1200, height: 800), in: nil)]
        for (index, video) in videos.enumerated() {
            let x = 40 + Double(index % 3) * 380, y = 150 + Double(index / 3) * 330, card = "l" + video.0
            elements += [
                element(card, .group, "AXGroup", nil, Rect(x: x, y: y, width: 360, height: 300), in: "w"),
                element("p" + video.0, .link, "AXLink", video.3, Rect(x: x, y: y, width: 360, height: 202), in: card),
                element("i" + video.0, .image, "AXImage", nil, Rect(x: x, y: y, width: 360, height: 202), in: "p" + video.0),
                element("s" + video.0, .staticText, "AXStaticText", video.4, Rect(x: x + 300, y: y + 176, width: 50, height: 18), in: "p" + video.0),
                element("t" + video.0, .link, "AXLink", video.1, Rect(x: x, y: y + 212, width: 340, height: 22), in: card),
                element("c" + video.0, .link, "AXLink", video.2, Rect(x: x, y: y + 240, width: 110, height: 18), in: card),
                element("n" + video.0, .staticText, "AXStaticText", "88 mil visualizações • há 1 semana", Rect(x: x, y: y + 264, width: 300, height: 18), in: card),
            ]
        }
        return AccessibilitySnapshot(app: SilentPages.app, windowTitle: "Início · Vídeos", elements: elements, capturedAt: Date(timeIntervalSince1970: 1_750_000_000))
    }

    @Test("which press is the one asked for", arguments: [
        // By its place, which one is the second is for the list to say. The link to a channel is none of them.
        ("abre o segundo vídeo", ["pb", "tb"], ["ca", "cb"]), ("open the second video", ["pb", "tb"], ["cb", "cc"]),
        ("coloca o vídeo do KamiKit", ["pa", "ta"], ["ca", "pb", "tc"]), ("abre o vídeo do pão de ervas", ["pb", "tb"], ["pa", "cb"]),
        ("play the Astro Rafa video", ["pc", "tc"], ["cc", "pa"]), ("clica em Astro Rafa", ["cc"], ["pa", "cb"]),
    ])
    func whichPress(_ request: String, _ its: [String], _ others: [String]) throws {
        let screen = cards()
        let here = try #require(AskedHere(LoopTestFixtures.transcript(request), on: screen))
        #expect(here.isOn(screen))
        func isIt(_ id: String) throws -> Bool {
            let element = try #require(screen.elements.first { $0.id.rawValue == id })
            var scene = StepScene()
            (scene.targetRole, scene.targetName, scene.targetFrame) = (element.role, element.label, element.frame)
            return here.isIt(.init(action: .click(target: .element(element.id), button: .left, count: 1), scene: scene, changedScreen: true, round: 0), on: screen)
        }
        for id in its { #expect(try isIt(id), "\(id)") }
        for id in others { #expect(try !isIt(id), "\(id)") }
    }

    @Test("what leaves the screen, and what does not")
    func leaves() throws {
        let screen = screen(.list)
        let here = try #require(AskedHere(LoopTestFixtures.transcript("abre o segundo vídeo"), on: screen))
        func press(_ key: String, _ modifiers: Set<Modifier>) throws -> Action { .press(try KeyCombo(key: key, modifiers: modifiers)) }
        func click(_ id: String) -> Action { .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1) }
        let address = try #require(URL(string: "https://www.example.com/search?q=v%C3%ADdeo"))
        for action: Action in [.openURL(address), .openApplication(name: "Notas"), .typeText(text: "vídeo", into: nil), click("e41"),
                               try press("t", [.command]), try press("l", [.command]), try press("2", [.command]), try press("tab", [.control])] {
            #expect(here.leaves(action, on: screen), "\(LoopDiagnostics.verb(of: action))")
        }
        for action: Action in [click("e12"), .wait(milliseconds: 500), .scroll(target: .focused, dx: 0, dy: -600), try press("return", []), try press("down", [])] {
            #expect(!here.leaves(action, on: screen), "\(LoopDiagnostics.verb(of: action))")
        }
    }

    @Test("the address of what was named is no way out")
    func isNamed() throws {
        let screen = screen(.posts)
        let here = try #require(AskedHere(LoopTestFixtures.transcript("clica em Caio Prado"), on: screen))
        #expect(here.isOn(screen))
        #expect(!here.leaves(.openURL(try #require(URL(string: "https://caioprado.example.com"))), on: screen))
        #expect(here.leaves(.openURL(try #require(URL(string: "https://example.com/?q=caio+prado"))), on: screen))
    }
}
