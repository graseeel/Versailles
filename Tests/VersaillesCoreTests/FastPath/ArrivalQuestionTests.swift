import Foundation
import Testing
@testable import VersaillesCore

/// "Chega" is also the verb of what arrives. A question about when something does was taken for "chega", and ended in silence.
@Suite("Asking when something arrives stops nothing")
struct ArrivalQuestionTests {
    private func said(_ text: String, _ origin: RequestOrigin, final: Bool = true) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: origin == .typed ? FastPathEngine.typedProviderID : "apple-speech", origin: origin,
                          endsSegment: !final, soundWhileSaid: false)
    }

    private func stops(_ text: String, _ origin: RequestOrigin) -> Bool {
        FastPathEngine().evaluate(transcript: said(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil).stop
    }

    /// Recognizers do not always write the question mark: "que dia" and "que horas" ask by themselves.
    @Test(arguments: [
        "Chega que dia o meu pedido?", "Chega que horas o ônibus", "Chega quando a minha encomenda?", "Chega hoje a minha encomenda?",
        "Chega amanhã o pacote?", "Versailles, chega que dia o meu pedido?", "Enough room for two people?", "Enough time for one more episode?",
        "Chega a minha encomenda hoje?", "Chega o pacote na sexta?", "Enough, what time is it", "Enough, when is the next one",
    ])
    func aQuestionIsNoStop(_ text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .typed] { #expect(!stops(text, origin), "\(origin)") }
    }

    /// The same word, alone or with something that asks for nothing.
    @Test(arguments: ["Chega", "Chega?", "Chega por hoje", "Chega, já entendi", "Versailles, chega", "Enough", "Enough for today", "Enough, I got it",
                      "Chega disso?", "Chega por hoje?", "Já chega", "Já chega, né?", "Chega hoje", "Chega, amanhã a gente vê", "That's enough, right?"])
    func enoughIsStillAStop(_ text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .typed] { #expect(stops(text, origin), "\(origin)") }
    }

    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    /// A pause after "chega" makes a stop of it before the question is over; the end of the speech takes it back.
    @Test(arguments: [("Chega", "Chega que dia o meu pedido?"), ("Chega", "Chega a minha encomenda hoje?")])
    func thePauseAfterTheVerbLosesNothing(first: String, whole: String) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(said(first, .shortcut, final: false))
        for pause in [LiveSpeechSegmenter.stabilityDelay, LiveSpeechSegmenter.pauseDelay] {
            clock.instant += pause
            _ = live.poll()
        }
        guard case let .finalTurn(turn)? = live.ingest(said(whole, .shortcut)).map(\.kind).first else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == whole)
    }

    /// With something running the pause stops it at once, and the question that goes on is still asked.
    @Test(arguments: [("Rola pra baixo", "chega", "que dia o meu pedido?"), ("Scroll down", "enough", "when is the next one?")])
    func theQuestionAfterAStopIsStillAsked(first: String, stop: String, question: String) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        var stopped = false
        for text in [first, "\(first), \(stop)"] {
            _ = live.ingest(said(text, .shortcut, final: false))
            for pause in [LiveSpeechSegmenter.stabilityDelay, LiveSpeechSegmenter.pauseDelay] {
                clock.instant += pause
                stopped = live.poll().contains { if case .stop = $0.kind { true } else { false } } || stopped
            }
        }
        #expect(stopped, "the pause makes a stop of it")
        guard case let .finalTurn(turn)? = live.ingest(said("\(first), \(stop) \(question)", .shortcut)).map(\.kind).first else {
            Issue.record("the question was left out")
            return
        }
        #expect(turn.text.hasSuffix(question), "\(turn.text)")
    }
}
