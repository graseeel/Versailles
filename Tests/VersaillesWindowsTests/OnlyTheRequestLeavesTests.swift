import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
private let voice = AudioChunk(format: format, data: Data(repeating: 0x20, count: 3_200), hostTimeNanos: 0)

/// The recognizer of Settings as it is, with nobody at the other end.
private struct Internet {
    let transport = MockHTTPTransport()
    let recognizer: OpenAISpeechToTextProvider
    /// How many recordings were sent.
    var sent: Int { transport.recordedRequests().count }

    init(understands words: String) throws {
        let address = try #require(URL(string: "https://voz.example.com"))
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(#"{"text":"\#(words)"}"#.utf8)), for: address.appendingPathComponent("v1/audio/transcriptions"))
        recognizer = OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(baseURL: address), transport: transport)
    }
}

/// Answers only when the test says so.
private final class SlowInternet: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private let asked = AsyncStream<Void>.makeStream(), answers = AsyncStream<String>.makeStream()
    var sent: Int { lock.withLock { count } }
    func isAsked() async { for await _ in asked.stream { break } }
    func answer(_ words: String) { answers.continuation.yield(words) }
    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { count += 1 }
        asked.continuation.yield()
        for await words in answers.stream { return HTTPResponse(statusCode: 200, body: Data(#"{"text":"\#(words)"}"#.utf8)) }
        throw CancellationError()
    }
    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { $0.finish() } }
}

/// Who hears on this computer.
enum HeardHere: CaseIterable, Sendable {
    case works, fails, missing

    fileprivate func recognizer(reserve: any SpeechToTextProvider) -> any SpeechToTextProvider {
        switch self {
        case .works: WindowsParakeetProvider(hear: { _ in "daqui" }, reserve: reserve)
        case .fails: WindowsParakeetProvider(hear: { _ in throw VersaillesError.providerUnavailable("broken") }, reserve: reserve)
        case .missing: reserve
        }
    }
}

@Suite("Only a request leaves this computer to be understood")
struct OnlyTheRequestLeavesTests {
    private func provider(_ here: HeardHere, _ internet: Internet) -> OnlyTheRequestLeaves {
        let asked = here.recognizer(reserve: internet.recognizer)
        return OnlyTheRequestLeaves(asked: asked, waiting: (asked as? WindowsParakeetProvider)?.onlyHere)
    }

    private func say(to session: any SpeechToTextSession) async throws {
        try await session.append(voice)
        try await session.finishInput()
    }

    @Test("a microphone nobody asked for sends nothing, also when the recognizer here fails", arguments: HeardHere.allCases)
    func waitingSendsNothing(here: HeardHere) async throws {
        let internet = try Internet(understands: "de longe"), provider = provider(here, internet)
        if here == .missing {
            await #expect(throws: VersaillesError.self) { try await provider.makeSession(locale: "pt-BR", format: format) }
        } else {
            let session = try await provider.makeSession(locale: "pt-BR", format: format)
            if here == .works { try await say(to: session) } else { await #expect(throws: (any Error).self) { try await say(to: session) } }
            await session.cancel()
        }
        #expect(internet.sent == 0)
    }

    @Test("the request may use the reserve, and what the same microphone hears after it may not", arguments: HeardHere.allCases)
    func afterTheRequestNothingIsSent(here: HeardHere) async throws {
        let internet = try Internet(understands: "de longe"), provider = provider(here, internet), sends = here == .works ? 0 : 1
        for request in 1...2 {
            let session = try await OnlyTheRequestLeaves.$isAsked.withValue(true) { try await provider.makeSession(locale: "pt-BR", format: format) }
            var words = session.transcripts.makeAsyncIterator()
            try await say(to: session)
            #expect(try await words.next()?.text == (here == .works ? "daqui" : "de longe"))
            #expect(internet.sent == sends * request, "a new request is heard as before")
            if here == .works {
                try await say(to: session)
                #expect(try await words.next()?.text == "daqui")
            } else {
                await #expect(throws: (any Error).self) { try await say(to: session) }
            }
            #expect(internet.sent == sends * request, "talk after it stays here")
            await session.cancel()
        }
    }

    @Test("what is said while the words of the request are still on their way back is not sent either", .timeLimit(.minutes(1)))
    func talkBeforeTheAnswerOfTheInternet() async throws {
        let internet = SlowInternet()
        let asked = OpenAISpeechToTextProvider(configuration: OpenAISpeechConfiguration(baseURL: try #require(URL(string: "https://voz.example.com"))), transport: internet)
        let here = WindowsParakeetProvider(hear: { _ in "daqui" }, reserve: nil).onlyHere
        // The request and two sentences to somebody else, all said before the internet answers.
        let quiet = AudioChunk(format: format, data: Data(count: 3_200), hostTimeNanos: 0)
        let sentence = Array(repeating: voice, count: 7) + Array(repeating: quiet, count: 20)
        let room = FakeAudioInput(chunks: sentence + sentence + sentence, staysOpen: true)
        let pipeline = VoicePipeline(dependencies: .init(audioInput: room, speechToText: OnlyTheRequestLeaves(asked: asked, waiting: here),
                                                         textToSpeech: nil, audioOutput: nil))
        try await OnlyTheRequestLeaves.$isAsked.withValue(true) { try await pipeline.startListening(locale: "pt-BR", format: format) }
        await internet.isAsked()
        internet.answer("de longe")
        var heard: [String] = []
        for await event in pipeline.events {
            if case let .transcript(words) = event, words.isFinal { heard.append(words.text) }
            if heard.count == 3 { break }
        }
        #expect(heard == ["de longe", "daqui", "daqui"])
        #expect(internet.sent == 1)
        await pipeline.stop()
    }

    @Test("a noise is not the request: the sentence after it still is")
    func aNoiseIsNotTheRequest() async throws {
        let internet = try Internet(understands: ""), provider = provider(.missing, internet)
        let session = try await OnlyTheRequestLeaves.$isAsked.withValue(true) { try await provider.makeSession(locale: "pt-BR", format: format) }
        try await say(to: session)
        try await say(to: session)
        #expect(internet.sent == 2)
        await session.cancel()
    }

    @Test("after a request, the talk in the room is not sent to anybody, and the pill says how to speak again", .timeLimit(.minutes(1)),
          arguments: [HeardHere.fails, .missing])
    @MainActor func theRoomIsNotSent(here: HeardHere) async throws {
        let internet = try Internet(understands: WindowsSessionAssembly.speechLocale().hasPrefix("pt") ? "quanto é 2 mais 2" : "what is 2 plus 2")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-teste-\(UUID().uuidString)", isDirectory: true)
        // A request, and then somebody who talks over and over.
        let clock = JumpingClock(until: .zero), room = AgentTestWAV(samples: (0..<60_000 * 16).map { index in
            (200..<900).contains(index / 16 % 2_300) ? Int16(8_000 * sin(Double(index) * 2 * .pi * 440 / 16_000)) : 0
        })
        let recording = AgentTestAudioInput(room: AgentTestRoom(recording: room, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        defer { clock.letGo(); try? FileManager.default.removeItem(at: folder) }
        let pill = FakeOverlay()
        let assembly = WindowsSessionAssembly(overlay: pill, secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: recording, voicesFolder: folderWithNoVoices())
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = here.recognizer(reserve: internet.recognizer)
        (hooks.observer, hooks.executor, hooks.silent) = (NotepadInFront(), HandsThatOnlyCount(), true)
        hooks.wakeClock = RoomWakeClock(clock)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: true))
        await assembly.start()
        // The room is quiet until the session listens: a microphone opened ahead of it does not wait for ever, and a busy computer is slow.
        #expect(await assembly.listenForTheBar())
        clock.goOn(until: .milliseconds(2_400))
        while internet.sent == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let talking = Task {
            for step in 1...570 where !Task.isCancelled {
                clock.goOn(until: .milliseconds(2_400 + 100 * step))
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { talking.cancel() }
        let how = WindowsSessionAssembly.howToSpeakAgain()
        #expect(how.contains(WindowsSoundHint.shortcutName()))
        while !pill.recordedStates().contains(where: { $0.detail == how }) { try await Task.sleep(for: .milliseconds(5)) }
        await talking.value
        #expect(internet.sent == 1, "the request, and nothing after it")
        #expect(assembly.wakeStateForTest().idle, "and nobody listens any more")
        await assembly.stop()
        await recording.stop()
    }

    @Test("only the person's own press asks: going on, the microphone of a question and the name do not")
    func whoAsks() async throws {
        let microphone = Microphone(), voice = CalledVoiceIO(microphone)
        voice.press()
        try await voice.startListening(locale: "pt-BR", format: format)
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        try await voice.startListening(locale: "pt-BR", format: format)
        voice.press(origin: .wakePhrase)
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(microphone.asked.withLock { $0 } == [true, false, false, false], "nor does the name, which a video can say")
    }

    /// With the screen locked the session refuses to listen, and nobody opened a microphone for that press.
    @Test("a press that opened nothing does not vouch for the next microphone")
    func aRefusedPress() async throws {
        let microphone = Microphone(), voice = CalledVoiceIO(microphone)
        await voice.press(conversation: true) {}
        #expect(!voice.isConversing)
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(voice.listensFor == .answer)
        // One that came while the other was being refused is a request all the same.
        await voice.press { voice.press() }
        try await voice.startListening(locale: "pt-BR", format: format)
        #expect(voice.listensFor == .request(held: false))
        await voice.press(held: true) { try? await voice.startListening(locale: "pt-BR", format: format) }
        #expect(voice.listensFor == .request(held: true))
        #expect(microphone.asked.withLock { $0 } == [false, true, true])
    }
}

/// The time of the recorded room, for the listening that waits in it.
struct RoomWakeClock: WakeClock {
    private let room: JumpingClock, start = ContinuousClock.now
    init(_ room: JumpingClock) { self.room = room }
    var now: ContinuousClock.Instant { start + room.now }
    func sleep(for duration: Duration) async throws {
        let due = room.now + duration
        while room.now < due { try await Task.sleep(for: .milliseconds(1)) }
    }
}

/// Tells who opened it.
private final class Microphone: WindowsRequestVoice, Sendable {
    let asked = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let events = AsyncStream<VoiceEvent> { $0.finish() }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
    func startListening(locale: String, format: AudioFormat) async throws { asked.withLock { $0.append(OnlyTheRequestLeaves.isAsked) } }
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}
