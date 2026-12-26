import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

private let format16k = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

final class Box<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); defer { lock.unlock() }; stored = newValue }
    }
    func update(_ body: (inout Value) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&stored)
    }
}

/// What the test gives the listener. The listener reads the time as it takes each element: time by hand waits for ``allTaken()``.
final class WatchedStream<Element: Sendable>: @unchecked Sendable {
    private let given = Box(0), asked = Box(0), isOver = Box(false)
    private let (stream, continuation) = AsyncStream<Element>.makeStream()

    func give(_ element: Element) {
        given.update { $0 += 1 }
        continuation.yield(element)
    }

    func finish() {
        isOver.value = true
        continuation.finish()
    }

    /// Asked for once the listener is done with the one before.
    func next() async -> Element? {
        asked.update { $0 += 1 }
        for await element in stream { return element }
        isOver.value = true
        return nil
    }

    func allTaken() async {
        #expect(await SignalWait.poll(every: .milliseconds(1)) { isOver.value || asked.value > given.value })
    }
}

/// A microphone the test speaks into.
final class FakeWakeAudio: WakeAudioSource, @unchecked Sendable {
    let starts = Box(0)
    let stops = Box(0)
    private let frames = Box<WatchedStream<WakeAudioFrame>?>(nil)

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        starts.update { $0 += 1 }
        let frames = WatchedStream<WakeAudioFrame>()
        self.frames.value = frames
        return AsyncStream(unfolding: { await frames.next() })
    }

    func stopWakeListening() async {
        stops.update { $0 += 1 }
        frames.value?.finish()
        frames.value = nil
    }

    var isOpen: Bool { frames.value != nil }

    /// 20 ms of audio at `level`, which ended at `time`, `age` ago; the first byte marks the buffer.
    @discardableResult
    func send(level: Float, marker: UInt8 = 0, at time: UInt64 = 0, age: Duration = .zero) -> Bool {
        guard let frames = frames.value else { return false }
        let chunk = AudioChunk(format: format16k, data: Data(repeating: marker, count: 640), hostTimeNanos: time)
        var frame = WakeAudioFrame(chunk: chunk, level: level)
        frame.age = age
        frames.give(frame)
        return true
    }

    func allTaken() async { await frames.value?.allTaken() }
}

final class FakeWakeSession: SpeechToTextSession, @unchecked Sendable {
    let appended = Box<[AudioChunk]>([])
    let finished = Box(false)
    let cancelled = Box(false)
    /// It closes its input and goes away only when this is false.
    let isSlow = Box(false)
    let transcripts: AsyncThrowingStream<Transcript, Error>
    private let texts = WatchedStream<Transcript>()

    init() { transcripts = AsyncThrowingStream(unfolding: { [texts] in await texts.next() }) }

    func append(_ chunk: AudioChunk) async throws { appended.update { $0.append(chunk) } }
    func finishInput() async throws {
        finished.value = true
        await untilItIsQuick()
    }
    func cancel() async {
        cancelled.value = true
        texts.finish()
        await untilItIsQuick()
    }
    /// As a real one, it takes its time also when whoever waits was cancelled.
    private func untilItIsQuick() async { if isSlow.value { await Task { [isSlow] in _ = await SignalWait.poll { !isSlow.value } }.value } }

    func say(_ text: String, isFinal: Bool, wordTimes: [UInt64]? = nil) {
        let now = Date()
        texts.give(Transcript(
            id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", confidence: nil,
            startedAt: now, updatedAt: now, providerID: "fake", wordTimes: wordTimes
        ))
    }

    func allTaken() async { await texts.allTaken() }
}

final class FakeWakeRecognizer: WakeRecognizer, @unchecked Sendable {
    let isOnDevice: Bool
    let sessions = Box<[FakeWakeSession]>([])
    let lastPhrases = Box<[String]>([])
    let lastLocale = Box("")

    init(isOnDevice: Bool = true) { self.isOnDevice = isOnDevice }

    func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws -> any SpeechToTextSession {
        let session = FakeWakeSession()
        lastPhrases.value = contextualPhrases
        lastLocale.value = locale
        sessions.update { $0.append(session) }
        return session
    }
}

final class FakeWakeHandler: WakeActivationHandler, @unchecked Sendable {
    let activations = Box<[WakeActivation]>([])
    let prepared = Box<[WakeActivation]>([])
    let levels = Box<[Float]>([])
    let dismissed = Box(0)
    let windows = Box<[Bool]>([])

    func prepareVoiceMode(_ call: WakeActivation) async { prepared.update { $0.append(call) } }
    func voiceLevelChanged(_ level: Float) { levels.update { $0.append(level) } }
    func dismissPreparedVoiceMode() async { dismissed.update { $0 += 1 } }
    func openVoiceMode(_ activation: WakeActivation) async { activations.update { $0.append(activation) } }
    func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async { windows.update { $0.append(isOpen) } }
}

/// Waits (briefly) for asynchronous work to reach a condition.
private func eventually(_ condition: () async -> Bool, timeout: Duration = SignalWait.limit) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@Suite("WakeListener")
struct WakeListenerTests {
    let audio = FakeWakeAudio()
    let handler = FakeWakeHandler()
    let clock = ManualWakeClock()

    private func listener(
        enabled: Bool = true,
        recognizer: FakeWakeRecognizer = FakeWakeRecognizer(),
        soundPlaying: (@Sendable () async -> Bool?)? = nil
    ) -> WakeListener {
        WakeListener(
            settings: WakeSettings(isEnabled: enabled, phrases: ["Versailles", "Oi Versailles"], preferredLanguages: ["pt-BR"]),
            audio: audio,
            recognizer: recognizer,
            handler: handler,
            locale: "pt-BR",
            configuration: WakeListenerConfiguration(
                gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero),
                tickInterval: nil
            ),
            clock: clock,
            soundPlaying: soundPlaying
        )
    }

    @Test("what played while the request was said goes with it, though it is over by the end", arguments: [
        (true as Bool?, true), (nil, true), (false, false),
    ])
    func soundDuringTheSentence(plays: Bool?, counts: Bool) async throws {
        let playing = Box<Bool?>(plays), reads = Box(0)
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer, soundPlaying: { reads.update { $0 += 1 }; return playing.value })
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        #expect(await eventually { reads.value > 0 })
        try? await Task.sleep(for: .milliseconds(20))
        playing.value = false
        clock.advance(by: .seconds(1))
        session.say("Versailles, manda oi pra Ana", isFinal: true)
        #expect(await eventually { handler.activations.value.count == 1 })
        #expect(handler.activations.value.first?.soundWhileSaid == counts)
        await listener.shutdown()
    }

    @Test("a sound just before the voice counts, and one long before does not", arguments: [(Duration.milliseconds(1_500), true), (.seconds(5), false)])
    func soundBeforeTheSentence(gap: Duration, counts: Bool) async throws {
        let playing = Box<Bool?>(true), reads = Box(0)
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer, soundPlaying: { reads.update { $0 += 1 }; return playing.value })
        await listener.start()
        #expect(await eventually { audio.isOpen })
        #expect(await eventually { audio.send(level: 0.001); return reads.value > 0 })
        try? await Task.sleep(for: .milliseconds(20))
        playing.value = false
        clock.advance(by: gap)
        let session = try #require(await speakUntilRecognizing(recognizer))
        session.say("Versailles, manda oi pra Ana", isFinal: true)
        #expect(await eventually { handler.activations.value.count == 1 })
        #expect(handler.activations.value.first?.soundWhileSaid == counts)
        await listener.shutdown()
    }

    @Test func whenTheWordsWereSaidGoesWithTheCall() async throws {
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer, soundPlaying: { true })
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        session.say("Versailles, fecha", isFinal: false, wordTimes: [1, 2, 3])
        session.say("Versailles, fecha o YouTube", isFinal: true, wordTimes: [1, 2, 3, 4, 5])
        #expect(await eventually { handler.activations.value.count == 1 })
        #expect(handler.activations.value.first?.wordTimes == [1, 2, 3, 4, 5])
        await listener.shutdown()
    }

    @Test("a call still being said goes with what is known of this Mac's sound", arguments: [(true as Bool?, true), (nil, true), (false, false)])
    func soundOfACallStillBeingSaid(plays: Bool?, counts: Bool) async throws {
        let reads = Box(0)
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer, soundPlaying: { reads.update { $0 += 1 }; return plays })
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        clock.advance(by: .milliseconds(200))
        let before = reads.value
        #expect(await eventually { audio.send(level: 0.3); return reads.value > before })
        try? await Task.sleep(for: .milliseconds(20))
        #expect(handler.levels.value.isEmpty, "the level goes nowhere before the name")
        session.say("Versailles, abre", isFinal: false, wordTimes: [1, 2, 3])
        #expect(await eventually { handler.prepared.value.count == 1 })
        #expect(handler.prepared.value.first?.soundWhileSaid == counts)
        #expect(handler.prepared.value.first?.wordTimes == [1, 2, 3])
        #expect(await eventually { audio.send(level: 0.25); return handler.levels.value.last == 0.25 })
        session.say("Versailles é lindo", isFinal: false)
        #expect(await eventually { handler.dismissed.value == 1 })
        let told = handler.levels.value.count
        for _ in 0..<5 { audio.send(level: 0.3) }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(handler.levels.value.count == told)
        await listener.shutdown()
    }

    @Test func soundNobodyReadYetIsUnknown() async throws {
        let recognizer = FakeWakeRecognizer(), never = AsyncStream<Void>.makeStream()
        let listener = listener(recognizer: recognizer, soundPlaying: { for await _ in never.stream {}; return false })
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        session.say("Versailles", isFinal: false)
        #expect(await eventually { handler.prepared.value.count == 1 }, "the words do not wait for the reading")
        #expect(handler.prepared.value.first?.soundWhileSaid == nil)
        never.continuation.finish()
        await listener.shutdown()
    }

    /// Speaks loud buffers until the recognizer has a session.
    private func speakUntilRecognizing(_ recognizer: FakeWakeRecognizer) async -> FakeWakeSession? {
        var marker: UInt8 = 100
        let started = await eventually {
            audio.send(level: 0.3, marker: marker)
            marker &+= 1
            return !recognizer.sessions.value.isEmpty
        }
        return started ? recognizer.sessions.value.first : nil
    }

    @Test func turnedOffItNeverOpensTheMicrophone() async {
        let recognizer = FakeWakeRecognizer()
        let listener = listener(enabled: false, recognizer: recognizer)
        await listener.start()
        await listener.requestStarted()
        await listener.requestFinished()
        await listener.settle()
        #expect(audio.starts.value == 0)
        #expect(recognizer.sessions.value.isEmpty)
        #expect(await listener.state == .disabled)
    }

    @Test func aCallOpensSpeechModeWithTheRequest() async throws {
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer)
        await listener.start()
        #expect(await eventually { audio.isOpen })

        // Quiet room: buffers go to the pre-roll only.
        for marker in UInt8(1)...UInt8(5) { audio.send(level: 0.001, marker: marker) }
        let session = try #require(await speakUntilRecognizing(recognizer))

        // The recognizer heard the audio from before the gate opened, in order.
        #expect(await eventually { session.appended.value.count >= 6 })
        let markers = session.appended.value.prefix(6).compactMap(\.data.first)
        #expect(Array(markers.prefix(5)) == [1, 2, 3, 4, 5])
        #expect(recognizer.lastPhrases.value == ["Versailles", "Oi Versailles"])
        #expect(recognizer.lastLocale.value == "pt-BR")

        session.say("Versailles", isFinal: false)
        #expect(await eventually { handler.prepared.value.count == 1 })
        session.say("Versailles, abre o YouTube", isFinal: true)
        #expect(await eventually { handler.activations.value.count == 1 })
        var call = handler.activations.value.first
        #expect(call?.voiceSince != nil)
        call?.voiceSince = nil
        call?.voiceLevel = nil
        #expect(call == WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o YouTube"))
        await listener.settle()
        #expect(session.cancelled.value)
        #expect(!audio.isOpen)
        #expect(await listener.state == .busy)

        // After the request the microphone comes back with the open window.
        await listener.requestFinished()
        await listener.settle()
        #expect(audio.isOpen)
        #expect(handler.windows.value == [true])
    }

    @Test func aMentionStopsTheRecognizerWithoutCalling() async throws {
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer)
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        session.say("o time do Versailles", isFinal: false)
        #expect(await eventually { session.cancelled.value })
        #expect(handler.activations.value.isEmpty)
        #expect(await listener.state == .ignoring)
        #expect(audio.isOpen)
    }

    @Test func aRecognizerOffTheDeviceIsNeverStarted() async {
        let recognizer = FakeWakeRecognizer(isOnDevice: false)
        let listener = listener(recognizer: recognizer)
        await listener.start()
        #expect(await eventually { audio.isOpen })
        for _ in 0..<20 { audio.send(level: 0.3) }
        #expect(await eventually { await listener.state == .ignoring })
        #expect(recognizer.sessions.value.isEmpty)
        #expect(handler.activations.value.isEmpty)
    }

    @Test func turningOffClosesTheMicrophone() async throws {
        let recognizer = FakeWakeRecognizer()
        let listener = listener(recognizer: recognizer)
        await listener.start()
        #expect(await eventually { audio.isOpen })
        let session = try #require(await speakUntilRecognizing(recognizer))
        var off = await listener.settings
        off.isEnabled = false
        await listener.update(settings: off)
        await listener.settle()
        #expect(!audio.isOpen)
        #expect(session.cancelled.value)
        #expect(await listener.state == .disabled)
        #expect(audio.send(level: 0.3) == false)
    }
}
