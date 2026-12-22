import Foundation
import Testing
@testable import VersaillesCore

private struct RewriteCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        case "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")
        default: nil
        }
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// The recognizer's final transcript is a fresh transcription of the whole utterance: it may write an early clause
/// that already ran with other words. That alone must never drop the rest of the request (teste 22h20, 3ª tentativa).
@Suite("Live speech final rewrites")
struct LiveSpeechFinalRewriteTests {
    private let engine = FastPathEngine(appResolver: RewriteCatalog())

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "parakeet-local")
    }

    /// Opens Notas and creates a note while the person speaks, as the partials of the test did.
    private func coordinatorThatOpenedAndCreated() -> LiveSpeechCoordinator {
        final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = TestClock()
        var coordinator = LiveSpeechCoordinator(fastPath: engine, now: { clock.instant })
        _ = coordinator.ingest(transcript("Abre as notas. Crie"))
        clock.instant += .milliseconds(300)
        let opened = coordinator.poll()
        _ = coordinator.ingest(transcript("Abre as notas. Crie uma nova nota. E preencha"))
        clock.instant += .milliseconds(300)
        let created = coordinator.poll()
        #expect(opened.map(\.clause) == [.open])
        #expect(created.map(\.clause) == [.newNote])
        #expect(coordinator.actedCount == 2)
        return coordinator
    }

    @Test func aRewrittenVerbThatDoesTheSameThingKeepsTheRest() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let result = coordinator.ingest(transcript(
            "Abra as notas. Cria uma nova nota. E preencha uma lista de compras com arroz e feijão.", final: true))
        #expect(result.count == 1)
        guard case let .finalTurn(rest) = result.first?.kind else {
            Issue.record("the rest was dropped: \(result.map(\.detail))")
            return
        }
        #expect(rest.text == "E preencha uma lista de compras com arroz e feijão.")
        #expect(result.first?.skippedClauses == 2)
    }

    @Test func aRewrittenObjectThatNamesTheSameAppKeepsTheRest() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let result = coordinator.ingest(transcript(
            "Abre o Notas, crie uma nova nota e preencha uma lista de compras.", final: true))
        guard case let .finalTurn(rest) = result.first?.kind else {
            Issue.record("the rest was dropped: \(result.map(\.detail))")
            return
        }
        #expect(rest.text == "e preencha uma lista de compras.")
    }

    @Test func oneMisheardWordInAClauseThatRanKeepsTheRest() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let result = coordinator.ingest(transcript(
            "Abre as notas. Crie uma nova nossa. E preencha uma lista de compras.", final: true))
        guard case let .finalTurn(rest) = result.first?.kind else {
            Issue.record("the rest was dropped: \(result.map(\.detail))")
            return
        }
        #expect(rest.text == "E preencha uma lista de compras.")
        #expect(result.first?.skippedClauses == 2)
    }

    @Test func aFinalThatEndsBeforeWhatRanFinishesWithoutAnError() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let result = coordinator.ingest(transcript("Abre as notas.", final: true))
        #expect(result.map(\.kind) == [.finalHandled])
    }

    @Test func aFinalThatNamesAnotherAppStopsAndSaysWhatWasDone() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let final = "Abre o Safari. Crie uma nova nota. E preencha uma lista de compras."
        let result = coordinator.ingest(transcript(final, final: true))
        #expect(result.count == 1)
        guard case let .corrected(acted, text) = result.first?.kind else {
            Issue.record("a different app was taken as the same: \(result.map(\.detail))")
            return
        }
        #expect(acted == "Abre as notas")
        #expect(text == final)
        let detail = result.first?.detail ?? ""
        #expect(detail.hasPrefix(localizedText("Abri Notas e criei uma nova nota", "Opened Notas and created a new note")))
        #expect(detail.contains("Safari") == false)
    }

    @Test func aRealChangeInALaterClauseStillSaysEverythingThatRan() {
        var coordinator = coordinatorThatOpenedAndCreated()
        let result = coordinator.ingest(transcript("Abre as notas. Abre o Safari. E preencha uma lista.", final: true))
        guard case .corrected = result.first?.kind else {
            Issue.record("a different action was taken as the same: \(result.map(\.detail))")
            return
        }
        #expect(result.first?.detail.hasPrefix(localizedText("Abri Notas e criei uma nova nota", "Opened Notas and created a new note")) == true)
    }
}
