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

    @Test("a request said after the name alone carries what played since the microphone opened, or in the call", arguments: [
        (true, false, true), (false, true, true), (false, false, false),
    ])
    func soundWhileTheMicrophoneIsOpen(plays: Bool, before: Bool, heard: Bool) async throws {
        let playing = LockedFlag(plays)
        let (events, feed) = AsyncStream<VoiceEvent>.makeStream()
        let voice = CalledVoice(Source(events: events), origin: .wakePhrase, soundPlaying: { playing.value }, soundBefore: before)
        try await voice.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        try await Task.sleep(for: .milliseconds(60))
        playing.value = false
        let now = Date()
        feed.yield(.transcript(Transcript(id: UUID(), text: "manda oi pra Ana", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                          providerID: "apple")))
        feed.finish()
        for await event in voice.events {
            guard case let .transcript(transcript) = event else { continue }
            #expect(transcript.soundWhileSaid == heard)
            #expect(transcript.speaker(soundPlaying: false) == (heard ? .loudspeaker : .caller))
        }
        await voice.stopListening()
    }

    @Test("the words after the name, over sound, are the caller's when the microphone says somebody near said them", arguments: [
        (MeasuredVoice.room as MeasuredVoice?, RequestSpeaker.caller), (.silence, .caller), (nil, .loudspeaker),
    ])
    func whoSaidTheRequest(measured: MeasuredVoice?, speaker: RequestSpeaker) async throws {
        let (events, feed) = AsyncStream<VoiceEvent>.makeStream()
        let voice = CalledVoice(Source(events: events), origin: .wakePhrase, soundPlaying: { true }, measure: { _ in measured })
        let now = Date()
        for final in [false, true] {
            feed.yield(.transcript(Transcript(id: UUID(), text: "fecha o YouTube", isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                                              providerID: "apple")))
        }
        feed.finish()
        for await event in voice.events {
            guard case let .transcript(transcript) = event else { continue }
            #expect(transcript.soundWhileSaid == true)
            #expect(transcript.speaker(soundPlaying: true) == (transcript.isFinal ? speaker : .loudspeaker), "a partial is not measured")
        }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}
