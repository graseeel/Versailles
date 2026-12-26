import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows
import WinSDK

/// Time that jumps to whatever is waited for, up to `end`, and there stands still until it is let go.
final class JumpingClock: AgentTestAudioClock, @unchecked Sendable {
    private let lock = NSLock()
    private var end: Duration
    private var time = Duration.zero
    private var waiting: [(until: Duration, wake: CheckedContinuation<Void, Never>)] = []
    private var over = false
    private let leftOpen: @Sendable () -> Void
    /// Let go, it goes on for so much of the recording: a microphone takes a moment to close. One that nobody closes hears as fast as the
    /// computer can, its sound fills the memory, and the suite dies far from the test that left it open.
    static let afterTheEnd = Duration.seconds(3_600)

    /// `leftOpen`: something still listens long after it was let go.
    init(until end: Duration, leftOpen: (@Sendable () -> Void)? = nil) {
        self.end = end
        let test = Test.current?.name ?? "?"
        self.leftOpen = leftOpen ?? { Issue.record("a microphone of the recording was left open by \(test)") }
    }

    var now: Duration { lock.withLock { time } }

    func sleep(until deadline: Duration) async throws {
        await withCheckedContinuation { wake in
            let (goesOn, isLeftOpen) = lock.withLock {
                guard deadline <= end else {
                    waiting.append((deadline, wake))
                    return (false, over)
                }
                time = max(time, deadline)
                return (true, false)
            }
            if goesOn { wake.resume() }
            if isLeftOpen { leftOpen() }
        }
    }

    /// What comes next in the recording may be heard now, up to `end`.
    func goOn(until end: Duration) {
        let ready = lock.withLock {
            // Whoever plays the recording may say it once more as the test ends.
            guard !over else { return [(until: Duration, wake: CheckedContinuation<Void, Never>)]() }
            self.end = end
            let ready = waiting.filter { $0.until <= end }
            waiting.removeAll { $0.until <= end }
            time = ready.map(\.until).max().map { max(time, $0) } ?? time
            return ready
        }
        for sleeper in ready { sleeper.wake.resume() }
    }

    func letGo() {
        let left = lock.withLock {
            defer { waiting = [] }
            (over, end) = (true, time + Self.afterTheEnd)
            return waiting
        }
        for sleeper in left { sleeper.wake.resume() }
    }
}

@Suite("App tested with a recording")
struct WindowsAgentTestTests {
    /// A folder of its own, a recording in it, and an app that touches nothing of the person's.
    fileprivate struct Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-teste-\(UUID().uuidString)", isDirectory: true)
        /// The room is quiet until the session listens (`speaks`): the recording goes by in a moment, and a microphone opened ahead of a
        /// session that a busy computer makes slowly does not wait for ever.
        let clock = JumpingClock(until: .zero)
        func speaks() { clock.goOn(until: .seconds(4)) }

        init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        func end() {
            clock.letGo()
            try? FileManager.default.removeItem(at: folder)
        }

        /// Half a second of silence, one of a voice (a tone), and silence.
        static var voice: AgentTestWAV {
            AgentTestWAV(samples: (0..<48_000).map { (8_000..<24_000).contains($0) ? Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) : 0 })
        }

        func file() throws -> URL {
            let samples = Self.voice.samples
            var data = Data("RIFF".utf8)
            func put(_ value: Int, _ width: Int) { for index in 0..<width { data.append(UInt8((value >> (8 * index)) & 0xFF)) } }
            put(36 + samples.count * 2, 4)
            data.append(Data("WAVEfmt ".utf8))
            for (value, width) in [(16, 4), (1, 2), (1, 2), (16_000, 4), (32_000, 4), (2, 2), (16, 2)] { put(value, width) }
            data.append(Data("data".utf8))
            put(samples.count * 2, 4)
            for sample in samples { put(Int(UInt16(bitPattern: sample)), 2) }
            let url = folder.appendingPathComponent("fala.wav")
            try data.write(to: url)
            return url
        }

        func options(_ audio: AgentTestAudioOptions? = nil) -> AgentTestOptions {
            AgentTestOptions(command: audio == nil ? "que horas são" : "", reportDirectory: folder.appendingPathComponent("relatorio", isDirectory: true), audio: audio)
        }

        func assembly(_ recording: AgentTestAudioInput) -> WindowsSessionAssembly {
            WindowsSessionAssembly(secrets: InMemorySecretStore(), configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                   microphone: recording, voicesFolder: folderWithNoVoices())
        }

        func recording() -> AgentTestAudioInput {
            AgentTestAudioInput(room: AgentTestRoom(recording: Self.voice, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        }

        func write(_ wav: AgentTestWAV) throws -> URL {
            let samples = wav.samples
            var data = Data("RIFF".utf8)
            func put(_ value: Int, _ width: Int) { for index in 0..<width { data.append(UInt8((value >> (8 * index)) & 0xFF)) } }
            put(36 + samples.count * 2, 4)
            data.append(Data("WAVEfmt ".utf8))
            for (value, width) in [(16, 4), (1, 2), (1, 2), (16_000, 4), (32_000, 4), (2, 2), (16, 2)] { put(value, width) }
            data.append(Data("data".utf8))
            put(samples.count * 2, 4)
            for sample in samples { put(Int(UInt16(bitPattern: sample)), 2) }
            let url = folder.appendingPathComponent("fala.wav")
            try data.write(to: url)
            return url
        }

        /// Silence, a voice, and then a pause and another voice, `times` over; silence. 16 kHz.
        static func speech(silenceMs: Int, voiceMs: Int, pauseMs: Int, thenVoiceMs: Int, times: Int = 1, afterMs: Int) -> AgentTestWAV {
            let again = pauseMs + thenVoiceMs, first = silenceMs + voiceMs
            return AgentTestWAV(samples: (0..<(first + again * times + afterMs) * 16).map { index in
                let ms = index / 16
                let speaks = ms < first ? ms >= silenceMs : ms < first + again * times && (ms - first) % again >= pauseMs
                return speaks ? Int16(8_000 * sin(Double(index) * 2 * .pi * 440 / 16_000)) : 0
            })
        }
    }

    private let on = ["VERSAILLES_AGENT_TEST": "1"]

    @Test func onlyAskedForDoesTheAppRunAsATest() throws {
        let bench = try Bench()
        defer { bench.end() }
        let wav = try bench.file().path, report = bench.folder.appendingPathComponent("r").path
        func launch(_ arguments: [String], _ environment: [String: String], folderIsFine: Bool = true) -> WindowsAgentTest.Launch {
            WindowsAgentTest.launch(["VersaillesWinApp.exe"] + arguments, environment) { _ in folderIsFine }
        }
        let audio = ["--agent-test-audio", wav, "--agent-test-report", report]
        guard case .ordinary = launch([], on), case .ordinary = launch(audio, [:]) else { Issue.record("an ordinary launch became a test"); return }
        guard case let .test(test) = launch(audio, on) else { Issue.record("the test did not start"); return }
        #expect(test.recording?.recording.samples.count == 48_000)
        #expect(test.paidCalls == nil, "no key is read unless it is asked for")
        guard case .nowhere = launch(audio, on, folderIsFine: false) else { Issue.record("a report with no folder"); return }
        for (wrong, reason) in [
            (["--agent-test-audio", wav + ".mp3", "--agent-test-report", report], "cannot read the file"),
            (audio + ["--agent-test-voice", "apple"], "Windows has no voice of Apple"),
            (audio + ["--agent-test-audio-mode", "tap"], "must be hold, open or wake"),
        ] {
            guard case let .failed(why, options) = launch(wrong, on) else { Issue.record("took \(wrong)"); continue }
            #expect(why.contains(reason))
            #expect(options.reportDirectory.lastPathComponent == "r")
        }
    }

    @Test("the recording is heard as the microphone, up to the request it makes", .timeLimit(.minutes(2)))
    func aRecordingMakesARequest() async throws {
        let bench = try Bench(), recording = bench.recording(), assembly = bench.assembly(recording)
        defer { bench.end() }
        let (stages, stage) = AsyncStream<LoopTimingEvent>.makeStream()
        let heard = OSAllocatedUnfairLock<[String]>(initialState: [])
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in WindowsSessionAssembly.speechLocale().hasPrefix("pt") ? "quanto é 2 mais 2" : "what is 2 plus 2" }, reserve: nil)
        hooks.heard = { event in if case let .transcript(words) = event { heard.withLock { $0.append(words.text) } } }
        hooks.timing = { stage.yield($0) }
        assembly.use(hooks)
        await assembly.start()
        #expect(assembly.hearsSpeech && !recording.hasStarted)
        #expect(await assembly.listenForTheBar())
        bench.speaks()
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        let timeout = Task {
            try? await Task.sleep(for: .seconds(90))
            timedOut.withLock { $0 = true }
            stage.finish()
        }
        defer { timeout.cancel() }
        var seen: [LoopTimingStage] = []
        var end: LoopTimingEvent?
        for await event in stages {
            seen.append(event.stage)
            if event.stage == .turnFinished { end = event; break }
        }
        if end == nil {
            let session = assembly.currentSession()
            let state: AgentState? = await session?.state
            Issue.record("turnFinished did not arrive\(timedOut.withLock { $0 } ? " in 90 s" : ""); stages: \(seen.map(\.rawValue).joined(separator: ", ")); session: \(String(describing: state))")
        }
        #expect(end?.detail == "answered")
        #expect(heard.withLock { $0 }.count == 1)
        #expect(recording.openedSpans.first?.startMs == 0)
        await assembly.leaveConversation()
        #expect(!assembly.isConversing)
        await assembly.stopAndClose()
    }

    /// The shortcut opens the microphone ahead only where there is one, and most servers have none.
    @Test func aRecordingIsAMicrophoneThatIsThere() async throws {
        let bench = try Bench(), recording = bench.recording(), assembly = bench.assembly(recording)
        defer { bench.end() }
        await assembly.listening.requests.openAhead(AudioInputConfiguration(format: AgentTestRoom.format, voiceProcessing: false))
        #expect(recording.hasStarted)
        await assembly.listening.requests.stop()
        await recording.stop()
    }

    /// It stands still again, and says so once: the sound of a microphone nobody closed has an end.
    @Test(.timeLimit(.minutes(1))) func aMicrophoneLeftOpenIsToldAndDoesNotFillTheMemory() async {
        let (told, tell) = AsyncStream<Void>.makeStream()
        let clock = JumpingClock(until: .zero, leftOpen: { tell.yield() })
        let room = AgentTestRoom(recording: Bench.voice, clock: clock)
        let leave = room.listen { _ in true }
        clock.letGo()
        for await _ in told { break }
        #expect(room.position <= JumpingClock.afterTheEnd)
        leave()
        clock.letGo()
    }

    @Test @MainActor func theRunGoesOnWhileThereIsSomethingToWaitFor() async throws {
        let bench = try Bench(), wav = try bench.file()
        defer { bench.end() }
        let test = try WindowsAgentTest(bench.options(AgentTestAudioOptions(file: wav, mode: .hold)))
        let presses = OSAllocatedUnfairLock(initialState: 0)
        let app = WindowsAgentTestHost(test, bench.assembly(bench.recording()), press: { presses.withLock { $0 += 1 } }) { _ in }
        #expect(app.isIdle)
        app.pressShortcut()
        #expect(presses.withLock { $0 } == 1)
        #expect(!app.isIdle, "the microphone is on its way")
        #expect(await !app.isQuiet())
        app.happened(.stateChanged(.listening))
        #expect(await app.isQuiet())
        app.heard(.userSpeechStarted)
        #expect(await !app.isQuiet(), "the words are being read")
        // In this order, as the pipeline says it.
        app.heard(.transcript(Transcript(id: UUID(), text: "que horas são", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "teste")))
        app.heard(.endpointReached)
        #expect(await app.isQuiet())
        // Closed in the middle of a sentence, nothing else comes from it.
        app.heard(.userSpeechStarted)
        app.happened(.stateChanged(.interrupted))
        #expect(await app.isQuiet() && app.isIdle)
        app.happened(.stateChanged(.acting))
        #expect(await !app.isQuiet() && !app.isIdle)
        app.happened(.stateChanged(.idle))
        #expect(app.isIdle)
        // What cannot open ends the wait too.
        app.pressShortcut()
        app.happened(.failure(.system(operation: "audio.input.start", code: 0)))
        #expect(app.isIdle)
        let report = try #require(await app.audioReport())
        #expect(report.transcripts.map(\.text) == ["que horas são"])
        #expect(report.release == nil, "the microphone never opened, so nothing ended at a release")
        #expect(app.listeningProblem == nil, "the name can be listened for; it is off until the test turns it on")
    }

    @Test @MainActor func aTestIsNeverHeardInTheRoom() async throws {
        let bench = try Bench(), assembly = bench.assembly(bench.recording())
        defer { bench.end() }
        let app = WindowsAgentTestHost(try WindowsAgentTest(bench.options()), assembly, press: {}) { _ in }
        assembly.use(await app.hooks(registry: ProviderRegistry()) { _ in })
        #expect(assembly.sessionConfiguration().silentMode)
    }

    @Test("with no voice model, the script of the test says each sentence, and nothing for what has no voice", .timeLimit(.minutes(1)))
    @MainActor func theScriptSaysTheWords() async throws {
        let bench = try Bench(), wav = try bench.file(), script = bench.folder.appendingPathComponent("roteiro.json")
        defer { bench.end() }
        func words(_ json: String) throws -> (any SpeechToTextProvider)? {
            try Data(json.utf8).write(to: script)
            var options = bench.options(AgentTestAudioOptions(file: wav, mode: .open))
            options.providerScript = script
            return WindowsAgentTestHost(try WindowsAgentTest(options), bench.assembly(bench.recording()), press: {}) { _ in }.wordsOfTheScript()
        }
        #expect(try words(#"{"version": 1}"#) == nil, "the voice of the app hears then")
        let recognizer = try #require(try words(#"{"version": 1, "hears": ["abre o navegador", "fecha"]}"#))
        let session = try await recognizer.makeSession(locale: "pt-BR", format: AgentTestRoom.format)
        var said = session.transcripts.makeAsyncIterator()
        func sentence(loud: Bool) async throws {
            let samples = (0..<16_000).flatMap { index -> [UInt8] in
                let bits = UInt16(bitPattern: loud ? Int16(8_000 * sin(Double(index) * 2 * .pi * 440 / 16_000)) : 0)
                return [UInt8(bits & 0xFF), UInt8(bits >> 8)]
            }
            try await session.append(AudioChunk(format: AgentTestRoom.format, data: Data(samples), hostTimeNanos: 0))
            try await session.finishInput()
        }
        try await sentence(loud: true)
        #expect(try await said.next()?.text == "abre o navegador")
        try await sentence(loud: false)
        try await sentence(loud: true)
        #expect(try await said.next()?.text == "fecha")
        // The list ended.
        try await sentence(loud: true)
        await session.cancel()
        #expect(try await said.next() == nil)
    }

    @Test func theReportComesWithTheLogAndWithoutKeys() async throws {
        let bench = try Bench(), options = bench.options(), folder = options.reportDirectory
        defer { bench.end() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let raw = folder.appendingPathComponent(WindowsAgentTest.rawLogName)
        // Invented for this test.
        let key = "abcdefghijklmnopqrstuvwxyz012345"
        try Data("[versailles] pedido\nAuthorization: Bearer \(key)\n".utf8).write(to: raw)
        #expect(await WindowsAgentTest.write("no voice", options))
        let log = try String(contentsOf: folder.appendingPathComponent("log.txt"), encoding: .utf8)
        #expect(log.contains("[versailles] pedido") && !log.contains(key))
        #expect(!FileManager.default.fileExists(atPath: raw.path))
        let report = try JSONDecoder.agentTest.decode(AgentTestReport.self, from: Data(contentsOf: folder.appendingPathComponent("result.json")))
        #expect(report.outcome == .error && report.error == "no voice" && report.command == "que horas são")
        #expect(await !WindowsAgentTest.write("no voice", AgentTestOptions(command: "", reportDirectory: raw.appendingPathComponent("nada"))))
    }

    /// Beside the tests, in the folder of the build.
    private static let app = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("VersaillesWinApp.exe")

    @Test("opened by its icon, with no console, the app still keeps its log",
          .enabled(if: FileManager.default.fileExists(atPath: Self.app.path)), .timeLimit(.minutes(1)), arguments: [true, false])
    func theInstalledAppKeepsItsLog(isKept: Bool) async throws {
        let bench = try Bench(), folder = bench.options().reportDirectory
        defer { bench.end() }
        // Ends before any window: there is no such recording.
        let missing = bench.folder.appendingPathComponent("nada.wav").path
        // The privacy option and the folder of the record are of this launch alone.
        let option = ["-\(FailureLogStore.defaultsKey)", isKept ? "YES" : "NO"], own = on.merging(["LOCALAPPDATA": bench.folder.path]) { $1 }
        #expect(await exitCode(of: Self.app, ["--agent-test-audio", missing, "--agent-test-report", folder.path] + option, own) == 1)
        let trace = FailureLogStore.defaultDirectory(environment: own).appendingPathComponent(TraceLogFile.activeFilename)
        #expect(try String(contentsOf: folder.appendingPathComponent("log.txt"), encoding: .utf8).contains("agent test: error"),
                "who ran the test asked for its log, whatever the option says")
        #expect(FileManager.default.fileExists(atPath: trace.path) == isKept)
    }

    @Test func thePaidCallLimitIsSignaledOnceByTheTransport() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let test = try WindowsAgentTest(bench.options())
        let transport = PaidCallLimitedTransport(base: MockHTTPTransport(), onLimitExceeded: {
            test.paidCallLimit.exceeded()
        })
        let notified = OSAllocatedUnfairLock(initialState: 0)
        test.paidCallLimit.onLimit { notified.withLock { $0 += 1 } }
        let request = HTTPRequest(url: try #require(URL(string: "https://example.invalid/v1")), method: "POST",
                                  headers: [:], body: Data("{}".utf8))
        for _ in 0..<PaidCallLimitedTransport.defaultLimit {
            _ = try? await transport.send(request)
        }
        _ = try? await transport.send(request)
        _ = try? await transport.send(request)
        #expect(transport.usage.limitExceeded)
        #expect(notified.withLock { $0 } == 1)
    }
}

/// Starts a program with no console and with `extra` in its environment. It gets no open file of the tests that run beside this one:
/// Windows would not let them replace those files while it runs.
func launch(_ program: URL, _ arguments: [String], _ extra: [String: String], in current: URL? = nil) -> HANDLE? {
    let environment = ProcessInfo.processInfo.environment.merging(extra) { $1 }.map { "\($0)=\($1)\0" }.sorted().joined() + "\0"
    var block = Array(environment.utf16), line = Array(([program.path] + arguments).map { "\"\($0)\"" }.joined(separator: " ").utf16) + [0]
    var startup = STARTUPINFOW(), process = PROCESS_INFORMATION()
    startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
    guard CreateProcessW(nil, &line, nil, nil, false, DWORD(DETACHED_PROCESS | CREATE_UNICODE_ENVIRONMENT), &block,
                         current.map { wideString($0.path) }, &startup, &process) else { return nil }
    CloseHandle(process.hThread)
    return process.hProcess
}

func exitCode(of program: URL, _ arguments: [String], _ extra: [String: String]) async -> DWORD? {
    guard let running = launch(program, arguments, extra) else { return nil }
    defer { CloseHandle(running) }
    let address = UInt(bitPattern: running)
    let ended = await withCheckedContinuation { over in
        Thread.detachNewThread { over.resume(returning: WaitForSingleObject(HANDLE(bitPattern: address), 40_000) == WAIT_OBJECT_0) }
    }
    var code = DWORD(0)
    guard ended, GetExitCodeProcess(running, &code) else {
        TerminateProcess(running, 1)
        return nil
    }
    return code
}

/// They open a pill of their own: a program has one, and these take turns with the others that do.
extension WindowsPillTests {
    private typealias Bench = WindowsAgentTestTests.Bench

    @Test("holding through a pause keeps the request; the release sends it", .timeLimit(.minutes(1)))
    @MainActor func holdingSendsTheRequestAtTheRelease() async throws {
        let bench = try Bench(), clock = JumpingClock(until: .zero)
        defer { bench.end(); clock.letGo() }
        let wav = Bench.speech(silenceMs: 200, voiceMs: 500, pauseMs: 1_200, thenVoiceMs: 500, afterMs: 300)
        let recording = AgentTestAudioInput(room: AgentTestRoom(recording: wav, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        let host = WindowsUIHost()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: bench.folder.appendingPathComponent("providers.json")),
                                              microphone: recording, voicesFolder: folderWithNoVoices())
        let heard = OSAllocatedUnfairLock<[String]>(initialState: []), hands = HandsThatOnlyCount()
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "quanto é 2 mais 2" }, reserve: nil)
        hooks.heard = { event in if case let .transcript(words) = event, words.isFinal { heard.withLock { $0.append(words.text) } } }
        (hooks.observer, hooks.executor, hooks.silent) = (NotepadInFront(), hands, true)
        assembly.use(hooks)
        await assembly.start()
        let hold = WindowsInvocation(host, assembly), pressed = WindowsAudioInput.hostTimeNanos()
        host.onShortcut?(.pressed, pressed)
        await Self.until { await assembly.currentSession()?.state == .listening }
        clock.goOn(until: .milliseconds(2_750))
        await Self.until { recording.positionMs >= 2_700 }
        #expect(heard.withLock { $0 } == [], "the pause did not end the hold")
        // In the time of the recording, which went by in a moment.
        host.onShortcut?(.released, pressed + 2_750_000_000)
        await Self.until { !heard.withLock { $0 }.isEmpty }
        #expect(heard.withLock { $0 } == ["quanto é 2 mais 2"])
        #expect((recording.openedSpans.first?.endMs ?? 0) >= 2_700)
        _ = hold
        await assembly.leaveConversation()
        await assembly.stopAndClose()
        await recording.stop()
    }

    @Test("a spoken yes in silence approves the question", .timeLimit(.minutes(1)))
    @MainActor func theQuestionHearsAYes() async throws {
        // What the pill says to say.
        try await Self.answerTheQuestion(saying: "confirmar", playing: false, staysAsking: false, approves: true)
    }

    @Test("a spoken no refuses the question", .timeLimit(.minutes(1)))
    @MainActor func theQuestionHearsANo() async throws {
        try await Self.answerTheQuestion(saying: "não", playing: false, staysAsking: false)
    }

    @Test("a yes over sound may be the sound's, and approves nothing", .timeLimit(.minutes(1)))
    @MainActor func theQuestionDoesNotTakeAYesOverSound() async throws {
        try await Self.answerTheQuestion(saying: "confirmar", playing: true, staysAsking: true)
    }

    @MainActor private static func answerTheQuestion(saying answer: String, playing: Bool, staysAsking: Bool, approves: Bool = false) async throws {
        let bench = try Bench(), clock = JumpingClock(until: .milliseconds(900)), hands = HandsThatOnlyCount()
        defer { bench.end(); clock.letGo() }
        // The request, and nothing more until the question is there. Then the answer, over and over: whenever the microphone of the
        // question opens, one comes whole.
        let wav = Bench.speech(silenceMs: 200, voiceMs: 600, pauseMs: 1_500, thenVoiceMs: 700, times: 30, afterMs: 0)
        let recording = AgentTestAudioInput(room: AgentTestRoom(recording: wav, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
        let host = WindowsUIHost()
        defer { host.stop() }
        let assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(),
                                              configurationStore: ConfigurationStore(fileURL: bench.folder.appendingPathComponent("providers.json")),
                                              microphone: recording, voicesFolder: folderWithNoVoices())
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "arruma a janela" }, reserve: nil)
        (hooks.router, hooks.observer, hooks.executor) = (AsksBeforeQuitting(), NotepadInFront(), hands)
        hooks.stopRecognizer = WindowsOnDeviceParakeetProvider(inference: HearsOnly(text: answer))
        hooks.playback = SoundPlaying(playing)
        hooks.silent = true
        assembly.use(hooks)
        await assembly.start()
        let session = try #require(assembly.currentSession()), hold = WindowsInvocation(host, assembly)
        let events = await assembly.eventBus.subscribe()
        let pressed = WindowsAudioInput.hostTimeNanos()
        host.onShortcut?(.pressed, pressed)
        await until { recording.positionMs >= 850 }
        // In the time of the recording, which went by in a moment.
        host.onShortcut?(.released, pressed + 900_000_000)
        await until { await session.hasPendingConfirmation }
        let ending = Task {
            for await event in events { if case let .stepFinished(_, outcome) = event { return Optional(outcome) } }
            return nil
        }
        defer { ending.cancel() }
        let saying = Task {
            for step in 1...650 where !Task.isCancelled {
                clock.goOn(until: .milliseconds(900 + 100 * step))
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        defer { saying.cancel() }
        if staysAsking {
            // It was heard, and the pill says what does answer.
            await until { assembly.uiOverlay?.presentedHint == SpokenMessages.howToConfirm(shortcut: nil, saying: nil) }
            #expect(await session.state == .awaitingConfirmation, "a yes over sound must not approve")
            await assembly.interrupt()
        } else {
            await until { await !session.hasPendingConfirmation }
            // Nobody answering ends the question too: only the reason tells a no that was heard.
            if !approves { #expect(await ending.value == .skipped(reason: "confirmation declined")) }
        }
        await until { await session.state != .awaitingConfirmation }
        if approves { await until { await hands.steps == 1 } }
        #expect(await hands.steps == (approves ? 1 : 0))
        _ = hold
        await assembly.leaveConversation()
        await assembly.stopAndClose()
        await recording.stop()
    }

    /// Only the time limit of the test ends a wait for what never comes.
    @MainActor private static func until(_ condition: @MainActor () async -> Bool) async {
        while await !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
    }
}

/// Nobody asked to quit anything, so the real gate asks, whatever the settings of this computer.
struct AsksBeforeQuitting: TurnRouter {
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: [ActionStep(id: UUID(), action: .press(try KeyCombo(key: "q", modifiers: [.command])), origin: .planner)])
    }
}

/// The same screen on every computer.
struct NotepadInFront: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "notepad", name: "Bloco de notas", pid: 7), elements: [], capturedAt: Date()))
    }
    func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
}

/// Counts what it is asked to do, and does nothing.
actor HandsThatOnlyCount: StepExecutor {
    private(set) var steps = 0
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        steps += 1
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
    }
    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// The voice of this computer as it is, with a model that hears one thing in any voice.
struct HearsOnly: ParakeetTranscribing {
    let text: String
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        (samples.contains { abs($0) > 0.03 } ? text : "", nil)
    }
}

struct SoundPlaying: MediaPlaybackProbing {
    let playing: Bool
    init(_ playing: Bool) { self.playing = playing }
    func isAudioPlaying() async -> Bool? { playing }
    func isAnySoundPlaying() async -> Bool? { playing }
}
