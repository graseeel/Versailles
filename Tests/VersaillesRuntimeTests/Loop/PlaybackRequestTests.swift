import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// What the system says about sound, in order; the last answer goes on being given.
private actor ScriptedPlayback: MediaPlaybackProbing {
    private var answers: [Bool?]
    init(_ answers: [Bool?]) { self.answers = answers }
    func isAudioPlaying() async -> Bool? { answers.count > 1 ? answers.removeFirst() : answers[0] }
    func isAnySoundPlaying() async -> Bool? { await isAudioPlaying() }
}

@Suite("A request to play is done when it plays", .serialized)
struct PlaybackRequestTests {
    private static let search = URL(string: "https://www.youtube.com/results?search_query=Adele+Easy+On+Me")!

    @Test("Verbs that ask to play, in Portuguese and English", arguments: [
        "toca Hello da Adele", "coloca a música Easy On Me da Adele", "bota um vídeo de gatos",
        "põe pra tocar Garota de Ipanema", "play Bohemian Rhapsody", "put on some music",
        "entra no youtube e coloca um clipe", "coloca essa música no Spotify", "bota um vídeo de gatos no YouTube",
    ])
    func asksToPlay(_ text: String) {
        #expect(PlaybackRequest.asks(text, opened: []))
    }

    @Test("Requests that do not ask to play", arguments: [
        "toca no botão de enviar", "coloca o volume no máximo", "coloca o vídeo em tela cheia",
        "pesquisa músicas da Adele", "pesquisa como tocar violão", "coloca reunião no assunto",
        "search how to play guitar",
        // Putting it somewhere is done when it is there.
        "coloca o vídeo na pasta Viagem", "coloca essa música na playlist Treino", "bota o vídeo na lixeira",
        "coloca o filme na lista de compras", "põe o nome do álbum na planilha", "coloque um vídeo no slide 3",
        // A tap.
        "toque duas vezes na foto", "toca o botão enviar",
    ])
    func doesNotAskToPlay(_ text: String) {
        #expect(!PlaybackRequest.asks(text, opened: []))
    }

    @Test("A verb that puts anything anywhere counts once a media site was opened")
    func weakVerbNeedsMedia() {
        #expect(!PlaybackRequest.asks("coloca Hello da Adele", opened: []))
        #expect(PlaybackRequest.asks("coloca Hello da Adele", opened: [.openURL(Self.search)]))
    }

    @Test("With something already sounding, sound proves nothing")
    func alreadySounding() {
        let pause = LoopTestFixtures.snapshot(elements: [Self.element(.button, "Pausar")])
        let empty = LoopTestFixtures.snapshot(elements: [])
        func playing(_ screen: AccessibilitySnapshot, acted: Bool = true) -> Bool {
            PlaybackRequest.isPlaying(soundBefore: true, soundNow: true, acted: acted, screenBefore: empty, screen: screen)
        }
        #expect(!playing(empty))
        #expect(playing(pause))
        #expect(!playing(pause, acted: false))
    }

    @Test("A page's results are new links and buttons of its content that hold what was searched")
    func resultsAreNewItemsOfThePage() {
        func results(_ elements: [ScreenElement], before: [ScreenElement] = []) -> Int {
            PlaybackRequest.newResults(
                in: LoopTestFixtures.snapshot(elements: elements),
                before: LoopTestFixtures.snapshot(elements: before), openedFor: Self.search)
        }
        let result = Self.element(.link, "Adele - Easy On Me (Official Video)")
        #expect(results([result, Self.element(.button, "Filtros")]) == 2)
        #expect(results([result], before: [result]) == 0)
        #expect(results([Self.element(.textField, "Adele Easy On Me")]) == 0)
        #expect(results([Self.element(.staticText, "Adele Easy On Me")]) == 0)
        #expect(results([Self.element(.link, "Página inicial")]) == 0)
        let area = ScreenElement(id: ElementID(rawValue: "w"), role: .group, rawRole: "AXWebArea",
                                 frame: Rect(x: 0, y: 400, width: 800, height: 400), isEnabled: true)
        // Outside the web content: the browser's own bar.
        #expect(results([area, result]) == 0)
    }

    private static func element(_ role: ElementRole, _ label: String) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX" + role.rawValue, label: label,
                      frame: Rect(x: 20, y: 200, width: 300, height: 30), isEnabled: true)
    }

    private func run(
        _ sound: [Bool?], request: String = "toca Easy On Me da Adele", thenPlays: Bool = false
    ) async -> (LoopTestHarness, [String?]) {
        let open = LoopTestFixtures.step(.openURL(Self.search), origin: .fastPath)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(open), .control(.done)])) },
            continueHandler: { _, context in
                guard thenPlays, context.iteration == 1 else { return makePlannedStream([.control(.done)]) }
                let play = LoopTestFixtures.step(.press(try KeyCombo(key: "space")), origin: .planner)
                return makePlannedStream([.action(play), .control(.done)])
            })
        let harness = LoopTestHarness(router: router, mediaPlayback: ScriptedPlayback(sound))
        // The loop's polls sleep on the test's time: it moves in small steps, far from the turn's own limit.
        let clock = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                harness.time.advance(by: .milliseconds(50))
            }
        }
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        clock.cancel()
        let notes = await harness.router.continuationContexts.map(\.plannerNote)
        return (harness, notes)
    }

    @Test("done after only opening a search goes on to the results at once")
    func openingASearchIsHalfTheWay() async {
        let (harness, notes) = await run([false, true], thenPlays: true)
        #expect(notes == [nil])
        #expect(await harness.executor.executedSteps.count == 2)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("done with nothing playing gets two more rounds, then the person is told")
    func silenceIsNeverDone() async {
        let (harness, notes) = await run([false])
        #expect(notes == [nil, PlaybackRequest.note])
        let shown = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(shown == [PlaybackRequest.notPlayingMessage(opened: true)])
        await harness.coordinator.stop()
    }

    @Test("Sound that starts after the request is the proof")
    func soundEndsTheRequest() async {
        let (harness, notes) = await run([false, false, true])
        #expect(notes == [nil])
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("A search asked as a search is done when it is opened")
    func aSearchNeedsNoSound() async {
        let (harness, notes) = await run([false], request: "pesquisa Easy On Me da Adele")
        #expect(notes.isEmpty)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }
}
