import Foundation
import Testing
@testable import VersaillesCore

private struct PauseCatalog: FastPathApplicationResolving {
    static let names = ["Notas", "Notes", "Spotify", "X"]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        let wanted = TextNormalizer.normalize(name)
        return Self.names.first { TextNormalizer.normalize($0) == wanted }
            .map { FastPathApplication(displayName: $0, bundleID: "test.\($0)") }
    }
}

private final class PauseClock: @unchecked Sendable { var instant = ContinuousClock.now }

/// The partial of a pause (`Transcript.endsSegment`): a complete request runs at once, one that something may still
/// complete waits for a longer pause, and never runs while the person is talking again.
@Suite("Live speech pauses")
struct LiveSpeechPauseTests {
    private let clock = PauseClock()

    private func coordinator() -> LiveSpeechCoordinator {
        LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: PauseCatalog()),
                              applicationNames: { PauseCatalog.names }, now: { [clock] in clock.instant })
    }

    private func transcript(_ text: String, pause: Bool = false, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: "parakeet-local", endsSegment: pause)
    }

    /// What ran, as the words that ran.
    private func ran(_ requests: [LiveSpeechRequest]) -> [String] {
        requests.compactMap {
            switch $0.kind {
            case let .immediate(transcript), let .clauseTurn(transcript), let .stop(transcript): transcript.text
            case .deferred, .finalTurn, .finalHandled, .corrected: nil
            }
        }
    }

    @Test(arguments: [
        "Abre as notas.", "Abre o Spotify.", "Tela cheia.", "Sai da tela cheia.", "Pausa o vídeo.",
        "Open notes.", "Open Spotify.", "Full screen.", "Exit full screen.", "Pause the video.",
    ])
    func aCompleteRequestRunsAtThePause(_ text: String) {
        var live = coordinator()
        #expect(live.ingest(transcript(text, pause: true)).isEmpty)
        #expect(ran(live.poll()).count == 1)
        let final = live.ingest(transcript(text, pause: false, final: true))
        #expect(final.map(\.kind) == [.finalHandled], "nothing is left for the release")
    }

    @Test(arguments: [
        ("Abre o.", "Abre o Spotify.", "Abre o Spotify"),
        ("Rola para baixo.", "Rola para baixo. Até o fim.", nil),
        ("Toca.", "Toca. Go Easy.", nil),
        ("Abre o X.", "Abre o X. Ponto com.", nil),
        ("Open.", "Open Spotify.", "Open Spotify"),
        ("Scroll down.", "Scroll down. To the bottom.", nil),
        ("Play.", "Play. Go Easy.", nil),
        ("Open X.", "Open X. Dot com.", nil),
    ] as [(String, String, String?)])
    func aRequestSaidInTwoPartsNeverRunsByHalf(half: String, whole: String, runs: String?) {
        var live = coordinator()
        _ = live.ingest(transcript(half, pause: true))
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(900)
        #expect(ran(live.poll()).isEmpty, "still the person's own pause")
        // They go on; the new words take a while to be read.
        _ = live.ingest(transcript(half))
        clock.instant += .milliseconds(1_500)
        #expect(ran(live.poll()).isEmpty, "talking again")
        _ = live.ingest(transcript(whole, pause: true))
        #expect(ran(live.poll()) == (runs.map { [$0] } ?? []))
        if runs == nil {
            let final = live.ingest(transcript(whole, final: true))
            guard case let .finalTurn(turn)? = final.first?.kind else { Issue.record("no final turn"); return }
            #expect(turn.text == whole)
        }
    }

    @Test(arguments: ["Rola para baixo.", "Abre o X.", "Scroll down.", "Open X.", "Play."])
    func withNothingMoreSaidTheLongerPauseRunsIt(_ text: String) {
        var live = coordinator()
        _ = live.ingest(transcript(text, pause: true))
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()).count == 1)
    }

    /// A cough after "rola para baixo": the pause is marked again with the same words, and counts from there.
    @Test func aNoiseThatWasNoWordStartsThePauseOver() {
        var live = coordinator()
        _ = live.ingest(transcript("Rola para baixo.", pause: true))
        clock.instant += .milliseconds(1_000)
        _ = live.ingest(transcript("Rola para baixo."))
        _ = live.ingest(transcript("Rola para baixo.", pause: true))
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()) == ["Rola para baixo"])
    }

    @Test func aClauseTheNextOneFollowsRunsAtThePauseToo() {
        var live = coordinator()
        _ = live.ingest(transcript("Abre as notas e cria", pause: true))
        #expect(ran(live.poll()) == ["Abre as notas"])
    }

    // MARK: What the next words may take back (21/12/2026)

    /// Closing, leaving and deleting wait for the final, whatever comes after them, and so does what follows.
    @Test(arguments: ["Fecha a aba", "Fecha a janela", "Fecha o Safari", "Sai do Spotify", "Apaga a última", "Aperta command q",
                      "Close the tab", "Quit Slack", "Delete the note"])
    func closingAndDeletingNeverRunBeforeTheFinal(_ closing: String) {
        for (rest, stops) in [(", abre as notas.", []), (". Não, cancela.", ["cancela"]), (". Cancela.", ["Cancela"])] as [(String, [String])] {
            var live = coordinator()
            _ = live.ingest(transcript(closing + ".", pause: true))
            #expect(ran(live.poll()).isEmpty)
            clock.instant += .milliseconds(1_300)
            #expect(ran(live.poll()).isEmpty, "a long pause is no release")
            let whole = closing + rest
            _ = live.ingest(transcript(whole, pause: true))
            var early = ran(live.poll())
            clock.instant += .milliseconds(1_200)
            early += ran(live.poll())
            #expect(early == stops, "\(whole)")
            guard case let .finalTurn(turn)? = live.ingest(transcript(whole, final: true)).first?.kind else {
                Issue.record("no final turn: \(whole)")
                continue
            }
            #expect(turn.text == whole, "the final reads the request and what took it back")
        }
    }

    /// "para" may go on ("o vídeo"): until it is sure to be a stop, the request before it does not start.
    @Test func aRequestForTheModelWaitsForTheStopSaidAfterIt() {
        var live = coordinator()
        _ = live.ingest(transcript("Take me to X, cancela.", pause: true))
        #expect(live.poll().isEmpty)
        clock.instant += .milliseconds(1_200)
        let both = live.poll()
        #expect(ran(both) == ["Take me to X", "cancela"], "together: the panel lets the stop drop what did not start")
        #expect(live.ingest(transcript("Take me to X, cancela.", final: true)).map(\.kind) == [.finalHandled])

        var other = coordinator()
        _ = other.ingest(transcript("Take me to X, para.", pause: true))
        #expect(other.poll().isEmpty)
        _ = other.ingest(transcript("Take me to X, para o vídeo.", pause: true))
        #expect(ran(other.poll()) == ["Take me to X", "para o vídeo"])
    }

    @Test func aRecognizerThatMarksNothingWaitsAsBefore() {
        var live = coordinator()
        _ = live.ingest(transcript("Tela cheia"))
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()) == ["Tela cheia"])
    }

    @Test func aCommandAfterABareVerbIsStillACommand() {
        var segmenter = LiveSpeechSegmenter()
        #expect(segmenter.ingest("Toca. Rola pra baixo.").ready.map(\.text) == ["Toca"])
    }
}
