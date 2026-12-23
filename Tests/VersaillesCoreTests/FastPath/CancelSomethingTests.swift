import Foundation
import Testing
@testable import VersaillesCore

/// "Cancela a reunião das três" was read as "pare", and the request was lost.
@Suite("Cancelling something is a request")
struct CancelSomethingTests {
    static let things = [
        "cancela a reunião das três", "cancela a pizza", "cancel my two o'clock with Dana", "cancela o alarme", "cancela a minha assinatura", "cancela reunião de amanhã",
        "cancel the meeting", "cancel dinner tonight", "por favor cancela a reunião das três", "pode cancelar a consulta de sexta", "please cancel my subscription",
        "cancela o pedido da pizza", "cancel that meeting", "cancela essa reunião", "cancela todos os alarmes",
    ]
    static let stops = [
        "cancela", "cancela isso", "cancela por favor", "cancel that", "cancel", "cancela tudo", "cancela aí", "cancela agora", "cancela o pedido", "cancela a ação",
        "cancela esse pedido", "cancela o último pedido", "cancel it", "cancel it please", "cancel the request", "cancel everything", "por favor cancela", "pode cancelar",
        // In doubt it stops.
        "cancela a", "cancela não quero mais", "cancela que eu mudei de ideia", "cancela, deixa como estava", "cancela o que você está fazendo", "cancela o pedido que eu fiz",
        "cancel never mind", "cancel what you are doing", "cancela abre o Safari", "cancela eu errei", "cancela essa",
    ]

    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func isStop(_ text: String, isAtWork: Bool) -> Bool {
        StopPhrases.isStop(normalized: TextNormalizer.normalize(text), config: .default, isAtWork: isAtWork)
    }
    private func said(_ text: String, final: Bool = true, pause: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                          origin: .shortcut, endsSegment: pause, soundWhileSaid: false)
    }

    @Test(arguments: things)
    func goesToTheModelWithNothingToStop(text: String) {
        #expect(!isStop(text, isAtWork: false))
        let decision = FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(!decision.stop && decision.route == .planner)
    }

    @Test(arguments: things + stops)
    func stopsWhatRuns(text: String) { #expect(isStop(text, isAtWork: true)) }

    @Test(arguments: stops)
    func alwaysStops(text: String) {
        #expect(isStop(text, isAtWork: false))
        #expect(FastPathEngine().evaluate(transcript: said(text), sessionOpen: true, snapshot: nil, lastActionLine: nil).stop)
    }

    @Test(arguments: ["não cancela a reunião", "ele cancela a reunião", "a reunião"])
    func isNoStopEither(text: String) {
        #expect(!isStop(text, isAtWork: false) && !isStop(text, isAtWork: true))
    }

    /// With the shortcut held, a pause after "cancela" stops at once; the words that follow make a request of the whole.
    @Test func aPauseAfterTheVerbLosesNothing() {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Cancela", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(live.poll().contains { if case .stop = $0.kind { true } else { false } })
        guard case let .finalTurn(turn)? = live.ingest(said("Cancela a reunião das três")).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == "Cancela a reunião das três")
    }

    /// What it does is not undone by the words that take it back, so it waits for the end.
    @Test func neverRunsBeforeTheFinal() {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said("Cancela a reunião das três, abre as notas", final: false, pause: true))
        clock.instant += .milliseconds(1_300)
        #expect(!live.poll().contains { if case .clauseTurn = $0.kind { true } else { false } })
    }
}
