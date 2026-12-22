import Foundation
import Testing
@testable import VersaillesCore

/// A stop said while the shortcut is held is a request of its own: the panel runs it at once, never behind the
/// queue of clauses.
@Suite("Live speech stop request")
struct LiveSpeechStopRequestTests {
    private let engine = FastPathEngine()

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func make() -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        let clock = TestClock()
        return (LiveSpeechCoordinator(fastPath: engine, now: { clock.instant }), { clock.instant += $0 })
    }

    private func speak(_ partials: [String], into coordinator: inout LiveSpeechCoordinator,
                       advance: @Sendable (Duration) -> Void) -> [LiveSpeechRequest] {
        var requests: [LiveSpeechRequest] = []
        for partial in partials {
            requests += coordinator.ingest(transcript(partial))
            advance(LiveSpeechSegmenter.stabilityDelay)
            requests += coordinator.poll()
        }
        advance(LiveSpeechSegmenter.pauseDelay)
        requests += coordinator.poll()
        return requests
    }

    private func growing(_ text: String) -> [String] {
        let words = text.split(separator: " ")
        return (1...words.count).map { words.prefix($0).joined(separator: " ") }
    }

    private func shape(_ requests: [LiveSpeechRequest]) -> [String] {
        requests.map {
            switch $0.kind {
            case .immediate: "immediate"
            case .clauseTurn: "turn"
            case .stop: "stop"
            case .deferred: "deferred"
            default: "other"
            }
        }
    }

    @Test func aStopInTheMiddleIsItsOwnRequestAndTheNextClauseStillRuns() {
        for text in ["rola pra baixo, para, rola pra cima", "rola pra baixo, pare, rola pra cima",
                     "scroll down, stop, scroll up", "scroll down, cancela, scroll up", "rola pra baixo, pausa, rola pra cima",
                     "scroll down, pause, scroll up"] {
            var (coordinator, advance) = make()
            let requests = speak(growing(text), into: &coordinator, advance: advance)
            #expect(shape(requests) == ["immediate", "stop", "immediate"], "\(text): \(shape(requests))")
        }
    }

    @Test func aStopWithoutCommasAfterAScrollIsAStop() {
        var (coordinator, advance) = make()
        let requests = speak(growing("scroll down stop scroll up"), into: &coordinator, advance: advance)
        #expect(shape(requests) == ["immediate", "stop", "immediate"])
    }

    @Test func aStopThenTheFinalRepeatsNothing() {
        var (coordinator, advance) = make()
        _ = speak(growing("rola pra baixo, para, rola pra cima"), into: &coordinator, advance: advance)
        let final = coordinator.ingest(transcript("Rola pra baixo, para, rola pra cima.", final: true))
        guard case .finalHandled? = final.first?.kind else { Issue.record("final: \(final)"); return }
    }

    @Test func aStopTheWaitingClausesNeverHoldBack() {
        var (coordinator, advance) = make()
        let requests = speak(growing("continua rolando pra baixo, para"), into: &coordinator, advance: advance)
        #expect(shape(requests) == ["deferred", "stop"])
    }

    @Test func aStopSaidLastRunsAfterAPause() {
        var (coordinator, advance) = make()
        let requests = speak(growing("rola pra baixo, para"), into: &coordinator, advance: advance)
        #expect(shape(requests) == ["immediate", "stop"])
    }

    @Test func aStopCarriesItsWords() {
        var (coordinator, advance) = make()
        let requests = speak(growing("rola pra baixo, pare, rola pra cima"), into: &coordinator, advance: advance)
        guard case let .stop(transcript) = requests[1].kind else { Issue.record("no stop: \(requests)"); return }
        #expect(transcript.text == "pare")
    }

    @Test func pausingTheMediaIsNeverAStop() {
        for text in ["rola pra baixo, para o vídeo, rola pra cima", "scroll down, stop the video, scroll up",
                     "rola pra baixo, pausa o vídeo, rola pra cima", "scroll down, pause the video, scroll up"] {
            var (coordinator, advance) = make()
            let requests = speak(growing(text), into: &coordinator, advance: advance)
            #expect(shape(requests) == ["immediate", "immediate", "immediate"], "\(text): \(shape(requests))")
        }
    }

    @Test func aPrepositionIsNeverAStop() {
        for text in ["rola pra baixo e para mim abre as notas", "scroll down, para o café fica longe"] {
            var segmenter = LiveSpeechSegmenter()
            let result = segmenter.ingest(text)
            #expect(!result.ready.contains { $0.words.first == "para" }, "\(text): \(result)")
        }
        var (coordinator, advance) = make()
        let requests = speak(growing("abre as notas e para mim abre o Safari"), into: &coordinator, advance: advance)
        #expect(!shape(requests).contains("stop"))
    }

    @Test func aStopRequestKeepsTheClauseKindNeutral() {
        var (coordinator, advance) = make()
        let requests = speak(growing("rola pra baixo, para"), into: &coordinator, advance: advance)
        #expect(requests.last?.clause == .other)
    }
}

/// "para" alone held: the stop reaches the session at once, and the final too, since only the session knows whether it
/// was for the assistant or for the player. "pausa" is one request, sent once (`LiveSpeechContinuedActionTests`).
@Suite("Live speech bare pause final")
struct LiveSpeechBarePauseTests {
    private func transcript(_ text: String, final: Bool) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    @Test(arguments: ["para", "pare"])
    func theFinalGoesToTheSessionAfterTheStop(word: String) {
        final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        _ = live.ingest(transcript(word, final: false))
        clock.instant += LiveSpeechSegmenter.pauseDelay
        _ = live.poll()
        let requests = live.ingest(transcript(word, final: true))
        #expect(requests.map(\.kind).contains {
            if case let .finalTurn(sent) = $0 { sent.text == word } else { false }
        })
    }
}
