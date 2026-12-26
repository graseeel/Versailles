import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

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

    @Test("called only by the sound of the name: a request, from whoever is near; not when this Mac may have said it", arguments: [
        (false, nil, true, RequestSpeaker.anyone, false), (true, .room, true, .anyone, false), (true, nil, false, .loudspeaker, true),
        (true, .partly, false, .loudspeaker, false), (true, .partly, true, .loudspeaker, true), (true, .mixed, true, .loudspeaker, true),
    ] as [(Bool, MeasuredVoice?, Bool, RequestSpeaker, Bool)])
    func calledByTheSoundOfTheName(plays: Bool, measured: MeasuredVoice?, isJudged: Bool, speaker: RequestSpeaker, hasItsTarget: Bool) async throws {
        let (events, feed) = AsyncStream<VoiceEvent>.makeStream()
        let voice = CalledVoice(Source(events: events), origin: .openMicrophone, soundPlaying: { plays }, soundBefore: plays, measure: { _ in measured },
                                isJudged: true, isItsTargetHere: { _, _ in hasItsTarget })
        let now = Date()
        feed.yield(.transcript(Transcript(id: UUID(), text: "manda oi pra Ana", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                          providerID: "apple")))
        feed.finish()
        for await event in voice.events {
            guard case let .transcript(transcript) = event else { continue }
            #expect(transcript.isDeliberate == isJudged && transcript.speaker(soundPlaying: plays) == speaker)
        }
    }

    @Test("what the microphone hears of a call by the sound is cut as the call is", arguments: [
        ("Nessa abre o Safari", "abre o Safari" as String?), ("Versalhes, abre o Safari", "abre o Safari"), ("Nessa fica na França", nil),
        ("Versailles fica na França", nil),
    ])
    func theRestOfACallByTheSound(written: String, asked: String?) {
        let names = WakePhraseDetector(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        var call = UnwrittenCall(names: names, isInTheSound: { true }, requestWithoutTheName: {
            NameInTheSound.request(in: $0.text, score: 1, actsAtOnce: { $0 == "abre o Safari" })
        })
        let now = Date()
        let heard = call.take(.transcript(Transcript(id: UUID(), text: written, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                                     providerID: "apple"))).compactMap { if case .transcript(let said) = $0 { said.text } else { nil } }
        #expect(heard == (asked.map { [$0] } ?? []))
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

    @Test("a sentence this Mac played after the name asks for nothing, and a stop still stops", arguments: [
        ("fecha o YouTube", ""), ("pausa", ""), ("pare", "pare"), ("para quem não me conhece, eu sou o apresentador", ""),
    ])
    func whatThisMacPlayed(said: String, heard: String) async {
        let (events, feed) = AsyncStream<VoiceEvent>.makeStream()
        let voice = CalledVoice(Source(events: events), origin: .wakePhrase, soundPlaying: { true }, measure: { _ in .loudspeaker })
        let now = Date()
        feed.yield(.transcript(Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple")))
        feed.finish()
        var received: [String] = []
        for await event in voice.events {
            guard case let .transcript(transcript) = event else { continue }
            received.append(transcript.text)
        }
        #expect(received == [heard])
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

@Suite("The panel's voice for a call whose request nobody wrote yet")
struct UnwrittenCallVoiceTests {
    private struct Source: InvocationVoiceControlling {
        let events: AsyncStream<VoiceEvent>
        var errors: AsyncStream<VersaillesError> { AsyncStream { $0.finish() } }
        var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
    }

    private func heard(_ events: [VoiceEvent], isInTheSound: @escaping @Sendable () -> Bool = { true }) async -> [VoiceEvent] {
        let (source, feed) = AsyncStream<VoiceEvent>.makeStream()
        events.forEach { feed.yield($0) }
        feed.finish()
        let names = WakePhraseDetector(settings: WakeSettings(phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        var received: [VoiceEvent] = []
        let voice = CalledVoice(Source(events: source), origin: .wakePhrase, call: UnwrittenCall(names: names, isInTheSound: isInTheSound))
        for await event in voice.events { received.append(event) }
        return received
    }

    private func said(_ text: String, final: Bool = true, times: [UInt64]? = nil) -> VoiceEvent {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return .transcript(Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                                      providerID: "apple", wordTimes: times))
    }

    private func shown(_ events: [VoiceEvent]) -> [String] {
        events.map {
            switch $0 {
            case .userSpeechStarted: "speaks"
            case .endpointReached: "end"
            case let .transcript(words): words.text
            default: "other"
            }
        }
    }

    /// The name from 1 s to 3 s, and what happens before the request's microphone gives its first sound.
    @Test("a call whose sound was lost on the way does not swallow the request said next", arguments: [
        ("nothing", true), ("a hole", false), ("the microphone of the name closed", false), ("a reply", false),
    ])
    func lostOnTheWay(meanwhile: String, isThere: Bool) async throws {
        func sound(_ tenths: UInt64) -> AudioChunk {
            AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: Data(count: 3_200),
                       hostTimeNanos: tenths * 100_000_000)
        }
        let tail = MicrophoneTail(now: { 3_200_000_000 })
        tail.keep(true)
        tail.opening(.wake)
        for tenth in UInt64(1)...30 { _ = tail.take(sound(tenth), level: 0.1, from: .wake, keeps: true) }
        #expect(tail.begin(at: 3_000_000_000, offering: 1_000_000_000))
        tail.hearTheCallAgain()
        #expect(!tail.gaveTheCall, "not yet")
        if meanwhile == "the microphone of the name closed" { tail.closed(.wake) }
        if meanwhile == "a reply" { tail.assistantSpeaks(true); tail.assistantSpeaks(false) }
        tail.opening(.request)
        for tenth in UInt64(isThere ? 31 : 35)...45 { _ = tail.take(sound(tenth), level: 0.1, from: .request, keeps: false) }
        #expect(tail.gaveTheCall == isThere)
        let received = await heard([.userSpeechStarted, said("Abre o Safari."), .endpointReached], isInTheSound: { tail.gaveTheCall })
        #expect(shown(received) == (isThere ? [] : ["speaks", "Abre o Safari.", "end"]))
    }

    @Test func theNameIsNoWordOfTheRequest() async throws {
        let received = await heard([.userSpeechStarted, said("Versa", final: false), said("Versailles", final: false),
                                    said("Versailles, abre o", final: false),
                                    said("Versailles, abre o Chrome.", times: [1, 2, 3, 4, 5]), .endpointReached])
        #expect(shown(received) == ["speaks", "abre o", "abre o Chrome.", "end"])
        guard case let .transcript(request) = received[2] else { return }
        #expect(request.origin == .wakePhrase)
        #expect(request.wordTimes == [2, 3, 4, 5])
    }

    /// The same sentence, written in one go by the listening for the name, is no request either.
    @Test("without a request nothing is said, and the next words are heard as always", arguments: [
        "Versalhes.", "Versailles, Versailles.", "Versailles recebeu dez milhões de visitantes.", "Lles.", "Hum.",
    ])
    func noRequest(words: String) async {
        let received = await heard([.userSpeechStarted, said(words), .endpointReached,
                                    .userSpeechStarted, said("abre o Mail"), .endpointReached])
        #expect(shown(received) == ["speaks", "abre o Mail", "end"])
    }

    @Test func aNoiseWithNoWordsIsNoRequest() async {
        #expect(await heard([.userSpeechStarted, .endpointReached]).isEmpty)
    }

    @Test("the name goes, said once or twice, and nothing else does", arguments: [
        ("Versailles, abre o Chrome.", "abre o Chrome."), ("Oi, Versailles, abre o Chrome.", "abre o Chrome."),
        ("Versalhes, Versailles, abre o Chrome.", "abre o Chrome."), ("Versailles, pesquisa Versailles.", "pesquisa Versailles."),
    ])
    func onlyTheNameGoes(words: String, request: String) async {
        #expect(shown(await heard([said(words), .endpointReached])) == ["speaks", request, "end"])
    }

    @Test func aFinalThatComesAfterTheEndStillCounts() async {
        #expect(shown(await heard([.userSpeechStarted, .endpointReached, said("Versailles, abre o Chrome.")])) == ["speaks", "abre o Chrome.", "end"])
        #expect(await heard([.userSpeechStarted, .endpointReached, said("Versailles.")]).isEmpty)
    }
}
