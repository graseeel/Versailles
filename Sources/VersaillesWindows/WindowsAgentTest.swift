import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// The first paid call past the limit, shared by the transport and the app running the test.
final class PaidCallLimitSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (@Sendable () -> Void)?

    func onLimit(_ action: @escaping @Sendable () -> Void) { lock.withLock { self.action = action } }
    func exceeded() { lock.withLock { action }?() }
}

/// One run of the app as a test (`AgentTestOptions`, the same as on the Mac): a typed request, or a recording in the
/// microphone's place. What the app did goes to a folder, and the app quits. Nothing from outside the process is listened
/// to, and no confirmation is ever approved.
public struct WindowsAgentTest: Sendable {
    static let rawLogName = ".log.raw"
    /// No report could be written, as on the Mac.
    static let nowhereToWrite: Int32 = 73

    let options: AgentTestOptions
    let recording: AgentTestAudioInput?
    let paidCalls: PaidCallLimitedTransport?
    let paidCallLimit: PaidCallLimitSignal
    private let keys: [String: String]?

    enum Launch {
        case ordinary
        case test(WindowsAgentTest)
        /// The test cannot start, and why.
        case failed(String, AgentTestOptions)
        case nowhere
    }

    // MARK: - The launch

    /// What this launch asks for. Nil: the app opens as always. A test that cannot start says why in its report and ends the
    /// process here.
    public static func asked() -> WindowsAgentTest? {
        switch launch(CommandLine.arguments, ProcessInfo.processInfo.environment, keepingLogs: { keepLogs(in: $0) }) {
        case .ordinary: return nil
        case let .test(test): return test
        case let .failed(reason, options): end(options, reason)
        case .nowhere: exit(nowhereToWrite)
        }
    }

    /// `keepingLogs`: false when the folder cannot take the report.
    static func launch(_ arguments: [String], _ environment: [String: String], keepingLogs: (URL) -> Bool) -> Launch {
        switch AgentTestOptions.parse(arguments: arguments, environment: environment) {
        case .disabled: return .ordinary
        case let .invalid(message):
            guard let flag = arguments.firstIndex(of: AgentTestOptions.reportFlag), flag + 1 < arguments.count,
                  let folder = try? AgentTestOptions.validateReportPath(arguments[flag + 1]), keepingLogs(folder) else { return .nowhere }
            return .failed("invalid agent test options: \(message)", AgentTestOptions(command: "", reportDirectory: folder))
        case let .enabled(options):
            guard keepingLogs(options.reportDirectory) else { return .nowhere }
            do { return .test(try WindowsAgentTest(options)) } catch { return .failed("\(error)", options) }
        }
    }

    init(_ options: AgentTestOptions) throws {
        guard options.audio?.voice != .appleSpeech else {
            throw VersaillesError.unsupported("Windows has no voice of Apple: leave \(AgentTestOptions.voiceFlag) out, or ask for parakeet")
        }
        self.options = options
        recording = try options.audio.map { audio in
            // On the clock of the Windows microphone: what joins two openings compares both.
            AgentTestAudioInput(room: AgentTestRoom(recording: try AgentTestWAV.load(audio.file), hostTime: WindowsAudioInput.hostTimeNanos))
        }
        keys = options.loadKeys ? try AgentTestKeys.loadEnvironment(from: AgentTestKeys.defaultFileURL) : nil
        let limit = PaidCallLimitSignal()
        paidCallLimit = limit
        paidCalls = options.loadKeys ? PaidCallLimitedTransport(base: URLSessionTransport(), onLimitExceeded: {
            limit.exceeded()
        }) : nil
    }

    /// What the app logs goes to a file beside the report from here on. It has to come before the first line logged:
    /// Foundation remembers where that one went.
    static func keepLogs(in folder: URL) -> Bool {
        guard (try? AgentTestOptions.validateReportDestination(folder.path)) != nil,
              (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return false }
        let file = folder.appendingPathComponent(rawLogName).path.replacingOccurrences(of: "/", with: "\\")
            .withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_APPEND_DATA), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
        guard let file, file != INVALID_HANDLE_VALUE else { return false }
        let log = _open_osfhandle(Int(bitPattern: file), _O_APPEND)
        var outputs: [Int32] = [1, 2]
        // Opened by its icon, the app has no console: these two lead nowhere, and get numbers of their own when opened again.
        for stream in [stdout, stderr] where _fileno(stream) < 0 {
            var opened: UnsafeMutablePointer<FILE>?
            _ = freopen_s(&opened, "NUL", "w", stream)
            outputs.append(_fileno(stream))
        }
        return log >= 0 && outputs.allSatisfy { _dup2(log, $0) == 0 }
    }

    // MARK: - The run

    /// The app's own session, hearing the recording and with the keys of the test.
    public func assembly(_ ui: WindowsUIHost) -> WindowsSessionAssembly {
        let secrets = keys.map { keys in
            LayeredSecretStore(overlay: EnvironmentSecretStore(environment: keys),
                               base: ChainedSecretStore(primary: WindowsCredentialStore(), fallback: EnvironmentSecretStore()))
        }
        return WindowsSessionAssembly(uiHost: ui, includeConsoleHostsAsOwn: false, secrets: secrets,
                                      transport: paidCalls ?? URLSessionTransport(), microphone: recording ?? WindowsAudioInput())
    }

    /// Does what the launch asked for, writes the report and ends the process.
    @MainActor
    public func run(_ assembly: WindowsSessionAssembly, on ui: WindowsUIHost) async {
        // The shortcut itself, from where Windows tells of it.
        let app = WindowsAgentTestHost(self, assembly, press: {
            if let shortcut = ui.onShortcut {
                shortcut(.pressed, WindowsAudioInput.hostTimeNanos())
            } else {
                ui.onAction?(.hotkeyPressed)
            }
        }, release: {
            ui.onShortcut?(.released, WindowsAudioInput.hostTimeNanos())
        }) { code in
            // Whatever a request under way is waiting for.
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { exit(code) }
            await assembly.stop()
            ui.stop()
            exit(code)
        }
        paidCallLimit.onLimit {
            WindowsTrace.log("agent test: paid call limit exceeded")
            Task { @MainActor in await app.stop() }
        }
        _ = await AgentTestDriver(options: options, host: app).run()
    }

    /// Two of them would answer to the same shortcut.
    public func endAsItIsOpenAlready() -> Never { Self.end(options, "Versailles is open on this computer: quit it first") }

    private static func end(_ options: AgentTestOptions, _ reason: String) -> Never {
        Task { exit(await write(reason, options) ? 1 : nowhereToWrite) }
        dispatchMain()
    }

    // MARK: - The report

    static func write(_ failure: String, _ options: AgentTestOptions) async -> Bool {
        let recorder = AgentTestRecorder(command: options.command, provider: options.providerScript == nil ? .configured : .scripted,
                                         startedAt: Date())
        await recorder.recordError(failure)
        WindowsTrace.log("Versailles agent test: \(AgentTestOutcome.error.rawValue)")
        return write(await recorder.finish(succeeded: false, timedOut: false, journal: [], captures: .init(), finishedAt: Date()),
                     to: options.reportDirectory)
    }

    /// `log.txt` first, then `result.json`: with the result there, the report is whole.
    static func write(_ report: AgentTestReport, to folder: URL) -> Bool {
        WindowsTrace.flush()
        let raw = folder.appendingPathComponent(rawLogName)
        let log = (try? Data(contentsOf: raw)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        do {
            try Data(AgentTestReport.redactLog(log).utf8).write(to: folder.appendingPathComponent("log.txt"), options: .atomic)
            try? FileManager.default.removeItem(at: raw)
            try report.encoded().write(to: folder.appendingPathComponent("result.json"), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

/// What the run puts in the app's session.
extension WindowsSessionAssembly {
    /// The app leaves it empty. Nothing here answers a confirmation.
    struct TestHooks: Sendable {
        /// Decides and plans in the place of the providers of Settings. Who hears is still theirs.
        var registry: ProviderRegistry?
        /// In the place of the saved one, which stays as it is.
        var configuration: ProvidersConfiguration?
        /// The voice on this computer, even turned off in Settings, and nobody in its place when it fails.
        var hearsOnThisComputer = false
        /// Who hears, on a computer with no voice on it.
        var recognizer: (any SpeechToTextProvider)?
        /// Nothing is said aloud: the answers are in the report.
        var silent = false
        /// Who reads the replies, so that a test decides for how long.
        var textToSpeech: (any TextToSpeechProvider)?
        /// All that the microphone brings, also what the open conversation then leaves out.
        var heard: (@Sendable (VoiceEvent) async -> Void)?
        var timing: (@Sendable (LoopTimingEvent) async -> Void)?
        /// In the place of the router of Settings, so a recording can reach a question.
        var router: (any TurnRouter)?
        /// In the place of the screen of this computer, and of the hands on it: a question can be answered to the end with nothing done.
        /// What asks is always the real gate.
        var observer: (any Observer)?
        var executor: (any StepExecutor)?
        /// The time by which the listening for the name counts, when the recorded room has its own.
        var wakeClock: (any WakeClock)?
        /// In the place of the voice on this computer, for "para" and the answer. Never a cloud recognizer.
        var stopRecognizer: (any OnDeviceSpeechRecognizing)?
        /// Whether something is playing, when the test must not depend on the speakers of this computer.
        var playback: (any MediaPlaybackProbing)?
        /// What the room measurement says, when the test must not depend on what this computer plays while the
        /// whole suite runs beside it. Nil: measured from the machine, as in the app.
        var measured: MeasuredVoice?
        /// Takes the lines of what happens to a request, in the place of the record of this computer.
        var log: (@Sendable (String) -> Void)?
    }

    /// For the sessions built from now on.
    func use(_ hooks: TestHooks) { stateLock.withLock { test = hooks } }

    func watchForTest(_ coordinator: SessionCoordinator) async {
        guard let timing = stateLock.withLock({ test.timing }) else { return }
        let stages = await coordinator.subscribeTiming()
        Task { for await stage in stages { await timing(stage) } }
    }

    /// `submitText`, and whether all that was asked was done.
    func submitForTest(_ text: String) async -> Bool {
        guard let (transcript, session) = await typed(text) else { return false }
        return await TurnCompletion.run(transcript, using: session)
    }

    /// Why nobody would understand a recording, or nil. The voice on this computer loads first, as in an app open for a while.
    func voiceProblemForTest() async -> String? {
        guard hearsSpeech else { return "no voice is chosen in this app's settings" }
        guard let engine = stateLock.withLock({ voiceState.parakeet }) else { return nil }
        let silence = AudioChunk(format: AgentTestRoom.format, data: Data(count: 2 * AgentTestRoom.blockFrames), hostTimeNanos: 0)
        guard (try? await engine.words(in: [silence])) != nil else { return "the voice on this computer did not load" }
        return nil
    }
}

/// The app as the common driver sees it.
@MainActor
final class WindowsAgentTestHost: AgentTestHost, AgentTestVoiceSurface {
    private let test: WindowsAgentTest
    private let assembly: WindowsSessionAssembly
    private let press: @Sendable () -> Void
    private let release: @Sendable () -> Void
    private let quit: @Sendable (Int32) async -> Void
    private var timeline = AgentTestVoiceTimeline()
    /// Only in a run called by name.
    private var calls = AgentTestCallTimeline()
    private var state = AgentState.idle
    /// From the press to the microphone, or to what went wrong on the way.
    private var isOpening = false
    /// From the start of a sentence to its words, which a busy computer may take long to read.
    private var isBeingSaid = false
    private var stopped = false
    private var wroteReport = false
    private var configurationSource: AgentTestProviderConfigSource?
    private let answer = OSAllocatedUnfairLock<String?>(initialState: nil)

    init(_ test: WindowsAgentTest, _ assembly: WindowsSessionAssembly, press: @escaping @Sendable () -> Void,
         release: @escaping @Sendable () -> Void = {},
         quit: @escaping @Sendable (Int32) async -> Void) {
        (self.test, self.assembly, self.press, self.release, self.quit) = (test, assembly, press, release, quit)
    }

    // MARK: - The request

    func hooks(registry: ProviderRegistry?, onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> WindowsSessionAssembly.TestHooks {
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.registry = registry
        if registry == nil { hooks.configuration = await configurationForThisRun() }
        hooks.hearsOnThisComputer = test.options.audio?.voice == .parakeetLocal
        hooks.recognizer = wordsOfTheScript()
        hooks.silent = true
        hooks.heard = { [weak self] in await self?.heard($0) }
        hooks.timing = { [weak self] in
            await self?.measured($0)
            await onTiming($0)
        }
        return hooks
    }

    func runTurn(command: String, registry: ProviderRegistry?, onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome {
        assembly.use(await hooks(registry: registry, onTiming: onTiming))
        let recording = test.recording
        assembly.uiOverlay?.watchAnswers { [answer, weak self, recording] text in
            answer.withLock { $0 = text }
            Task { @MainActor in self?.calls.answered(atMs: recording?.positionMs ?? 0) }
        }
        let events = await assembly.eventBus.subscribe()
        let watching = Task { [weak self] in
            for await event in events {
                guard let self else { break }
                happened(event)
                if let recording = test.recording { calls.record(event, atMs: recording.positionMs) }
                await onEvent(event)
            }
        }
        defer { watching.cancel() }
        await assembly.start()
        if test.options.audio?.mode == .wake { followTheListening() }
        var outcome: AgentTestTurnOutcome
        if let audio = test.options.audio, let recording = test.recording {
            outcome = await play(recording, audio)
        } else {
            outcome = AgentTestTurnOutcome(succeeded: await assembly.submitForTest(command))
        }
        outcome.answer = answer.withLock { $0 }
        return outcome
    }

    /// The words of each sentence, when the script of the test says them. All the rest hears the recording.
    func wordsOfTheScript() -> (any SpeechToTextProvider)? {
        guard test.options.audio != nil, let file = test.options.providerScript,
              let lines = (try? AgentTestScript.decode(Data(contentsOf: file)))?.hears, !lines.isEmpty else { return nil }
        WindowsTrace.log("audio: the words of the sentences come from the script of the test, and not from a voice model")
        let left = OSAllocatedUnfairLock(initialState: lines[...])
        return WindowsParakeetProvider(hear: { _ in left.withLock { $0.popFirst() } ?? "" }, reserve: nil)
    }

    /// With keys of the test and no provider in Settings, the smallest set of providers that uses them.
    private func configurationForThisRun() async -> ProvidersConfiguration? {
        let selection = await AgentTestProviderConfigSelector.select(
            hasTestKeys: test.options.loadKeys, onboardingCompleted: await assembly.hasEnabledProviders(), secretStore: assembly.secrets)
        configurationSource = selection.source
        return selection.configuration
    }

    private func play(_ recording: AgentTestAudioInput, _ audio: AgentTestAudioOptions) async -> AgentTestTurnOutcome {
        if let problem = await assembly.voiceProblemForTest() { return AgentTestTurnOutcome(succeeded: false, notice: problem) }
        var problem: String?
        do {
            if try await !AgentTestVoiceScript(options: audio, input: recording).run(on: self) {
                problem = audio.mode == .wake ? listeningProblem : "the microphone never opened"
            }
        } catch {
            problem = "the recorded run was interrupted"
        }
        await assembly.leaveConversation()
        await recording.stop()
        if audio.mode == .wake { ShortcutTrace.observe(nil) }
        for line in await audioReport()?.summary ?? [] { WindowsTrace.log(line) }
        problem = problem ?? (timeline.routed ? nil : "no request was routed")
        return AgentTestTurnOutcome(succeeded: problem == nil, notice: problem)
    }

    func stop() async {
        stopped = true
        await assembly.interrupt()
        await assembly.leaveConversation()
    }

    /// No to the question on the screen, as Esc: the run goes on with the next utterance.
    func declineConfirmation() async {
        guard let overlay = assembly.uiOverlay, overlay.pendingConfirmationCount > 0 else {
            await stop()
            return
        }
        overlay.declinePresentedConfirmation()
    }

    /// In a run called by name, the controller's calls and refusals go to their own timeline.
    private func followTheListening() {
        guard let recording = test.recording, let controller = MainActor.assumeIsolated({ assembly.wakeOnMainForTest.controller }) else { return }
        let open = controller.open
        controller.open = { [weak self] call in
            let opened = open(call)
            Task { @MainActor in
                self?.calls.called(phrase: call.phrase, request: call.request, opened: opened,
                                   lastWordMs: call.wordTimes?.last.flatMap(recording.room.positionMs(ofHostTime:)),
                                   atMs: recording.positionMs)
            }
            return opened
        }
        let transcripts = controller.transcripts
        controller.transcripts = TranscriptDebugLog(handingOver: { [weak self] stage, text, reason in
            transcripts.record(stage, text, reason: reason)
            guard stage == .wake else { return }
            Task { @MainActor in self?.calls.refused(text, reason: reason ?? "refused", atMs: recording.positionMs) }
        })
        ShortcutTrace.observe { [weak self] line, category in
            guard category == "wake" else { return }
            Task { @MainActor in self?.calls.listening(line, atMs: recording.positionMs) }
        }
    }

    // MARK: - What happened

    func happened(_ event: AgentEvent) {
        if let recording = test.recording { timeline.record(event, atMs: recording.positionMs) }
        switch event {
        case let .stateChanged(now):
            state = now
            if now != .idle { isOpening = false }
            // The microphone closed: no words are coming.
            if now != .listening { isBeingSaid = false }
        case .failure: isOpening = false
        default: break
        }
    }

    func heard(_ event: VoiceEvent) {
        guard let recording = test.recording else { return }
        switch event {
        case .userSpeechStarted: isBeingSaid = true
        // After the words, if there were any.
        case .endpointReached: isBeingSaid = false
        case let .transcript(words):
            timeline.heard(words.text, isFinal: words.isFinal, atMs: recording.positionMs)
            calls.heard(words.text, isFinal: words.isFinal,
                        lastWordMs: words.wordTimes?.last.flatMap(recording.room.positionMs(ofHostTime:)),
                        atMs: recording.positionMs)
            // The words are in the report and never in the log.
            WindowsTrace.log("audio heard t=\(recording.positionMs) \(words.isFinal ? "final" : "partial") chars=\(words.text.count)")
        default: break
        }
    }

    private func measured(_ timing: LoopTimingEvent) {
        if let recording = test.recording {
            timeline.record(timing, atMs: recording.positionMs)
            calls.record(timing, atMs: recording.positionMs)
        }
    }

    // MARK: - The shortcut and the pill

    func pressShortcut() {
        guard !stopped else { return }
        isOpening = true
        press()
    }

    func releaseShortcut() {
        guard !stopped else { return }
        release()
    }

    /// "Falar agora", in the tray, is the shortcut.
    func activateListening() { pressShortcut() }

    /// The listening for the name, in the same room (`AgentTestRoom`) as the request.
    func listenForTheName() { assembly.listenForTheNameForTest() }
    var listeningProblem: String? { MainActor.assumeIsolated { assembly.wakeListeningProblem() } }

    private var isResting: Bool { [.idle, .interrupted, .error].contains(state) }
    var isIdle: Bool { !isOpening && isResting && !assembly.isConversing && !assembly.isMidRequest }

    func isAtRest() async -> Bool {
        guard isIdle else { return false }
        return await assembly.wakeIsAtRest()
    }

    func isQuiet() async -> Bool { !isOpening && !isBeingSaid && (isResting || state == .listening) }

    func close() { Task { await assembly.leaveConversation() } }

    // MARK: - The report

    func log(_ message: String) async { WindowsTrace.log(message) }
    /// The session reads the settings as it is built.
    func loadConfigured() async {}

    func capture(named name: String) async -> AgentTestCaptureResult {
        do {
            let frame = try await assembly.screen.capture(CaptureConfiguration(
                maxDimension: 2560, format: .png, idleFPS: 1, activeFPS: 1, changeThreshold: 0, excludeOwnWindows: false, showsCursor: true))
            try frame.image.data.write(to: test.options.reportDirectory.appendingPathComponent(name), options: .atomic)
            return .captured(name)
        } catch {
            return .failed("\(error)")
        }
    }

    func audioReport() async -> AgentTestAudioReport? {
        guard let audio = test.options.audio, let recording = test.recording else { return nil }
        var report = timeline.report(options: audio, recording: recording.recording, microphone: recording.openedSpans)
        if audio.mode == .wake {
            report.utterances = calls.utterances(of: recording.recording.speechSpans(), journal: await assembly.journal.entries())
        }
        return report
    }

    func extraTimeout() async -> Duration {
        guard let audio = test.options.audio, let recording = test.recording else { return .zero }
        // The recording itself, plus the list of applications and the voice, which load before it starts.
        return .milliseconds(recording.recording.durationMs) + audio.releaseAfter + .seconds(20)
    }

    func journalEntries() async -> [JournalEntry] { await assembly.journal.entries() }
    func paidCallUsage() async -> AgentTestPaidCallUsage { test.paidCalls?.usage ?? AgentTestPaidCallUsage() }
    func providerConfigSource() async -> AgentTestProviderConfigSource? { configurationSource }
    func writeReport(_ report: AgentTestReport) async { wroteReport = WindowsAgentTest.write(report, to: test.options.reportDirectory) }
    func terminate(exitCode: Int32) async { await quit(wroteReport ? exitCode : WindowsAgentTest.nowhereToWrite) }
}
