import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A recognizer session whose transcripts the test sends.
private final class ScriptedStopSession: SpeechToTextSession, @unchecked Sendable {
    let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
    private let lock = NSLock()
    private var cancelled = false

    init() {
        (transcripts, continuation) = AsyncThrowingStream.makeStream(of: Transcript.self)
    }

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func say(_ text: String) {
        let now = Date()
        continuation.yield(Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", confidence: 0.9,
                                      startedAt: now, updatedAt: now, providerID: "on-device"))
    }

    func append(_ chunk: AudioChunk) async throws {}
    func finishInput() async throws {}
    func cancel() async {
        lock.withLock { cancelled = true }
        continuation.finish()
    }
}

private actor ScriptedOnDeviceRecognizer: OnDeviceSpeechRecognizing {
    nonisolated let id = ProviderID(rawValue: "on-device")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "On device"
    nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
    private(set) var sessions: [ScriptedStopSession] = []
    private let fails: Bool

    init(fails: Bool = false) { self.fails = fails }

    func supportedLocales() async -> [String] { ["pt-BR", "en-US"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        if fails { throw VersaillesError.invalidInput("no recognizer") }
        let session = ScriptedStopSession()
        sessions.append(session)
        return session
    }
}

/// Waits by yielding, never on a clock, until `condition` holds.
private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<10_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

@Suite("StopOnlyListener: the microphone that hears only stop phrases")
struct StopOnlyListenerTests {
    @Test("only a stop phrase comes out; other speech is dropped")
    func onlyStopPhrasesComeOut() async throws {
        let audio = FakeAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer)
        let stops = await listener.open(locale: "pt-BR")
        #expect(await listener.isListening)
        let session = try #require(await recognizer.sessions.first)

        let heard = HeardCount()
        let reader = Task { for await _ in stops { heard.add() } }
        session.say("continua rolando")
        session.say("abre o terminal")
        session.say("ok pode parar")
        #expect(await eventually { heard.value == 1 })

        await listener.close()
        await reader.value
        #expect(heard.value == 1)
    }

    @Test("the recognizer's growing words give one direction, then the stop said after it (15h27)")
    func directionOnceThenStop() async throws {
        let audio = FakeAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer)
        let commands = await listener.open(locale: "pt-BR")
        let session = try #require(await recognizer.sessions.first)

        let heard = HeardCommands()
        let reader = Task { for await command in commands { heard.add(command) } }
        session.say("agora role para")
        session.say("agora role para cima")
        session.say("Agora role para cima.")
        #expect(await eventually { heard.values == [.direction(up: true)] })
        session.say("Agora role para cima. Pari.")
        #expect(await eventually { heard.values == [.direction(up: true), .stop] })

        await listener.close()
        await reader.value
        #expect(heard.values == [.direction(up: true), .stop])
    }

    @Test("close stops the microphone, cancels recognition and finishes the stream")
    func closeClosesEverything() async throws {
        let audio = FakeAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer)
        let stops = await listener.open(locale: "en-US")
        await listener.close()
        #expect(await !listener.isListening)
        #expect(audio.stopCount() == 1)
        #expect(try #require(await recognizer.sessions.first).wasCancelled)
        for await _ in stops { Issue.record("nothing after close") }
        // Idempotent.
        await listener.close()
        #expect(audio.stopCount() == 1)
    }

    @Test("without the person's permission the microphone never opens and nothing is asked")
    func neverOpensWithoutPermission() async {
        let audio = FakeAudioInput()
        let recognizer = ScriptedOnDeviceRecognizer()
        let listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, mayOpenMicrophone: { false })
        let stops = await listener.open(locale: "pt-BR")
        for await _ in stops { Issue.record("no stop without a microphone") }
        #expect(audio.recordedConfigurations().isEmpty)
        #expect(await recognizer.sessions.isEmpty)
        #expect(await !listener.isListening)
    }

    @Test("a recognizer that cannot start leaves the microphone closed")
    func failedRecognizerLeavesItClosed() async {
        let audio = FakeAudioInput()
        let listener = StopOnlyListener(audioInput: audio, recognizer: ScriptedOnDeviceRecognizer(fails: true))
        let stops = await listener.open(locale: "pt-BR")
        for await _ in stops { Issue.record("no stop without a recognizer") }
        #expect(audio.recordedConfigurations().isEmpty)
        #expect(await !listener.isListening)
    }

    @Test("stop phrases at the end of what is heard: pt and en, with lead-ins; anything else is not a stop")
    func spotter() {
        for text in ["pare", "para", "ok pode parar", "stop", "please stop", "rolando rolando pare", "Pare!"] {
            #expect(StopPhraseSpotter.heardStop(in: text), "\(text)")
        }
        for text in ["", "continua rolando", "mais", "abre o terminal", "desce"] {
            #expect(!StopPhraseSpotter.heardStop(in: text), "\(text)")
        }
    }
}

private final class HeardCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class HeardCommands: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [ContinuousVoiceCommand] = []
    var values: [ContinuousVoiceCommand] { lock.withLock { commands } }
    func add(_ command: ContinuousVoiceCommand) { lock.withLock { commands.append(command) } }
}
