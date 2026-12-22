import Foundation
import Testing
@testable import VersaillesCore

/// An installed browser that is also installed as a development copy ("Ardia Dev", in a build folder), the way
/// the test Mac was on 20/12/2026, and the app Notes.
private struct BrowserAndItsDevCopy: FastPathApplicationResolving {
    let ardia = FastPathApplication(displayName: "Ardia", bundleID: "dev.test.ardia")

    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "ardia": ardia
        case "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes")
        default: nil
        }
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }

    /// What a recognizer writes for the name by ear.
    func similarApplications(to name: String) -> [FastPathApplication] {
        ["arde a", "ardea", "ardia"].contains(TextNormalizer.normalize(name)) ? [ardia] : []
    }

    /// The copy in the build folder does not count: nobody means it by "Ardia".
    func isApplicationNameContinued(_ name: String) -> Bool? { false }
}

/// The same catalog, with an installed app whose name goes on ("Safari Technology Preview" after "Safari").
private struct SafariAndItsPreview: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "safari" ? FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari") : nil
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func similarApplications(to name: String) -> [FastPathApplication] {
        TextNormalizer.normalize(name) == "safarri" ? [FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")] : []
    }
    func isApplicationNameContinued(_ name: String) -> Bool? { TextNormalizer.normalize(name) == "safari" }
}

/// "Abre o <app>, entra no <site> e coloca X" said while the shortcut is held: the app opens at once, and the
/// rest is read as one request once the person lets go, so that the page opens in the app just opened.
@Suite("Live speech: applications and sites")
struct LiveSpeechApplicationTests {
    private func transcript(_ text: String, final: Bool = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "parakeet-local")
    }

    private func makeCoordinator(
        _ resolver: any FastPathApplicationResolving = BrowserAndItsDevCopy(),
        names: [String] = ["Ardia", "Ardia Dev", "Notas"]
    ) -> (LiveSpeechCoordinator, @Sendable (Duration) -> Void) {
        final class TestClock: @unchecked Sendable { var instant = ContinuousClock.now }
        let clock = TestClock()
        let coordinator = LiveSpeechCoordinator(
            fastPath: FastPathEngine(appResolver: resolver),
            applicationNames: { names },
            now: { clock.instant }
        )
        return (coordinator, { clock.instant += $0 })
    }

    @Test func aNameWrittenByEarOpensTheAppWhenItsClauseIsComplete() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o arde A, entra no YouTube"))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        guard case let .immediate(first)? = requests.first?.kind else {
            Issue.record("the opening waited for the release: \(requests)")
            return
        }
        #expect(first.text == "Abre o arde A")
        #expect(requests.first?.clause == .open)
        #expect(requests.first?.application?.displayName == "Ardia")
        #expect(requests.first?.detail == localizedText("Abrindo Ardia", "Opening Ardia"))
    }

    @Test func aNameWrittenByEarSaidAloneOpensTheAppOnceItIsStable() {
        // The usual case: one clause, and the recognizer writes the name its own way. Nothing follows it, so it
        // is the tail of the speech: it runs when stable, with no name that goes on, before the keys are released.
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o arde A."))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        guard case let .immediate(first)? = requests.first?.kind else {
            Issue.record("the opening waited for the release: \(requests)")
            return
        }
        #expect(first.text == "Abre o arde A")
        #expect(requests.first?.clause == .open)
        #expect(requests.first?.application?.displayName == "Ardia")
    }

    @Test func aNameWrittenByEarWaitsWhileAnotherInstalledNameGoesOnFromTheApp() {
        var (coordinator, advance) = makeCoordinator(SafariAndItsPreview(), names: ["Safari", "Safari Technology Preview"])
        _ = coordinator.ingest(transcript("Abre o safarri"))
        advance(.milliseconds(300))
        #expect(coordinator.poll().isEmpty)
    }

    @Test func aNameNobodyResolvesNeverOpensAnything() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o zimbrolo."))
        advance(.milliseconds(300))
        #expect(coordinator.poll().isEmpty)
    }

    @Test func theOpeningRunsOnItsOwnWhenOnlyALooseCopyContinuesItsName() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o Ardia"))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        guard case let .immediate(first)? = requests.first?.kind else {
            Issue.record("the opening waited for something that continues its name: \(requests)")
            return
        }
        #expect(first.text == "Abre o Ardia")
        #expect(requests.first?.application?.displayName == "Ardia")
    }

    @Test func anInstalledNameThatGoesOnStillMakesTheOpeningWait() {
        var (coordinator, advance) = makeCoordinator(SafariAndItsPreview(), names: ["Safari", "Safari Technology Preview"])
        _ = coordinator.ingest(transcript("Abre o Safari"))
        advance(.milliseconds(300))
        #expect(coordinator.poll().isEmpty)
    }

    @Test func aSiteClauseWaitsWhenTheRequestAlreadyOpenedAnApp() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o Ardia, entra no YouTube e coloca Lumière"))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        #expect(requests.count == 2, "\(requests)")
        guard case .immediate? = requests.first?.kind else { Issue.record("the opening did not run early"); return }
        // The page must open in the app just opened, which only the whole request, said again from the opening,
        // can do: this clause does not go to the default browser.
        guard case .deferred? = requests.last?.kind else { Issue.record("the site clause ran early: \(requests)"); return }
        #expect(requests.last?.clause == .search)

        let final = coordinator.ingest(transcript("Abre o Ardia, entra no YouTube e coloca Lumière.", final: true))
        #expect(final.count == 1)
        guard case let .finalTurn(whole)? = final.first?.kind else { Issue.record("no final turn: \(final)"); return }
        // From the opening on, in the person's own words: "abre o Ardia" again only brings the app to the front.
        #expect(whole.text == "Abre o Ardia, entra no YouTube e coloca Lumière.")
        #expect(final.first?.skippedClauses == 0)
    }

    @Test func aSiteClauseThatTheNextClauseGoesOnWithWaitsToo() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Entra no YouTube e coloca Lumière"))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        guard case .deferred? = requests.first?.kind else { Issue.record("the site clause ran early: \(requests)"); return }
        let final = coordinator.ingest(transcript("Entra no YouTube e coloca Lumière.", final: true))
        guard case let .finalTurn(whole)? = final.first?.kind else { Issue.record("no final turn: \(final)"); return }
        #expect(whole.text == "Entra no YouTube e coloca Lumière.")
    }

    @Test func aSearchThatNothingContinuesAndNoAppOpenedStillRunsEarly() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Pesquisa receita de bolo no Google e abre o Notas"))
        advance(.milliseconds(300))
        let requests = coordinator.poll()
        guard case .immediate? = requests.first?.kind else { Issue.record("the search did not run early: \(requests)"); return }
        #expect(requests.first?.clause == .search)
    }

    @Test func aFinalThatWritesTheAppNameAnotherWayIsTheSameClause() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o arde A, entra no YouTube"))
        advance(.milliseconds(300))
        _ = coordinator.poll()
        // The recognizer settled on the real spelling in the final: it is the same app, so nothing is "corrected".
        let final = coordinator.ingest(transcript("Abre o Ardia, entra no YouTube e coloca Lumière.", final: true))
        guard case let .finalTurn(whole)? = final.first?.kind else {
            Issue.record("the final was taken for a correction: \(final)")
            return
        }
        #expect(whole.text == "Abre o Ardia, entra no YouTube e coloca Lumière.")
    }

    @Test func aFinalThatNamesAnotherAppStillStopsAsACorrection() {
        var (coordinator, advance) = makeCoordinator()
        _ = coordinator.ingest(transcript("Abre o Ardia, entra no YouTube"))
        advance(.milliseconds(300))
        _ = coordinator.poll()
        let final = coordinator.ingest(transcript("Abre o Notas, entra no YouTube e coloca Lumière.", final: true))
        guard case .corrected? = final.first?.kind else { Issue.record("a different app was not surfaced: \(final)"); return }
    }
}
