import AppKit
import Darwin
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// One-shot agent test run (`VERSAILLES_AGENT_TEST=1`): connects `AgentTestDriver` to `AppComposition`.
/// Nothing listens for input from outside the process, and no confirmation is ever approved.
@MainActor
final class AgentTestRunner {
    private static let rawLogName = ".log.raw"
    private let driver: AgentTestDriver

    /// Sends stdout and stderr to the report directory before anything logs.
    /// Returns `false` when the directory is unsafe or cannot be prepared; the app then quits without a report.
    static func prepare(_ options: AgentTestOptions) -> Bool {
        let directory: URL
        do {
            directory = try AgentTestOptions.validateReportDestination(options.reportDirectory.path)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            FileHandle.standardError.write(Data("Versailles agent test: cannot prepare the report folder: \(error)\n".utf8))
            return false
        }
        let raw = directory.appendingPathComponent(rawLogName).path
        let descriptor = open(raw, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { return false }
        setvbuf(stdout, nil, _IOLBF, 0)
        dup2(descriptor, STDOUT_FILENO)
        dup2(descriptor, STDERR_FILENO)
        close(descriptor)
        return true
    }

    init(options: AgentTestOptions, app: AppComposition, paidCallTransport: PaidCallLimitedTransport? = nil,
         front: AgentTestFrontApplication? = nil, recording: AgentTestAudioInput? = nil) {
        let host = AppAgentTestHost(options: options, app: app, paidCallTransport: paidCallTransport, front: front,
                                    recording: recording)
        driver = AgentTestDriver(options: options, host: host)
    }

    /// Writes an error-only report for a valid test launch that failed before creating the session
    /// (for example, when `--agent-test-keys` rejects `~/.config/versailles/keys.env`).
    static func reportError(_ message: String, options: AgentTestOptions) {
        let recorder = AgentTestRecorder(command: options.command,
                                         provider: options.providerScript == nil ? .configured : .scripted,
                                         startedAt: Date())
        Task {
            await recorder.recordError(message)
            let report = await recorder.finish(succeeded: false, timedOut: false, journal: [], captures: .init(),
                                               finishedAt: Date(), paidCalls: 0, paidCallLimitExceeded: false)
            print("Versailles agent test: \(report.outcome.rawValue)")
            write(report, to: options.reportDirectory)
            AgentTestRunner.quit()
        }
    }

    /// Writes a report that only carries an error, for launches whose options are malformed.
    /// Returns `false` when no safe report can be written; the caller must then quit by itself.
    static func reportInvalid(_ message: String, arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: AgentTestOptions.reportFlag), index + 1 < arguments.count,
              let directory = try? AgentTestOptions.validateReportDestination(arguments[index + 1]) else {
            return false
        }
        let options = AgentTestOptions(command: "", reportDirectory: directory)
        guard prepare(options) else { return false }
        let recorder = AgentTestRecorder(command: "", provider: .configured, startedAt: Date())
        Task {
            await recorder.recordError("invalid agent test options: \(message)")
            let report = await recorder.finish(succeeded: false, timedOut: false, journal: [], captures: .init(),
                                               finishedAt: Date())
            write(report, to: directory)
            AgentTestRunner.quit()
        }
        return true
    }

    @discardableResult
    func run() async -> AgentTestRunResult {
        await driver.run()
    }

    /// By the run loop, never from inside a task: what gives the volume back as the app quits checks its queue, and in an app
    /// linked as this one that check fails inside a task and brings the app down.
    fileprivate static func quit() {
        RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    /// `log.txt` first, then `result.json`: the result marks a complete report.
    fileprivate static func write(_ report: AgentTestReport, to directory: URL) {
        fflush(stdout)
        fflush(stderr)
        let raw = directory.appendingPathComponent(rawLogName)
        let log = (try? String(contentsOf: raw, encoding: .utf8)) ?? ""
        try? Data(AgentTestReport.redactLog(log).utf8).write(to: directory.appendingPathComponent("log.txt"),
                                                            options: .atomic)
        try? FileManager.default.removeItem(at: raw)
        // Later output would recreate nothing: the descriptor still points at the unlinked raw file.
        if let data = try? report.encoded() {
            try? data.write(to: directory.appendingPathComponent("result.json"), options: .atomic)
        }
    }
}

@MainActor
private final class AppAgentTestHost: AgentTestHost, AgentTestVoiceSurface {
    private let recording: AgentTestAudioInput?
    private var timeline = AgentTestVoiceTimeline()
    /// Only in a run called by name.
    private var calls = AgentTestCallTimeline()
    private var pillFailure: String?
    private var answer: String?
    private var stopped = false
    private let options: AgentTestOptions
    private let app: AppComposition
    private let paidCallTransport: PaidCallLimitedTransport?
    private let front: AgentTestFrontApplication?
    private let screen = ScreenCaptureKitSource()

    init(options: AgentTestOptions, app: AppComposition, paidCallTransport: PaidCallLimitedTransport?,
         front: AgentTestFrontApplication?, recording: AgentTestAudioInput?) {
        self.recording = recording
        self.options = options
        self.app = app
        self.paidCallTransport = paidCallTransport
        self.front = front
        app.model.voiceForThisRun = options.audio?.voice
    }

    func log(_ message: String) async {
        print(message)
    }

    func loadConfigured() async {
        await app.model.load()
    }

    func capture(named name: String) async -> AgentTestCaptureResult {
        // Preflight only: the test mode must never raise a permission prompt on the bench.
        guard CGPreflightScreenCaptureAccess() else {
            return .failed("screen recording is not granted to this process")
        }
        let config = CaptureConfiguration(maxDimension: 2560, format: .png, idleFPS: 1, activeFPS: 1,
                                          changeThreshold: 0, excludeOwnWindows: false, showsCursor: true)
        do {
            let frame = try await screen.capture(config)
            try frame.image.data.write(to: options.reportDirectory.appendingPathComponent(name), options: .atomic)
            return .captured(name)
        } catch {
            return .failed(String(describing: error))
        }
    }

    func runTurn(command: String,
                 registry: ProviderRegistry?,
                 onEvent: @escaping @Sendable (AgentEvent) async -> Void,
                 onTiming: @escaping @Sendable (LoopTimingEvent) async -> Void) async -> AgentTestTurnOutcome {
        let front = front
        let hooks = AppComposition.AgentTestHooks(
            registry: registry,
            event: { event in await onEvent(event) },
            timing: { timing in await onTiming(timing) },
            restoreFront: {
                guard let front else { return }
                // Kinds only in the log, never which app.
                let outcome = await front.restore()
                print("Versailles agent test: front app \(outcome.rawValue)")
            })
        app.overlay.answered = { [weak self] in
            self?.answer = $0
            self?.calls.answered(atMs: self?.recording?.positionMs ?? 0)
        }
        if let audio = options.audio, let recording {
            var outcome = await runRecording(audio, recording, hooks: hooks)
            outcome.answer = answer
            return outcome
        }
        let succeeded = await app.runInvocationForAgentTest(command, hooks: hooks)
        return AgentTestTurnOutcome(succeeded: succeeded, notice: app.model.notice, answer: answer)
    }

    func stop() async {
        stopped = true
        app.stop()
        if recording != nil { await app.interruptRecordingTest() }
    }

    func declineConfirmation() async { await app.declineForTest() }

    // MARK: - Recorded audio

    private func runRecording(_ audio: AgentTestAudioOptions, _ input: AgentTestAudioInput,
                              hooks typed: AppComposition.AgentTestHooks) async -> AgentTestTurnOutcome {
        // A scripted run skips the settings load, and the chosen voice comes from them.
        if typed.registry != nil { await app.model.load() }
        var hooks = typed
        hooks.event = { [weak self] event in
            self?.timeline.record(event, atMs: input.positionMs)
            self?.calls.record(event, atMs: input.positionMs)
            await typed.event(event)
        }
        hooks.timing = { [weak self] timing in
            self?.timeline.record(timing, atMs: input.positionMs)
            self?.calls.record(timing, atMs: input.positionMs)
            await typed.timing(timing)
        }
        hooks.voice = { [weak self] voice in
            RecordedVoice(base: voice) { transcript in
                self?.timeline.heard(transcript.text, isFinal: transcript.isFinal, atMs: input.positionMs)
                self?.calls.heard(transcript.text, isFinal: transcript.isFinal,
                                  lastWordMs: transcript.wordTimes?.last.flatMap(input.room.positionMs(ofHostTime:)),
                                  atMs: input.positionMs)
                // Called by name, the words are only in the report.
                if audio.mode == .wake { return }
                print("audio heard t=\(input.positionMs) \(transcript.isFinal ? "final" : "partial"): \(transcript.text)")
            }
        }
        hooks.heardTwice = { [weak self] in self?.timeline.decided($0, atMs: input.positionMs) }
        hooks.failure = { [weak self] in
            self?.pillFailure = $0
            self?.calls.failed($0, atMs: input.positionMs)
        }
        if audio.mode == .wake { followTheListening(input, &hooks) }
        if let problem = await app.prepareRecordingTest(hooks) {
            return AgentTestTurnOutcome(succeeded: false, notice: problem)
        }
        var opened = false
        do {
            opened = try await AgentTestVoiceScript(options: audio, input: input).run(on: self)
        } catch {
            pillFailure = "the recorded run was interrupted"
        }
        let problem = opened ? nil : listeningProblem
        await app.endRecordingTest()
        ShortcutTrace.observe(nil)
        for line in await audioReport()?.summary ?? [] { print(line) }
        if audio.mode == .wake {
            // What the pill could not do is said with its utterance: the run itself went to the end.
            return AgentTestTurnOutcome(succeeded: opened, notice: opened ? nil
                : problem ?? "the listening for the name did not open its microphone")
        }
        let notice = pillFailure
            ?? (!opened ? "the microphone never opened" : timeline.routed ? nil : "no request was routed")
        return AgentTestTurnOutcome(succeeded: notice == nil, notice: notice)
    }

    private func followTheListening(_ input: AgentTestAudioInput, _ hooks: inout AppComposition.AgentTestHooks) {
        hooks.room = input.room
        // Everybody works in the app in front, whatever the last request left there.
        hooks.restoreFront = nil
        hooks.called = { [weak self] call, opened in
            self?.calls.called(phrase: call.phrase, request: call.request, opened: opened,
                               lastWordMs: call.wordTimes?.last.flatMap(input.room.positionMs(ofHostTime:)),
                               atMs: input.positionMs)
        }
        hooks.refused = { [weak self] text, reason in
            let atMs = input.positionMs
            Task { @MainActor in self?.calls.refused(text, reason: reason, atMs: atMs) }
        }
        ShortcutTrace.observe { [weak self] line, category in
            guard category == "wake" else { return }
            let atMs = input.positionMs
            Task { @MainActor in self?.calls.listening(line, atMs: atMs) }
        }
    }

    func audioReport() async -> AgentTestAudioReport? {
        guard let audio = options.audio, let recording else { return nil }
        var report = timeline.report(options: audio, recording: recording.recording, microphone: recording.openedSpans)
        if audio.mode == .wake {
            report.utterances = calls.utterances(of: recording.recording.speechSpans(), journal: await app.journalEntries())
        }
        return report
    }

    func extraTimeout() async -> Duration {
        guard let audio = options.audio, let recording else { return .zero }
        // The recording itself, plus the app list and the recognizer load before it starts.
        return .milliseconds(recording.recording.durationMs) + audio.releaseAfter + .seconds(20)
    }

    func pressShortcut() { if !stopped { app.pressShortcutForTest() } }
    func releaseShortcut() { app.releaseShortcutForTest() }
    func activateListening() { if !stopped { app.toggleInvocation() } }
    func listenForTheName() { if !stopped { app.startWake() } }
    var listeningProblem: String? { app.recordingTestListeningProblem }
    func isAtRest() async -> Bool { await app.recordingTestIsAtRest() }
    var isIdle: Bool { app.recordingTestIsIdle }
    func isQuiet() async -> Bool { await app.recordingTestIsQuiet() }
    func close() { app.closeRecordingTestPill() }

    func journalEntries() async -> [JournalEntry] {
        await app.journalEntries()
    }

    func paidCallUsage() async -> AgentTestPaidCallUsage {
        paidCallTransport?.usage ?? AgentTestPaidCallUsage()
    }

    func providerConfigSource() async -> AgentTestProviderConfigSource? {
        app.lastProviderConfigSource
    }

    func writeReport(_ report: AgentTestReport) async {
        AgentTestRunner.write(report, to: options.reportDirectory)
    }

    func terminate(exitCode: Int32) async {
        AgentTestRunner.quit()
    }
}

/// The pill's voice, unchanged, with every partial and final noted on the way.
private struct RecordedVoice: InvocationVoiceControlling {
    let base: any InvocationVoiceControlling
    let heard: @MainActor @Sendable (Transcript) -> Void

    var events: AsyncStream<VoiceEvent> {
        let (events, copied) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, heard] in
            for await event in source {
                if case let .transcript(transcript) = event { await heard(transcript) }
                copied.yield(event)
            }
            copied.finish()
        }
        copied.onTermination = { _ in forwarding.cancel() }
        return events
    }

    var errors: AsyncStream<VersaillesError> { base.errors }
    var level: AsyncStream<Float> { base.level }
    var isListeningNow: Bool { get async { await base.isListeningNow } }
    func startListening(locale: String, format: AudioFormat) async throws {
        try await base.startListening(locale: locale, format: format)
    }
    func stopListening() async { await base.stopListening() }
    func stopListeningAfterTheRequest() async { await base.stopListeningAfterTheRequest() }
    func setManualEndpointing(_ manual: Bool) async { await base.setManualEndpointing(manual) }
    func finishUtterance() async { await base.finishUtterance() }
}
