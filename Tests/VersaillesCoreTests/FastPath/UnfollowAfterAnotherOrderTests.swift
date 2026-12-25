import Foundation
import Testing
@testable import VersaillesCore

/// "Para de seguir… a Ana Luz", with a pause in the middle, is a request when it opens the speech (`StopFollowingTests`). After
/// another order it lost its verb, and only the name was left. The names are invented.
@Suite("Unfollowing somebody after another order")
struct UnfollowAfterAnotherOrderTests {
    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func said(_ text: String, final: Bool) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                          origin: .shortcut, endsSegment: !final, soundWhileSaid: false)
    }

    /// `first`, a pause, `stop` after it, another pause, and then the end of the speech.
    private func end(_ first: String, _ stop: String, with whole: String) -> [LiveSpeechRequest.Kind] {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        var stopped = false
        for text in [first, "\(first), \(stop)"] {
            _ = live.ingest(said(text, final: false))
            for pause in [LiveSpeechSegmenter.stabilityDelay, LiveSpeechSegmenter.pauseDelay] {
                clock.instant += pause
                stopped = live.poll().contains { if case .stop = $0.kind { true } else { false } } || stopped
            }
        }
        #expect(stopped, "the pause makes a stop of it")
        return live.ingest(said(whole, final: true)).map(\.kind)
    }

    private static let orders = [("Rola pra baixo", "para de seguir", "a Ana Luz"), ("Scroll down", "stop following", "Ana Luz")]

    @Test(arguments: orders)
    func theNameAfterThePauseKeepsItsVerb(first: String, stop: String, name: String) {
        guard case let .finalTurn(turn)? = end(first, stop, with: "\(first), \(stop) \(name)").first else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text.hasSuffix("\(stop) \(name)"), "\(turn.text)")
    }

    /// With nobody named it was only a stop, and nothing is left to do.
    @Test(arguments: orders)
    func withNoNameNothingIsLeft(first: String, stop: String, name: String) {
        guard case .finalHandled? = end(first, stop, with: "\(first), \(stop)").first else {
            Issue.record("something was left")
            return
        }
    }
}
