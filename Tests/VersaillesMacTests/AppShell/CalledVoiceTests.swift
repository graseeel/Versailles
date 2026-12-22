import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

@Suite("The panel's voice says the person called")
struct CalledVoiceTests {
    private struct Source: InvocationVoiceControlling {
        let events: AsyncStream<VoiceEvent>
        var errors: AsyncStream<VersaillesError> { AsyncStream { $0.finish() } }
        var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
    }

    @Test func everyTranscriptIsMarkedAndTheOrderIsKept() async {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        func transcript(_ text: String, final: Bool) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                       providerID: "apple")
        }
        let (events, feed) = AsyncStream<VoiceEvent>.makeStream()
        feed.yield(.userSpeechStarted)
        feed.yield(.transcript(transcript("abro", final: false)))
        feed.yield(.transcript(transcript("abro notas", final: true)))
        feed.yield(.endpointReached)
        feed.finish()

        var received: [VoiceEvent] = []
        for await event in CalledVoice(Source(events: events), origin: .shortcut).events { received.append(event) }

        #expect(received.count == 4)
        #expect(received.first == .userSpeechStarted)
        #expect(received.last == .endpointReached)
        let heard = received.compactMap { if case let .transcript(transcript) = $0 { transcript } else { nil } }
        #expect(heard.map(\.text) == ["abro", "abro notas"])
        #expect(heard.allSatisfy { $0.origin == .shortcut })
    }
}
