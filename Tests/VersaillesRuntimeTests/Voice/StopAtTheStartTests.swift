import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
private let origin: UInt64 = 9_000_000_000

private func moment(_ ms: Int) -> UInt64 { origin + UInt64(ms) * 1_000_000 }

/// Every sample says when it was heard.
private func room(_ from: Int, _ to: Int) -> AudioChunk {
    let samples = (from * 16..<to * 16).map { Int16($0 % 30_000) }
    return AudioChunk(format: format, data: samples.withUnsafeBytes { Data($0) }, hostTimeNanos: moment(to))
}

private func all(_ from: Int, _ to: Int) -> [Int] { (from * 16..<to * 16).map { $0 % 30_000 } }

/// A microphone the test speaks into.
private final class Device: AudioInput, @unchecked Sendable {
    let opens = Box<[String]>([])
    private let output = Box<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(nil)
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, output) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        self.output.value = output
        opens.update { $0.append("open") }
        return stream
    }
    func stop() async {
        guard let open = output.value else { return }
        output.value = nil
        open.finish()
        opens.update { $0.append("close") }
    }
    func hear(_ from: Int, _ to: Int) { _ = output.value?.yield(room(from, to)) }
}

/// Whoever listens, and the samples that reached them.
private final class Ear: @unchecked Sendable {
    private let samples = Box<[Int]>([])
    init(_ stream: AsyncThrowingStream<AudioChunk, Error>) {
        _ = Task { [samples] in
            for try await chunk in stream {
                let new = chunk.data.withUnsafeBytes { bytes in
                    (0..<bytes.count / 2).map { Int(bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) }
                }
                samples.update { $0 += new }
            }
        }
    }
    var heard: [Int] { samples.value }
}

private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    await SignalWait.poll(every: .milliseconds(1)) { await condition() }
}

/// A request asked by voice runs, and the microphone of "pare" opens a moment later.
@Suite("\"Pare\" said as the request starts", .timeLimit(.minutes(5)))
struct StopAtTheStartTests {
    private let device = Device(), now = Box(moment(0))
    private let configuration = AudioInputConfiguration(format: format, voiceProcessing: false)

    private func microphones() -> (MicrophoneTail, SharedMicrophone) {
        let tail = MicrophoneTail(now: { [now] in now.value })
        tail.keep(true)
        return (tail, SharedMicrophone(device, tail: tail, sleep: { _ in try await Task.sleep(for: .seconds(600)) }))
    }

    @Test("what the microphone of the name heard since the request reaches whoever listens for \"pare\"")
    func fromTheMicrophoneOfTheName() async throws {
        let (tail, shared) = microphones()
        for from in stride(from: 0, to: 480, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .wake, keeps: true) }
        // The words of the request end here.
        tail.begin(at: moment(160))
        let stop = Ear(try await shared.commands.startToStop(configuration))
        device.hear(500, 520)
        _ = tail.take(room(480, 560), level: 0.1, from: .wake, keeps: true, isRead: false)
        device.hear(520, 600)
        #expect(await eventually { stop.heard.count >= 440 * 16 })
        #expect(stop.heard == all(160, 600))
        await shared.commands.stop()
    }

    @Test("a hole after it, or a microphone that gives nothing more, does not hold \"pare\" back for long", arguments: [300, 900])
    func withAHole(opens: Int) async throws {
        let (tail, shared) = microphones()
        for from in stride(from: 0, to: 160, by: 80) { _ = tail.take(room(from, from + 80), level: 0.1, from: .wake, keeps: true) }
        let stop = Ear(try await shared.commands.startToStop(configuration))
        for from in stride(from: opens, to: opens + 100, by: 20) { device.hear(from, from + 20) }
        #expect(await eventually { stop.heard == all(0, 160) + all(opens, opens + 100) })
        await shared.commands.stop()
    }

    @Test("the microphone of the request, left open when its words end, gives \"pare\" what it heard since")
    func fromTheMicrophoneOfTheRequest() async throws {
        let (_, shared) = microphones()
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(0, 80)
        #expect(await eventually { request.heard == all(0, 80) })
        await shared.requests.stop(leavingItFor: .nextRequest)
        for from in stride(from: 80, to: 400, by: 80) { device.hear(from, from + 80) }
        let stop = Ear(try await shared.commands.startToStop(configuration))
        device.hear(400, 480)
        #expect(await eventually { stop.heard.count >= 400 * 16 })
        #expect(stop.heard == all(80, 480))
        #expect(device.opens.value == ["open"], "the same microphone")
        await shared.commands.stop()
    }

    @Test("a request that ends leaves its microphone open for \"pare\", and anything else closes it", arguments: [true, false])
    func thePipelineLeavesItOpen(isLeft: Bool) async throws {
        let (_, shared) = microphones()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: shared.requests, speechToText: ScriptedOnDeviceRecognizer()))
        try await pipeline.start(locale: "pt-BR", format: format)
        if isLeft { await pipeline.stop(leavingItFor: .nextRequest) } else { await pipeline.stop() }
        // The session makes sure of it before it listens for "pare".
        await pipeline.stop()
        #expect(device.opens.value == (isLeft ? ["open"] : ["open", "close"]))
        await shared.closeIfUnused()
        #expect(device.opens.value == ["open", "close"])
    }

    // MARK: What the words may do

    private struct Heard {
        let listener: StopOnlyListener, session: ScriptedStopSession, commands = HeardCommands(), time = ManualTimeSource()
        let audio = FakeAudioInput(chunks: [AudioChunk(format: format, data: Data(count: 320), hostTimeNanos: moment(100))], staysOpen: true)
        let reader: Task<Void, Never>, ended = Box(0)

        /// The first audio is of 0.9 s before the microphone opened, at `moment(1_000)`.
        init(question: Bool) async throws {
            let recognizer = ScriptedOnDeviceRecognizer(), time = time, ended = ended, commands = commands
            listener = StopOnlyListener(
                audioInput: audio, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) }, clock: time.source,
                hostTime: { moment(1_000) + UInt64(time.elapsed / .nanoseconds(1)) }, onCommand: { ended.update { $0 += 1 } })
            if question { await listener.expectAnswer(ExpectedAnswer()) }
            let stream = await listener.open(locale: "pt-BR", during: .request)
            reader = Task { for await command in stream { commands.add(command) } }
            session = try #require(await recognizer.sessions.first)
            let listener = listener
            #expect(await eventually { await listener.gaveAudioForTesting })
        }

        /// `at`: when its first word was said; nil when the recognizer does not say.
        func say(_ text: String, at: Int?) async {
            let count = text.split(separator: " ").count, listener = listener
            session.say(text, isFinal: true, wordTimes: at.map { at in (0...count).map { moment(at + $0 * 300) } })
            #expect(await eventually { await listener.weighedForTesting > 0 })
            for _ in 0..<200 { await Task.yield() }
        }

        func close() async {
            await listener.close()
            await reader.value
        }
    }

    @Test("said before the microphone opened, it stops the request, with a question on the screen or not", arguments: [
        "pare", "para", "stop", "cancela", "não", "Não.", "no", "cancelar", "Versailles, não", "Versailles, cancela", "para com isso",
    ], [true, false])
    func stops(words: String, question: Bool) async throws {
        for at in [300, nil] {
            let heard = try await Heard(question: question)
            await heard.say(words, at: at)
            #expect(heard.commands.values == [.stop], "at \(String(describing: at))")
            #expect(heard.ended.value == 1, "nobody's next request")
            await heard.close()
        }
    }

    @Test("and it answers nothing", arguments: ["confirmar", "pode mandar", "Versailles, confirmar", "sim", "não esquece", "abre o Mail"], [true, false])
    func answersNothing(words: String, question: Bool) async throws {
        for at in [300, nil] {
            let heard = try await Heard(question: question)
            await heard.say(words, at: at)
            #expect(heard.commands.values.isEmpty, "at \(String(describing: at))")
            await heard.close()
        }
    }

    @Test("said after it opened, everything is as always", arguments: [("confirmar", true), ("não", true), ("não", false)])
    func afterItOpened(words: String, question: Bool) async throws {
        let heard = try await Heard(question: question)
        heard.time.advance(by: .seconds(3))
        await heard.say(words, at: 2_500)
        #expect(heard.commands.answers == (question ? [words] : []))
        #expect(heard.commands.values.count == (question ? 1 : 0))
        await heard.close()
    }

    // MARK: The shortcut let go before anybody listens

    @Test("a slow recognizer gets nothing said after the shortcut came up, and the whole of the last word", arguments: [true, false])
    func afterTheRelease(opensAhead: Bool) async throws {
        let (tail, shared) = microphones()
        now.value = moment(0)
        tail.beginAtThePress()
        if opensAhead {
            await shared.openAhead(configuration)
            for from in stride(from: 0, to: 400, by: 80) { device.hear(from, from + 80) }
            #expect(await eventually { tail.goesOn(with: .request) })
        }
        now.value = moment(600)
        tail.endAtTheRelease()
        if opensAhead {
            for from in stride(from: 400, to: 1_600, by: 80) { device.hear(from, from + 80) }
        }
        let request = Ear(try await shared.requests.start(configuration))
        for from in stride(from: opensAhead ? 1_600 : 0, to: 1_760, by: 80) { device.hear(from, from + 80) }
        await shared.requests.stop()
        let end = 600 + Int(MicrophoneTail.afterTheRelease / .milliseconds(1))
        #expect(await eventually { request.heard.count >= end * 16 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(request.heard == all(0, end))
    }

    @Test("a release nobody listened to cuts nothing of the next request")
    func afterATap() async throws {
        let (tail, shared) = microphones()
        now.value = moment(100)
        tail.beginAtThePress()
        tail.endAtTheRelease()
        now.value = moment(2_000)
        tail.begin()
        let request = Ear(try await shared.requests.start(configuration))
        device.hear(2_000, 2_080)
        device.hear(2_080, 2_160)
        #expect(await eventually { request.heard == all(2_000, 2_160) })
        await shared.requests.stop()
    }
}
