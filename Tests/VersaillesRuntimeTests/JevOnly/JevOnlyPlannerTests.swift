import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

@Suite("JevOnly: one grouped Jev call per step")
struct JevOnlyPlannerTests {
    private let pt = ["pt-BR"]

    private func round(
        _ planner: JevOnlyPlanner, _ transcript: Transcript, _ snapshot: AccessibilitySnapshot,
        replan: String? = nil, starts: Bool = true, done: [String] = []
    ) async -> [PlannedStep] {
        await planner.nextSteps(
            transcript: transcript, snapshot: snapshot, metadata: nil, generation: 7,
            replanReason: replan, startsTurn: starts, done: done, preferredLanguages: pt
        )
    }

    // MARK: an app that is not installed is said so, never clicked for (issue #90)

    @Test func aClauseNamingAnAppThatDoesNotExistSaysSoAndMakesNoCall() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let planner = JevOnlyFixtures.planner(jev, apps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
        ])
        let planned = await round(planner, JevOnlyFixtures.transcript("abre o Photoshop Mágico"), JevOnlyFixtures.resultsPage())
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("the missing app must end the turn with a reason")
            return
        }
        #expect(reason == "Não achei o app “Photoshop Mágico”.")
        #expect(await jev.recordedRequests().isEmpty)
    }

    // MARK: a clause the local grammar closes costs no Jev call

    @Test func aSearchThatNamesTheSiteIsLocalAndMakesNoCall() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("pesquisa no YouTube lo-fi"), JevOnlyFixtures.resultsPage())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 1)
        guard case let .openURL(url) = steps[0].action else {
            Issue.record("expected open-url, got \(steps[0].action)")
            return
        }
        #expect(url.absoluteString.contains("youtube.com/results"))
        #expect(steps[0].origin == .fastPath)
        #expect(JevOnlyFixtures.controls(planned) == [.done])
        #expect(await jev.recordedRequests().isEmpty)
    }

    @Test func theLocalClauseIsNotFollowedByDoneWhenMoreClausesRemain() async throws {
        let planner = JevOnlyFixtures.planner(JevOnlyFixtures.jev(picks: nil))
        let planned = await round(
            planner, JevOnlyFixtures.transcript("pesquisa no YouTube lo-fi e clica no primeiro vídeo"), JevOnlyFixtures.resultsPage()
        )
        #expect(JevOnlyFixtures.steps(planned).count == 1)
        #expect(JevOnlyFixtures.controls(planned).isEmpty)
    }

    // MARK: a clause about the screen is one Jev call

    @Test func theFirstVideoIsOneCallAndOneClickByTheAppsOwnAction() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let planner = JevOnlyFixtures.planner(jev)
        let transcript = JevOnlyFixtures.transcript("clica no primeiro vídeo")
        // An ad over the list: the screen alone does not settle "o primeiro", so the Jev chooses.
        let planned = await round(planner, transcript, JevOnlyFixtures.resultsPage(adAbove: true))
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 1)
        guard case let .click(target, .left, 1) = steps[0].action, case let .element(id) = target else {
            Issue.record("expected a click on an element, got \(steps[0].action)")
            return
        }
        #expect(id.rawValue == "e10")
        #expect(steps[0].origin == .planner)
        #expect(steps[0].provenance?.referencedElementIDs == [id])
        #expect(steps[0].provenance?.snapshotGeneration == 7)
        #expect(JevOnlyFixtures.controls(planned) == [.done])

        let requests = await jev.recordedRequests()
        #expect(requests.count == 1)
        let request = requests[0]
        #expect(Set(request.questions.keys) == ["element", "exists", "shortcut"])
        #expect(Set(request.evidence.map(\.key)) == ["app", "requested_action", "elements"])
        if case let .choice(options, allowNone)? = request.questions["element"]?.kind {
            #expect(allowNone)
            #expect(options.count <= 40)
        } else {
            Issue.record("the element question must be a choice")
        }
    }

    @Test func theJevOnlyEverPicksAnOptionTheAppBuilt() async throws {
        let jev = FakeDecisionProvider(answers: [
            "element": .choice(key: "id_999", scores: ["id_999": 0.99]), "exists": .noul(0.99),
        ])
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("clica no primeiro vídeo"), JevOnlyFixtures.resultsPage(adAbove: true))
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("an invented key must end the turn with a reason")
            return
        }
        #expect(reason.contains("Não encontrei na tela"))
    }

    @Test func lowConfidenceNoneAndAFailedGuardAllStopWithAReason() async throws {
        let cases: [(String, FakeDecisionProvider)] = [
            ("confidence", JevOnlyFixtures.jev(picks: "Lofi Girl", confidence: 0.6)),
            ("none", JevOnlyFixtures.jev(picks: nil)),
            ("guard", JevOnlyFixtures.jev(picks: "Lofi Girl", exists: 0.2)),
        ]
        for (name, jev) in cases {
            let planner = JevOnlyFixtures.planner(jev)
            let planned = await round(planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage())
            #expect(JevOnlyFixtures.steps(planned).isEmpty, "\(name): nothing may run")
            guard case .cannot? = JevOnlyFixtures.controls(planned).first else {
                Issue.record("\(name): expected a reason")
                continue
            }
        }
    }

    @Test func textTheJevMustComposeIsNotWrittenByTheJev() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Pesquisar", compose: 0.93)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(
            planner, JevOnlyFixtures.transcript("escreve uma lista de compras"), JevOnlyFixtures.resultsPage()
        )
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected the compose reason")
            return
        }
        #expect(reason.contains("texto novo"))
        let request = try #require(await jev.recordedRequests().first)
        #expect(request.questions["compose"] != nil)
    }

    @Test func aLiteralWriteIsTypedWhenTheJevSaysItIsNotNewText() async throws {
        let jev = JevOnlyFixtures.jev(picks: "textField \"Pesquisar\"", compose: 0.03)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("escreve olá mundo"), JevOnlyFixtures.resultsPage())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 1)
        guard case let .typeText(text, _) = steps[0].action else {
            Issue.record("expected typing, got \(steps[0].action)")
            return
        }
        #expect(text == "olá mundo")
        #expect(await jev.recordedRequests().count == 1, "the compose check rides the same call")
    }

    @Test func theComposeQuestionIsOnlyAskedForVerbsThatMayMeanIt() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let planner = JevOnlyFixtures.planner(jev)
        _ = await round(planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage())
        let request = try #require(await jev.recordedRequests().first)
        #expect(request.questions["compose"] == nil)
    }

    // MARK: shortcuts and scrolls from the fixed menu

    @Test func aStepNoElementAnswersCanBeAShortcutFromTheFixedMenu() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil, exists: 0.03, shortcut: "close the current tab")
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("some com essa aba"), JevOnlyFixtures.resultsPage())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 1)
        guard case let .press(combo) = steps[0].action else {
            Issue.record("expected a key press, got \(steps.map(\.action))")
            return
        }
        #expect(combo.key == "w")
        #expect(combo.modifiers == [.command])
        #expect(steps[0].origin == .planner, "the gate sees it as a planner step")
        #expect(JevOnlyFixtures.controls(planned) == [.done])
        let request = try #require(await jev.recordedRequests().first)
        #expect(Set(request.questions.keys) == ["element", "exists", "shortcut"], "same grouped call")
    }

    @Test func aScrollFromTheMenuKeepsTheDistanceOfTheLocalGrammar() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil, exists: 0.03, shortcut: "scroll down a little")
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("desce um pouquinho mais"), JevOnlyFixtures.resultsPage())
        guard case let .scroll(.focused, dx, dy)? = JevOnlyFixtures.steps(planned).first?.action else {
            Issue.record("expected a scroll, got \(planned)")
            return
        }
        #expect(dx == 0 && dy == -400)
    }

    @Test func anElementThatDoesTheStepWinsOverAShortcutThatAlsoDoesIt() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl", shortcut: "reload the page")
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage())
        guard case .click? = JevOnlyFixtures.steps(planned).first?.action else {
            Issue.record("the element must win, got \(planned)")
            return
        }
    }

    @Test func aShortcutBelowItsHigherConfidenceBarIsNotUsed() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil, exists: 0.03, shortcut: "close the current tab", shortcutConfidence: 0.88)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("some com essa aba"), JevOnlyFixtures.resultsPage())
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case .cannot? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected a reason")
            return
        }
    }

    @Test func typingStepsNeverCarryTheShortcutMenu() async throws {
        let jev = JevOnlyFixtures.jev(picks: "textField \"Pesquisar\"", shortcut: "close the current tab")
        let planner = JevOnlyFixtures.planner(jev)
        _ = await round(planner, JevOnlyFixtures.transcript("digita Clair de Lune"), JevOnlyFixtures.resultsPage())
        let request = try #require(await jev.recordedRequests().first)
        #expect(request.questions["shortcut"] == nil, "dictated text goes into a field, never to a shortcut")
    }

    @Test func theMenuHoldsOnlyNavigationAndViewShortcuts() {
        let labels = JevOnlyShortcuts.menu.map(\.label)
        #expect(labels.count == 14)
        #expect(Set(JevOnlyShortcuts.menu.map(\.key)).count == 14, "keys are unique")
        // Editing shortcuts (copy, paste, save, undo) stay with the local grammar.
        for action in JevOnlyShortcuts.menu.map(\.action) {
            if case let .press(combo) = action {
                #expect(!["c", "v", "x", "s", "z", "a"].contains(combo.key))
            }
        }
    }

    // MARK: typing the person's own words

    @Test func dictatedTextIsTypedIntoTheFieldTheJevPicksAndNeverGeneratedByIt() async throws {
        let jev = JevOnlyFixtures.jev(picks: "textField \"Pesquisar\"")
        let planner = JevOnlyFixtures.planner(jev)
        // The results page has no focused text input, so the local `type` cannot close the clause.
        let planned = await round(planner, JevOnlyFixtures.transcript("digita Clair de Lune"), JevOnlyFixtures.resultsPage())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 1)
        guard case let .typeText(text, target?) = steps[0].action, case .element = target else {
            Issue.record("expected typing into a field, got \(steps[0].action)")
            return
        }
        #expect(text == "Clair de Lune")
        let request = try #require(await jev.recordedRequests().first)
        // Only fields were offered for this step.
        if case let .choice(options, _)? = request.questions["element"]?.kind {
            #expect(options.allSatisfy { $0.label.hasPrefix("type ") })
        }
    }

    @Test func aSearchWithoutASiteTypesTheQueryAndPressesReturn() async throws {
        let jev = JevOnlyFixtures.jev(picks: "textField \"Pesquisar\"")
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("busca Clair de Lune aqui"), JevOnlyFixtures.resultsPage())
        let steps = JevOnlyFixtures.steps(planned)
        #expect(steps.count == 2)
        guard case let .typeText(text, _) = steps[0].action, case let .press(combo) = steps[1].action else {
            Issue.record("expected type then press, got \(steps.map(\.action))")
            return
        }
        #expect(text == "Clair de Lune aqui")
        #expect(combo.key == "return")
    }

    // MARK: rounds, retries and limits

    @Test func aTurnWalksItsClausesOneRoundAtATime() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let planner = JevOnlyFixtures.planner(jev)
        let transcript = JevOnlyFixtures.transcript("pesquisa no YouTube lo-fi e clica no primeiro vídeo")
        let first = await round(planner, transcript, JevOnlyFixtures.resultsPage())
        #expect(JevOnlyFixtures.steps(first).count == 1)
        #expect(JevOnlyFixtures.controls(first).isEmpty)
        let second = await round(planner, transcript, JevOnlyFixtures.resultsPage(adAbove: true), starts: false)
        #expect(JevOnlyFixtures.steps(second).count == 1)
        #expect(JevOnlyFixtures.controls(second) == [.done])
        #expect(await jev.recordedRequests().count == 1)
    }

    @Test func aFailedStepIsTriedAgainOnceThenEndsWithAReason() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let planner = JevOnlyFixtures.planner(jev)
        let transcript = JevOnlyFixtures.transcript("clica no primeiro vídeo e depois clica em Entrar")
        _ = await round(planner, transcript, JevOnlyFixtures.resultsPage())
        let retry = await round(planner, transcript, JevOnlyFixtures.resultsPage(), replan: "click failed", starts: false)
        #expect(JevOnlyFixtures.steps(retry).count == 1, "the same clause is tried once more")
        let giveUp = await round(planner, transcript, JevOnlyFixtures.resultsPage(), replan: "click failed", starts: false)
        #expect(JevOnlyFixtures.steps(giveUp).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(giveUp).first else {
            Issue.record("expected a reason after the retry")
            return
        }
        #expect(reason.contains("depois de tentar de novo"))
    }

    @Test func aTurnCannotSpendMoreThanItsCallBudget() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let planner = JevOnlyFixtures.planner(jev)
        // Not an exact label, so the local grammar cannot close these: each one needs the Jev.
        let clauses = Array(repeating: "clica no vídeo da Lofi Girl", count: 12).joined(separator: ", ")
        let transcript = JevOnlyFixtures.transcript(clauses)
        var rounds = 0
        var last: [PlannedStep] = []
        while rounds < 12 {
            last = await round(planner, transcript, JevOnlyFixtures.resultsPage(), starts: rounds == 0)
            rounds += 1
            if JevOnlyFixtures.steps(last).isEmpty { break }
        }
        #expect(await jev.recordedRequests().count == 8)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(last).first else {
            Issue.record("expected the limit reason")
            return
        }
        #expect(reason.contains("limite"))
    }

    @Test func anUnavailableJevEndsTheTurnWithTheDecisionReason() async throws {
        let broken = FakeDecisionProvider(rules: [], failure: .timeout)
        let planner = JevOnlyFixtures.planner(broken)
        let planned = await round(planner, JevOnlyFixtures.transcript("clica no primeiro vídeo"), JevOnlyFixtures.resultsPage(adAbove: true))
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected the timeout reason")
            return
        }
        #expect(reason.contains("demorou demais"))
    }

    // MARK: a page that is still loading

    @Test func nothingFittingOnTheFirstLookOfATurnIsFinalBecauseNothingChangedTheScreen() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage())
        #expect(JevOnlyFixtures.steps(planned).isEmpty, "no wait: the person's own screen is what it is")
        guard case .cannot? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected a reason")
            return
        }
    }

    @Test func afterAStepOfTheTurnNothingFittingWaitsThenLooksAgainWithTheSameClause() async throws {
        // The Jev finds nothing on the page that is still loading, then finds the video on the next look.
        let answers = AnswerQueue([nil, "Lofi Girl"])
        let jev = FakeDecisionProvider(rules: [{ request in
            let needle = answers.next()
            var out: [String: DecisionAnswer] = [:]
            if case let .choice(options, _)? = request.questions["element"]?.kind {
                let key = needle.flatMap { needle in options.first(where: { $0.label.contains(needle) })?.key }
                out["element"] = .choice(key: key ?? "none", scores: [key ?? "none": 0.97])
            }
            out["exists"] = .noul(needle == nil ? 0.05 : 0.99)
            return DecisionResponse(answers: out, usage: DecisionUsage(model: "fake-jev", inputTokens: 1, latency: .zero, estimatedCostUSD: 0))
        }])
        let planner = JevOnlyFixtures.planner(jev)
        let transcript = JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl")
        let first = await round(planner, transcript, JevOnlyFixtures.resultsPage(), starts: false, done: ["open-url youtube"])
        let waiting = JevOnlyFixtures.steps(first)
        #expect(waiting.count == 1)
        guard case let .wait(milliseconds) = waiting[0].action else {
            Issue.record("expected a wait, got \(waiting.map(\.action))")
            return
        }
        #expect(milliseconds == 400)
        #expect(JevOnlyFixtures.controls(first).isEmpty, "the turn is not over")

        let second = await round(planner, transcript, JevOnlyFixtures.resultsPage(), starts: false, done: ["open-url youtube", "wait"])
        guard case .click? = JevOnlyFixtures.steps(second).first?.action else {
            Issue.record("expected the click on the second look, got \(second)")
            return
        }
        #expect(JevOnlyFixtures.controls(second) == [.done])
        #expect(await jev.recordedRequests().count == 2)
    }

    @Test func theLooksAreBoundedAndThenTheTurnEndsWithAReason() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil)
        let planner = JevOnlyFixtures.planner(jev)
        let transcript = JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl")
        var waits = 0
        var last: [PlannedStep] = []
        for _ in 0..<6 {
            last = await round(planner, transcript, JevOnlyFixtures.resultsPage(), starts: false, done: ["open-url youtube"])
            if case .wait? = JevOnlyFixtures.steps(last).first?.action { waits += 1 } else { break }
        }
        #expect(waits == 2)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(last).first else {
            Issue.record("expected the reason after the looks")
            return
        }
        #expect(reason.contains("Não encontrei na tela"))
        #expect(await jev.recordedRequests().count == 3)
    }

    @Test func aComposeRequestIsNeverWaitedFor() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil, compose: 0.95)
        let planner = JevOnlyFixtures.planner(jev)
        let planned = await round(
            planner, JevOnlyFixtures.transcript("escreve uma lista de compras"), JevOnlyFixtures.resultsPage(),
            starts: false, done: ["open Notas"]
        )
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        guard case let .cannot(reason)? = JevOnlyFixtures.controls(planned).first else {
            Issue.record("expected the compose reason")
            return
        }
        #expect(reason.contains("texto novo"))
    }

    @Test func anEmptyTreeRightAfterAStepAlsoWaitsBeforeGivingUp() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let planner = JevOnlyFixtures.planner(jev)
        let empty = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [], capturedAt: Date())
        let planned = await round(
            planner, JevOnlyFixtures.transcript("clica no primeiro vídeo"), empty, starts: false, done: ["open-url youtube"]
        )
        guard case .wait? = JevOnlyFixtures.steps(planned).first?.action else {
            Issue.record("expected a wait, got \(planned)")
            return
        }
        #expect(await jev.recordedRequests().isEmpty, "no options, no call")
    }

    // MARK: actor reentrancy

    @Test func aNewRequestDuringASlowJevCallIsNotOverwrittenWhenTheOldCallReturns() async throws {
        // The first request waits 200 ms on the Jev. While it waits, a second request starts and finishes its
        // first (local) clause. When the first call returns it must not put its stale state over the second's.
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl", latency: .milliseconds(200))
        let planner = JevOnlyFixtures.planner(jev)
        let slow = JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl e clica em Menu")
        let second = JevOnlyFixtures.transcript("pesquisa no YouTube lo-fi e clica em Menu")
        let page = JevOnlyFixtures.resultsPage()
        let pending = Task { await self.round(planner, slow, page) }
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await jev.recordedRequests().count == 1 }, "the first is waiting on the Jev")
        let firstOfSecond = await round(planner, second, page)
        #expect(JevOnlyFixtures.steps(firstOfSecond).count == 1, "the search is local")
        _ = await pending.value
        // The second request goes on with ITS next clause, not back to its first.
        let next = await round(planner, second, page, starts: false)
        guard case let .click(target, _, _)? = JevOnlyFixtures.steps(next).first?.action, case let .element(id) = target else {
            Issue.record("expected the click on Menu, got \(next)")
            return
        }
        #expect(id.rawValue == "e91")
        #expect(JevOnlyFixtures.controls(next) == [.done])
    }

    @Test func aScreenWithNothingToChooseEndsWithoutCallingTheJev() async throws {
        let jev = JevOnlyFixtures.jev(picks: nil)
        let planner = JevOnlyFixtures.planner(jev)
        let empty = AccessibilitySnapshot(app: JevOnlyFixtures.browser, elements: [], capturedAt: Date())
        let planned = await round(planner, JevOnlyFixtures.transcript("clica no primeiro vídeo"), empty)
        #expect(JevOnlyFixtures.steps(planned).isEmpty)
        #expect(await jev.recordedRequests().isEmpty)
    }

    @Test func whatWasAlreadyDoneTravelsWithTheCall() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let planner = JevOnlyFixtures.planner(jev)
        _ = await round(
            planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage(),
            done: ["open \"Ardia\"", "open-url https://www.youtube.com/results", "one", "two"]
        )
        let request = try #require(await jev.recordedRequests().first)
        let done = request.evidence.first { $0.key == "already_done" }
        guard case let .text(text)? = done?.value else {
            Issue.record("expected already_done evidence")
            return
        }
        #expect(text.split(separator: "\n").count == 3, "only the last three lines go")
    }

    @Test func metricsNeverCarryTheRequestOrTheScreen() async throws {
        let collected = MetricsBox()
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl", latency: .milliseconds(5))
        let planner = JevOnlyPlanner(
            decision: jev, fastPath: FastPathEngine(),
            onMetrics: { collected.append($0) }
        )
        _ = await round(planner, JevOnlyFixtures.transcript("clica no vídeo da Lofi Girl"), JevOnlyFixtures.resultsPage())
        let metrics = try #require(collected.all.first)
        #expect(metrics.kind == .jev)
        #expect(metrics.optionCount > 0)
        #expect(metrics.decisionDuration != nil)
        #expect(metrics.totalDuration >= metrics.decisionDuration!)
        let text = "\(metrics)"
        #expect(!text.contains("Lofi Girl"))
    }
}

final class MetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [JevOnlyStepMetrics] = []
    func append(_ metrics: JevOnlyStepMetrics) { lock.lock(); storage.append(metrics); lock.unlock() }
    var all: [JevOnlyStepMetrics] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Answers handed out one by one, for a scripted Jev that changes its mind as the page loads.
final class AnswerQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String?]
    init(_ items: [String?]) { self.items = items }
    func next() -> String? {
        lock.lock(); defer { lock.unlock() }
        return items.isEmpty ? nil : items.removeFirst()
    }
}
