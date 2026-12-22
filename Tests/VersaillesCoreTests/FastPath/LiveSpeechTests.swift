import Foundation
import Testing
@testable import VersaillesCore

private struct LiveSpeechCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        case "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")
        case "terminal": FastPathApplication(displayName: "Terminal", bundleID: "com.apple.Terminal")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

@Suite("Live speech")
struct LiveSpeechTests {
    private let engine = FastPathEngine(appResolver: LiveSpeechCatalog())
    private func transcript(_ text: String, final: Bool = false, providerID: String = "apple") -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: providerID)
    }
    private func makeCoordinator() -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = TestClock()
        return (LiveSpeechCoordinator(fastPath: engine, now: { clock.instant }), { clock.instant += $0 })
    }
    @Test func changingApplePartialsDoNotActUntilTheirBoundaryIsStable() {
        var (coordinator, advance) = makeCoordinator()
        #expect(coordinator.ingest(transcript("abre o")).isEmpty)
        #expect(coordinator.ingest(transcript("abre o Not")).isEmpty)
        #expect(coordinator.ingest(transcript("abre o Notas")).isEmpty)
        #expect(coordinator.poll().isEmpty)
        #expect(coordinator.ingest(transcript("abre o Notas e cria")).isEmpty)
        advance(.milliseconds(299))
        #expect(coordinator.poll().isEmpty)
        advance(.milliseconds(1))
        #expect(coordinator.poll().count == 1)
    }
    @Test func openingAndCreationRunWhileTheTypingClauseWaitsForRelease() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("abre o Notas e cria"))
        advance(.milliseconds(300))
        let opening = coordinator.poll()
        #expect(opening.count == 1)
        #expect(opening[0].detail == localizedText("Abrindo Notas", "Opening Notas"))
        guard case let .immediate(first) = opening[0].kind else { Issue.record("opening was not immediate"); return }
        #expect(first.text == "abre o Notas")
        _ = coordinator.ingest(transcript("abre o Notas e cria uma nova nota e preenche"))
        advance(.milliseconds(300))
        let creation = coordinator.poll()
        #expect(creation.count == 1)
        // The app this request opened gets the new note; Cmd+N goes only to it (the panel checks it is in front).
        guard case let .immediate(second) = creation[0].kind else { Issue.record("creation did not run early"); return }
        #expect(second.text == "cria uma nova nota")
        #expect(creation[0].clause == .newNote)
        #expect(creation[0].application?.bundleID == "com.apple.Notes")
        #expect(creation[0].requiresFrontmostApplication)
        #expect(coordinator.ingest(transcript("abre o Notas e cria uma nova nota e preenche uma lista de compras")).isEmpty)
    }
    @Test func punctuationAndANewVerbSplitWithoutDroppingWords() {
        var segmenter = LiveSpeechSegmenter()
        let result = segmenter.ingest("abre o Notas, crie uma nova nota")
        #expect(result.ready.map(\.text) == ["abre o Notas"])
        #expect(result.remaining == "crie uma nova nota")
    }
    @Test func anAppleFinalMatchingThePartialsDoesNotRepeatActions() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("abre o Notas e cria"))
        advance(.milliseconds(300))
        _ = coordinator.poll()
        let text = "abre o Notas e cria uma nova nota"
        _ = coordinator.ingest(transcript(text))
        let result = coordinator.ingest(transcript(text, final: true))
        #expect(result.count == 1)
        guard case let .finalTurn(remainder) = result[0].kind else { Issue.record("missing remainder"); return }
        #expect(remainder.text == "e cria uma nova nota")
    }
    @Test func anAppleCorrectionStopsInsteadOfGuessingAnUndo() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("abre o Notas e cria"))
        advance(.milliseconds(300))
        _ = coordinator.poll()
        let result = coordinator.ingest(transcript("abre o Safari e cria uma nova nota", final: true))
        #expect(result.count == 1)
        guard case let .corrected(acted, final) = result[0].kind else { Issue.record("correction was not surfaced"); return }
        #expect(acted == "abre o Notas")
        #expect(final == "abre o Safari e cria uma nova nota")
    }
    @Test func aWholeUtteranceParakeetResultRunsOnlyAtTheEnd() {
        var coordinator = LiveSpeechCoordinator(fastPath: engine)
        let result = coordinator.ingest(transcript("abre o Notas e cria uma nova nota", final: true, providerID: "parakeet"))
        #expect(result.count == 1)
        guard case let .finalTurn(final) = result[0].kind else { Issue.record("whole final did not use the normal path"); return }
        #expect(final.text == "abre o Notas e cria uma nova nota")
    }
    @Test func aFinalAfterEarlyClausesKeepsOnlyWhatDidNotRunWithItsOriginalText() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("abre o Notas e cria uma nova nota e preenche"))
        advance(.milliseconds(300))
        #expect(coordinator.poll().count == 2)
        let result = coordinator.ingest(transcript("Abre o Notas, e cria uma nova nota e preenche uma lista de compras: feijão, pão.", final: true))
        #expect(result.count == 1)
        guard case let .finalTurn(remainder) = result[0].kind else { Issue.record("missing deferred remainder"); return }
        // Accents and punctuation survive: this text may be typed. The spoken "e" stays: "e preenche …" is a
        // request for the session's grammar, "preenche …" alone is not.
        #expect(remainder.text == "e preenche uma lista de compras: feijão, pão.")
        #expect(result[0].skippedClauses == 2)
    }

    @Test func aFirstUnsafeClauseIsNotDroppedAtTheEnd() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("envia uma mensagem e cria"))
        advance(.milliseconds(300))
        // A message's text is free: nothing after "envia" is cut into clauses.
        #expect(coordinator.poll().isEmpty)
        let result = coordinator.ingest(transcript("envia uma mensagem e cria uma nova nota", final: true))
        #expect(result.count == 1)
        guard case let .finalTurn(remainder) = result[0].kind else { Issue.record("unsafe clause was dropped"); return }
        #expect(remainder.text == "envia uma mensagem e cria uma nova nota")
    }

    @Test func aDeferredFirstClauseBlocksEveryFollowingClauseUntilRelease() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("envia uma mensagem e abre o Notas e cria"))
        advance(.milliseconds(300))
        let result = coordinator.poll()
        #expect(result.allSatisfy {
            if case .deferred = $0.kind { return true }
            return false
        })
        let final = coordinator.ingest(transcript("envia uma mensagem e abre o Notas", final: true))
        guard case let .finalTurn(whole) = final[0].kind else { Issue.record("missing whole final"); return }
        #expect(whole.text == "envia uma mensagem e abre o Notas")
    }

    @Test func riskyAndAmbiguousCommandsNeverBecomeImmediate() {
        for text in ["abre o Terminal e cria", "envia uma mensagem e cria", "apaga a nota e cria", "abre o Nota e cria"] {
            var (coordinator, advance) = makeCoordinator()
            _ = coordinator.ingest(transcript(text))
            advance(.milliseconds(300))
            let result = coordinator.poll()
            // Never a local action: at most a turn of its own, which the session's safety gate decides.
            #expect(result.allSatisfy {
                if case .immediate = $0.kind { return false }
                return true
            }, "unexpected early action for \(text)")
        }
    }
    @Test func onlyCreationShortcutsAreEligible() {
        let creation = engine.evaluate(transcript: transcript("cria uma nova nota", final: true), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(creation.route == .local, "\(creation)")
        #expect(creation.actions.count == 1, "\(creation)")
        for (text, eligible) in [("cria uma nova nota", true), ("abre uma nova aba", true),
                                 ("cria uma nova janela", true), ("fecha a aba", false), ("salva o arquivo", false)] {
            var (coordinator, advance) = makeCoordinator()
            _ = coordinator.ingest(transcript("abre o Notas e \(text) e cria"))
            advance(.milliseconds(300))
            let result = coordinator.poll()
            // "salva" is no action verb the segmenter knows: "abre o Notas e salva o arquivo" stays one clause,
            // which waits as a whole. Either way only creation runs early.
            let early = result.filter { if case .immediate = $0.kind { true } else { false } }
            #expect(early.count == (eligible ? 2 : (result.count == 2 ? 1 : 0)), "\(text)")
        }
        // Without an app opened by this request, Cmd+N would land in whatever is in front: it waits.
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("cria uma nova nota e escreve"))
        advance(.milliseconds(300))
        let alone = coordinator.poll()
        #expect(alone.count == 1)
        // Not the early Cmd+N: a turn of its own, where the session finds the app in front and its gate decides.
        guard case .clauseTurn = alone[0].kind else { Issue.record("creation ran without an app opened by the request"); return }
    }
}
