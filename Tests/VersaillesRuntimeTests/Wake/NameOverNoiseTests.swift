import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// A stream the test feeds one element at a time: ``send(_:)`` returns once the consumer is done with it.
final class PacedStream<Element: Sendable>: @unchecked Sendable {
    private struct State {
        var element: Element?
        var consumer: CheckedContinuation<Element?, Never>?
        var sender: CheckedContinuation<Void, Never>?
        var isClosed = false
    }
    private let state = Box(State())

    /// What the consumer calls for its next element: it is done with the one before.
    func next() async -> Element? {
        await withCheckedContinuation { consumer in
            var sender: CheckedContinuation<Void, Never>?
            var isClosed = false
            state.update { state in
                (sender, state.sender) = (state.sender, nil)
                isClosed = state.isClosed
                if !isClosed { state.consumer = consumer }
            }
            if isClosed { consumer.resume(returning: nil) }
            sender?.resume()
        }
    }

    func send(_ element: Element) async {
        guard await eventually({ self.state.value.consumer != nil || self.state.value.isClosed }) else { return }
        await withCheckedContinuation { sender in
            var consumer: CheckedContinuation<Element?, Never>?
            state.update { state in
                (consumer, state.consumer) = (state.consumer, nil)
                if consumer != nil { state.sender = sender }
            }
            if let consumer { consumer.resume(returning: element) } else { sender.resume() }
        }
    }

    func close() {
        var consumer: CheckedContinuation<Element?, Never>?, sender: CheckedContinuation<Void, Never>?
        state.update { state in
            (consumer, state.consumer) = (state.consumer, nil)
            (sender, state.sender) = (state.sender, nil)
            state.isClosed = true
        }
        consumer?.resume(returning: nil)
        sender?.resume()
    }
}

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + SignalWait.limit
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

final class RoomMicrophone: WakeAudioSource, @unchecked Sendable {
    let current = Box<PacedStream<WakeAudioFrame>?>(nil)
    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        let paced = PacedStream<WakeAudioFrame>()
        current.value = paced
        return AsyncStream(unfolding: { await paced.next() })
    }
    func stopWakeListening() async {
        current.value?.close()
        current.value = nil
    }
}

final class RoomSession: SpeechToTextSession, @unchecked Sendable {
    /// When the first audio it was given begins: the pre-roll is part of it.
    let hearsFrom = Box<Duration?>(nil)
    let heardUntil = Box(Duration.zero)
    let paced = PacedStream<Transcript>()
    let isFinishing = Box(false), isOver = Box(false)
    var lastText = ""
    var transcripts: AsyncThrowingStream<Transcript, Error> { AsyncThrowingStream(unfolding: { [paced] in await paced.next() }) }
    /// As Apple's session does: audio after the end was asked for is an error.
    func append(_ chunk: AudioChunk) async throws {
        if isFinishing.value { throw VersaillesError.providerUnavailable("input is closed") }
        heardUntil.value = .nanoseconds(Int64(chunk.hostTimeNanos))
        hearsFrom.update { $0 = $0 ?? .nanoseconds(Int64(chunk.hostTimeNanos)) - Room.step }
    }
    func finishInput() async throws { isFinishing.value = true }
    func cancel() async {
        isOver.value = true
        paced.close()
    }
    func say(_ text: String, isFinal: Bool) async {
        let now = Date()
        await paced.send(Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", confidence: nil,
                                    startedAt: now, updatedAt: now, providerID: "fake"))
    }
}

final class RoomRecognizer: WakeRecognizer, @unchecked Sendable {
    let isOnDevice = true
    let sessions = Box<[RoomSession]>([])
    func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws -> any SpeechToTextSession {
        let session = RoomSession()
        sessions.update { $0.append(session) }
        return session
    }
}

/// A room with a sound that does not stop and somebody in it: the real listener, a microphone and a recognizer that hear
/// the same words, and time by hand.
final class Room {
    static let step = Duration.milliseconds(80)
    /// Apple's recognizer writes in blocks: the first after two of these, then one at a time (measured with real audio).
    static let block = Duration.milliseconds(960)

    struct Word { var text: String; var from: Duration; var to: Duration; var loudness: Float = 1 }

    let microphone = RoomMicrophone(), handler = FakeWakeHandler(), clock = ManualWakeClock()
    let time = Box(Duration.zero)
    let recognizer = RoomRecognizer()
    let listener: WakeListener
    let reports = Box<[WakeListenerReport]>([]), refusals = Box<[WakeRefusal]>([])
    let sound: (Duration) -> Float
    let voice: Float
    var words: [Word] = []
    private(set) var openedAt: Duration?
    private var frames: [WakeAudioFrame] = []

    /// `window`: whether the listening goes on after a request without the name.
    init(voice: Float, window: Bool = true, soundPlaying: (@Sendable () async -> Bool?)? = nil,
         mayRunAtAPause: (@Sendable (String) -> Bool)? = nil, sound: @escaping (Duration) -> Float) {
        self.voice = voice
        self.sound = sound
        listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles", "Oi Versailles"], followUpEnabled: window,
                                   preferredLanguages: ["pt-BR"]),
            audio: microphone, recognizer: recognizer, handler: handler, locale: "pt-BR",
            configuration: WakeListenerConfiguration(tickInterval: nil), clock: clock, soundPlaying: soundPlaying,
            onRefusal: { [refusals] refusal in refusals.update { $0.append(refusal) } }, mayRunAtAPause: mayRunAtAPause,
            onReport: { [reports] report in reports.update { $0.append(report) } })
    }

    /// A fan: the same level but for a slow swing and what any noise varies.
    static func fan(_ level: Float) -> (Duration) -> Float {
        { time in
            let steps = Double(time / step)
            return level * Float(1 + 0.1 * sin(steps / 9) + 0.06 * sin(steps * 2.7))
        }
    }

    /// Music with a beat, twice a second, and louder and softer parts.
    static func music(_ level: Float) -> (Duration) -> Float {
        { time in
            let seconds = time / .seconds(1), beat = (seconds * 2).truncatingRemainder(dividingBy: 1)
            return level * Float((0.6 + 0.9 * exp(-beat * 4)) * (1 + 0.3 * sin(seconds / 5)))
        }
    }

    /// Says `sentence` from `start`, a word after the other; "…" is a pause of 600 ms, "·" one of 350 ms and "300" one of that many.
    /// `pace`: how much longer each word takes. Returns when it ends.
    @discardableResult
    func say(_ sentence: String, at start: Duration, loudness: Float = 1, pace: Double = 1) -> Duration {
        var at = start
        for word in sentence.split(separator: " ").map(String.init) {
            if word == "…" { at += .milliseconds(600); continue }
            if word == "·" { at += .milliseconds(350); continue }
            if let pause = Int(word) { at += .milliseconds(pause - 40); continue }
            let end = at + .milliseconds(max(200, word.count * 75)) * pace
            words.append(Word(text: word, from: at, to: end, loudness: loudness))
            at = end + .milliseconds(40)
        }
        return at - .milliseconds(40)
    }

    private func level(at time: Duration) -> Float {
        let noise = sound(time)
        guard let word = words.first(where: { $0.from <= time && time < $0.to }) else { return noise }
        // Syllables: loud, less loud, nearly nothing.
        let shape: [Float] = [1, 1.2, 0.6, 0.25]
        let said = voice * word.loudness * shape[Int((time - word.from) / Self.step) % shape.count]
        return (noise * noise + said * said).squareRoot()
    }

    /// What happened, for a failure.
    var story: String {
        let left = reports.value.compactMap { report -> String? in
            if case let .left(state, reason, time, _) = report { return "\(state) by=\(reason) after=\(time)" }
            return nil
        }
        return "\(left); refused \(refusals.value.map { "\($0.text) (\($0.reason))" }); heard \(recognizer.sessions.value.map(\.lastText))"
    }

    func open() async {
        await listener.start()
        _ = await eventually { self.microphone.current.value != nil }
    }

    /// Lets time pass until `end`, or until the app opens.
    func run(until end: Duration) async {
        var steps = 0
        while time.value < end, openedAt == nil {
            let frame = nextFrame()
            await microphone.current.value?.send(frame)
            await hear(at: time.value)
            steps += 1
            if steps.isMultiple(of: 2) { await listener.tick() }
            // The call is on its way to the app: time waits for it.
            if await listener.state == .busy { _ = await eventually { !self.handler.activations.value.isEmpty } }
            if !handler.activations.value.isEmpty { openedAt = time.value }
        }
    }

    private func nextFrame() -> WakeAudioFrame {
        time.update { $0 += Self.step }
        clock.advance(by: Self.step)
        // The time of a buffer is when it ends, rounded as a real clock rounds it: up in one, down in the next.
        let rounded = UInt64(Int(time.value / Self.step) % 2)
        let chunk = AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                               data: Data(count: 2_560), hostTimeNanos: UInt64(time.value / .nanoseconds(1)) + rounded)
        return WakeAudioFrame(chunk: chunk, level: level(at: time.value))
    }

    /// Lets time pass until `end` as in the app: each call runs for `request`, and the listening comes back with all that was heard
    /// since its last word, as `MicrophoneTail` keeps it. `isTaken`: whether the app does what it is asked.
    func live(until end: Duration, request: Duration = .milliseconds(480), isTaken: Bool = true) async -> [(call: WakeActivation, at: Duration)] {
        var calls: [(call: WakeActivation, at: Duration)] = [], steps = 0
        while time.value < end {
            let frame = nextFrame()
            if await listener.state == .busy {
                frames.append(frame)
                guard let last = calls.last, time.value - last.at >= request else { continue }
                if isTaken { await listener.requestFinished() } else { await listener.requestDismissed() }
                await listener.settle()
                _ = await eventually { self.microphone.current.value != nil }
                let missed = frames
                frames = []
                for var frame in missed {
                    let at = Duration.nanoseconds(Int64(frame.chunk.hostTimeNanos))
                    frame.age = max(.zero, time.value - at)
                    await microphone.current.value?.send(frame)
                    await hear(at: at)
                }
            } else {
                await microphone.current.value?.send(frame)
                await hear(at: time.value)
            }
            steps += 1
            if steps.isMultiple(of: 2) { await listener.tick() }
            guard await listener.state == .busy else { continue }
            _ = await eventually { self.handler.activations.value.count > calls.count }
            if let call = handler.activations.value.last { calls.append((call, time.value)) }
            await listener.settle()
        }
        return calls
    }

    private func hear(at now: Duration) async {
        guard await listener.state == .recognizing else { return }
        _ = await eventually { self.recognizer.sessions.value.last?.isOver.value == false }
        guard let session = recognizer.sessions.value.last, !session.isOver.value else { return }
        // Given all the audio up to now, or time by hand would run ahead of it.
        _ = await eventually { session.heardUntil.value >= now || session.isFinishing.value || session.isOver.value }
        guard let hearsFrom = session.hearsFrom.value else { return }
        let isFinal = session.isFinishing.value
        let blocks = Int((now - hearsFrom) / Self.block)
        guard isFinal || blocks >= 2 else { return }
        let written = isFinal ? now : hearsFrom + Self.block * blocks
        let heard = words.filter { $0.from >= hearsFrom && $0.to <= written }.map(\.text).joined(separator: " ")
        guard !heard.isEmpty, isFinal || heard != session.lastText else { return }
        session.lastText = heard
        await session.say(heard, isFinal: isFinal)
    }
}

/// Whole sequences, with a sound that goes on around the person.
@Suite("The name with noise around")
struct NameOverNoiseTests {
    @Test("said once over a fan that was on from the start", arguments: [Float(0.0126), 0.02, 0.03])
    func onceOverAFan(level: Float) async throws {
        let room = Room(voice: level * 5, sound: Room.fan(level))
        await room.open()
        let end = room.say("Versailles", at: .seconds(6))
        await room.run(until: .seconds(30))
        let opened = try #require(room.openedAt, "\(room.story)")
        #expect(opened - end <= .milliseconds(1_300), "\(opened - end) after the name")
        let calls = room.handler.activations.value
        #expect(calls.count == 1 && calls[0].source == .wakePhrase && calls[0].phrase == "Versailles" && calls[0].request == nil, "\(calls)")
    }

    @Test func threeTimesInARowOverAFan() async throws {
        let room = Room(voice: 0.06, sound: Room.fan(0.0126))
        await room.open()
        let end = room.say("Versailles oi Versailles Versailles", at: .seconds(1))
        await room.run(until: .seconds(30))
        let opened = try #require(room.openedAt, "\(room.story)")
        #expect(opened - end <= .milliseconds(1_300), "\(opened - end) after the last name")
        #expect(room.handler.activations.value.first?.request == nil)
    }

    @Test("over music that plays all the time", arguments: ["Versailles", "Oi Versailles", "Versailles abre o YouTube"])
    func overMusic(sentence: String) async throws {
        let room = Room(voice: 0.16, sound: Room.music(0.04))
        await room.open()
        let end = room.say(sentence, at: .seconds(60))
        await room.run(until: .seconds(90))
        let opened = try #require(room.openedAt, "\(room.story)")
        #expect(opened >= .seconds(60) && opened - end <= .milliseconds(2_600), "\(opened - end) after the call")
        #expect(room.handler.activations.value.first?.request == (sentence.hasSuffix("YouTube") ? "abre o YouTube" : nil))
    }

    @Test func aRequestWithoutTheNameInTheOpenWindowOverAFan() async throws {
        let room = Room(voice: 0.06, sound: Room.fan(0.0126))
        await room.open()
        await room.listener.requestStarted()
        await room.listener.settle()
        await room.listener.requestFinished()
        _ = await eventually { room.microphone.current.value != nil }
        let end = room.say("agora aumenta o volume", at: .seconds(8))
        await room.run(until: .seconds(40))
        let opened = try #require(room.openedAt, "\(room.story)")
        #expect(opened - end <= .milliseconds(2_000), "\(opened - end) after the request")
        #expect(room.handler.activations.value.first?.request == "agora aumenta o volume")
    }

    @Test("a long conversation without a call opens nothing, and the call after it does", arguments: [false, true])
    func aLongConversation(overMusic: Bool) async throws {
        let room = Room(voice: overMusic ? 0.16 : 0.06, sound: overMusic ? Room.music(0.04) : Room.fan(0.0126))
        await room.open()
        var at = Duration.seconds(3)
        for sentence in Array(repeating: [
            "ontem eu fui ao mercado e encontrei a Marina", "ela disse que o Versailles é lindo … no verão",
            "o Versailles recebeu muita gente", "Versailles é uma cidade perto de Paris", "e depois falamos do trabalho",
        ], count: 6).flatMap(\.self) {
            at = room.say(sentence, at: at) + .milliseconds(900)
        }
        await room.run(until: at + .seconds(12))
        #expect(room.openedAt == nil, "opened with \(room.handler.activations.value)")
        let end = room.say("Versailles", at: at + .seconds(12))
        await room.run(until: end + .seconds(5))
        #expect(room.openedAt != nil)
    }

    @Test func hoursOfMusicCostFewChecks() async {
        let room = Room(voice: 0, sound: Room.music(0.04))
        await room.open()
        await room.run(until: .seconds(600))
        #expect(room.openedAt == nil)
        #expect(room.recognizer.sessions.value.count <= 63)
    }

    @Test func aShortPauseInTheMiddleOfARequestIsNotItsEnd() async throws {
        let room = Room(voice: 0.16, sound: Room.music(0.04))
        await room.open()
        room.say("Versailles manda um oi … pra Ana", at: .seconds(30))
        await room.run(until: .seconds(60))
        _ = try #require(room.openedAt, "\(room.story)")
        #expect(room.handler.activations.value.first?.request == "manda um oi pra Ana")
    }

    @Test("the name said after somebody else's words, in the same check", arguments: [
        ("e a chuva volta amanhã no litoral", Float(0.25), "Versailles"),
        ("depois a gente conversa melhor ·", 1, "Versailles abre o YouTube"),
    ])
    func afterOtherWords(before: String, loudness: Float, call: String) async throws {
        let room = Room(voice: 0.12, sound: Room.fan(0.004))
        await room.open()
        // The room is known by now; then the words and the call come with no silence that ends the voice.
        let middle = room.say(before, at: .seconds(4), loudness: loudness)
        let end = room.say(call, at: middle + .milliseconds(before.hasSuffix("·") ? 0 : 40))
        await room.run(until: end + .seconds(5))
        let activation = try #require(room.handler.activations.value.first)
        #expect(activation.phrase == "Versailles")
        #expect(activation.request == (call.hasSuffix("YouTube") ? "abre o YouTube" : nil))
        #expect(room.refusals.value.contains { !$0.text.isEmpty && $0.reason != .noName })
    }

    @Test("the name in the middle of a sentence stays a mention, whatever the pauses and the stress", arguments: [
        "a gente foi a Versailles no domingo", "eu gosto do palácio · de Versailles", "lá em Paris · o Versailles é lindo",
        "o museu · Versailles recebeu muita gente",
    ])
    func aMention(sentence: String) async {
        let room = Room(voice: 0.12, sound: Room.fan(0.004))
        await room.open()
        let end = room.say(sentence, at: .seconds(4))
        await room.run(until: end + .seconds(6))
        #expect(room.openedAt == nil, "opened with \(room.handler.activations.value)")
    }

    @Test func eachStateSaysWhyItEnded() async throws {
        let room = Room(voice: 0.16, sound: Room.music(0.04))
        await room.open()
        room.say("Versailles", at: .seconds(20))
        await room.run(until: .seconds(40))
        _ = try #require(room.openedAt, "\(room.story)")
        let left = room.reports.value.compactMap { report -> (WakeListeningState, WakeChangeReason, WakeGateLevels)? in
            if case let .left(state, reason, _, levels) = report { return (state, reason, levels) }
            return nil
        }
        #expect(left.last?.0 == .recognizing && left.last?.1 == .text)
        #expect(left.last.map { $0.2.floor > 0.01 && $0.2.onset > $0.2.hold && $0.2.hold > $0.2.floor } == true)
        // As many reasons as states.
        #expect(left.count == room.reports.value.count { if case .state = $0 { true } else { false } })
    }
}
