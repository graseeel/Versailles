import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("The name, with no key pressed", .timeLimit(.minutes(1)))
struct NameListeningTests {
    @Test func theRequestSaidWithTheNameIsDoneAndThenItListensAgain() async throws {
        let room = Room(hears: "Versailles, abre a calculadora")
        await room.names.personReturned()
        await room.until { $0.isOpen }
        room.speak()
        await room.until { !$0.calls.isEmpty }
        let call = try #require(room.state.calls.first)
        #expect(call.request == "abre a calculadora")
        #expect(call.origin == .wakePhrase)
        // Its microphone closes while the request runs, and comes back after it.
        await room.until { !$0.isOpen }
        #expect(room.state.opened == 1)
        room.change { $0.isBusy = false }
        await room.names.changed(to: .idle)
        await room.until { $0.isOpen }
        #expect(room.state.opened == 2)
        await room.names.stop()
        #expect(!room.state.isOpen)
    }

    @Test func talkWithSomebodyElseIsNoCall() async {
        let room = Room(hears: "o time do Versailles joga hoje")
        await room.names.personReturned()
        await room.until { $0.isOpen }
        room.speak()
        await room.until { $0.sessionsOver > 0 }
        #expect(room.state.calls.isEmpty && room.state.isOpen)
        await room.names.stop()
    }

    /// "Versailles, abre a calculadora", written as something else: the sound has the name, and what follows is asked. It is worth
    /// less than the name written, and nothing over what this computer plays, unless somebody in the room said it.
    @Test(arguments: [(false, nil), (true, nil), (true, .partly), (true, .room)] as [(Bool, MeasuredVoice?)])
    func theNameMayBeOnlyInTheSound(isPlaying: Bool, who: MeasuredVoice?) async throws {
        let room = Room(hears: "Nessa abre a calculadora", nameScore: 0.95, isPlaying: isPlaying, who: who)
        await room.names.personReturned()
        await room.until { $0.isOpen }
        await room.readWhatPlays()
        room.speak()
        if isPlaying, who != .room {
            await room.until { $0.opened == 2 }
            #expect(room.state.calls.isEmpty)
        } else {
            await room.until { !$0.calls.isEmpty }
            let call = try #require(room.state.calls.first)
            #expect(call.request == "abre a calculadora" && call.isByTheSound && call.origin == .openMicrophone && call.measured == who)
        }
        await room.names.stop()
    }

    @Test func nothingListensBehindTheLockOrWithoutTheSwitchOrAModel() async {
        let room = Room(hears: "")
        await room.names.apply()
        await room.names.settle()
        #expect(room.state.opened == 0)
        await room.names.personReturned()
        await room.until { $0.isOpen }
        await room.names.personLeft()
        await room.until { !$0.isOpen }
        room.change { $0.isOn = false }
        await room.names.personReturned()
        await room.names.settle()
        room.change { ($0.isOn, $0.hasModel) = (true, false) }
        await room.names.apply()
        await room.names.settle()
        #expect(room.state.opened == 1)
    }

    @Test func aRequestByTheShortcutTakesTheMicrophone() async {
        let room = Room(hears: "")
        await room.names.personReturned()
        await room.until { $0.isOpen }
        await room.names.changed(to: .listening)
        await room.until { !$0.isOpen }
        await room.names.changed(to: .thinking)
        await room.names.changed(to: .idle)
        await room.until { $0.isOpen }
        await room.names.stop()
    }

    @Test func aMicrophoneThatFailsIsTriedAgainLessAndLessOften() async {
        let room = Room(hears: "", hasMicrophone: false)
        await room.names.personReturned()
        await room.until { $0.waits.count >= 8 }
        #expect(room.state.waits.prefix(8) == [5, 10, 20, 40, 80, 160, 300, 300])
        await room.names.stop()
    }

    @Test func aSentenceAfterTheNameIsACallAndNotTheShortcut() async throws {
        let voice = CalledVoiceIO(OneSentence(), soundPlaying: { true })
        var events = voice.events.makeAsyncIterator()
        voice.press(by: .wakePhrase)
        try await voice.startListening(locale: "pt-BR", format: Room.format)
        _ = await events.next()
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.origin == .wakePhrase && heard.soundWhileSaid == true)
    }

    @Test(arguments: [false, true]) func aSentenceAfterANameInTheSoundIsWorthLess(isPlaying: Bool) async throws {
        let voice = CalledVoiceIO(OneSentence(), soundPlaying: { isPlaying })
        var events = voice.events.makeAsyncIterator()
        voice.press(by: .openMicrophone)
        try await voice.startListening(locale: "pt-BR", format: Room.format)
        _ = await events.next()
        guard case let .transcript(heard)? = await events.next() else { return #expect(Bool(false)) }
        #expect(heard.origin == .openMicrophone && heard.soundWhileSaid == isPlaying && heard.isJudgedRequest == !isPlaying)
    }
}

/// Somebody who says one thing, near a microphone and a computer that do what the test says.
private final class Room: @unchecked Sendable {
    struct State {
        var isOn = true, hasModel = true, hasMicrophone = true, isBusy = false
        var isOpen = false, opened = 0, sessionsOver = 0
        var calls: [WakeActivation] = [], waits: [Int] = []
    }
    static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    private let lock = NSLock()
    private var current = State()
    private var frames: AsyncStream<WakeAudioFrame>.Continuation?
    private(set) var names: NameListening!
    private let tail: MicrophoneTail, isPlaying: Bool
    var state: State { lock.withLock { current } }
    func change(_ change: (inout State) -> Void) { lock.withLock { change(&current) } }

    init(hears words: String, hasMicrophone: Bool = true, nameScore: Float? = nil, isPlaying: Bool = false, who: MeasuredVoice? = nil) {
        current.hasMicrophone = hasMicrophone
        self.isPlaying = isPlaying
        tail = MicrophoneTail(now: { 0 }, soundPlaying: { isPlaying })
        var app = NameListening.App(
            recognizer: { [self] in state.hasModel ? Recognizer(room: self, words: words) : nil },
            microphone: { [self] in Microphone(room: self) }, soundPlaying: { isPlaying },
            open: { [self] call in
                change { $0.calls.append(call); $0.isBusy = true }
                return true
            },
            isResting: { [self] in !state.isBusy })
        app.settings = { [self] in WakeSettings(isEnabled: state.isOn, phrases: ["Versailles"]) }
        app.locale = { "pt-BR" }
        app.whoSaid = { _ in who }
        app.nameSound = nameScore.map(SameScore.init)
        app.actsAtOnce = { $0.hasPrefix("abre ") }
        app.clock = StoppedClock()
        app.sleep = { [self] time in
            if time >= .seconds(5) { change { $0.waits.append(Int(time.components.seconds)) } }
            await Task.yield()
        }
        names = NameListening(app: app, tail: tail)
    }

    /// What was heard a while ago counts as silence only when somebody looked then. With sound
    /// playing there is no silence to wait for.
    func readWhatPlays() async {
        _ = tail.take(AudioChunk(format: Self.format, data: Data(count: 640), hostTimeNanos: 1), level: 0, from: .wake, keeps: true, isRead: false)
        while !isPlaying, tail.mayHaveSounded(since: 0), !Task.isCancelled { await Task.yield() }
    }

    /// 400 ms of the room, 600 ms of a voice and two seconds of the room again, all heard by now: the ages stand for a clock.
    func speak() {
        let frames = lock.withLock { self.frames }
        for at in 1...150 {
            let isVoice = (21...50).contains(at)
            let sound = [Int16](repeating: isVoice ? 6_000 : 10, count: 320).withUnsafeBufferPointer { Data(buffer: $0) }
            frames?.yield(WakeAudioFrame(chunk: AudioChunk(format: Self.format, data: sound, hostTimeNanos: UInt64(at) * 20_000_000),
                                         level: isVoice ? 0.18 : 0.0003, age: .milliseconds(20 * (150 - at))))
        }
    }

    func until(_ isSo: (State) -> Bool) async { while !isSo(state), !Task.isCancelled { await Task.yield() } }

    /// The ages of the pieces say when each was heard: a computer that stops for a moment does not make the sentence longer.
    private struct StoppedClock: WakeClock {
        let now = ContinuousClock.now
        func sleep(for _: Duration) async throws { try await Task.sleep(for: .seconds(3_600)) }
    }

    private struct SameScore: NameSoundScoring {
        let score: Float
        func load() -> Bool { true }
        func unload() {}
        func score(_: [Float]) -> Float? { score }
    }

    private struct Microphone: WakeAudioSource {
        let room: Room
        func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
            guard room.state.hasMicrophone else { throw VersaillesError.permissionDenied(.microphone) }
            let (stream, frames) = AsyncStream<WakeAudioFrame>.makeStream()
            room.lock.withLock { room.frames = frames }
            room.change { $0.isOpen = true; $0.opened += 1 }
            return stream
        }
        func stopWakeListening() async { room.change { $0.isOpen = false } }
    }

    private struct Recognizer: WakeRecognizer {
        let room: Room, words: String
        let isOnDevice = true
        func makeWakeSession(locale _: String, format _: AudioFormat, contextualPhrases _: [String]) async throws -> any SpeechToTextSession {
            Session(room: room, words: words)
        }
    }

    private actor Session: SpeechToTextSession {
        private let room: Room, words: String
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        init(room: Room, words: String) { (self.room, self.words) = (room, words) }
        func append(_: AudioChunk) {}
        func finishInput() {
            pair.continuation.yield(Transcript(id: UUID(), text: words, isFinal: true, locale: "pt-BR", confidence: nil,
                                               startedAt: Date(), updatedAt: Date(), providerID: "test"))
        }
        func cancel() {
            pair.continuation.finish()
            room.change { $0.sessionsOver += 1 }
        }
    }
}

private final class OneSentence: VoiceIO {
    let (events, input) = AsyncStream<VoiceEvent>.makeStream()
    func startListening(locale _: String, format _: AudioFormat) async throws {
        input.yield(.userSpeechStarted)
        input.yield(.transcript(Transcript(id: UUID(), text: "abre o navegador", isFinal: true, locale: "pt-BR",
                                           startedAt: Date(), updatedAt: Date(), providerID: "test")))
    }
    func stopListening() async {}
    func speak(_: String, voice _: String?, locale _: String) async throws {}
    func stopSpeaking() async {}
}
