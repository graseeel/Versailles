import Foundation
import Testing
@testable import VersaillesCore

private struct IgnoredClauseCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// A clause turn the session set aside did nothing: the final turn must carry its words, never cut them as done
/// (voice test of 21/12/2026, 15h25: "Abro as notas…" set aside, then "cria uma nova nota" ran in the browser).
@Suite("Live speech: a clause set aside goes to the final turn")
struct LiveSpeechIgnoredClauseTests {
    private let engine = FastPathEngine(appResolver: IgnoredClauseCatalog())

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple")
    }

    private func speak(_ partials: [String], into coordinator: inout LiveSpeechCoordinator,
                       clock: TestClock) -> [LiveSpeechRequest] {
        var requests: [LiveSpeechRequest] = []
        for partial in partials {
            requests += coordinator.ingest(transcript(partial))
            clock.instant += LiveSpeechSegmenter.stabilityDelay
            requests += coordinator.poll()
        }
        return requests
    }

    @Test("a command is of the speech that handed it over, until it is taken back")
    func whoseCommandItIs() throws {
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        let turn = try #require(speak(["take me to X", "take me to X, scroll"], into: &coordinator, clock: clock).first)
        #expect(coordinator.handedOver(turn))
        #expect(!LiveSpeechCoordinator(fastPath: engine).handedOver(turn), "another speech")
        coordinator.revoke(turn)
        #expect(!coordinator.handedOver(turn))
        let final = try #require(coordinator.ingest(transcript("Take me to X.", final: true)).first)
        #expect(!coordinator.handedOver(final), "the final is no command of a pause")
    }

    @Test("revoked before the final: the final is the whole utterance")
    func revokedBeforeTheFinal() throws {
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        let requests = speak(["take me to X", "take me to X, scroll"], into: &coordinator, clock: clock)
        let turn = try #require(requests.first { if case .clauseTurn = $0.kind { true } else { false } })
        #expect(coordinator.actedCount == 1)
        let revoked = coordinator.revoke(turn)
        #expect(revoked == nil, "no final yet: nothing to replace")
        #expect(coordinator.actedCount == 0)
        let final = coordinator.ingest(transcript("Take me to X, scroll down.", final: true))
        guard case let .finalTurn(tail)? = final.first?.kind else { Issue.record("\(final)"); return }
        #expect(tail.text == "Take me to X, scroll down.")
        #expect(final.first?.skippedClauses == 0)
    }

    @Test("revoked after the final: the recomputed final carries the clause again")
    func revokedAfterTheFinal() throws {
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        let requests = speak(["take me to X", "take me to X, scroll"], into: &coordinator, clock: clock)
        let turn = try #require(requests.first { if case .clauseTurn = $0.kind { true } else { false } })
        _ = coordinator.ingest(transcript("Take me to X, scroll down.", final: true))
        let revoked = coordinator.revoke(turn)
        let replaced = try #require(revoked)
        guard case let .finalTurn(tail)? = replaced.first?.kind else { Issue.record("\(replaced)"); return }
        #expect(tail.text == "Take me to X, scroll down.")
    }

    @Test("the recognizer's first person opens Notes at once, and the final keeps the rest for the session")
    func firstPersonUtteranceOfTheTest() {
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        let requests = speak(["Abro as notas", "Abro as notas no meu Mac.", "Abro as notas no meu Mac. Crio uma"],
                             into: &coordinator, clock: clock)
        let opened = requests.contains {
            if case let .immediate(spoken) = $0.kind { return spoken.text.hasPrefix("Abre") && $0.clause == .open }
            return false
        }
        #expect(opened, "\(requests)")
        let final = coordinator.ingest(transcript("Abro as notas no meu Mac. Crio uma nova nota.", final: true))
        guard case let .finalTurn(tail)? = final.first?.kind else { Issue.record("\(final)"); return }
        #expect(tail.text == "Cria uma nova nota.")
    }
}
