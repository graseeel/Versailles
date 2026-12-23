import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// "Pare" said right after "Versailles, abre o Mail": the pill's microphone goes on for whoever hears it.
@Suite("The microphone after a request made in the pill")
@MainActor
struct StopAfterTheRequestTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private(set) var log: [String] = []

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws { log.append("open") }
        func stopListening() async { log.append("close") }
        func stopListeningAfterTheRequest() async { log.append("leave") }
        nonisolated func say(_ text: String) {
            let now = Date()
            continuation.yield(.userSpeechStarted)
            continuation.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                                      startedAt: now, updatedAt: now, providerID: "test")))
            continuation.yield(.endpointReached)
        }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var turns: [String] = []
        func runTurn(transcript: Transcript) async { turns.append(transcript.text) }
        func interrupt() async {}
    }

    @Test(arguments: [(RequestOrigin.wakePhrase, "leave"), (.shortcut, "close")])
    func onlyARequestByNameLeavesItOpen(origin: RequestOrigin, first: String) async {
        let voice = Voice(), coordinator = Coordinator()
        let controller = InvocationPanelController(
            model: InvocationPanelModel(), voice: CalledVoice(voice, origin: origin), coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in }, presentForVoice: {})
        controller.open(mode: .voiceOnly)
        await waitWhile { await voice.log.isEmpty }
        voice.say("abre o Mail")
        await waitWhile { await coordinator.turns.isEmpty }
        await waitWhile { await voice.log.count < 2 }
        #expect(await voice.log.prefix(2) == ["open", first])
        await controller.shutdown()
    }
}
