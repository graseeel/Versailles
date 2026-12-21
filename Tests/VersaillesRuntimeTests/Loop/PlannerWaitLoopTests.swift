import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A multi-step request never stays on "thinking" without end. The real router (FastPath, compound
/// split, planner prompt and parser) runs against a scripted text model; only the screen and the executor
/// are fakes.
@Suite("PlannerWait in the loop", .serialized)
struct PlannerWaitLoopTests {
    private static let limit: Duration = .milliseconds(300)

    /// `limit` is short only for the test that hangs, on its own clock. The others get an answer, which on the real
    /// clock must never be late, however loaded the machine is.
    private static func engine(_ model: ScriptedTextModel, clock: TextModelWaitClock = .continuous,
                               limit: Duration = .seconds(60)) -> TurnRouterEngine {
        var engine = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: [
                InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
                InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
            ])),
            generator: model
        )
        engine.textModelWait = TextModelWaitLimits(firstText: limit, betweenText: limit, firstTextBeforeNewTry: limit)
        engine.textModelWaitClock = clock
        return engine
    }

    private static func router(_ engine: TurnRouterEngine) -> FakeTurnRouter {
        FakeTurnRouter(
            routeHandler: { transcript, context in try await engine.route(transcript: transcript, context: context) },
            continueHandler: { transcript, context in
                try await engine.continuePlanner(transcript: transcript, context: context)
            }
        )
    }

    private static func typed(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
    }

    private static let ardiaRequest = "abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy"
    /// What runs before the model: the opening and the YouTube search page.
    private static let ardiaLocalSteps: [Action] = [
        .openApplication(name: "Ardia"),
        .openURL(URL(string: "https://www.youtube.com/results?search_query=Clair%20de%20Lune%20do%20Debussy")!),
    ]

    private func errorMessages(_ harness: LoopTestHarness) async -> [String] {
        await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
    }

    @Test("Log 18:41 t=213799: the app opens, the model stays silent twice, the pill says it did not answer in time")
    func silentModelAfterTheOpeningEndsWithTheReason() async {
        // The limit runs on a clock the test moves: the turn ends when time reaches it, not when a loaded
        // machine happens to. Time moves only while the watchdog and the model are both asleep.
        // The opening ran, but nothing of the model's answer did, so the round gets its one new try (the
        // opening is in the history it is asked with, and is not done again). Silent again: the plain sentence.
        let clock = ManualWaitClock()
        let model = ScriptedTextModel(rounds: [[.hang]], sleep: { try await clock.sleep(for: $0) })
        let harness = LoopTestHarness(router: Self.router(Self.engine(model, clock: clock.waitClock, limit: Self.limit)))

        await clock.run(isQuiet: { true }) {
            await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest))
            #expect(await waitUntil { await harness.coordinator.state == .error })
        }

        // Each call past the limit by at most one recheck of the watchdog.
        #expect(clock.elapsed >= Self.limit * 2 && clock.elapsed <= (Self.limit + TextModelWait.recheck) * 2)
        #expect(await harness.executor.executedSteps.map(\.action) == Self.ardiaLocalSteps)
        #expect(model.requestCount == 2)
        #expect(await errorMessages(harness) == [TextModelRetry.lateAgainMessage()])
        #expect(await waitUntil { model.cancelledRequests == 2 })
        await harness.coordinator.stop()
    }

    @Test("Log 18:41 t=213836: the service fails, the pill says the text model is down")
    func serviceErrorNamesTheTextModel() async {
        let model = ScriptedTextModel(rounds: [[
            .wait(.milliseconds(50)), .fail(.http(status: 503, bodyPreview: "all combo targets unavailable")),
        ]])
        let harness = LoopTestHarness(router: Self.router(Self.engine(model)))

        await harness.coordinator.runTurn(transcript: Self.typed("organiza minhas fotos de ontem"))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        let expected = SpokenMessages.textModelFailure(VersaillesError.http(status: 503, bodyPreview: ""))
        #expect(expected != nil)
        #expect(await errorMessages(harness) == [expected].compactMap { $0 })
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("An error inside the stream (status 200, then upstream_error) also names the text model")
    func midStreamUpstreamErrorNamesTheTextModel() async {
        let model = ScriptedTextModel(rounds: [[.fail(.providerUnavailable("upstream error"))]])
        let harness = LoopTestHarness(router: Self.router(Self.engine(model)))

        await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        #expect(await errorMessages(harness) == [SpokenMessages.textModelFailure(VersaillesError.providerUnavailable(""))].compactMap { $0 })
        #expect(await harness.executor.executedSteps.map(\.action) == Self.ardiaLocalSteps)
        await harness.coordinator.stop()
    }

    @Test("An answer made only of prose ends with the format reason, not a generic sentence")
    func proseAnswerNamesTheFormat() async {
        let prose = "Claro! Vou ajudar.\nPrimeiro abro o YouTube.\nDepois procuro a música.\nPor fim, dou play.\n"
        let model = ScriptedTextModel(rounds: [[.text(prose)]])
        let harness = LoopTestHarness(router: Self.router(Self.engine(model)))

        await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        #expect(await errorMessages(harness) == [SpokenMessages.textModelFailure(VersaillesError.invalidInput(""))].compactMap { $0 })
        await harness.coordinator.stop()
    }

    /// The loop's own share of the gap between two visible actions, with a model that answers at once:
    /// observe again, build the prompt, parse, gate and hand the step over. The model's own time (1.9 s for
    /// muse-ember-1.1 through QuebraGalho with reasoning "low", measured 20/12/2026) comes on top.
    @Test("The loop adds little between the opening and the model's first action")
    func loopOverheadBetweenActionsIsSmall() async throws {
        let model = ScriptedTextModel(rounds: [
            [.text("open-url https://www.youtube.com/results?search_query=Clair+de+Lune+Debussy\n")],
            [.text("done\n")],
        ])
        let times = TimeLog()
        let executor = FakeStepExecutor(customHandler: { step in
            times.started(step.action)
            defer { times.finished(step.action) }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        let harness = LoopTestHarness(router: Self.router(Self.engine(model)), executor: executor)

        await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        let actions = await harness.executor.executedSteps.map(\.action)
        #expect(actions.count == 3)
        let gap = try #require(times.gapBeforeModelStep())
        #expect(gap < .milliseconds(250), "loop overhead between actions: \(gap)")
        #expect(await errorMessages(harness).isEmpty)
        await harness.coordinator.stop()
    }
}

/// When each fake action started and finished.
final class TimeLog: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: [ContinuousClock.Instant] = []
    private var ends: [ContinuousClock.Instant] = []

    func started(_ action: Action) { lock.withLock { starts.append(.now) } }
    func finished(_ action: Action) { lock.withLock { ends.append(.now) } }

    /// From the end of the last local step (the YouTube search page, direct writing) to the model's first action.
    func gapBeforeModelStep() -> Duration? {
        lock.withLock {
            guard ends.count >= 2, starts.count >= 3 else { return nil }
            return ends[1].duration(to: starts[2])
        }
    }

    /// From the end of the first action to the start of the second.
    func gapBetweenFirstTwo() -> Duration? {
        lock.withLock {
            guard ends.count >= 1, starts.count >= 2 else { return nil }
            return ends[0].duration(to: starts[1])
        }
    }
}
