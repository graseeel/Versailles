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
        "nessa página, abre o segundo vídeo", "aqui, toca o segundo vídeo", "no Teste vídeos, abre o segundo vídeo", "toca esse outro vídeo", "abre esse vídeo do KamiKit",
        "open the second video", "on this page, open the second video", "click the third one", "play this one", "can you play the last video?", "hey, open that video over there",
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
        // Where it is, said first.
        "na outra aba, abre o segundo vídeo", "no YouTube, abre o segundo vídeo", "no Spotify, toca a primeira música", "no meu e-mail, abre a primeira mensagem",
        "na netflix, assiste o primeiro episódio", "in the other tab, open the second video", "on YouTube, play the first video",
        // Words that nothing there has, or that one of somebody's does not answer.
        "mostra esse vídeo em português", "abre esse vídeo em outro lugar", "toca esse vídeo mais curto", "abre o último vídeo do KamiKit", "toca o primeiro vídeo do KamiKit",
        "show this video in French", "open the last KamiKit video", "abre o meu vídeo", "toca minha música", "open my video", "toca o outro vídeo",
        "toca o segundo vídeo da minha lista", "abre o segundo vídeo da outra página", "open the second video on my list",
        "play Someone Like You", "open the fifth message", "entra nessa reunião", "abre o segundo vídeo e baixa a legenda", "join this meeting",
    ])
    func mayBeElsewhere(_ request: String) { #expect(!isHere(request, .list)) }

    @Test("what was talked about before is on no screen with nothing to play", arguments: ["toca essa música", "bota esse vídeo aí", "play this song"])
    func isOfTheConversation(_ request: String) { #expect(!isHere(request, .tab)) }

    // MARK: - Things that are somebody's

    /// A page of links and texts, and a list with rows of a few lines each.
    private func page(links: [String] = [], texts: [String] = [], rows: [[String]] = [], app: AppRef = SilentPages.app, title: String = "Portal da Serra") -> AccessibilitySnapshot {
        func element(_ id: String, _ role: ElementRole, _ raw: String, _ text: String?, _ frame: Rect, in parent: String? = nil) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: role == .staticText ? nil : text, value: role == .staticText ? text : nil,
                          frame: frame, isEnabled: true, actions: role == .link ? ["AXPress"] : [], parent: parent.map(ElementID.init(rawValue:)), app: app)
        }
        var elements = [element("w", .group, "AXWebArea", nil, Rect(x: 0, y: 80, width: 1200, height: 800)),
                        element("bar", .textField, "AXTextField", "Pesquisar", Rect(x: 300, y: 30, width: 500, height: 30)),
                        element("search", .textField, "AXTextField", "Pesquisar", Rect(x: 900, y: 90, width: 200, height: 30))]
        elements += links.enumerated().map { element("k\($0)", .link, "AXLink", $1, Rect(x: 40, y: 130 + Double($0) * 40, width: 500, height: 24)) }
        elements += texts.enumerated().map { element("x\($0)", .staticText, "AXStaticText", $1, Rect(x: 600, y: 130 + Double($0) * 40, width: 500, height: 24)) }
        for (index, lines) in rows.enumerated() {
            let y = 400 + Double(index) * 70
            elements.append(element("r\(index)", .row, "AXRow", nil, Rect(x: 40, y: y, width: 400, height: 64)))
            elements += lines.enumerated().map { element("r\(index)l\($0)", .staticText, "AXStaticText", $1, Rect(x: 60, y: y + 6 + Double($0) * 20, width: 300, height: 18), in: "r\(index)") }
        }
        return AccessibilitySnapshot(app: app, windowTitle: title, elements: elements, capturedAt: Date(timeIntervalSince1970: 1_750_000_000))
    }

    private func isOn(_ request: String, _ screen: AccessibilitySnapshot) -> Bool { AskedHere(LoopTestFixtures.transcript(request), on: screen)?.isOn(screen) == true }

    @Test("a page that only has the name somewhere has no such thing", arguments: [
        "abre a conversa com a Marisa", "abre o e-mail do banco", "abre o meu e-mail", "abre a mensagem do Jonas", "abre a foto da Elisa", "abre o chat da Marisa",
        "open the message from Jonas", "open Elisa's photo", "show my email", "open the chat with Marisa",
    ])
    func hasOnlyTheName(_ request: String) {
        let links = ["Marisa Prates lança disco de inéditas", "Banco do Vale sobe os juros outra vez", "Meu Painel", "Jonas Teles anuncia turnê", "Elisa Couto fala da foto nova"]
        #expect(!isOn(request, page(links: links)))
    }

    @Test("words that ask for another one than the one there", arguments: [
        "mostra esse artigo em português", "abre esse produto em outra loja", "mostra esse produto mais barato", "show this article in Portuguese", "open this product in another store",
    ])
    func asksForAnother(_ request: String) {
        #expect(!isOn(request, page(links: ["Loja", "Store", "How to fold a crane"], texts: ["This article was first written in Portuguese, em português."])))
        #expect(isOn("mostra esse artigo em português", page(links: ["Português", "English"])), "there is a link for it")
    }

    @Test("a conversation is there when a row is of it, and not when somebody wrote in another one")
    func rowOfAConversation() throws {
        let family = ["Família", "Marisa: oi, gente"], jonas = ["Jonas Teles", "Mandei o contrato"], marisa = ["Marisa Prates", "Combinado, até amanhã"]
        let without = page(rows: [family, jonas]), with = page(rows: [family, jonas, marisa])
        for request in ["abre a conversa com a Marisa", "abre o chat da Marisa", "open the chat with Marisa"] {
            #expect(!isOn(request, without), "\(request)")
            #expect(isOn(request, with), "\(request)")
        }
        #expect(isOn("abre a mensagem do Jonas", with))
        #expect(isOn("abre essa conversa", without), "it is pointed at")
        let here = try #require(AskedHere(LoopTestFixtures.transcript("abre a conversa com a Marisa"), on: with))
        func isIt(_ id: String) throws -> Bool {
            var scene = StepScene()
            scene.targetFrame = try #require(with.elements.first { $0.id.rawValue == id }?.frame)
            return here.isIt(.init(action: .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1), scene: scene, changedScreen: true, round: 0), on: with)
        }
        #expect(try isIt("r2"))
        #expect(try !isIt("r0"))
    }

    // MARK: - What it may leave for

    @Test("an address that is written there, or was just told, is no way out")
    func writtenAddress() throws {
        let screen = page(texts: ["Inscrições em www.feiradaserra.example.org/programa, até sexta."])
        func leaves(_ request: String, _ address: String, told: [String] = []) throws -> Bool {
            try #require(AskedHere(LoopTestFixtures.transcript(request), on: screen)).leaves(.openURL(try #require(URL(string: address))), on: screen, told: told)
        }
        #expect(try !leaves("abre isso aqui", "https://feiradaserra.example.org/programa"))
        #expect(try leaves("abre isso aqui", "https://feiradaserra.example.org/ingressos"))
        #expect(try leaves("abre isso aqui", "https://www.example.com/search?q=feiradaserra.example.org/programa"))
        #expect(try !leaves("abre isso aqui", "https://garca.example.org", told: ["O site é garca.example.org."]))
        // In a picture there is nothing to press, and nothing to compare it with.
        #expect(try !leaves("abre esse link", "https://garca.example.org/dobras"))
        #expect(try leaves("abre esse link", "https://www.example.com/search?q=garca"))
        #expect(try leaves("abre esse link", "https://www.google.com/search?q=garca"))
        #expect(try leaves("abre essa notícia", "https://garca.example.org/dobras"))
    }

    @Test("the search field of the page is a part of it until what was asked for is open, and the browser's own never is")
    func searchField() throws {
        func leaves(_ id: String, _ app: AppRef, isOpen: Bool = false) throws -> Bool {
            let screen = page(rows: [["Marisa Prates", "Combinado"], ["Jonas Teles", "Mandei"]], app: app)
            return try #require(AskedHere(LoopTestFixtures.transcript("abre a conversa com a Marisa"), on: screen))
                .leaves(.typeText(text: "Marisa", into: .element(ElementID(rawValue: id))), on: screen, isOpen: isOpen)
        }
        let browser = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 9)
        #expect(try !leaves("search", browser))
        #expect(try leaves("bar", browser))
        #expect(try !leaves("bar", AppRef(bundleID: "com.example.recados", name: "Recados", pid: 9)), "of an application, wherever it is")
        #expect(try leaves("search", browser, isOpen: true))
        #expect(try leaves("k0", browser))
    }

    // MARK: - The end

    @Test("a box over the page is how another page shows it, and on the same page it is a question", arguments: [(UInt64(2), true), (UInt64(1), false)])
    func inABox(_ address: UInt64, _ isDone: Bool) throws {
        var before = cards(), now = before
        (before.pageFingerprint, now.pageFingerprint) = (1, address)
        now.elements.append(ScreenElement(id: ElementID(rawValue: "box"), role: .group, rawRole: "AXGroup", subrole: "AXApplicationDialog",
                                          frame: Rect(x: 200, y: 150, width: 700, height: 500), isEnabled: true, app: SilentPages.app))
        let here = try #require(AskedHere(LoopTestFixtures.transcript("abre a segunda foto"), on: before))
        let picture = try #require(before.elements.first { $0.id.rawValue == "pb" })
        var scene = StepScene()
        (scene.targetRole, scene.targetName, scene.targetFrame) = (picture.role, picture.label, picture.frame)
        let click = RepeatedStepGuard.Worked(action: .click(target: .element(picture.id), button: .left, count: 1), scene: scene, changedScreen: true, round: 0)
        #expect(here.isDone(by: click, on: before, leaving: now) == isDone)
    }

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
