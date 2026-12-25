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
private final class JumpingClock: AgentTestAudioClock, @unchecked Sendable {
    private let lock = NSLock()
    private let end: Duration
    private var time = Duration.zero
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var over = false

    init(until end: Duration) { self.end = end }

    var now: Duration { lock.withLock { time } }

    func sleep(until deadline: Duration) async throws {
        await withCheckedContinuation { wake in
            let goesOn = lock.withLock {
                guard over || deadline <= end else {
                    waiting.append(wake)
                    return false
                }
                time = max(time, deadline)
                return true
            }
            if goesOn { wake.resume() }
        }
    }

    func letGo() {
        let left = lock.withLock {
            defer { waiting = [] }
            over = true
            return waiting
        }
        for wake in left { wake.resume() }
    }
}

@Suite("App tested with a recording")
struct WindowsAgentTestTests {
    /// A folder of its own, a recording in it, and an app that touches nothing of the person's.
    private struct Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-teste-\(UUID().uuidString)", isDirectory: true)
        let clock = JumpingClock(until: .seconds(4))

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
                                   microphone: recording)
        }

        func recording() -> AgentTestAudioInput {
            AgentTestAudioInput(room: AgentTestRoom(recording: Self.voice, clock: clock, hostTime: WindowsAudioInput.hostTimeNanos))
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
        await assembly.listenForTheBar()
        let end = await stages.first { $0.stage == .turnFinished }
        #expect(end?.detail == "answered")
        #expect(heard.withLock { $0 }.count == 1)
        #expect(recording.openedSpans.first?.startMs == 0)
        await assembly.leaveConversation()
        #expect(!assembly.isConversing)
        await assembly.stop()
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
        #expect(report.release == nil, "nothing ends at the release yet")
        #expect(app.listeningProblem != nil)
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
          .enabled(if: FileManager.default.fileExists(atPath: Self.app.path)), .timeLimit(.minutes(1)))
    func theInstalledAppKeepsItsLog() async throws {
        let bench = try Bench(), folder = bench.options().reportDirectory
        defer { bench.end() }
        // Ends before any window: there is no such recording.
        let missing = bench.folder.appendingPathComponent("nada.wav").path
        #expect(await exitCode(of: ["--agent-test-audio", missing, "--agent-test-report", folder.path]) == 1)
        #expect(try String(contentsOf: folder.appendingPathComponent("log.txt"), encoding: .utf8).contains("agent test: error"))
    }

    private func exitCode(of arguments: [String]) async -> DWORD? {
        let environment = ProcessInfo.processInfo.environment.merging(on) { $1 }.map { "\($0)=\($1)\0" }.sorted().joined() + "\0"
        var block = Array(environment.utf16), line = Array(([Self.app.path] + arguments).map { "\"\($0)\"" }.joined(separator: " ").utf16) + [0]
        var startup = STARTUPINFOW(), process = PROCESS_INFORMATION()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        guard CreateProcessW(nil, &line, nil, nil, false, DWORD(DETACHED_PROCESS | CREATE_UNICODE_ENVIRONMENT), &block, nil, &startup, &process),
              let running = process.hProcess else { return nil }
        CloseHandle(process.hThread)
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
}
