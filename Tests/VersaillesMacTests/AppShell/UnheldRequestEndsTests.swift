import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesMac

/// The live finding of 21/12/2026: opened without the key held, the pill ran the request and then stayed open, its
/// microphone on, deaf to everything said next.
@Suite("AppShell request with no key held", .timeLimit(.minutes(5)))
@MainActor
struct UnheldRequestEndsTests {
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

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        func runTurn(transcript: Transcript) async { turns.append(transcript.text) }
        func interrupt() async {}
    }

    @Test func theFinalThatRanClosesThePill() async {
        let voice = Voice(), coordinator = Coordinator()
        let controller = InvocationPanelController(
            model: InvocationPanelModel(), voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(60),
            watchdogSleep: UnexercisedClocks.watchdogSleep, present: {}, dismiss: {}, announce: { _ in })
        let catalog = InstalledAppsCatalog(initialApps: [])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath)
        controller.open()
        let now = Date()
        voice.emit(.userSpeechStarted)
        voice.emit(.transcript(Transcript(id: UUID(), text: "Rola pra baixo.", isFinal: true, locale: "pt-BR",
                                          startedAt: now, updatedAt: now, providerID: "test")))
        voice.emit(.endpointReached)
        await waitWhile { controller.isActive }
        #expect(await coordinator.turns == ["Rola pra baixo."])
        #expect(!controller.isActive)
        await controller.shutdown()
    }
}
