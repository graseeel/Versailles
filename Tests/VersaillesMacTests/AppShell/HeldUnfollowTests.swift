import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// "Segue a Ana Luz… para de seguir a Ana Luz", said with the shortcut held all along.
@Suite("Taking a follow back while it is being done, with the shortcut held", .timeLimit(.minutes(3)))
@MainActor
struct HeldUnfollowTests {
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

    /// The first turn goes on until it is interrupted, or let go.
    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var started: [String] = []
        private(set) var interruptions = 0
        private var gate: CheckedContinuation<Void, Never>?

        func runTurn(transcript: Transcript) async {
            started.append(transcript.text)
            guard started.count == 1 else { return }
            await withCheckedContinuation { gate = $0 }
        }
        func interrupt() async {
            interruptions += 1
            letGo()
        }
        func letGo() {
            gate?.resume()
            gate = nil
        }
    }

    /// Marked as a pause, a partial is read as it arrives: there is no time to wait for.
    private func words(_ text: String, final: Bool = false) -> VoiceEvent {
        let now = Date()
        return .transcript(Transcript(
            id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", endsSegment: !final))
    }

    private func panel(_ voice: Voice, _ coordinator: Coordinator, model: InvocationPanelModel = InvocationPanelModel(), conversation: Bool = false)
        -> InvocationPanelController {
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, audioLimit: .seconds(60), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in }, frontmostApplication: { "com.apple.Safari" })
        let fastPath = RoutingServices(registry: ProviderRegistry(), applications: InstalledAppsCatalog(initialApps: [])).fastPath
        controller.configureLiveSpeech(fastPath: fastPath)
        if conversation {
            controller.configureConversation(window: .seconds(60), soundPlaying: { false }) {
                HeardVoice.isForTheAssistant($0, fastPath: fastPath, locale: "pt-BR", soundPlaying: $1)
            }
        }
        return controller
    }

    /// Queued behind it, she would be followed and only then unfollowed.
    @Test("the words that undo it stop it, as they do in the session", arguments: [
        ("Segue a Ana Luz", "para de seguir a Ana Luz", "rola"), ("Follow Ana Luz", "stop following Ana Luz", "scroll"),
    ])
    func theyStopIt(_ follow: String, _ undo: String, _ next: String) async {
        let voice = Voice(), coordinator = Coordinator(), controller = panel(voice, coordinator)
        controller.open(hold: true)
        voice.emit(words("\(follow), \(next)"))
        await pollWhile { await coordinator.started.isEmpty }
        #expect(await coordinator.started == [follow])
        voice.emit(words("\(follow), \(undo), \(next)"))
        await pollWhile { await coordinator.interruptions == 0 }
        #expect(await coordinator.interruptions > 0)
        await coordinator.letGo()
        await controller.shutdown()
    }

    @Test("so they do with the conversation open, where each sentence comes whole", arguments: [
        ("Segue a Ana Luz.", "Para de seguir a Ana Luz."), ("Follow Ana Luz.", "Stop following Ana Luz."),
    ])
    func inAConversation(_ follow: String, _ undo: String) async {
        let voice = Voice(), coordinator = Coordinator(), controller = panel(voice, coordinator, conversation: true)
        controller.open()
        for (count, text) in [follow, undo].enumerated() {
            voice.emit(.userSpeechStarted)
            voice.emit(words(text, final: true))
            voice.emit(.endpointReached)
            if count == 0 { await pollWhile { await coordinator.started.isEmpty } }
        }
        await pollWhile { await coordinator.interruptions == 0 }
        #expect(await coordinator.interruptions > 0)
        #expect(await coordinator.started.count == 1, "stopped, there is nothing left to undo")
        await coordinator.letGo()
        await controller.shutdown()
    }

    /// Said only as the shortcut came up, they arrive in the last words of all.
    @Test("so do the last words of what was held, and the rest of them still runs", arguments: [
        ("para de seguir a Ana Luz", 1), ("para de seguir a Ana Luz e abre uma nova aba", 2), ("para de seguir a Ana Luz e a Bia Reis", 2),
    ])
    func atTheEnd(_ undo: String, _ turns: Int) async {
        let voice = Voice(), coordinator = Coordinator(), controller = panel(voice, coordinator)
        controller.open(hold: true)
        voice.emit(words("Segue a Ana Luz, para"))
        await pollWhile { await coordinator.started.isEmpty }
        #expect(await coordinator.started == ["Segue a Ana Luz"])
        controller.endHold(.talk)
        voice.emit(words("Segue a Ana Luz, \(undo)", final: true))
        voice.emit(.endpointReached)
        await pollWhile { await coordinator.interruptions == 0 }
        #expect(await coordinator.interruptions > 0)
        await pollWhile { await coordinator.started.count < turns }
        #expect(await coordinator.started.count == turns)
        await coordinator.letGo()
        await controller.shutdown()
    }

    @Test("those about somebody else wait for their turn")
    func somebodyElse() async {
        let voice = Voice(), coordinator = Coordinator(), model = InvocationPanelModel(), controller = panel(voice, coordinator, model: model)
        controller.open(hold: true)
        voice.emit(words("Segue a Ana Luz, rola"))
        await pollWhile { await coordinator.started.isEmpty }
        voice.emit(words("Segue a Ana Luz, para de seguir o Caio Reis, rola"))
        // By the time the pill shows them they were read, and what stops does it at once.
        await pollWhile { !model.heard.contains("Caio") }
        #expect(await coordinator.interruptions == 0)
        #expect(await coordinator.started == ["Segue a Ana Luz"])
        await coordinator.letGo()
        await pollWhile { await coordinator.started.count < 2 }
        #expect(await coordinator.started.last == "para de seguir o Caio Reis")
        await controller.shutdown()
    }
}
