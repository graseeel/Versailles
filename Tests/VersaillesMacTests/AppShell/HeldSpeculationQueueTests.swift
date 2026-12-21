import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// Orchestrator, round 2 (20/12/2026): held partials reach the session for speculation through one queue,
/// one at a time and in order, and none does once a clause ran (the final turn then carries only the rest of the
/// request, which a draft over the whole partial can never match).
@Suite("AppShell held partials queued for speculation")
@MainActor
struct HeldSpeculationQueueTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    /// Records the partials handed over for speculation; each takes a while, like the session's own reads.
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        private(set) var speculated: [String] = []
        private(set) var mostAtOnce = 0
        private var inFlight = 0

        func runTurn(transcript: Transcript) async { turns.append(transcript.text) }
        func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async { turns.append(transcript.text) }
        func interrupt() async {}

        func speculate(partial: Transcript) async {
            inFlight += 1
            mostAtOnce = max(mostAtOnce, inFlight)
            try? await Task.sleep(for: .milliseconds(120))
            speculated.append(partial.text)
            inFlight -= 1
        }
    }

    private struct Fixture {
        let controller: InvocationPanelController
        let voice: Voice
        let coordinator: Coordinator
    }

    private func fixture() -> Fixture {
        let voice = Voice(), coordinator = Coordinator()
        let controller = InvocationPanelController(
            model: InvocationPanelModel(), voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout,
            audioLimit: .seconds(60), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in }, releaseFocus: {},
            frontmostApplication: { "com.apple.Notes" }, frontmostLimit: UnexercisedClocks.frontmostLimit)
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                                       applicationNames: { ["Notas"] })
        return Fixture(controller: controller, voice: voice, coordinator: coordinator)
    }

    private func partial(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test")
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async {
        await pollWhile { await !condition() }
    }

    @Test func heldPartialsReachTheSessionOneAtATimeInOrderNewestLast() async {
        let f = fixture()
        f.controller.open(hold: true)
        let words = ["Organiza", "Organiza os", "Organiza os próximos", "Organiza os próximos compromissos",
                     "Organiza os próximos compromissos da semana"]
        for text in words { f.voice.emit(.transcript(partial(text))) }
        await waitFor { await f.coordinator.speculated.last == words.last }

        let speculated = await f.coordinator.speculated
        #expect(await f.coordinator.mostAtOnce == 1, "one partial at a time")
        #expect(speculated.last == words.last, "the newest partial is never dropped")
        let positions = speculated.compactMap { words.firstIndex(of: $0) }
        #expect(positions == positions.sorted(), "never an older partial after a newer one: \(speculated)")
        #expect(speculated.count < words.count, "while one is handled, only the newest waits: \(speculated)")
        await f.controller.shutdown()
    }

    @Test func nothingIsSpeculatedOnceAClauseRan() async {
        let f = fixture()
        f.controller.open(hold: true)
        for text in ["Abre", "Abre as", "Abre as notas"] { f.voice.emit(.transcript(partial(text))) }
        await waitFor { await f.coordinator.turns == ["Abre as notas"] }
        #expect(await f.coordinator.turns == ["Abre as notas"], "the early clause ran")
        try? await Task.sleep(for: .milliseconds(120))

        let later = ["Abre as notas e escreve", "Abre as notas e escreve uma lista de compras"]
        for text in later { f.voice.emit(.transcript(partial(text))) }
        try? await Task.sleep(for: .milliseconds(250))

        let speculated = await f.coordinator.speculated
        #expect(speculated.allSatisfy { !later.contains($0) }, "nothing after the clause ran: \(speculated)")
        await f.controller.shutdown()
    }
}
