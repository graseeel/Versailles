import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Every held partial could become a paid planner call. A draft starts only where the recognizer marks a pause, at most
// twice per speech, the previous one cancelled first, and the log says when one starts, is reused or is thrown away,
// with counts and reasons only.
@Suite("Cost of planner speculation", .serialized)
struct SpeculationCostTests {
    private static let request = "Versailles, organiza os próximos compromissos"
    private let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!

    private func partial(_ text: String) -> Transcript { RoutingFixtures.transcript(text, final: false).paused }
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
    private let compound = RoutingFixtures.transcript("Abre o Ardia e pesquisa no YouTube lo-fi", final: false).paused

    /// Nobody marks a pause: however long the words hold still, nothing is paid for.
    @Test func wordsWithoutAPauseNeverPayForADraft() async throws {
        let events = SpeculationEvents()
        let generator = CountingGenerator()
        let router = router(generator, events: events)
        for text in ["Versailles, organiza", Self.request, Self.request, Self.request + " por data"] {
            let prepared = await router.speculate(transcript: RoutingFixtures.transcript(text, final: false), context: context())
            #expect(prepared != nil, "the request itself is still prepared")
            try await Task.sleep(for: .milliseconds(120))
        }
        #expect(generator.starts == 0)
        _ = try await router.route(transcript: RoutingFixtures.transcript(Self.request + " por data"), context: context(), preparedRoute: nil)
        #expect(events.all == [.skipped(.noPause)])
        #expect(generator.starts == 1, "the final's own call")
    }

    @Test func wordsThatGoOnAfterThePauseEndTheDraft() async throws {
        let events = SpeculationEvents()
        let generator = CountingGenerator()
        let router = router(generator, events: events)
        _ = await router.speculate(transcript: partial(Self.request), context: context())
        #expect(await generator.waitForStarts(1))
        // The same words, unmarked: the recognizer repeats itself.
        _ = await router.speculate(transcript: RoutingFixtures.transcript(Self.request, final: false), context: context())
        #expect(events.all.count == 1)
        _ = await router.speculate(transcript: RoutingFixtures.transcript(Self.request + " por data", final: false), context: context())
        #expect(events.all.last == .discarded(.changed))
        #expect(generator.starts == 1)
    }

    /// `speech`: the clauses said and run while the key is held are one speech, and share its two drafts. Without it,
    /// each final ends one.
    @Test(arguments: [true, false])
    func atMostTwoDraftsPerSpeechWhateverRunsInBetween(oneSpeech: Bool) async throws {
        #expect(SpeculativePlannerCoordinator.maximumDraftsPerSpeech == 2)
        let events = SpeculationEvents()
        let generator = CountingGenerator()
        let router = router(generator, events: events)
        var context = context()
        if oneSpeech { context.speech = UUID() }
        for (index, word) in ["agenda", "reunião", "semana"].enumerated() {
            _ = await router.speculate(transcript: partial(Self.request + " " + word), context: context)
            // A draft starts on a task of its own: it must be out before the next words take it back. The third is
            // refused at once, with nothing to wait for.
            if index < 2 { #expect(await generator.waitForStarts(index + 1)) }
            // Not draftable for a moment: the draft goes, the count stays.
            var other = context
            other.sessionOpen = true
            _ = await router.speculate(transcript: compound, context: other)
        }
        #expect(generator.starts == 2, "the third one never starts")

        _ = try await router.route(transcript: RoutingFixtures.transcript(Self.request + " fim"), context: context, preparedRoute: nil)
        let finals = generator.starts
        _ = await router.speculate(transcript: partial("Versailles, resume o e-mail aberto"), context: context)
        // A new speech drafts again, and that is waited for; within the same speech nothing starts.
        if oneSpeech {
            try await Task.sleep(for: .milliseconds(100))
        } else {
            #expect(await generator.waitForStarts(finals + 1))
        }
        #expect(generator.starts == finals + (oneSpeech ? 0 : 1))
        if oneSpeech {
            _ = try await router.route(transcript: RoutingFixtures.transcript("Versailles, resume o e-mail aberto"), context: context, preparedRoute: nil)
            #expect(events.all.last == .skipped(.limit))
            context.speech = UUID()
            let before = generator.starts
            _ = await router.speculate(transcript: partial(Self.request), context: context)
            #expect(await generator.waitForStarts(before + 1), "the next speech drafts again")
        }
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
        let characters = TextNormalizer.normalize(Self.request).count
        #expect(events.all.count == 2)
        #expect(events.all.first == .started(draft: 1, characters: characters))
        guard case let .reused(saved) = events.all.last else {
            Issue.record("expected the draft to be reused, got \(events.all)")
            return
        }
        #expect(saved > .zero && saved < .seconds(60))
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
            PlannerSpeculationEvent.started(draft: 1, characters: 42), .reused(saved: .milliseconds(940)),
            .discarded(.changed), .discarded(.final), .discarded(.screen), .discarded(.route), .discarded(.cancelled),
            .discarded(.failed), .cut("text"),
            .skipped(.noScreen), .skipped(.localRoute), .skipped(.noise), .skipped(.secureField), .skipped(.noPause), .skipped(.limit),
        ].map(\.logLine)
        #expect(lines == [
            "speculation started draft=1 chars=42", "speculation reused saved-ms=940",
            "speculation discarded reason=changed", "speculation discarded reason=final",
            "speculation discarded reason=screen", "speculation discarded reason=route",
            "speculation discarded reason=cancelled",
            "speculation discarded reason=failed", "speculation cut text",
            "speculation skipped reason=no-screen", "speculation skipped reason=local-route",
            "speculation skipped reason=noise", "speculation skipped reason=secure-field",
            "speculation skipped reason=no-pause", "speculation skipped reason=limit",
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
