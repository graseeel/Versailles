import Foundation
import Testing
@testable import VersaillesCore

private struct AppleFormatCatalog: FastPathApplicationResolving {
    static let apps = [
        FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        FastPathApplication(displayName: "Safari Technology Preview", bundleID: "com.apple.SafariTechnologyPreview"),
    ]
    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        Self.apps.first { TextNormalizer.normalize($0.displayName) == TextNormalizer.normalize(name) }
    }
}

/// The partials below are what the real `SpeechTranscriber` (`.progressiveTranscription`, pt-BR) published for
/// synthetic speech on 20/12/2026, copied from the probe data files: one growing text, sent in
/// bursts about a second apart, re-punctuated as it goes ("Abre as notas cria" became "Abre as notas, cria").
@Suite("Live speech with Apple's real partial format")
struct LiveSpeechAppleFormatTests {
    private let engine = FastPathEngine(appResolver: AppleFormatCatalog())

    /// Each burst of partials, as published, then 960 ms without change (the gap measured between bursts).
    static let continuousBursts: [[String]] = [
        ["Abre", "Abre as", "Abre as notas"],
        ["Abre as notas cria", "Abre as notas cria uma"],
        ["Abre as notas cria uma nova", "Abre as notas cria uma nova nota", "Abre as notas cria uma nova nota e",
         "Abre as notas cria uma nova nota e pre", "Abre as notas cria uma nova nota e preen"],
        ["Abre as notas cria uma nova nota e preencha", "Abre as notas cria uma nova nota e preencha uma",
         "Abre as notas cria uma nova nota e preencha uma lista"],
        ["Abre as notas cria uma nova nota e preencha uma lista de compras com arroz, feijão",
         "Abre as notas, cria uma nova nota e preencha uma lista de compras com arroz, feijão, leite"],
        ["Abre as notas, cria uma nova nota e preencha uma lista de compras com arroz, feijão, leite, ovos, pão e café."],
    ]
    static let continuousFinal =
        "Abre as notas, cria uma nova nota e preencha uma lista de compras com arroz, feijão, leite, ovos, pão e café."

    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "apple-speech")
    }

    private final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }

    private func coordinator(names: [String]? = AppleFormatCatalog.apps.map(\.displayName))
        -> (LiveSpeechCoordinator, TestClock) {
        let clock = TestClock()
        var provider: (@Sendable () -> [String])?
        if let names { provider = { names } }
        return (LiveSpeechCoordinator(fastPath: engine, applicationNames: provider, now: { clock.instant }), clock)
    }

    /// Feeds every burst like the panel does: each partial is ingested, and a poll runs once the burst has been
    /// stable for 300 ms. Returns what each burst produced.
    private func play(_ bursts: [[String]], into coordinator: inout LiveSpeechCoordinator, clock: TestClock)
        -> [[LiveSpeechRequest]] {
        bursts.map { burst in
            for partial in burst { _ = coordinator.ingest(transcript(partial)) }
            clock.instant += .milliseconds(300)
            let produced = coordinator.poll()
            clock.instant += .milliseconds(660)
            return produced
        }
    }

    /// The cause, before this fix: the clause found was "Abre as notas cria uma nova nota" (no comma, no
    /// connector between the two commands), which the local path does not resolve alone, so it and everything
    /// after it waited for the release; Apple's later comma then broke the character prefix for good.
    @Test func withoutACommaTheFirstClauseUsedToSwallowTheSecond() {
        var segmenter = LiveSpeechSegmenter()
        let ready = segmenter.ingest("Abre as notas cria uma nova nota e preencha uma lista").ready
        #expect(ready.map(\.text) == ["Abre as notas", "cria uma nova nota"])
        let decision = engine.evaluate(transcript: transcript("Abre as notas cria uma nova nota", final: true),
                                       sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.route != .local, "one unsplit clause can never run early")
    }

    @Test func theRealContinuousPartialsOpenNotesThenCreateTheNoteBeforeRelease() {
        var (coordinator, clock) = coordinator()
        let produced = play(Self.continuousBursts, into: &coordinator, clock: clock)
        // "Abre as notas" alone, stable: Notes opens in the first second, before the person goes on.
        #expect(produced[0].count == 1)
        guard case let .immediate(opening) = produced[0].first?.kind else { Issue.record("Notes did not open early"); return }
        #expect(opening.text == "Abre as notas")
        #expect(produced[0][0].clause == .open)
        // "cria uma nova nota" is complete once "e preencha" starts.
        #expect(produced[1].isEmpty)
        #expect(produced[2].isEmpty, "\"e preen\" is not a verb yet")
        #expect(produced[3].count == 1)
        guard case let .immediate(creation) = produced[3].first?.kind else { Issue.record("the note was not created early"); return }
        #expect(creation.text == "cria uma nova nota")
        #expect(produced[3][0].application?.bundleID == "com.apple.Notes")
        // Apple's re-punctuation of words already acted on changes nothing; the list is free text.
        #expect(produced[4].isEmpty)
        #expect(produced[5].isEmpty)
        let final = coordinator.ingest(transcript(Self.continuousFinal, final: true))
        #expect(final.count == 1)
        guard case let .finalTurn(rest) = final[0].kind else { Issue.record("the list was lost"); return }
        // Nothing done is repeated; the spoken "e" stays so the session reads it as a request.
        #expect(rest.text == "e preencha uma lista de compras com arroz, feijão, leite, ovos, pão e café.")
        #expect(final[0].skippedClauses == 2)
    }

    @Test func theBriefsUnpunctuatedSentenceSplitsIntoThreeClauses() {
        var segmenter = LiveSpeechSegmenter()
        let result = segmenter.ingest("abre as notas cria uma nova nota e escreve uma lista de compras")
        #expect(result.ready.map(\.text) == ["abre as notas", "cria uma nova nota"])
        #expect(result.remaining == "escreve uma lista de compras")
    }

    @Test func apostrophesAndRecasingKeepTheSameIdentity() {
        var segmenter = LiveSpeechSegmenter()
        #expect(segmenter.ingest("abre as notas cria uma nova nota e preencha").ready.count == 2)
        let later = segmenter.ingest("Abre as Notas, cria uma nova nota. E preencha uma lista com pão")
        #expect(later.ready.isEmpty)
        #expect(later.remaining == "preencha uma lista com pão")
    }

    @Test func crieIsRunAsTheGrammarsCria() {
        var (coordinator, clock) = coordinator()
        let produced = play([["Abre as notas"], ["Abre as notas crie uma nova nota e pesquisa"]], into: &coordinator, clock: clock)
        guard case let .immediate(creation) = produced[1].first?.kind else { Issue.record("\"crie\" did not run"); return }
        #expect(creation.text == "cria uma nova nota")
        let final = coordinator.ingest(transcript("Abre as notas. Crie uma nova nota e pesquisa gatos.", final: true))
        guard case let .finalTurn(rest) = final.first?.kind else { Issue.record("missing rest"); return }
        #expect(rest.text == "e pesquisa gatos.")
    }

    @Test func aNameAnotherAppContinuesWaitsForTheNextClause() {
        var (coordinator, clock) = coordinator()
        let produced = play([["Abre o Safari"], ["Abre o Safari e pesquisa"]], into: &coordinator, clock: clock)
        #expect(produced[0].isEmpty, "Safari Technology Preview might follow")
        guard case let .immediate(opening) = produced[1].first?.kind else { Issue.record("Safari did not open"); return }
        #expect(opening.text == "Abre o Safari")
    }

    @Test func withoutTheInstalledNamesAStableNameWaitsForTheNextClause() {
        var (coordinator, clock) = coordinator(names: nil)
        let produced = play([["Abre as notas"], ["Abre as notas e cria"]], into: &coordinator, clock: clock)
        #expect(produced[0].isEmpty)
        #expect(produced[1].count == 1)
    }

    @Test func anIncompleteNameNeverOpensAnything() {
        var (coordinator, clock) = coordinator()
        let produced = play([["Abre as no"], ["Abre as not"]], into: &coordinator, clock: clock)
        #expect(produced.allSatisfy { $0.isEmpty })
    }

    @Test func nounsThatLookLikeVerbsDoNotSplit() {
        var segmenter = LiveSpeechSegmenter()
        #expect(segmenter.ingest("abre a busca do Safari").ready.isEmpty)
        var other = LiveSpeechSegmenter()
        #expect(other.ingest("pesquisa como abrir uma conta").ready.isEmpty)
    }

    @Test func freeTextIsNeverCutIntoCommands() {
        var segmenter = LiveSpeechSegmenter()
        #expect(segmenter.ingest("escreve compre pão e abre a porta").ready.isEmpty)
    }

    @Test func anOpeningTheSpeakerKeptQualifyingGoesWholeToTheFinalTurn() {
        var (coordinator, clock) = coordinator()
        _ = play([["Abre as notas"]], into: &coordinator, clock: clock)
        #expect(coordinator.actedCount == 1)
        let final = coordinator.ingest(transcript("Abre as notas do trabalho.", final: true))
        guard case let .finalTurn(rest) = final.first?.kind else { Issue.record("the qualifier was lost"); return }
        #expect(rest.text == "Abre as notas do trabalho.")
        #expect(final[0].skippedClauses == 0)
    }

    @Test func everythingDoneEarlyLeavesNothingForTheFinalTurn() {
        var (coordinator, clock) = coordinator()
        _ = play([["Abre as notas"], ["Abre as notas e cria uma nova nota e abre o Safari e pesquisa"]], into: &coordinator, clock: clock)
        #expect(coordinator.actedCount == 3)
        let final = coordinator.ingest(transcript("Abre as notas e cria uma nova nota e abre o Safari.", final: true))
        guard case .finalHandled = final.first?.kind else { Issue.record("the final repeated work: \(final)"); return }
    }

    @Test func aRevokedCreationAndWhatFollowsGoToTheFinalTurn() {
        var (coordinator, clock) = coordinator()
        let produced = play([["Abre as notas"], ["Abre as notas e cria uma nova nota e abre o Safari e pesquisa"]],
                            into: &coordinator, clock: clock)
        #expect(produced[1].count == 2)
        coordinator.revoke(produced[1][0])
        #expect(coordinator.actedCount == 1)
        let final = coordinator.ingest(transcript("Abre as notas e cria uma nova nota e abre o Safari e pesquisa gatos", final: true))
        guard case let .finalTurn(rest) = final.first?.kind else { Issue.record("missing rest"); return }
        #expect(rest.text == "e cria uma nova nota e abre o Safari e pesquisa gatos")
    }
}

extension LiveSpeechAppleFormatTests {
    /// The long-pause recording: "crie uma nova nota", then 3 s of silence before "e escreva".
    @Test func aCreationSaidLastRunsAfterAPauseNotBetweenBursts() {
        let clock = TestClockBox()
        var coordinator = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: AppleFormatCatalog()),
                                                applicationNames: { ["Notas"] }, createsAfterPause: true,
                                                now: { clock.instant })
        _ = coordinator.ingest(transcriptForPause("Abre as notas"))
        clock.instant += .milliseconds(300)
        #expect(coordinator.poll().count == 1)
        _ = coordinator.ingest(transcriptForPause("Abre as notas crie uma nova nota"))
        clock.instant += .milliseconds(300)
        #expect(coordinator.poll().isEmpty, "a gap between bursts is no pause")
        clock.instant += .milliseconds(660)
        #expect(coordinator.poll().isEmpty, "0.96 s is still the rhythm of speech")
        clock.instant += .milliseconds(240)
        let creation = coordinator.poll()
        guard case let .immediate(transcript) = creation.first?.kind else { Issue.record("no creation after the pause"); return }
        #expect(transcript.text == "cria uma nova nota")
        _ = coordinator.ingest(transcriptForPause("Abre as notas crie uma nova nota e escreva uma lista"))
        clock.instant += .milliseconds(300)
        #expect(coordinator.poll().isEmpty)
        let final = coordinator.ingest(transcriptForPause("Abre as notas crie uma nova nota e escreva uma lista.", final: true))
        guard case let .finalTurn(rest) = final.first?.kind else { Issue.record("missing rest"); return }
        #expect(rest.text == "e escreva uma lista.")
    }

    @Test func withPauseCreationsOffACreationWaitsForTheNextClause() {
        let clock = TestClockBox()
        var coordinator = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: AppleFormatCatalog()),
                                                applicationNames: { ["Notas"] }, createsAfterPause: false,
                                                now: { clock.instant })
        _ = coordinator.ingest(transcriptForPause("Abre as notas"))
        clock.instant += .milliseconds(300)
        #expect(coordinator.poll().count == 1)
        _ = coordinator.ingest(transcriptForPause("Abre as notas crie uma nova nota"))
        clock.instant += .milliseconds(1500)
        #expect(coordinator.poll().isEmpty)
    }

    @Test func aPausedCreationNeedsTheAppThisRequestOpened() {
        let clock = TestClockBox()
        var coordinator = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: AppleFormatCatalog()),
                                                applicationNames: { ["Notas"] }, createsAfterPause: true,
                                                now: { clock.instant })
        _ = coordinator.ingest(transcriptForPause("crie uma nova nota"))
        clock.instant += .milliseconds(1500)
        #expect(coordinator.poll().isEmpty)
    }
}

private final class TestClockBox: @unchecked Sendable { var instant = ContinuousClock.now }

private func transcriptForPause(_ text: String, final: Bool = false) -> Transcript {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech")
}

extension LiveSpeechAppleFormatTests {
    /// The person released while the panel still waited for Notes to come to the front: the final was cut as
    /// if the new note had been created. Revoking it afterwards gives the final back its words.
    @Test func revokingAfterTheFinalRecomputesIt() {
        let clock = TestClockBox()
        var coordinator = LiveSpeechCoordinator(fastPath: FastPathEngine(appResolver: AppleFormatCatalog()),
                                                applicationNames: { ["Notas"] }, now: { clock.instant })
        _ = coordinator.ingest(transcriptForPause("Abre as notas e cria uma nova nota e pesquisa"))
        clock.instant += .milliseconds(300)
        let early = coordinator.poll()
        #expect(early.count == 2)
        let final = coordinator.ingest(transcriptForPause("Abre as notas e cria uma nova nota e pesquisa gatos.", final: true))
        guard case let .finalTurn(cut) = final.first?.kind else { Issue.record("missing final"); return }
        #expect(cut.text == "e pesquisa gatos.")
        let replacement = coordinator.revoke(early[1])
        guard case let .finalTurn(whole)? = replacement?.first?.kind else { Issue.record("no recomputed final"); return }
        #expect(whole.text == "e cria uma nova nota e pesquisa gatos.")
    }
}
