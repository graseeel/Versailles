import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
private let player = AppRef(bundleID: "com.spotify.client", name: "Spotify", pid: 4)

private func typed(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                      providerID: FastPathEngine.typedProviderID)
}

/// A column of results: a picture with its title beside it, and whatever is written under the title.
private struct Results {
    /// Titles as a results page lists them without pictures: each a link inside a heading.
    static func results(_ titles: [String]) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        for (index, title) in titles.enumerated() {
            let frame = Rect(x: 690, y: 217 + Double(index) * 267, width: 280, height: 24)
            let heading = element("h\(index)", .other, nil, frame, rawRole: "AXHeading")
            var link = element("a\(index)", .link, title, frame)
            link.parent = heading.id
            elements += [heading, link]
        }
        return AccessibilitySnapshot(app: browser, windowTitle: "Easy On Me da Adele - YouTube", elements: elements,
                                     capturedAt: Date(timeIntervalSince1970: 1))
    }

    static func element(_ id: String, _ role: ElementRole, _ label: String?, _ frame: Rect,
                        rawRole: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole ?? "AX" + role.rawValue, label: label,
                      frame: frame, isEnabled: true, actions: ["AXPress"], app: browser)
    }

    static func page(_ titles: [String], notes: [Int: String] = [:]) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        for (index, title) in titles.enumerated() {
            let top = 140 + Double(index) * 220
            elements.append(element("p\(index)", .link, nil, Rect(x: 100, y: top, width: 320, height: 180)))
            elements.append(element("t\(index)", .link, title, Rect(x: 440, y: top, width: 420, height: 28)))
            if let note = notes[index] {
                elements.append(element("n\(index)", .staticText, note, Rect(x: 440, y: top + 40, width: 200, height: 18)))
            }
        }
        return AccessibilitySnapshot(app: browser, windowTitle: "Resultados", elements: elements,
                                     capturedAt: Date(timeIntervalSince1970: 1))
    }
}

@Suite("Play by name: what was asked")
struct PlayByNameRequestTests {
    @Test(arguments: [
        ("coloca a música Easy On Me da Adele", "Easy On Me da Adele"),
        ("Coloca a música Hello da Adele.", "Hello da Adele"),
        ("toca Evidências", "Evidências"),
        ("bota o clipe Bohemian Rhapsody do Queen pra mim", "Bohemian Rhapsody do Queen"),
        ("põe o vídeo receita de pão de queijo", "receita de pão de queijo"),
        ("play Hello by Adele", "Hello by Adele"),
        ("coloca uma música da Adele", "Adele"),
        ("coloca Easy On Me no YouTube", "Easy On Me"),
        ("toca this is what you came for", "this is what you came for"),
        ("toca Eduardo e Mônica", "Eduardo e Mônica"),
        ("coloca Clair de Lune pra tocar", "Clair de Lune"),
        ("põe pra tocar Garota de Ipanema", "Garota de Ipanema"),
        ("coloca a música Hello para tocar por favor", "Hello"),
    ])
    func named(_ said: String, _ query: String) {
        let request = PlayByName.read(typed(said), front: browser)
        #expect(request?.query == query)
        #expect(request?.page.host() == "www.youtube.com")
    }

    @Test(arguments: [
        "coloca uma música", "coloca uma música calma", "toca a próxima", "coloca o vídeo na pasta Viagem",
        "coloca o vídeo em tela cheia", "toca no botão enviar", "coloca essa música", "toca o primeiro vídeo",
        "coloca Hello no Spotify", "toca Hello na música", "coloca a música Hello no Google",
        "abre o YouTube e coloca a música Hello", "pesquisa Hello no YouTube", "coloca a música de novo",
        "coloca a música Hello e aumenta o volume", "toca a primeira música", "toca minha playlist de treino",
        "coloca a música mais alto", "coloca a música pra tocar", "coloca a música desde o começo",
    ])
    func leftToTheModelOrElsewhere(_ said: String) {
        #expect(PlayByName.read(typed(said), front: browser) == nil)
    }

    /// The person listens where the player in front is, unless they say where.
    @Test func aPlayerInFrontKeepsTheRequest() {
        #expect(PlayByName.read(typed("coloca a música Hello da Adele"), front: player) == nil)
        #expect(PlayByName.read(typed("coloca a música Hello no YouTube"), front: player)?.query == "Hello")
    }

    @Test func aMusicServiceInTheBrowserInFrontKeepsTheRequestToo() {
        let said = typed("coloca a música Hello da Adele")
        #expect(PlayByName.read(said, front: browser, windowTitle: "Spotify - Web Player") == nil)
        #expect(PlayByName.read(said, front: browser, windowTitle: "Caixa de entrada") != nil)
    }
}

@Suite("Play by name: which result")
struct PlayByNameChoiceTests {
    private let request = PlayByName.read(typed("coloca a música Easy On Me da Adele"), front: browser)!

    @Test func theTitleWithMostOfTheNameWins() {
        let page = Results.page(["Adele - Hello (Official Video)", "Adele - Easy On Me (Official Video)",
                                 "Easy piano for beginners"])
        #expect(request.choice(on: page)?.id.rawValue == "t1")
    }

    @Test func theFirstOfATie() {
        let page = Results.page(["Adele Easy On Me (Lyrics)", "Adele - Easy On Me (Official)"])
        #expect(request.choice(on: page)?.id.rawValue == "t0")
    }

    @Test func adsMixesAndListsAreNotResults() {
        let page = Results.page(
            ["Adele Easy On Me curso de canto", "Mix - Adele Easy On Me", "Adele Easy On Me playlist completa",
             "Adele - Easy On Me"],
            notes: [0: "Patrocinado"])
        #expect(request.choice(on: page)?.id.rawValue == "t3")
    }

    @Test func oneWordInCommonIsNotEnough() {
        let page = Results.page(["Adele entrevista completa hoje", "Como tocar piano em casa"])
        #expect(request.choice(on: page) == nil)
    }

    @Test func oneWordIsEnoughWhenOnlyOneWasSaid() {
        let one = PlayByName.read(typed("toca Evidências"), front: browser)!
        let page = Results.page(["Chitãozinho e Xororó - Evidências", "Outra música qualquer aqui"])
        #expect(one.choice(on: page)?.id.rawValue == "t0")
    }

    /// The second reading that has the choice presses it where it is now, even when the page moved it.
    @Test func theChoiceIsPressedOnTheSecondGoodReading() {
        var watch = PlayByName.Watch(request)
        let early = Results.results(["Adele - Easy On Me 3 minutos e 45 segundos"])
        let moved = Results.results(["Um resultado que chegou depois 2 minutos", "Adele - Easy On Me 3 minutos e 45 segundos"])
        #expect(watch.read(early) == .waiting)
        guard case let .chosen(element) = watch.read(moved) else {
            Issue.record("not chosen on the second good reading")
            return
        }
        #expect(element.id.rawValue == "a1")
    }

    @Test func theWatchSaysWhyNothingWasChosen() {
        var watch = PlayByName.Watch(request)
        let good = Results.results(["Adele - Easy On Me 3 minutos e 45 segundos"])
        var unnamed = good
        unnamed.windowTitle = nil
        #expect(watch.miss == .empty)
        _ = watch.read(unnamed)
        #expect(watch.miss == .title)
        _ = watch.read(Results.results([]))
        #expect(watch.miss == .empty)
        _ = watch.read(Results.results(["Como tocar piano em casa 3 minutos"]))
        #expect(watch.miss == .nomatch)
        _ = watch.read(good)
        #expect(watch.miss == .moving)
    }

    @Test func twoThirdsOfTheNameAreAsked() {
        let other = "Outro assunto qualquer aqui"
        // Three of the four words are enough; two are not.
        #expect(request.choice(on: Results.page(["Adele - Easy piano on stage", other]))?.id.rawValue == "t0")
        #expect(request.choice(on: Results.page(["Adele canta On the Road", other])) == nil)
    }

    @Test(arguments: ["Adele Easy On Me karaokê", "Adele Easy On Me (Cover)", "Adele Easy On Me ao vivo",
                      "Adele Easy On Me (Live)"])
    func onATieAnotherVersionNobodyAskedForLoses(_ other: String) {
        #expect(request.choice(on: Results.page([other, "Adele - Easy On Me"]))?.id.rawValue == "t1")
        #expect(request.choice(on: Results.page([other, "Outro assunto qualquer aqui"]))?.id.rawValue == "t0")
    }

    @Test func theVersionAskedForIsTaken() {
        let karaoke = PlayByName.read(typed("coloca a música Easy On Me karaokê"), front: browser)!
        #expect(karaoke.choice(on: Results.page(["Easy On Me karaokê", "Easy On Me"]))?.id.rawValue == "t0")
    }

    @Test(arguments: [
        ("(9) Adele - Easy On Me (Oficial) - YouTube", true), ("Adele - Easy On Me (Oficial) - YouTube - Navegador", true),
        ("Adele - Easy On Me - YouTube", false), ("Outra Adele - Easy On Me (Oficial) - YouTube", false),
        ("Easy On Me da Adele - YouTube", false), ("", false),
    ])
    func thePlayButtonIsOnlyTheOneOfTheVideoPressed(_ title: String, _ own: Bool) {
        let video = Results.element("a", .link, "Adele - Easy On Me (Oficial) 1 hora, 3 minutos e 46 segundos",
                                    Rect(x: 10, y: 10, width: 200, height: 24))
        var button = Results.element("play", .button, "Reproduzir", Rect(x: 20, y: 800, width: 36, height: 37))
        var page = AccessibilitySnapshot(app: browser, windowTitle: title, elements: [button],
                                         capturedAt: Date(timeIntervalSince1970: 1))
        #expect((request.playButton(on: page, pressed: video, in: browser) != nil) == own)
        #expect(request.playButton(on: page, pressed: video, in: player) == nil)
        button.subrole = ScreenElement.floatingPlayerSubrole
        page.elements = [button]
        #expect(request.playButton(on: page, pressed: video, in: browser) == nil)
    }

    /// The titles a results page reads out, each with its length, and no picture in the tree.
    @Test func titlesWithALengthAreTheResults() {
        let page = Results.results([
            "Mix de Adele - Easy On Me", "Adele - Hello (Clipe) 6 minutos e 7 segundos",
            "Adele - Easy On Me (Oficial) 3 minutos e 46 segundos",
        ])
        #expect(request.choice(on: page)?.id.rawValue == "a2")
    }

    /// A page of the same song that was in front before the search opened is not its results.
    @Test(arguments: [
        ("(9) Easy On Me da Adele - YouTube", true), ("Easy On Me da Adele - YouTube - Navegador", true),
        ("Adele - Easy On Me (Official Video) - YouTube", false), ("YouTube", false), ("Ajustes", false),
    ])
    func onlyTheResultPageCounts(_ title: String, _ counts: Bool) {
        var page = Results.results(["Adele - Easy On Me 3 minutos e 45 segundos"])
        page.windowTitle = title
        #expect(request.showsResults(page) == counts)
    }

    @Test func resultsThatStayAndNeverMatchAreAllThereIs() {
        var watch = PlayByName.Watch(request)
        let page = Results.results(["Como tocar piano em casa 3 minutos", "Receita de bolo simples 5 minutos"])
        for _ in 1..<PlayByName.Watch.settledReadings { #expect(watch.read(page) == .waiting) }
        #expect(watch.read(page) == .none)
    }
}

@Suite("Play by name: through the router")
struct PlayByNameRoutingTests {
    private static let engine = TurnRouterEngine()

    private static func steps(_ text: String, _ elements: [ScreenElement] = []) async throws -> [ActionStep] {
        let snapshot = AccessibilitySnapshot(app: browser, windowTitle: "Página", elements: elements,
                                             capturedAt: Date(timeIntervalSince1970: 1))
        let route = try await engine.route(
            transcript: typed(text), context: RoutingContext(snapshot: snapshot, sessionOpen: true))
        guard case let .local(steps, _) = route else { return [] }
        return steps
    }

    @Test(arguments: ["coloca a música Easy On Me da Adele", "toca Evidências", "coloca Hello no YouTube"])
    func opensTheSearchWithNoModel(_ text: String) async throws {
        let steps = try await Self.steps(text)
        #expect(steps.map(\.rationale) == [PlayByName.rationale])
        #expect(steps.allSatisfy { if case .openURL = $0.action { true } else { false } })
    }

    @Test func aBareVerbAndTheNameOfAControlOnScreenIsThatControl() async throws {
        let send = Results.element("b", .button, "Enviar", Rect(x: 10, y: 10, width: 80, height: 30))
        #expect(try await Self.steps("toca Enviar", [send]).allSatisfy { $0.rationale != PlayByName.rationale })
        #expect(try await Self.steps("coloca a música Enviar", [send]).map(\.rationale) == [PlayByName.rationale])
    }

    @Test(arguments: [("coloca a música Easy On Me da Adele", true), ("coloca Hello no YouTube", true),
                      ("toca Evidências", false), ("coloca uma música", false), ("toca Hello no Spotify", false)])
    func theScreenIsNotReadFirstOnlyWhenTheWordsSayWhatIsPlayed(_ text: String, _ settled: Bool) {
        #expect(Self.engine.needsNoScreen(typed(text), context: RoutingContext(sessionOpen: true)) == settled)
    }

    /// The pause while the name is being said pays for no call.
    @Test func aPauseInTheMiddleOfTheRequestStartsNoDraft() async {
        let generator = Uncalled()
        let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        var partial = typed("coloca a música Easy On Me")
        partial.isFinal = false
        partial.endsSegment = true
        let context = RoutingContext(snapshot: Results.results(["Outra coisa qualquer 3 minutos"]),
                                     sessionOpen: true, snapshotGeneration: 1)
        _ = await router.speculate(transcript: partial, context: context)
        await router.cancelSpeculation()
        #expect(generator.starts == 0)
    }
}

private final class Uncalled: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "uncalled")
    let kind = ProviderKind.generator
    let displayName = "Uncalled"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    private let lock = NSLock()
    private var startCount = 0

    var starts: Int { lock.withLock { startCount } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        lock.withLock { startCount += 1 }
        return AsyncThrowingStream { $0.finish() }
    }
}
