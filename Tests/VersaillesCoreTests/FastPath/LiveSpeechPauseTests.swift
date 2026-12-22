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
        ("Toca.", "Toca. Go Easy.", nil),
        ("Abre o X.", "Abre o X. Ponto com.", nil),
        ("Open.", "Open Spotify.", "Open Spotify"),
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

    @Test(arguments: ["Abre o X.", "Open X.", "Play."])
    func withNothingMoreSaidTheLongerPauseRunsIt(_ text: String) {
        var live = coordinator()
        _ = live.ingest(transcript(text, pause: true))
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()).count == 1)
    }

    /// A cough after "abre o X": the pause is marked again with the same words, and counts from there.
    @Test func aNoiseThatWasNoWordStartsThePauseOver() {
        var live = coordinator()
        _ = live.ingest(transcript("Abre o X.", pause: true))
        clock.instant += .milliseconds(1_000)
        _ = live.ingest(transcript("Abre o X."))
        _ = live.ingest(transcript("Abre o X.", pause: true))
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()) == ["Abre o X"])
    }

    // MARK: Reversible actions do not wait (21/12/2026: "rola para baixo" acted 1.4 s after it was said)

    @Test(arguments: ["Rola para baixo", "Scroll down", "Pausa o vídeo", "Vai para o fim da página", "Vai para o topo"])
    func aReversibleRequestRunsOnceItsWordsHoldStill(_ text: String) {
        var live = coordinator()
        _ = live.ingest(transcript(text))
        clock.instant += .milliseconds(299)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()) == [text])

        var marked = coordinator()
        _ = marked.ingest(transcript(text + ".", pause: true))
        #expect(ran(marked.poll()) == [text], "or at the mark of a pause, whichever comes first")
    }

    /// Said after it, a complement goes on from what was done; it never does it again.
    @Test(arguments: [
        ("Rola para baixo", "Até o fim", "rola Até o fim"),
        ("Rola para cima", "Até o topo", "rola Até o topo"),
        ("Scroll down", "To the bottom", "scroll To the bottom"),
        ("Rola para baixo", "Não, para cima", "rola para cima"),
        ("Rola para baixo", "Um pouco", nil),
        ("Rola para baixo", "Devagar", nil),
        ("Rola para baixo", "Por favor", nil),
    ] as [(String, String, String?)])
    func whatIsSaidNextCompletesIt(first: String, next: String, runs: String?) {
        var live = coordinator()
        _ = live.ingest(transcript(first + ".", pause: true))
        #expect(ran(live.poll()) == [first])
        let whole = first + ". " + next + "."
        _ = live.ingest(transcript(whole, pause: true))
        let more = ran(live.poll())
        #expect(more == (runs.map { [$0] } ?? []))
        #expect(live.ingest(transcript(whole, final: true)).map(\.kind) == [.finalHandled], "nothing runs twice")
    }

    /// "mais" may be the start of something else ("mais tarde…"): it scrolls again once the person stops.
    @Test func moreWaitsForThePersonToStop() {
        var live = coordinator()
        _ = live.ingest(transcript("Rola para baixo.", pause: true))
        #expect(ran(live.poll()) == ["Rola para baixo"])
        _ = live.ingest(transcript("Rola para baixo. Mais.", pause: true))
        #expect(ran(live.poll()).isEmpty)
        clock.instant += LiveSpeechSegmenter.pauseDelay
        #expect(ran(live.poll()) == ["Mais"])
    }

    /// The same complements when only the final brings them.
    @Test(arguments: [("Até o fim", "rola Até o fim."), ("Não, para cima", "rola para cima."), ("Um pouco", nil)]
          as [(String, String?)])
    func aComplementHeardOnlyInTheFinal(next: String, runs: String?) {
        var live = coordinator()
        _ = live.ingest(transcript("Rola para baixo.", pause: true))
        #expect(ran(live.poll()).count == 1)
        let final = live.ingest(transcript("Rola para baixo. " + next + ".", final: true))
        if let runs {
            guard case let .finalTurn(turn)? = final.first?.kind else { Issue.record("no final turn"); return }
            #expect(turn.text == runs)
        } else {
            #expect(final.map(\.kind) == [.finalHandled])
        }
    }

    /// "abre a calculadora e calcula…" opened the app twice: only what was not done yet may go on.
    @Test(arguments: [
        ("Abre o Spotify", "Abre o Spotify e calcula 50 vezes 44.", "e calcula 50 vezes 44."),
        ("Abre as notas", "Abre as notas. Calcula 50 vezes 44.", "Calcula 50 vezes 44."),
        ("Open Spotify", "Open Spotify and compute 50 times 44.", "and compute 50 times 44."),
        ("Abre as notas", "Abre as notas do trabalho.", "Abre as notas do trabalho."),
    ])
    func whatRanIsNotAskedAgain(opening: String, whole: String, left: String) {
        var live = coordinator()
        _ = live.ingest(transcript(opening, pause: true))
        #expect(ran(live.poll()) == [opening])
        guard case let .finalTurn(turn)? = live.ingest(transcript(whole, final: true)).first?.kind else {
            Issue.record("no final turn")
            return
        }
        #expect(turn.text == left)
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
        _ = live.ingest(transcript("Abre o X"))
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1_199)
        #expect(ran(live.poll()).isEmpty)
        clock.instant += .milliseconds(1)
        #expect(ran(live.poll()) == ["Abre o X"])
    }

    @Test func aCommandAfterABareVerbIsStillACommand() {
        var segmenter = LiveSpeechSegmenter()
        #expect(segmenter.ingest("Toca. Rola pra baixo.").ready.map(\.text) == ["Toca"])
    }
}
