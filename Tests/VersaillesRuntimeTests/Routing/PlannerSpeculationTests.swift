import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

extension Transcript {
    /// The same words, with the recognizer saying that the person paused after them.
    var paused: Transcript {
        var copy = self
        copy.endsSegment = true
        return copy
    }
}

@Suite("PlannerSpeculation", .timeLimit(.minutes(5)))
struct PlannerSpeculationTests {
    private let transcript = RoutingFixtures.transcript("Versailles, organiza os próximos compromissos")
    private let partial = RoutingFixtures.transcript("Versailles, organiza os próximos compromissos", final: false).paused

    /// A drafting engine whose model is never late: the real 8 s first-text limit would end a draft on a loaded
    /// machine, which fails the tests that read it and satisfies the ones that wait for a cancellation.
    private func drafting(_ generator: any GeneratorProvider,
                          fastPath: FastPathEngine = FastPathEngine()) -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: fastPath, generator: generator, plannerSpeculationEnabled: true)
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60),
                                                   firstTextBeforeNewTry: .seconds(60))
        return engine
    }

    private func context(snapshot: AccessibilitySnapshot) -> RoutingContext {
        RoutingContext(snapshot: snapshot, snapshotGeneration: 7)
    }

    private func waitForRequests(_ generator: FakeGeneratorProvider, count: Int) async -> Bool {
        await SignalWait.poll { generator.recordedRequests().count >= count }
    }

    @Test func matchingFinalConsumesAlreadyStreamingPlanWithoutSecondCall() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("press cmd+n\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ], latency: .milliseconds(15))
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: snapshot)))
        #expect(await waitForRequests(generator, count: 1))

        let route = try await router.route(
            transcript: transcript,
            context: context(snapshot: snapshot),
            preparedRoute: prepared
        )
        guard case let .planner(stream) = route else {
            Issue.record("Expected planner route")
            return
        }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        #expect(steps.count == 1)
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func changedFinalCancelsDraftAndGeneratesFromFinalText() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ], latency: .milliseconds(100))
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: snapshot)))
        #expect(await waitForRequests(generator, count: 1))

        let final = RoutingFixtures.transcript("Versailles, organiza os compromissos do mês que vem")
        _ = try await router.route(transcript: final, context: context(snapshot: snapshot), preparedRoute: prepared)
        #expect(await waitForRequests(generator, count: 2))
        let sent = generator.recordedRequests().last?.messages.flatMap(\.content).compactMap { part -> String? in
            guard case let .text(text) = part else { return nil }
            return text
        }.joined() ?? ""
        #expect(sent.contains(final.text))
    }

    @Test func changedObservationNeverReusesDraft() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = drafting(generator)
        let original = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let changed = RoutingFixtures.snapshot(named: "mail-compose-en")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: original)))
        #expect(await waitForRequests(generator, count: 1))

        _ = try await router.route(transcript: transcript, context: context(snapshot: changed), preparedRoute: prepared)
        #expect(await waitForRequests(generator, count: 2))
    }

    @Test func disabledSwitchKeepsFinalOnlyGeneration() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: snapshot)))
        try await Task.sleep(for: .milliseconds(230))
        #expect(generator.recordedRequests().isEmpty)
        _ = try await router.route(transcript: transcript, context: context(snapshot: snapshot), preparedRoute: prepared)
        #expect(await waitForRequests(generator, count: 1))
    }

    /// Asked twice before the call could start: only the last words are paid for.
    @Test func onlyTheLatestWordsStartADraft() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = drafting(generator)
        let gate = StartGate()
        var context = context(snapshot: RoutingFixtures.snapshot(named: "mail-compose-pt")!)
        context.screenImage = ImagePayload(data: Data([1]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10)
        context.pictureCheck = ScreenPictureCheck { await gate.pass() }
        _ = try #require(await router.speculate(transcript: partial, context: context))
        let corrected = RoutingFixtures.transcript("Versailles, organiza os compromissos da próxima semana", final: false).paused
        _ = try #require(await router.speculate(transcript: corrected, context: context))
        await gate.open()
        #expect(await waitForRequests(generator, count: 1))
        try await Task.sleep(for: .milliseconds(60))
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func discardedDraftCancelsTheModelCall() async throws {
        let generator = TerminationRecordingGenerator()
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: snapshot)))
        #expect(await generator.waitForStarts(1))

        let final = RoutingFixtures.transcript("Versailles, organiza os compromissos do mês que vem")
        _ = try await router.route(transcript: final, context: context(snapshot: snapshot), preparedRoute: prepared)
        #expect(await generator.waitForTerminations(1))
    }

    @Test func changedPartialCancelsThePreviousDraft() async throws {
        let generator = TerminationRecordingGenerator()
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        _ = await router.speculate(transcript: partial, context: context(snapshot: snapshot))
        #expect(await generator.waitForStarts(1))
        let longer = RoutingFixtures.transcript("Versailles, organiza os próximos compromissos por data", final: false).paused
        _ = await router.speculate(transcript: longer, context: context(snapshot: snapshot))
        #expect(await generator.waitForTerminations(1))
        #expect(await generator.waitForStarts(2))
    }

    @Test func repeatedStablePartialKeepsTheDraft() async throws {
        let generator = TerminationRecordingGenerator()
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        _ = await router.speculate(transcript: partial, context: context(snapshot: snapshot))
        #expect(await generator.waitForStarts(1))
        // Parakeet repeats the same words when the partial turns stable.
        _ = await router.speculate(transcript: partial, context: context(snapshot: snapshot))
        try await Task.sleep(for: .milliseconds(260))
        #expect(generator.starts == 1)
        #expect(generator.terminations == 0)
    }

    @Test func compoundRequestIsNotDrafted() async throws {
        let generator = TerminationRecordingGenerator()
        let apps = [InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app")]
        let fastPath = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: apps))
        let router = drafting(generator, fastPath: fastPath)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let compound = RoutingFixtures.transcript("Abre o Ardia e pesquisa no YouTube lo-fi e clica no primeiro vídeo", final: false).paused
        // The partial is a planner route whose first step (opening the app) is local: nothing to draft.
        let open = RoutingContext(snapshot: snapshot, sessionOpen: true, snapshotGeneration: 7)
        let prepared = await router.speculate(transcript: compound, context: open)
        #expect(prepared?.route == .planner)
        try await Task.sleep(for: .milliseconds(100))
        #expect(generator.starts == 0)
    }

    @Test func draftsPerSpeechAreCapped() async throws {
        let generator = TerminationRecordingGenerator()
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let words = ["agenda", "reunião", "semana", "projeto", "cliente", "relatório", "equipe"]
        for count in 1...words.count {
            let text = "Versailles, organiza os próximos compromissos " + words.prefix(count).joined(separator: " ")
            _ = await router.speculate(transcript: RoutingFixtures.transcript(text, final: false).paused, context: context(snapshot: snapshot))
            // Up to the cap, wait for the draft itself: a fixed pause lets the next partial cancel a call
            // that a loaded machine had not made yet. Past the cap there is nothing to wait for.
            if count <= SpeculativePlannerCoordinator.maximumDraftsPerSpeech {
                #expect(await generator.waitForStarts(count))
            } else {
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        #expect(generator.starts == SpeculativePlannerCoordinator.maximumDraftsPerSpeech)
    }

    @Test func stepDoneSinceTheDraftVoidsIt() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = drafting(generator)
        let snapshot = RoutingFixtures.snapshot(named: "mail-compose-pt")!
        let prepared = try #require(await router.speculate(transcript: partial, context: context(snapshot: snapshot)))
        #expect(await waitForRequests(generator, count: 1))

        let entry = JournalEntry(redactedLine: "press cmd+n", outcome: .success, duration: .zero, undoStrategy: .none(reason: "test"))
        let later = RoutingContext(snapshot: snapshot, history: [entry], snapshotGeneration: 7)
        _ = try await router.route(transcript: transcript, context: later, preparedRoute: prepared)
        #expect(await waitForRequests(generator, count: 2))
    }

    @Test func switchIsOnByDefaultAndCanBeTurnedOff() {
        #expect(PlannerSpeculationSettings.isEnabled(environment: [:], defaults: nil))
        #expect(!PlannerSpeculationSettings.isEnabled(environment: [PlannerSpeculationSettings.environmentKey: "0"], defaults: nil))
        #expect(PlannerSpeculationSettings.isEnabled(environment: [PlannerSpeculationSettings.environmentKey: "on"], defaults: nil))
    }
}

/// Holds the check of the picture until the test opens it.
private actor StartGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func pass() async -> Bool {
        if !isOpen { await withCheckedContinuation { waiters.append($0) } }
        return true
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

/// A generator whose answer never ends on its own; it counts starts and cancellations.
private final class TerminationRecordingGenerator: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "recording-generator")
    let kind = ProviderKind.generator
    let displayName = "Recording"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
    private let lock = NSLock()
    private var startCount = 0
    private var terminationCount = 0

    var starts: Int { lock.withLock { startCount } }
    var terminations: Int { lock.withLock { terminationCount } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        lock.withLock { startCount += 1 }
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.terminationCount += 1 }
            }
        }
    }

    func waitForStarts(_ count: Int) async -> Bool {
        await SignalWait.poll { starts >= count }
    }

    func waitForTerminations(_ count: Int) async -> Bool {
        await SignalWait.poll { terminations >= count }
    }
}
