import Foundation
import Testing
@testable import VersaillesCore

private struct ClauseTurnsCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// Each clause of a held utterance runs while the person still speaks: a low-risk local one at once, any other
/// one as its own turn in the serial queue, never held back by the clause before it.
@Suite("Live speech clause turns")
struct LiveSpeechClauseTurnsTests {
    private let engine = FastPathEngine(appResolver: ClauseTurnsCatalog())

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func makeCoordinator(
        decide: (@Sendable (Transcript, String?) -> FastPathDecision?)? = nil
    ) -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        let clock = TestClock()
        let coordinator: LiveSpeechCoordinator = if let decide {
            LiveSpeechCoordinator(fastPath: engine, now: { clock.instant }, decide: decide)
        } else {
            LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        }
        return (coordinator, { clock.instant += $0 })
    }

    /// Feeds `partials` as the recognizer sends them, each stable for 300 ms, then a pause; returns every request
    /// emitted before the final.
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

    /// The growing partials of `words`, one word more each time (Apple's partials carry few commas).
    private func growing(_ text: String) -> [String] {
        let words = text.split(separator: " ")
        return (1...words.count).map { words.prefix($0).joined(separator: " ") }
    }

    private func early(_ requests: [LiveSpeechRequest]) -> [(text: String, local: Bool)] {
        requests.compactMap {
            switch $0.kind {
            case let .immediate(transcript): (transcript.text, true)
            case let .clauseTurn(transcript): (transcript.text, false)
            default: nil
            }
        }
    }

    private func deferred(_ requests: [LiveSpeechRequest]) -> Int {
        requests.filter { if case .deferred = $0.kind { true } else { false } }.count
    }

    // MARK: - When each clause was said

    /// Whoever runs it tells a silence of the person's from the time this Mac took by these dates.
    @Test func aClauseIsDatedByItsOwnWords() throws {
        var (coordinator, advance) = makeCoordinator()
        let beginning = "abre as notas e cria uma nota", wordsOfIt = beginning + " anota comprar pão"
        var clauses = speak([beginning], into: &coordinator, advance: advance)
        advance(.seconds(40))
        // The words already handed over, written again, are no new ones.
        clauses += speak(["Abre as notas e cria uma nota."], into: &coordinator, advance: advance)
        advance(.seconds(20))
        clauses += speak([wordsOfIt], into: &coordinator, advance: advance)
        advance(.seconds(70))
        clauses += speak([wordsOfIt + " e abre as notas"], into: &coordinator, advance: advance)
        clauses += speak([wordsOfIt + " e abre as notas e rola"], into: &coordinator, advance: advance)
        clauses += speak([wordsOfIt + " e abre as notas e rola pra baixo"], into: &coordinator, advance: advance)
        let said = clauses.compactMap { request -> Transcript? in
            switch request.kind { case let .immediate(clause), let .clauseTurn(clause): clause; default: nil }
        }
        try #require(said.map(\.text) == ["abre as notas", "cria uma nota", "anota comprar pão", "abre as notas", "rola pra baixo"])
        func seconds(_ from: Date, _ to: Date) -> Double { (to.timeIntervalSince(from) * 10).rounded() / 10 }
        // From its first word to the pause that cut it: 0.3 s, and 1.2 s more.
        #expect(seconds(said[0].startedAt, said[0].updatedAt) == 0.3 && seconds(said[1].startedAt, said[1].updatedAt) == 1.5)
        // Silent for 40 s, 1.5 s and 20 s; then talking for 71.5 s and the 0.3 s it takes to be sure of the next order.
        #expect(seconds(said[1].updatedAt, said[2].startedAt) == 61.5 && seconds(said[2].startedAt, said[2].updatedAt) == 71.8)
        // Heard with the end of the one before.
        #expect(seconds(said[2].updatedAt, said[3].startedAt) == -0.3)
    }

    // MARK: - The utterance of the reference video

    @Test func theEnglishVideoUtteranceActsOncePerClauseInOrder() {
        var (coordinator, advance) = makeCoordinator()
        let text = "enter fullscreen pause the video exit the video take me to X scroll down scroll down scroll down scroll down scroll up"
        let requests = speak(growing(text), into: &coordinator, advance: advance)
        let acted = early(requests)
        #expect(acted.map(\.text) == [
            "enter fullscreen", "pause the video", "exit the video", "take me to X",
            "scroll down", "scroll down", "scroll down", "scroll down", "scroll up",
        ])
        #expect(deferred(requests) == 0)
        // Scrolling is local and harmless: it runs at once, never through a model.
        #expect(acted.suffix(5).allSatisfy { $0.local })
        #expect(requests.filter { $0.clause == .scroll }.count == 5)
        let final = coordinator.ingest(transcript("Enter fullscreen, pause the video, exit the video, take me to X, "
            + "scroll down, scroll down, scroll down, scroll down, scroll up.", final: true))
        #expect(final.count == 1)
        guard case .finalHandled = final.first?.kind else { Issue.record("final repeated a clause: \(final)"); return }
        #expect(final[0].skippedClauses == 9)
    }

    @Test func thePortugueseVideoUtteranceWithCommasActsOncePerClause() {
        var (coordinator, advance) = makeCoordinator()
        let text = "entra em tela cheia, pausa o vídeo, sai do vídeo, vai pro x.com, rola pra baixo, rola pra baixo, rola pra cima"
        let acted = early(speak(growing(text), into: &coordinator, advance: advance))
        #expect(acted.map(\.text) == [
            "entra em tela cheia", "pausa o vídeo", "sai do vídeo", "vai pro x.com",
            "rola pra baixo", "rola pra baixo", "rola pra cima",
        ])
        #expect(acted.suffix(3).allSatisfy { $0.local })
    }

    @Test func thePortugueseVideoUtteranceWithoutCommasSplitsAfterADomain() {
        var segmenter = LiveSpeechSegmenter()
        let result = segmenter.ingest("vai pro x.com rola pra baixo desce mais sobe")
        #expect(result.ready.map(\.text) == ["vai pro x.com", "rola pra baixo", "desce mais"])
        #expect(result.remaining == "sobe")
    }

    // MARK: - A clause that is not local does not hold the next ones

    @Test func aClauseForTheModelRunsAsItsOwnTurnAndTheLocalOnesAfterItStillRunEarly() {
        var (coordinator, advance) = makeCoordinator()
        let requests = speak(["take me to X", "take me to X, scroll down", "take me to X, scroll down, scroll up"],
                             into: &coordinator, advance: advance)
        #expect(deferred(requests) == 0)
        guard requests.count == 3 else { Issue.record("expected three clauses: \(requests)"); return }
        guard case let .clauseTurn(turn) = requests[0].kind else { Issue.record("not a turn: \(requests[0])"); return }
        #expect(turn.text == "take me to X")
        guard case .immediate = requests[1].kind, case .immediate = requests[2].kind else {
            Issue.record("local clauses after a turn waited: \(requests)"); return
        }
        #expect(requests.map(\.clause) == [.other, .scroll, .scroll])
    }

    @Test func aRiskyOrUnknownClauseNeverRunsAsALocalAction() {
        var (coordinator, advance) = makeCoordinator()
        let requests = speak(["abre o Nota, rola pra baixo"], into: &coordinator, advance: advance)
        // Its own turn: the session routes it and its safety gate decides, as after the release.
        guard case .clauseTurn? = requests.first?.kind else { Issue.record("\(requests)"); return }

        // "apaga" is no verb of the local grammar: the clause waits for the release, with what follows it.
        var (other, advanceOther) = makeCoordinator()
        let waiting = speak(["apaga a nota, rola pra baixo"], into: &other, advance: advanceOther)
        #expect(early(waiting).isEmpty, "\(waiting)")
        #expect(deferred(waiting) == 1)
    }

    // MARK: - Screen intents and the continuous scroll

    private static func screenDecisions(_ transcript: Transcript, _ last: String?) -> FastPathDecision? {
        switch LiveSpeechSegmenter.identity(transcript.text) {
        case "entra em tela cheia":
            FastPathDecision(addressed: true, stop: false, route: .local, intent: .fullScreen(enter: true))
        case "pausa o video":
            FastPathDecision(addressed: true, stop: false, route: .local, intent: .media(.pause))
        case "continua rolando pra baixo":
            FastPathDecision(addressed: true, stop: false, route: .local, intent: .scrollContinuously(up: false))
        default: nil
        }
    }

    @Test func aScreenIntentRunsAtOnceButAContinuousScrollWaitsForTheRelease() {
        var (coordinator, advance) = makeCoordinator(decide: Self.screenDecisions)
        let requests = speak(["entra em tela cheia, pausa o vídeo, continua rolando pra baixo, rola pra cima"],
                             into: &coordinator, advance: advance)
        guard requests.count == 3 else { Issue.record("expected three clauses: \(requests)"); return }
        guard case .immediate = requests[0].kind, case .immediate = requests[1].kind else {
            Issue.record("screen intents did not run at once: \(requests)"); return
        }
        #expect(requests[0].clause == .screen)
        #expect(requests[1].clause == .screen)
        // A loop until "pare" while the shortcut is held would hold the queue: it and what follows wait.
        guard case .deferred = requests[2].kind else { Issue.record("continuous ran early: \(requests[2])"); return }
        let final = coordinator.ingest(transcript("entra em tela cheia, pausa o vídeo, continua rolando pra baixo, rola pra cima",
                                                  final: true))
        guard case let .finalTurn(rest) = final.first?.kind else { Issue.record("missing final turn: \(final)"); return }
        #expect(rest.text == "continua rolando pra baixo, rola pra cima")
        #expect(final[0].skippedClauses == 2)
    }

    @Test func aScrollSaidLastRunsOnceItsWordsHoldStill() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("rola pra baixo"))
        advance(LiveSpeechSegmenter.stabilityDelay)
        let paused = coordinator.poll()
        guard case let .immediate(scroll)? = paused.first?.kind else { Issue.record("no scroll"); return }
        #expect(scroll.text == "rola pra baixo")
        #expect(paused[0].clause == .scroll)
    }

    // MARK: - The final still decides

    @Test func aFinalThatRewritesAClauseAlreadyRunIsACorrection() {
        var (coordinator, advance) = makeCoordinator()
        _ = speak(["rola pra baixo, take me to X, rola"], into: &coordinator, advance: advance)
        #expect(coordinator.actedCount == 2)
        let final = coordinator.ingest(transcript("rola pra cima, take me to X", final: true))
        guard case let .corrected(acted, _)? = final.first?.kind else { Issue.record("not corrected: \(final)"); return }
        #expect(acted == "rola pra baixo")
    }

    @Test func aFinalThatRewritesATurnAlreadyRunIsACorrection() {
        var (coordinator, advance) = makeCoordinator()
        _ = speak(["take me to X, rola pra baixo"], into: &coordinator, advance: advance)
        let final = coordinator.ingest(transcript("take me to the news site, rola pra baixo", final: true))
        guard case let .corrected(acted, _)? = final.first?.kind else { Issue.record("not corrected: \(final)"); return }
        #expect(acted == "take me to X")
    }

    @Test func aFinalThatGoesOnAfterTheClausesRunKeepsOnlyTheRest() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("rola pra baixo, take me to X, escreve"))
        advance(LiveSpeechSegmenter.stabilityDelay)
        #expect(early(coordinator.poll()).count == 2)
        let final = coordinator.ingest(transcript("Rola pra baixo, take me to X, escreve oi.", final: true))
        guard case let .finalTurn(rest)? = final.first?.kind else { Issue.record("missing rest: \(final)"); return }
        #expect(rest.text == "escreve oi.")
        #expect(final[0].skippedClauses == 2)
    }

    @Test func aRelativeClauseIsNotANewCommand() {
        var segmenter = LiveSpeechSegmenter()
        let result = segmenter.ingest("abre o site que vai mostrar o tempo")
        #expect(result.ready.isEmpty)
    }
}
