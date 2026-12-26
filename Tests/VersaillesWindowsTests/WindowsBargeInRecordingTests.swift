import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// What is heard in the room: the person, and the assistant out of the loudspeakers. The voices are recordings; what each says is what the
/// test makes of it.
private struct Said {
    struct Line {
        let voice: String, text: String, from: Int
        /// How loud, over the recording as it is.
        var gain = 1.0
    }
    struct Heard { let text: String, from: Int, to: Int }
    let lines: [Heard]
    let samples: [Int16]

    init(_ lines: [Line], until end: Int) throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/NameSound")
        var sound = [Double](repeating: 0, count: end * 16), heard: [Heard] = []
        for line in lines {
            let samples = try AgentTestWAV.load(folder.appendingPathComponent(line.voice + ".wav")).samples
            // From its first sound to its last one.
            let first = try #require(samples.firstIndex { abs(Int($0)) > 1_000 }), last = try #require(samples.lastIndex { abs(Int($0)) > 1_000 })
            for (index, sample) in samples[first...last].enumerated() { sound[line.from * 16 + index] += line.gain * Double(sample) }
            heard.append(.init(text: line.text, from: line.from, to: line.from + (last - first) / 16))
        }
        (self.lines, samples) = (heard, sound.map { Int16(max(-32_768, min(32_767, $0))) })
    }
}

/// The recorded room as the microphone of Windows gives it, 10 ms at a time.
private struct TenMilliseconds: AudioInput {
    let recording: AgentTestAudioInput
    var level: AsyncStream<Float> { recording.level }
    func stop() async { await recording.stop() }
    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let blocks = try await recording.start(config)
        let (pieces, give) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let cutting = Task {
            var left = Data()
            for try await block in blocks {
                left += block.data
                while left.count >= 320 {
                    let data = Data(left.prefix(320))
                    left = Data(left.dropFirst(320))
                    // Of its last sample: what is left comes after it. 16 samples are a millisecond.
                    give.yield(AudioChunk(format: block.format, data: data, hostTimeNanos: block.hostTimeNanos - UInt64(left.count) * 31_250))
                }
            }
            give.finish()
        }
        give.onTermination = { _ in cutting.cancel() }
        return pieces
    }
}

/// The microphone as the voice reads it: what time it is, is what was heard. However busy the computer, whether somebody spoke over a reply
/// is decided by the time of the recording.
private final class Room: AudioInput, VoicePipelineClock {
    private let base: any AudioInput
    private let recording: AgentTestRoom
    private let start = ContinuousClock.now
    private let heard = Locked(0)

    init(_ base: any AudioInput, _ recording: AgentTestRoom) { (self.base, self.recording) = (base, recording) }

    /// Up to where it was heard, in milliseconds.
    var position: Int { heard.value }
    var now: ContinuousClock.Instant { start + .milliseconds(heard.value) }
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        nonisolated(unsafe) var pieces = try await base.start(config).makeAsyncIterator()
        return AsyncThrowingStream { [self] in
            guard let piece = try await pieces.next() else { return nil }
            heard.value = recording.positionMs(ofHostTime: piece.hostTimeNanos) ?? 0
            return piece
        }
    }
    func stop() async { await base.stop() }
    /// Each piece brings its own.
    var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
}

/// Understands each line that it was given whole, whoever said it.
private struct Ears: OnDeviceSpeechRecognizing {
    let id = ProviderID(rawValue: "teste"), kind = ProviderKind.speechToText, displayName = "Teste", capabilities: Set<Capability> = [.speechToText]
    let said: Said, room: AgentTestRoom
    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { Session(said: said, room: room) }

    private final class Session: SpeechToTextSession {
        private let said: Said, room: AgentTestRoom
        /// The moments of each piece, in milliseconds.
        private let pieces = Locked<[Range<Int>]>([])
        private let words = AsyncThrowingStream<Transcript, Error>.makeStream()
        init(said: Said, room: AgentTestRoom) { (self.said, self.room) = (said, room) }

        var transcripts: AsyncThrowingStream<Transcript, Error> { words.stream }
        func append(_ chunk: AudioChunk) async throws {
            guard let end = room.positionMs(ofHostTime: chunk.hostTimeNanos) else { return }
            pieces.update { $0.append(end - chunk.data.count / 32..<end) }
        }
        func finishInput() async throws {
            let pieces = pieces.update { pieces in
                defer { pieces = [] }
                return pieces
            }
            let whole = said.lines.filter { line in
                let heard = pieces.map { $0.clamped(to: line.from..<line.to).count }.reduce(0, +)
                return heard >= (line.to - line.from) - 30
            }
            words.continuation.yield(Transcript(id: UUID(), text: whole.map(\.text).joined(separator: " "), isFinal: true, locale: "pt-BR",
                                                startedAt: Date(), updatedAt: Date(), providerID: "teste"))
        }
        func cancel() async { words.continuation.finish() }
    }
}

/// Answers whatever it is asked in the same words, aloud. It does nothing.
private struct AnswersAloud: TurnRouter {
    let asked = Locked<[String]>([])
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        asked.update { $0.append(transcript.text) }
        return .local(steps: [], spokenReply: "Hoje faz sol com vento.")
    }
}

/// Reads a reply: its sound begins and ends when the test says.
private struct ReadsWhenTold: TextToSpeechProvider {
    let id = ProviderID(rawValue: "teste-voz"), kind = ProviderKind.textToSpeech, displayName = "Teste", capabilities: Set<Capability> = []
    private let sound = Locked<AsyncThrowingStream<AudioChunk, Error>.Continuation?>(nil)
    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { sound.value = $0 }
    }
    func begins() {
        let loud = [Int16](repeating: 8_000, count: 1_600)
        sound.value?.yield(AudioChunk(format: AgentTestRoom.format, data: loud.withUnsafeBytes { Data($0) }, hostTimeNanos: 0))
    }
    func ends() { sound.value?.finish() }
}

/// A reply read aloud with the microphone open, which hears it. The microphone's filter, the voice, the session and what goes on listening
/// are the app's, over a recording.
@Suite("Speaking over a reply", .timeLimit(.minutes(1)))
struct WindowsBargeInRecordingTests {
    private static let request = "que tempo faz"

    private struct Bench {
        let clock = JumpingClock(until: .milliseconds(3_500)), router = AnswersAloud(), reads = ReadsWhenTold(), hands = HandsThatOnlyCount()
        let speakers = FakeAudioOutput(), tail = MicrophoneTail(now: { WindowsAudioInput.hostTimeNanos() })
        let recording: AgentTestAudioInput, room: Room, voice: CalledVoiceIO, session: SessionCoordinator, assembly: WindowsSessionAssembly
        private let folder = folderWithNoVoices()

        /// The request ends before 2 s. Its reply is asked to be read by 3,5 s, and its voice begins at 4 s. `echo`: how much of it the
        /// microphone hears. `said`: by the person, from 7 s, before it ends. However the pieces of the microphone fall over these
        /// voices, the rule of `BargeInGate` says the same.
        /// `playing`: a player plays, too low for the microphone.
        init(echo: Double, said: [(voice: String, text: String)] = [], conversation: Bool = true, playing: Bool = false) async throws {
            var lines = [Said.Line(voice: "faber-versai", text: WindowsBargeInRecordingTests.request, from: 500)]
            for (index, voice) in ["joe-versigh", "joe-sem-o-nome", "joe-versigh", "joe-sem-o-nome"].prefix(said.isEmpty ? 4 : 3).enumerated() {
                lines.append(.init(voice: voice, text: "resposta", from: 4_000 + index * 1_300, gain: echo))
            }
            for (index, line) in said.enumerated() { lines.append(.init(voice: line.voice, text: line.text, from: 7_000 + index * 1_350, gain: 2)) }
            let script = try Said(lines, until: 12_000)
            recording = AgentTestAudioInput(room: AgentTestRoom(recording: AgentTestWAV(samples: script.samples), clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
            assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                              microphone: recording, voicesFolder: folder)
            room = Room(WindowsFilteredMicrophone(TenMilliseconds(recording: recording), filter: MusicFilter(environment: .silent),
                                                  readsAReply: { [tail] in tail.isHearingTheAssistant }), recording.room)
            let ears = Ears(said: script, room: recording.room)
            var hooks = WindowsSessionAssembly.TestHooks()
            hooks.recognizer = ears
            assembly.use(hooks)
            voice = CalledVoiceIO(VoicePipeline(dependencies: .init(
                audioInput: room, speechToText: OnlyTheRequestLeaves(asked: ears, waiting: ears), textToSpeech: reads,
                audioOutput: AssistantSpeakers(speakers, tail: tail)
            ), configuration: .default, clock: room), isRequest: { [weak assembly] in assembly?.isForTheConversation($0, soundPlaying: $1) == true },
               // A busy computer tells of it when the turn of the reply is long over.
               heard: { if $0 == .bargeInDetected { try? await Task.sleep(for: .milliseconds(500)) } })
            let painting = #"c:\teste\pintura.exe"#
            let catalog = InstalledAppsCatalog(initialApps: [InstalledApp(displayName: "Pintura", bundleID: painting, path: painting)])
            assembly.stateLock.withLock { [assembly, voice] in
                (assembly.fastPath, assembly.voiceState.called, assembly.voiceState.hearsHere) = (FastPathEngine(appResolver: catalog), voice, true)
            }
            session = SessionCoordinator(dependencies: .init(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: hands,
                observer: NotepadInFront(), voice: voice, overlay: assembly.overlayWhileSpeaking(), journal: ActionJournal(),
                eventBus: assembly.eventBus, mediaPlayback: FakeMediaPlayback(playing: playing), recentRequest: assembly.recentRequest
            ), configuration: .init(), applicationResolver: catalog)
            await assembly.follow(session)
            assembly.hear(session)
            await session.start(monitorVoice: false)
            await assembly.requests.begins(opensMicrophone: true)
            await voice.press(conversation: conversation) { [session] in await session.beginListening() }
            // Up to where the person begins, with the reply being read.
            await pollWhile { !tail.isHearingTheAssistant }
            await hears(until: 4_000)
            reads.begins()
            await pollWhile { speakers.playedChunks().isEmpty }
            await hears(until: 7_000)
        }

        /// The recording goes on up to there.
        func hears(until end: Int) async {
            clock.goOn(until: .milliseconds(end))
            await pollWhile { room.position < end - 180 }
        }

        /// In the middle of the person's first word the reply is over, and the session listens before they end.
        func isSpokenOver() async throws {
            #expect(await session.isReadingAloud, "it heard itself, and stopped")
            clock.goOn(until: .milliseconds(7_600))
            await pollWhile { await session.isReadingAloud }
            let gaveWay = await !session.isReadingAloud
            if !gaveWay { await end() }
            try #require(gaveWay, "it talks over the person")
            await pollWhile { await session.state != .listening }
        }

        func end() async {
            await session.stop()
            await assembly.stopAndClose()
            clock.letGo()
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// As loud as somebody near, out of the loudspeakers, and late: a voice takes its time to begin.
    @Test func itsOwnVoiceNeitherStopsTheReplyNorAsksForAnything() async throws {
        let bench = try await Bench(echo: 1.8)
        await bench.hears(until: 9_500)
        #expect(await bench.session.isReadingAloud, "it heard itself, and stopped")
        bench.reads.ends()
        await pollWhile { await bench.session.state != .listening }
        // A pause that ends any sentence.
        await bench.hears(until: 12_000)
        #expect(bench.router.asked.value == [Self.request])
        #expect(await bench.session.state == .listening)
        await bench.end()
    }

    /// `conversation`: "Ativar escuta". Without it the microphone was opened for one request, and what is said over its reply is another.
    @Test(arguments: [true, false]) func whatIsSaidOverTheReplyStopsItAndIsHeardWhole(conversation: Bool) async throws {
        let bench = try await Bench(echo: 0.2, said: [("faber-versai", "abre"), ("faber-versalhes", "a pintura")], conversation: conversation)
        try await bench.isSpokenOver()
        bench.clock.goOn(until: .milliseconds(12_000))
        await pollWhile { bench.router.asked.value.count < 2 }
        #expect(bench.router.asked.value == [Self.request, "abre a pintura"])
        #expect(bench.recording.openedSpans.count == 1, "the microphone closed in the middle of it")
        #expect(bench.voice.isConversing == conversation)
        await bench.end()
    }

    /// "Para" alone also pauses what plays, and here it was said to the voice. As on the Mac, "Ativar escuta" listens on after it, and a
    /// microphone opened for one request closes.
    @Test(arguments: [true, false]) func aStopSaidOverTheReplyIsForTheVoiceAndNotForTheMusic(conversation: Bool) async throws {
        let bench = try await Bench(echo: 0.2, said: [("faber-versai", "para")], conversation: conversation, playing: true)
        let events = await bench.assembly.eventBus.subscribe(), stopped = Locked(false)
        let watching = Task { for await event in events { if case .interrupted(.voice) = event { stopped.value = true } } }
        defer { watching.cancel() }
        try await bench.isSpokenOver()
        bench.clock.goOn(until: .milliseconds(12_000))
        await pollWhile { !stopped.value }
        #expect(stopped.value, "nobody heard it")
        if conversation {
            await pollWhile { await bench.session.state == .listening }
            await pollWhile { await bench.session.state != .listening }
            await pollWhile { !bench.voice.isOpen }
            #expect(await bench.session.state == .listening, "it does not listen on")
            #expect(bench.voice.isOpen, "the pill says that it listens, with the microphone closed")
        } else {
            await pollWhile { bench.voice.isOpen }
            #expect(!bench.voice.isOpen)
            await pollWhile { await bench.session.state != .idle }
        }
        #expect(bench.voice.isConversing == conversation)
        #expect(await bench.hands.steps == 0, "it paused the music")
        #expect(bench.router.asked.value == [Self.request])
        await bench.end()
    }
}
