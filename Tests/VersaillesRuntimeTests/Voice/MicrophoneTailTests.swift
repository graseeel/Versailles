import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
/// Of the first millisecond of the tests, on the clock of the audio.
private let origin: UInt64 = 9_000_000_000

private func moment(_ ms: Int) -> UInt64 { origin + UInt64(ms) * 1_000_000 }

/// The room from one millisecond to another. Every sample says when it was heard, so a seam cannot hide anything.
private func room(_ from: Int, _ to: Int) -> AudioChunk {
    let samples = (from * 16..<to * 16).map { Int16($0 % 30_000) }
    return AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: moment(to))
}

private func samples(_ chunks: [AudioChunk]) -> [Int] {
    chunks.flatMap { chunk in
        chunk.data.withUnsafeBytes { bytes in
            (0..<bytes.count / 2).map { Int(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
        }
    }
}

private func all(_ from: Int, _ to: Int) -> [Int] { Array(from * 16..<to * 16) }

private func eventually(_ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + SignalWait.limit
    while ContinuousClock.now < deadline, !Task.isCancelled {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(2))
    }
    return await condition()
}

@Suite("Voice: from one microphone to the next")
struct MicrophoneTailTests {
    private let time = Box(moment(0))
    private let playing = Box<Bool?>(false)
    private let tail: MicrophoneTail

    init() {
        tail = MicrophoneTail(now: { [time] in time.value }, soundPlaying: { [playing] in playing.value })
        tail.keep(true)
    }

    /// The microphone of the name hears the room up to `ms`, 80 ms at a time.
    private func wake(from start: Int = 0, to ms: Int, isRead: Bool = true) {
        for from in stride(from: start, to: ms, by: 80) {
            _ = tail.take(room(from, from + 80), level: 0.1, from: .wake, keeps: true, isRead: isRead)
        }
    }

    private func request(_ from: Int, _ to: Int, keeps: Bool = false) -> [AudioChunk] {
        tail.take(room(from, to), level: 0.1, from: .request, keeps: keeps).map(\.chunk)
    }

    @Test func theNextStartsWhereTheOneBeforeWas() {
        wake(to: 800)
        tail.begin(at: moment(500))
        tail.opening(.request)
        let heard = request(770, 850) + request(850, 930)
        #expect(samples(heard) == all(500, 930), "every sample once, in order")
        #expect(heard.last?.hostTimeNanos == moment(930))
        for (one, next) in zip(heard, heard.dropFirst()) {
            let start = Double(next.hostTimeNanos) - Double(next.data.count / 2) / 16_000 * 1e9
            #expect(abs(start - Double(one.hostTimeNanos)) < 100_000, "the moments of the words stay right over the seam")
        }
    }

    @Test func theOneBeforeGoesOnUntilItReachesTheNext() async {
        wake(to: 800)
        tail.begin(at: moment(700))
        tail.opening(.request)
        let released = Box(false)
        let waiting = Task { [tail] in await tail.joined(); released.value = true }
        // Its first sound is of 840: up to there only the other one heard.
        #expect(request(840, 920).isEmpty)
        #expect(!released.value, "closing it now would lose what it is still hearing")
        wake(from: 800, to: 880, isRead: false)
        #expect(samples(request(920, 1_000)) == all(700, 1_000))
        await waiting.value
        #expect(released.value)
        wake(from: 880, to: 960, isRead: false)
        #expect(samples(request(1_000, 1_080)) == all(1_000, 1_080), "the one before is no longer listened to")
    }

    @Test func aHoleIsNotJoined() {
        wake(to: 800)
        tail.opening(.request)
        #expect(samples(request(1_000, 1_320)) == all(1_000, 1_320), "\"abre o\", and then \"Tube\", is another request")
    }

    @Test func aMicrophoneThatClosesGivesWhatItHeld() {
        wake(to: 800)
        tail.begin(at: moment(720))
        tail.opening(.request)
        #expect(request(860, 940).isEmpty)
        #expect(samples(tail.closed(.request).map(\.chunk)) == all(860, 940), "a key let go early keeps what was said")
    }

    @Test func aMicrophoneThatDoesNotOpenChangesNothing() async {
        wake(to: 400)
        tail.begin(at: moment(0))
        tail.opening(.request)
        tail.closed(.request)
        await tail.joined()
        wake(from: 400, to: 800)
        tail.opening(.request)
        #expect(samples(request(800, 880)) == all(0, 880))
    }

    @Test func thePressTakesTheMomentBeforeItAndNoMore() {
        wake(to: 1_600)
        time.value = moment(1_600)
        tail.beginAtThePress()
        tail.opening(.request)
        #expect(samples(request(1_600, 1_680)) == all(1_450, 1_680), "not the talk before the key went down")
    }

    @Test func whatWasReadAlreadyNeverComesBack() {
        _ = tail.take(room(0, 800), level: 0.1, from: .request, keeps: true)
        tail.begin(at: moment(600))
        tail.begin(at: moment(300))
        tail.opening(.wake)
        let heard = tail.take(room(720, 880), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(600, 880))
    }

    /// The words of a request are taken by whoever reads them: nothing of them is kept.
    @Test func aRequestIsNotKept() {
        tail.opening(.request)
        _ = request(0, 400)
        _ = request(400, 800)
        tail.opening(.wake)
        let heard = tail.take(room(780, 860), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(780, 860))
    }

    @Test func theAssistantsVoiceIsNeverHandedOn() {
        _ = tail.take(room(0, 400), level: 0.1, from: .request, keeps: true)
        time.value = moment(400)
        tail.assistantSpeaks(true)
        #expect(tail.isHearingTheAssistant)
        _ = tail.take(room(400, 1_000), level: 0.3, from: .request, keeps: true)
        time.value = moment(1_000)
        tail.assistantSpeaks(false)
        #expect(tail.isHearingTheAssistant, "the loudspeaker still plays its last word")
        _ = tail.take(room(1_000, 1_600), level: 0.2, from: .request, keeps: true)
        tail.opening(.wake)
        let heard = tail.take(room(1_600, 1_680), level: 0.1, from: .wake, keeps: true)
        #expect(samples(heard.map(\.chunk)) == all(1_400, 1_680), "0.4 s after the reply, and on")
        time.value = moment(1_400)
        #expect(!tail.isHearingTheAssistant)
    }

    @Test func itKeepsAFewSecondsAndForgetsAtTheEnd() {
        wake(to: 20_000)
        tail.begin(at: moment(0))
        tail.opening(.request)
        let kept = samples(request(20_000, 20_080)).count / 16
        #expect(kept <= 4_160 && kept >= 4_000)
        // The last microphone closed, with none on the way.
        tail.opening(.wake)
        wake(from: 20_080, to: 20_400)
        tail.closed(.wake)
        tail.opening(.request)
        #expect(samples(request(20_400, 20_480)).count == 80 * 16)
    }

    @Test func withTheNameOffNothingIsKept() {
        wake(to: 400)
        tail.keep(false)
        #expect(!tail.isKept)
        tail.opening(.request)
        #expect(samples(request(400, 480)).count == 80 * 16)
    }

    @Test("sound of this Mac while only the line listened", arguments: [(false, false), (true, true), (nil, true)] as [(Bool?, Bool)])
    func soundMeanwhile(reading: Bool?, mayHaveSounded: Bool) async {
        playing.value = reading
        #expect(tail.mayHaveSounded(since: moment(0)), "nobody read it yet")
        _ = tail.take(room(0, 80), level: 0.1, from: .request, keeps: true)
        #expect(await eventually { tail.mayHaveSounded(since: moment(0)) == mayHaveSounded })
        #expect(tail.mayHaveSounded(since: moment(500)), "nothing was read since")
    }

    /// Read out while the microphone of its answer gets ready.
    @Test func aQuestionReadOutIsNotHandedToWhoWaitsForItsAnswer() {
        tail.assistantSpeaks(true)
        tail.opening(.request)
        _ = tail.take(room(0, 400), level: 0.1, from: .request, keeps: true, isRead: false)
        time.value = moment(400)
        tail.assistantSpeaks(false)
        _ = tail.take(room(400, 840), level: 0.1, from: .request, keeps: true, isRead: false)
        tail.opening(.request)
        #expect(samples(request(840, 920)) == all(800, 920), "nor its echo")
    }

    /// The recognizer of the answer was slow: the key came up before anybody listened.
    @Test func whatIsSaidAfterTheReleaseIsNotSaidWithTheKey() {
        for from in stride(from: 0, to: 2_000, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .request, keeps: true) }
        time.value = moment(1_000)
        tail.beginAtThePress()
        time.value = moment(1_500)
        tail.endAtTheRelease()
        tail.opening(.request)
        #expect(samples(request(2_000, 2_080)) == all(850, 1_750), "with the end of the last word")
        // Ready in time: whoever listens stops by itself, and nothing is left for the next one.
        tail.endAtTheRelease()
        tail.opening(.wake)
        #expect(samples(tail.take(room(2_080, 2_160), level: 0.1, from: .wake, keeps: true).map(\.chunk)) == all(2_080, 2_160).map { $0 % 30_000 })
    }

    /// A Bluetooth headset: what was said at the release comes out of it 0.2 s later.
    @Test func whatALateMicrophoneStillBringsAtTheReleaseWasSaidWithTheKey() {
        let time = time, tail = MicrophoneTail(now: { time.value }, latency: { .milliseconds(200) })
        tail.keep(true)
        time.value = moment(1_000)
        tail.beginAtThePress()
        #expect(tail.releasedAt == nil)
        tail.opening(.request)
        _ = tail.take(room(1_000, 1_400), level: 0.1, from: .request, keeps: true, isRead: false)
        time.value = moment(1_400)
        tail.endAtTheRelease()
        #expect(tail.releasedAt == moment(1_400))
        tail.opening(.request)
        let heard = tail.take(room(1_400, 2_400), level: 0.1, from: .request, keeps: false).map(\.chunk)
        #expect(samples(heard) == all(1_000, 1_850), "0.2 s on the way and 0.25 s more")
        #expect(SharedMicrophone(LateMicrophone(), tail: tail).requests.latency == .milliseconds(200))
    }

    /// A video of half a second, between two of the readings made in a quiet room.
    @Test func aShortSoundIsNoticedByWhatTheMicrophoneHears() async {
        _ = tail.take(room(0, 80), level: 0, from: .request, keeps: true)
        #expect(await eventually { !tail.mayHaveSounded(since: moment(0)) })
        playing.value = true
        for from in stride(from: 240, to: 720, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .request, keeps: true) }
        #expect(await eventually { tail.mayHaveSounded(since: moment(0)) }, "words said over it were not said in silence")
        playing.value = false
    }

    @Test func aReplyIsAnnouncedByTheLoudspeakers() async throws {
        let speakers = AssistantSpeakers(FakeAudioOutput(), tail: tail)
        #expect(!tail.isHearingTheAssistant)
        try await speakers.play(AsyncThrowingStream { $0.finish() })
        #expect(tail.isHearingTheAssistant)
        time.value = moment(400)
        #expect(!tail.isHearingTheAssistant)
    }
}

/// A microphone the test speaks into, counting how often it was opened.
private final class CountedMicrophone: AudioInput, @unchecked Sendable {
    let log = Box<[String]>([])
    let fails = Box(false)
    private let output = Box<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(nil)

    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        if fails.value { throw VersaillesError.providerUnavailable("no device") }
        let (stream, output) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        self.output.value = output
        log.update { $0.append("open") }
        return stream
    }
    func stop() async {
        let open = output.value
        output.value = nil
        guard let open else { return }
        open.finish()
        log.update { $0.append("close") }
    }
    func hear(_ from: Int, _ to: Int) { _ = output.value?.yield(room(from, to)) }
    var opens: [String] { log.value }
}

/// Whoever listens, and what reached them.
private final class Ear: @unchecked Sendable {
    private let chunks = Box<[AudioChunk]>([])
    private let over = Box(false)
    init(_ stream: AsyncThrowingStream<AudioChunk, Error>) {
        Task { [chunks, over] in
            do { for try await chunk in stream { chunks.update { $0.append(chunk) } } } catch {}
            over.value = true
        }
    }
    var heard: [Int] { samples(chunks.value) }
    var isOver: Bool { over.value }
}

@Suite("Voice: one microphone, and who listens to it")
struct SharedMicrophoneTests {
    private let device = CountedMicrophone()
    private let tail = MicrophoneTail(now: { moment(0) })
    private let limits = AsyncStream<Void>.makeStream()
    private let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)

    private func shared(mayOpen: Bool = true) -> SharedMicrophone {
        SharedMicrophone(device, tail: tail, mayOpen: { mayOpen }, sleep: { [stream = limits.stream] _ in
            for await _ in stream { return }
            throw CancellationError()
        })
    }

    @Test func theAnswerHeldGoesOnWithTheSameMicrophone() async throws {
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { stop.heard == all(0, 80) })
        await shared.commands.stop(leavingItFor: .heldAnswer)
        #expect(await eventually { stop.isOver })
        device.hear(80, 160)
        let answer = Ear(try await shared.requests.start(configuration))
        device.hear(160, 240)
        #expect(await eventually { answer.heard == all(80, 240) }, "also what was said while nobody was ready")
        #expect(device.opens == ["open"])
        await shared.commands.stop()
        device.hear(240, 320)
        #expect(await eventually { answer.heard == all(80, 320) }, "the one who left cannot close it")
        await shared.requests.stop()
        #expect(device.opens == ["open", "close"])
        #expect(await eventually { answer.isOver })
    }

    /// Audio goes on arriving, on its own thread, while who listens changes.
    @Test func nothingIsLostWhileWhoListensChanges() async throws {
        for _ in 0..<40 {
            let device = CountedMicrophone(), tail = MicrophoneTail(now: { moment(0) })
            let shared = SharedMicrophone(device, tail: tail)
            await shared.openAhead(configuration)
            let speaking = Task.detached {
                for piece in 0..<60 {
                    device.hear(piece * 10, piece * 10 + 10)
                    if piece.isMultiple(of: 6) { await Task.yield() }
                }
            }
            let request = Ear(try await shared.requests.start(configuration))
            await speaking.value
            await shared.requests.stop()
            #expect(await eventually { request.isOver })
            #expect(request.heard == all(0, 600))
        }
    }

    @Test func anotherKindOfMicrophoneOpensAnew() async throws {
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        await shared.commands.stop(leavingItFor: .heldAnswer)
        _ = Ear(try await shared.requests.start(AudioInputConfiguration(format: format, voiceProcessing: true)))
        #expect(device.opens == ["open", "close", "open"])
        await shared.requests.stop()
    }

    @Test func forTheWindowItClosesOnceTheOtherFollows() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard.count == 400 * 16 })
        await shared.commands.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        device.hear(400, 480)
        #expect(await eventually { samples(tail.take(room(460, 470), level: 0.1, from: .wake, keeps: true).map(\.chunk)).isEmpty == false })
        #expect(device.opens == ["open"])
        device.hear(480, 560)
        #expect(await eventually { device.opens == ["open", "close"] }, "never two for longer than the change takes")
    }

    @Test func nobodyComesAndItCloses() async throws {
        tail.keep(true)
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        await shared.commands.stop(leavingItFor: .nextRequest)
        #expect(device.opens == ["open"])
        limits.continuation.yield()
        #expect(await eventually { device.opens == ["open", "close"] })
    }

    @Test("with no window to come, or a reply playing, it closes at once", arguments: [true, false])
    func noWindow(speaks: Bool) async throws {
        tail.keep(speaks)
        let shared = shared()
        _ = Ear(try await shared.commands.start(configuration))
        if speaks { tail.assistantSpeaks(true) }
        await shared.commands.stop(leavingItFor: .nextRequest)
        #expect(device.opens == ["open", "close"])
    }

    @Test func openedAheadNothingIsLostWhileTheRecognizerGetsReady() async throws {
        let shared = shared()
        await shared.openAhead(configuration)
        device.hear(0, 80)
        device.hear(80, 160)
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(160, 240)
        #expect(await eventually { request.heard == all(0, 240) })
        #expect(device.opens == ["open"])
        await shared.closeIfUnused()
        await shared.closeOrphan()
        #expect(device.opens == ["open", "close"], "an orphan closes, whoever listens; one in use is not unused")
    }

    /// Nearly 3 s while the pill and the recognizer get ready, from a microphone that brings 10 ms at a time.
    @Test func aLongWaitLosesNoneOfTheStart() async throws {
        let readings = Box(0)
        let tail = MicrophoneTail(now: { moment(0) }, soundPlaying: { readings.update { $0 += 1 }; return false })
        let shared = SharedMicrophone(device, tail: tail, sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        await shared.openAhead(configuration)
        for piece in 0..<290 { device.hear(piece * 10, piece * 10 + 10) }
        // With something heard, five readings for each second of audio.
        #expect(await eventually { readings.value == 15 })
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(2_900, 2_910)
        await shared.requests.stop()
        #expect(await eventually { request.isOver })
        #expect(request.heard == all(0, 2_910).map { $0 % 30_000 })
    }

    @Test func aTapClosesWhatWasOpenedAhead() async {
        let shared = shared()
        await shared.openAhead(configuration)
        await shared.closeIfUnused()
        #expect(device.opens == ["open", "close"])
    }

    @Test func withoutPermissionNothingOpensAhead() async {
        await shared(mayOpen: false).openAhead(configuration)
        #expect(device.opens.isEmpty)
    }

    @Test func whyItDoesNotOpenIsSaidToWhoListens() async {
        device.fails.value = true
        let shared = shared()
        await shared.openAhead(configuration)
        await #expect(throws: VersaillesError.self) { try await shared.requests.start(configuration) }
    }

    @Test func anotherWhoCannotOpenItRepeatsNothing() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard == all(0, 400) })
        device.fails.value = true
        await #expect(throws: VersaillesError.self) { try await shared.requests.start(configuration) }
        device.hear(400, 480)
        #expect(await eventually { stop.heard.count >= 480 * 16 })
        #expect(stop.heard == all(0, 480))
        await shared.commands.stop()
    }

    /// "Confirmar" said before the question was on the screen is no answer to it.
    @Test func commandsHearOnlyTheirOwnMicrophone() async throws {
        tail.keep(true)
        _ = tail.take(room(0, 80), level: 0.1, from: .wake, keeps: true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(80, 160)
        #expect(await eventually { stop.heard == all(80, 160) })
        await shared.commands.stop(leavingItFor: .nextRequest)
        tail.opening(.wake)
        let next = tail.take(room(150, 230), level: 0.1, from: .wake, keeps: true)
        #expect(samples(next.map(\.chunk)) == all(0, 230), "and the next request has it all")
        limits.continuation.yield()
    }

    /// "Pare" is cut by nothing of the microphone before, and waits for none of it.
    @Test("the microphone of \"pare\" gives all it hears, at once", arguments: [100, 200])
    func pareIsWholeAndAtOnce(opens: Int) async throws {
        tail.keep(true)
        _ = tail.take(room(0, 80), level: 0.1, from: .wake, keeps: true)
        _ = tail.take(room(80, 160), level: 0.1, from: .wake, keeps: true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(opens, opens + 80)
        #expect(await eventually { !stop.heard.isEmpty })
        #expect(stop.heard == all(opens, opens + 80))
        await shared.commands.stop()
    }

    /// Stopped with Esc or "pare": what was being said does not come back as a request.
    @Test func aRequestStoppedLeavesNothingForTheWindow() async throws {
        tail.keep(true)
        let shared = shared()
        let stop = Ear(try await shared.commands.start(configuration))
        device.hear(0, 400)
        #expect(await eventually { stop.heard == all(0, 400) })
        await shared.commands.stop()
        #expect(await eventually { stop.isOver })
        tail.opening(.wake)
        #expect(samples(tail.take(room(420, 500), level: 0.1, from: .wake, keeps: true).map(\.chunk)) == all(420, 500))
    }

    @Test func theNextQuestionHearsNothingSaidToTheOneBefore() async throws {
        let shared = shared()
        for from in [0, 1_000] {
            await shared.commands.openAhead(configuration)
            device.hear(from, from + 80)
            let answer = Ear(try await shared.commands.start(configuration))
            device.hear(from + 80, from + 400)
            #expect(await eventually { answer.heard == all(from, from + 400) })
            await shared.commands.stop()
            #expect(await eventually { answer.isOver })
        }
        #expect(device.opens == ["open", "close", "open", "close"])
    }

    // MARK: "Pare" and the answers

    @Test("what was said while a question waited is nobody's next request, however it ended", arguments: ["confirmar", "cancelar", "sim"])
    func afterAQuestion(words: String) async throws {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), shared = SharedMicrophone(device, tail: tail)
        tail.keep(true)
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source,
                                        onCommand: { tail.begin() })
        _ = await listener.open(locale: "pt-BR", during: .request)
        await listener.expectAnswer(ExpectedAnswer())
        device.hear(0, 400)
        // Clicked, or out of time, before the word was over.
        try #require(await recognizer.sessions.first).say(words)
        #expect(await eventually { await listener.weighedForTesting == 1 })
        now.value = moment(400)
        await listener.expectAnswer(nil)
        device.hear(400, 480)
        await listener.close(leavingItFor: .nextRequest)
        let next = Ear(try await shared.requests.start(configuration))
        device.hear(480, 560)
        // The whole of it, not only its last sample: the tail's piece can land after the new sound's.
        #expect(await eventually { next.heard == all(400, 560) })
        await shared.requests.stop()
    }

    @Test("a command is nobody's next request, and what follows it is", arguments: [("pt-BR", "pare"), ("en-US", "stop")])
    func afterACommand(locale: String, words: String) async throws {
        let now = Box(moment(0)), tail = MicrophoneTail(now: { now.value }), shared = SharedMicrophone(device, tail: tail)
        tail.keep(true)
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source,
                                        onCommand: { tail.begin() })
        let commands = await listener.open(locale: locale)
        device.hear(0, 400)
        now.value = moment(400)
        try #require(await recognizer.sessions.first).say(words)
        for await command in commands {
            #expect(command == .stop)
            break
        }
        device.hear(400, 480)
        #expect(await eventually { tail.goesOn(with: .request) })
        await listener.close(leavingItFor: .nextRequest)
        #expect(device.opens == ["open"], "until the next one listens")
        device.hear(480, 560)
        let next = Ear(try await shared.requests.start(configuration))
        device.hear(560, 640)
        #expect(await eventually { next.heard == all(400, 640) })
        await shared.requests.stop()
        #expect(device.opens == ["open", "close"])
    }

    @Test func aQuestionOpensItsMicrophoneBesideTheRecognizer() async throws {
        let shared = shared(), latch = LoopLatch(), recognizer = ScriptedOnDeviceRecognizer(slowAfterFirst: latch)
        _ = try await recognizer.makeSession(locale: "pt-BR", format: format)
        let listener = StopOnlyListener(audioInput: shared.commands, recognizer: recognizer, clock: ManualTimeSource().source)
        let opening = Task { await listener.open(locale: "pt-BR", during: .question) }
        #expect(await eventually { device.opens == ["open"] }, "the recognizer is not ready yet")
        await latch.open()
        _ = await opening.value
        #expect(await listener.isListening)
        await listener.close()
        #expect(device.opens == ["open", "close"])
    }

    @Test func aQuestionWithoutARecognizerLeavesNothingOpen() async {
        let listener = StopOnlyListener(audioInput: shared().commands, recognizer: ScriptedOnDeviceRecognizer(fails: true),
                                        clock: ManualTimeSource().source)
        _ = await listener.open(locale: "en-US", during: .question)
        #expect(await !listener.isListening)
        #expect(device.opens == device.opens.filter { $0 == "open" }.flatMap { [$0, "close"] })
        await listener.close()
    }
}

private struct LateMicrophone: AudioInput {
    let latency = Duration.milliseconds(200)
    let level = AsyncStream<Float> { _ in }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { AsyncThrowingStream { _ in } }
    func stop() async {}
}
