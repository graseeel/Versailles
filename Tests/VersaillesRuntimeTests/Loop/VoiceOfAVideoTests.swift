import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("A video does not speak for the person: drafts, calls and sends", .timeLimit(.minutes(1)))
struct VoiceOfAVideoTests {
    /// A mark that changes who or in which order, with no joining word nearby.
    @Test(arguments: [
        "manda oi pra ana maria|Manda oi pra Ana, Maria.",
        "seleciona ana maria|Seleciona Ana, Maria.",
        "fecha a janela depois salva|Fecha a janela depois, salva.",
        "salva antes fecha a janela|Salva. Antes, fecha a janela.",
        "apaga a nota compras abre a de viagem|Apaga a nota. Compras, abre a de viagem.",
    ])
    func aMarkThatChangesTheRequestDropsTheDraft(pair: String) {
        let parts = pair.split(separator: "|").map(String.init)
        #expect(!SpokenWords.same(parts[0], parts[1]), "the draft of '\(parts[0])' is used for '\(parts[1])'")
    }

    /// End to end: is the draft of "ana maria" what runs for "Ana, Maria"?
    @Test func theDraftForOneNameRunsForTwo() async {
        let review = PauseDraftReviewTests()
        let session = review.makeSession([.text("click @e1\ndone\n"), .text("done\n")], realGate: true)
        let screen = { (generation: UInt64) in
            review.screen([
                review.element("e1", .button, "AXButton", label: "Ana Maria", at: Rect(x: 0, y: 100, width: 200, height: 30), actions: ["AXPress"]),
                review.element("e2", .button, "AXButton", label: "Ana", at: Rect(x: 0, y: 140, width: 200, height: 30), actions: ["AXPress"]),
                review.element("e3", .button, "AXButton", label: "Maria", at: Rect(x: 0, y: 180, width: 200, height: 30), actions: ["AXPress"]),
            ], generation: generation)
        }
        await session.observer.setObservation(screen(1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken("organiza os compromissos da ana maria"))
        #expect(await waitUntil { session.generator.starts == 1 }, "the draft started")
        await session.observer.setObservation(screen(2))
        await session.coordinator.runTurn(transcript: review.spoken("Organiza os compromissos da Ana, Maria.", final: true))
        #expect(await session.verbs.isEmpty)
    }

    /// Stopping, giving up and taking back, each right after the draft started: nothing of it runs.
    @Test(arguments: ["não", "deixa", "deixa pra lá", "cancela", "pare", "esquece"])
    func aRefusalAfterThePauseKillsTheDraft(word: String) async {
        let review = PauseDraftReviewTests()
        let session = review.makeSession([.text("click @e1\ndone\n"), .text("done\n")], realGate: true)
        let button = review.element("e1", .button, "AXButton", label: "Organizar", at: Rect(x: 0, y: 100, width: 200, height: 30), actions: ["AXPress"])
        await session.observer.setObservation(review.screen([button], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken())
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.observer.setObservation(review.screen([button], generation: 2))
        await session.coordinator.runTurn(transcript: review.spoken("Organiza os próximos compromissos, \(word).", final: true))
        #expect(!session.log.events.contains { if case .reused = $0 { true } else { false } })
        #expect(await session.verbs.isEmpty)
    }

    /// Interrupt between the draft and the same words said again, with the app in front swapped.
    @Test func anotherAppInFrontWithTheSameWindowNameNeverGetsTheDraft() async {
        let review = PauseDraftReviewTests()
        let session = review.makeSession([.text("press return\ndone\n"), .text("done\n")])
        var other = LoopTestFixtures.sampleApp
        other.pid += 1
        let button = review.element("e1", .button, "AXButton", label: "Organizar", at: Rect(x: 0, y: 100, width: 200, height: 30), actions: ["AXPress"])
        await review.run(session, on: review.screen([button], generation: 1),
                         then: review.screen([button], app: other, generation: 2))
        #expect(await session.verbs.isEmpty)
    }

    /// What a documentary or a page read aloud says at the start of a sentence.
    @Test(arguments: [
        "Versailles recebeu dez milhões de visitantes no ano passado.",
        "Versailles virou museu em 1837.",
        "Versailles, a antiga residência dos reis da França, fica a vinte quilômetros de Paris.",
        "Versailles hoje abre às nove da manhã.",
        "Versailles became the seat of power in 1682.",
        "Versalhes custou uma fortuna aos cofres do reino.",
    ])
    func aSentenceAboutThePlaceIsNotACall(text: String) {
        let detector = WakePhraseDetector(settings: WakeSettings(isEnabled: true, preferredLanguages: ["pt-BR"]))
        let found = detector.evaluate(text, isFinal: true)
        #expect(found == .noMatch)
    }

    /// The same send, asked by the person's shortcut and by a voice nobody identified: does the real gate tell them apart?
    @Test(arguments: [RequestOrigin.shortcut, .wakePhrase, .openMicrophone])
    func aSendHeardFromAVideoAsksFirst(origin: RequestOrigin) async {
        let review = PauseDraftReviewTests()
        let session = review.makeSession([.text("click @e1\ndone\n"), .text("done\n")], realGate: true)
        let send = review.element("e1", .button, "AXButton", label: "Enviar", at: Rect(x: 0, y: 100, width: 200, height: 30), actions: ["AXPress"])
        await session.observer.setObservation(review.screen([send], generation: 1))
        var said = LoopTestFixtures.transcript("manda esse vídeo para um amigo", isFinal: true)
        said.origin = origin
        let turn = Task { await session.coordinator.runTurn(transcript: said) }
        _ = await waitUntil {
            let ran = await session.verbs.isEmpty == false
            let asked = await session.overlay.confirmationRequests.isEmpty == false
            return ran || asked
        }
        let asked = await session.overlay.confirmationRequests.count
        if origin != .shortcut { #expect(asked == 1, "sent with no question") }
        turn.cancel()
        await session.coordinator.stop()
    }

    /// After the false call: does the narrator's sentence, with the screen, reach the text model?
    @Test func aNarratorsSentenceNeverReachesTheModel() async {
        let review = PauseDraftReviewTests()
        let session = review.makeSession([.text("done\n")], realGate: true)
        let secret = review.element("e1", .staticText, "AXStaticText", value: "Texto da minha tela", at: Rect(x: 0, y: 100, width: 200, height: 30))
        await session.observer.setObservation(review.screen([secret], generation: 1))
        var said = LoopTestFixtures.transcript("recebeu dez milhões de visitantes no ano passado.", isFinal: true)
        said.origin = .wakePhrase
        await session.coordinator.runTurn(transcript: said)
        #expect(session.generator.starts == 0)
    }
}
