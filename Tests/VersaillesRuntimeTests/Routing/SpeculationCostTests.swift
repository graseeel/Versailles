import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Orchestrator, round 2 (20/12/2026): every held partial could become a paid planner call. A draft now
// starts only after the partial stayed the same for about 300 ms, at most 2 per turn, the previous one cancelled
// first, and the log says when one starts, is reused or is thrown away, with counts and reasons only.
@Suite("Cost of planner speculation", .serialized)
struct SpeculationCostTests {
    private static let request = "Versailles, organiza os próximos compromissos"
    private let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!

    private func partial(_ text: String) -> Transcript { RoutingFixtures.transcript(text, final: false) }
    private func context(_ snapshot: AccessibilitySnapshot? = nil) -> RoutingContext {
        RoutingContext(snapshot: snapshot ?? self.snapshot, snapshotGeneration: 7)
    }

    private func router(_ generator: any GeneratorProvider, events: SpeculationEvents? = nil) -> TurnRouterEngine {
        let apps = [InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app")]
        var router = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: apps)),
            generator: generator, plannerSpeculationEnabled: true)
        if let events { router.onSpeculation = { events.append($0) } }
        return router
    }

    /// A request the planner cannot draft from this screen: its first step opens an app.
    private let compound = RoutingFixtures.transcript("Abre o Ardia e pesquisa no YouTube lo-fi", final: false)

    @Test func aDraftStartsOnlyOnceThePartialStayedTheSameForAbout300Milliseconds() async throws {
        #expect(SpeculativePlannerCoordinator.debounce == .milliseconds(300))
        let generator = CountingGenerator()
        let clock = ManualSpeculationClock()
        var router = router(generator)
        router.speculationClock = clock.speculationClock
        _ = await router.speculate(transcript: partial(Self.request), context: context())

        // The wait asked for is the debounce, and until it ends nothing is sent.
        #expect(await SignalWait.poll { clock.sleepingCount == 1 })
        #expect(clock.lastRequestedDuration == SpeculativePlannerCoordinator.debounce)
        #expect(generator.starts == 0, "nothing is paid for before the words held still for the debounce")
        clock.fire()
        #expect(await generator.waitForStarts(1))
    }

    @Test func wordsThatKeepChangingNeverPayForADraft() async throws {
        let generator = CountingGenerator()
        // The debounce clock moves only when the test fires it: nothing here depends on how fast the machine is.
        let clock = ManualSpeculationClock()
        var router = router(generator)
        router.speculationClock = clock.speculationClock
        let words = ["agenda", "reunião", "semana", "projeto", "cliente", "relatório", "equipe", "prazo"]
        for count in 1...words.count {
            let text = Self.request + " " + words.prefix(count).joined(separator: " ")
            _ = await router.speculate(transcript: partial(text), context: context())
            // Each new partial re-arms the wait and cancels the previous one: only the latest is ever pending.
            #expect(await SignalWait.poll { clock.armedCount == count && clock.sleepingCount == 1 })
            #expect(clock.lastRequestedDuration == SpeculativePlannerCoordinator.debounce)
            #expect(generator.starts == 0, "a partial that keeps changing never stays still for the debounce")
        }

        // The person stops talking: the debounce ends for the last words only, and one draft starts.
        clock.fire()
        #expect(await generator.waitForStarts(1))
        #expect(clock.sleepingCount == 0, "the earlier waits were cancelled, none is left to start another draft")
        #expect(generator.starts == 1)
    }

    @Test func atMostTwoDraftsPerTurnEvenWhenTheRequestStopsBeingDraftableInBetween() async throws {
        #expect(SpeculativePlannerCoordinator.maximumDraftsPerUtterance == 2)
        let generator = CountingGenerator()
        let clock = ManualSpeculationClock()
        var router = router(generator)
        router.speculationClock = clock.speculationClock
        for (index, word) in ["agenda", "reunião", "semana", "projeto"].enumerated() {
            _ = await router.speculate(transcript: partial(Self.request + " " + word), context: context())
            // Past the maximum no wait is even armed.
            if index < SpeculativePlannerCoordinator.maximumDraftsPerUtterance {
                #expect(await SignalWait.poll { clock.sleepingCount == 1 })
                clock.fire()
                #expect(await generator.waitForStarts(index + 1))
            }
            // Not draftable for a moment: the draft goes, but the turn's count stays.
            _ = await router.speculate(transcript: compound, context: RoutingContext(snapshot: snapshot, sessionOpen: true, snapshotGeneration: 7))
        }
        #expect(clock.armedCount == 2)
        #expect(generator.starts == 2)

        // The final routing ends the turn; the next request may draft again.
        _ = try await router.route(transcript: RoutingFixtures.transcript(Self.request + " fim"), context: context(), preparedRoute: nil)
        let startsBefore = generator.starts
        _ = await router.speculate(transcript: partial("Versailles, resume o e-mail aberto"), context: context())
        #expect(await SignalWait.poll { clock.sleepingCount == 1 })
        clock.fire()
        #expect(await generator.waitForStarts(startsBefore + 1))
    }

    @Test func theLogSaysStartedThenReusedWhenTheFinalIsTheSame() async throws {
        let events = SpeculationEvents()
        let generator = FakeGeneratorProvider(events: [
            .textDelta("press cmd+n\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ], latency: .milliseconds(15))
        let router = router(generator, events: events)
        let prepared = try #require(await router.speculate(transcript: partial(Self.request), context: context()))
        #expect(await events.waitFor { $0.contains(.started(draft: 1, characters: TextNormalizer.normalize(Self.request).count)) })

        let route = try await router.route(transcript: RoutingFixtures.transcript(Self.request), context: context(), preparedRoute: prepared)
        guard case .planner = route else {
            Issue.record("expected the planner route")
            return
        }
        #expect(events.all == [.started(draft: 1, characters: TextNormalizer.normalize(Self.request).count), .reused])
        #expect(events.all.map(\.logLine) == ["speculation started draft=1 chars=\(TextNormalizer.normalize(Self.request).count)", "speculation reused"])
    }

    @Test func theLogSaysWhyADraftWasThrownAway() async throws {
        // The words changed.
        do {
            let events = SpeculationEvents()
            let router = router(CountingGenerator(), events: events)
            _ = await router.speculate(transcript: partial(Self.request), context: context())
            #expect(await events.waitFor { $0.count == 1 })
            _ = await router.speculate(transcript: partial(Self.request + " por data"), context: context())
            #expect(await events.waitFor { $0.count == 3 })
            #expect(events.all.dropFirst().first == .discarded(.changed))
            #expect(events.all.last == .started(draft: 2, characters: TextNormalizer.normalize(Self.request + " por data").count))
        }
        // The final said something else.
        do {
            let events = SpeculationEvents()
            let router = router(CountingGenerator(), events: events)
            let prepared = await router.speculate(transcript: partial(Self.request), context: context())
            #expect(await events.waitFor { $0.count == 1 })
            _ = try? await router.route(transcript: RoutingFixtures.transcript("Versailles, organiza a semana que vem"),
                                        context: context(), preparedRoute: prepared)
            #expect(events.all.last == .discarded(.final))
        }
        // The screen changed under the same words.
        do {
            let events = SpeculationEvents()
            let router = router(CountingGenerator(), events: events)
            let prepared = await router.speculate(transcript: partial(Self.request), context: context())
            #expect(await events.waitFor { $0.count == 1 })
            let changed = RoutingFixtures.snapshot(named: "mail-compose-en")!
            _ = try? await router.route(transcript: RoutingFixtures.transcript(Self.request),
                                        context: context(changed), preparedRoute: prepared)
            #expect(events.all.last == .discarded(.screen))
        }
        // The request stopped being one to draft.
        do {
            let events = SpeculationEvents()
            let router = router(CountingGenerator(), events: events)
            _ = await router.speculate(transcript: partial(Self.request), context: context())
            #expect(await events.waitFor { $0.count == 1 })
            _ = await router.speculate(transcript: compound, context: RoutingContext(snapshot: snapshot, sessionOpen: true, snapshotGeneration: 7))
            #expect(events.all.last == .discarded(.route))
        }
    }

    @Test func theLogNeverCarriesTheWords() {
        let lines = [
            PlannerSpeculationEvent.started(draft: 1, characters: 42), .reused,
            .discarded(.changed), .discarded(.final), .discarded(.screen), .discarded(.route),
        ].map(\.logLine)
        #expect(lines == [
            "speculation started draft=1 chars=42", "speculation reused",
            "speculation discarded reason=changed", "speculation discarded reason=final",
            "speculation discarded reason=screen", "speculation discarded reason=route",
        ])
    }
}

/// Counts model calls; its stream never ends on its own, like a slow model, until it is cancelled.
private final class CountingGenerator: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "counting-generator")
    let kind = ProviderKind.generator
    let displayName = "Counting"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    private let lock = NSLock()
    private var startCount = 0

    var starts: Int { lock.withLock { startCount } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        lock.withLock { startCount += 1 }
        return AsyncThrowingStream { _ in }
    }

    func waitForStarts(_ count: Int) async -> Bool {
        await SignalWait.poll { starts >= count }
    }
}

final class SpeculationEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [PlannerSpeculationEvent] = []

    var all: [PlannerSpeculationEvent] { lock.withLock { events } }

    func append(_ event: PlannerSpeculationEvent) { lock.withLock { events.append(event) } }

    func waitFor(_ condition: ([PlannerSpeculationEvent]) -> Bool) async -> Bool {
        await SignalWait.poll { condition(all) }
    }
}
