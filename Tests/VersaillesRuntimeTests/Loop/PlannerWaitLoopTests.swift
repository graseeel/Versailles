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

    @Test("An answer made only of prose, twice, ends with what could not be read, not a generic sentence")
    func proseAnswerNamesTheFormat() async {
        let prose = "Claro! Vou ajudar.\nPrimeiro abro o YouTube.\nDepois procuro a música.\nPor fim, dou play.\n"
        let model = ScriptedTextModel(rounds: [[.text(prose)]])
        let harness = LoopTestHarness(router: Self.router(Self.engine(model)))

        await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(await errorMessages(harness) == [PlannerRoundPolicy.unreadableAfterStepsMessage()])
        #expect(model.requestCount == 2)
        await harness.coordinator.stop()
    }

    /// Between two visible actions the loop only works: it observes again, builds the prompt, parses, gates and
    /// hands the step over. It waits for nothing. The model answers at once here and the clocks never move, so a
    /// wait on one of them keeps the turn from ending; a wait written straight on the real clock is found in the
    /// sources. No limit on the time the work takes: that depends on the machine. (The model's own time comes on
    /// top: 1.9 s for muse-ember-1.1 through QuebraGalho with reasoning "low", measured 20/12/2026.)
    @Test("The loop adds no wait between the opening and the model's first action", .timeLimit(.minutes(5)))
    func loopOverheadBetweenActionsIsSmall() async throws {
        let model = ScriptedTextModel(rounds: [
            [.text("open-url https://www.youtube.com/results?search_query=Clair+de+Lune+Debussy\n")],
            [.text("done\n")],
        ])
        let modelClock = ManualWaitClock()
        let harness = LoopTestHarness(router: Self.router(Self.engine(model, clock: modelClock.waitClock)))

        let turn = Task { await harness.coordinator.runTurn(transcript: Self.typed(Self.ardiaRequest)) }
        let ended = await waitUntil {
            let actions = await harness.executor.executedSteps.count
            let state = await harness.coordinator.state
            return actions == 3 && state == .idle
        }
        #expect(ended, "waiting: \(harness.time.sleeperCount) on the loop's clock, \(modelClock.sleeperCount) on the model's")
        await harness.coordinator.stop()
        if ended { await turn.value } else { turn.cancel() }

        #expect(await errorMessages(harness).isEmpty)
        #expect(try Self.waitsOnTheRealClock() == [
            // Bounds how long the whole page is read; a reading that is done does not wait for it.
            "SessionCoordinator.swift: try? await Task.sleep(for: limit)",
            // Listens for sound while a question waits for its answer: beside the loop, never between two actions.
            "SpokenApproval.swift: while !Task.isCancelled, await self?.read() != nil { try? await Task.sleep(for: Self.interval) }",
            // The real clock behind the model's waits, plain and on time, which the test above replaces.
            "TextModelWait.swift: sleep: { try await Task.sleep(until: $0, clock: .continuous) },",
            "TextModelWait.swift: sleepOnTime: { try await Task.sleep(until: $0, tolerance: .milliseconds(2), clock: .continuous) }",
        ], "a new wait in the loop must go through a clock a test can hold")
    }

    /// Lines of the loop and the routing that sleep on the real clock.
    private static func waitsOnTheRealClock() throws -> [String] {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        var found: [String] = []
        for folder in ["Loop", "Routing"] {
            let directory = root.appendingPathComponent("Sources/VersaillesRuntime/\(folder)")
            for name in try FileManager.default.subpathsOfDirectory(atPath: directory.path) where name.hasSuffix(".swift") {
                let source = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
                for line in source.split(whereSeparator: \.isNewline) {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    let sleeps = ["Task.sleep", "Thread.sleep", "usleep(", "asyncAfter"].contains { code.contains($0) }
                    if sleeps, !code.hasPrefix("//") { found.append("\(name): \(code)") }
                }
            }
        }
        return found.sorted()
    }
}
