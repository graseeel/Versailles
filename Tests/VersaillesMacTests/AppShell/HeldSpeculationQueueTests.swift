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
@Suite("AppShell held partials queued for speculation", .timeLimit(.minutes(3)))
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
        /// What the panel told the session about the speech itself, with the turns in between, in order.
        private(set) var speech: [String] = []

        func beginSpeech(handsOverPartials: Bool) async { speech.append("begin handsOver=\(handsOverPartials)") }
        func cancelSpeech() async { speech.append("cancel") }
        func runTurn(transcript: Transcript) async {
            speech.append("turn")
            turns.append(transcript.text)
        }
        func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
            speech.append("turn")
            turns.append(transcript.text)
        }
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
        configure(controller)
        return Fixture(controller: controller, voice: voice, coordinator: coordinator)
    }

    /// Before each opening, as the app does: closing the pill drops the live speech.
    private func configure(_ controller: InvocationPanelController) {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                                       applicationNames: { ["Notas"] })
    }

    private func partial(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test")
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async {
        await waitWhile { await !condition() }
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

    // MARK: The session is told when the speech begins and when it is given up (21/12/2026)

    @Test func aTapThatTypesGivesTheSpeechUp() async {
        let f = fixture()
        f.controller.open(hold: true)
        await waitFor { await f.coordinator.speech == ["begin handsOver=true"] }
        f.controller.endHold(.tap)
        await waitFor { await f.coordinator.speech.count == 2 }
        #expect(await f.coordinator.speech == ["begin handsOver=true", "cancel"])
        await f.controller.shutdown()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await f.coordinator.speech.count == 2, "told once")
    }

    /// Escape, and another key joining the shortcut, both come as `cancel`.
    @Test func cancellingTheHeldPillGivesTheSpeechUp() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.controller.cancel()
        await waitFor { await f.coordinator.speech.count == 2 }
        #expect(await f.coordinator.speech == ["begin handsOver=true", "cancel"], "in order, however fast")
        await f.controller.shutdown()
    }

    /// Given up and opened again at once: the old "given up" never lands on the new speech.
    @Test func openingAgainAtOnceKeepsTheOrder() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.controller.cancel()
        configure(f.controller)
        f.controller.open(hold: true)
        await waitFor { await f.coordinator.speech.count == 3 }
        #expect(await f.coordinator.speech == ["begin handsOver=true", "cancel", "begin handsOver=true"])
        await f.controller.shutdown()
    }

    @Test func typingInATappedPillGivesTheSpeechUp() async {
        let f = fixture()
        f.controller.open()
        await waitFor { await f.coordinator.speech == ["begin handsOver=false"] }
        f.controller.keyPressed()
        await waitFor { await f.coordinator.speech.count == 2 }
        #expect(await f.coordinator.speech == ["begin handsOver=false", "cancel"])
        await f.controller.shutdown()
    }

    @Test func aPillWithoutVoiceStartsNothing() async {
        for textOnly in [true, false] {
            let f = fixture()
            f.controller.open(mode: textOnly ? .textOnly : .unified, voiceSkippedInOnboarding: !textOnly)
            f.controller.cancel()
            try? await Task.sleep(for: .milliseconds(60))
            #expect(await f.coordinator.speech.isEmpty)
            await f.controller.shutdown()
        }
    }

    /// The release sends the request: what was started for it is for the turn to use, never cancelled before it.
    @Test func theReleaseKeepsWhatWasStartedForTheTurn() async {
        let f = fixture()
        f.controller.open(hold: true)
        f.voice.emit(.transcript(partial("Organiza os próximos compromissos")))
        await waitFor { await !f.coordinator.speculated.isEmpty }
        f.controller.endHold(.talk)
        var final = partial("Organiza os próximos compromissos")
        final.isFinal = true
        f.voice.emit(.transcript(final))
        f.voice.emit(.endpointReached)
        await waitFor { await !f.coordinator.turns.isEmpty }
        #expect(await f.coordinator.speech.prefix(2) == ["begin handsOver=true", "turn"])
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
