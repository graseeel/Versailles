import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite(.serialized) struct WindowsMicrophoneContentionTests {
    @Test func aRealRequestClosesAnOpenMicrophoneTestAndUpdatesTheScreen() async throws {
        try await withinOneMinute {
            let bench = try await ContentionBench()
            defer { bench.end() }

            await bench.take("voice.micTest\t")
            #expect(bench.microphone.starts == 1)
            #expect(bench.microphone.stops == 0)
            #expect(await bench.settings.lines.contains(.button("voice.micTest", "Parar teste")))

            let listened = await bench.assembly.listenForTheBar()
            #expect(listened, "the person's real request must open the microphone")
            #expect(bench.microphone.isOpen)
            #expect(bench.microphone.starts == 2)
            #expect(bench.microphone.stops == 1)

            var stoppedInUI = false
            for _ in 0..<60 {
                if await bench.settings.lines.contains(.button("voice.micTest", "Testar microfone")) {
                    stoppedInUI = true
                    break
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(stoppedInUI, "Settings should show the microphone test stopped")
            let lines = await bench.settings.lines
            #expect(!lines.contains { if case .status(.bad, _) = $0 { true } else { false } }, "stopping for a request must not show an error")
            #expect(bench.levels.take().contains("0"))

            // "Ativar escuta" also closes an open microphone test first and opens listening.
            let listenBench = try await ContentionBench()
            defer { listenBench.end() }
            await listenBench.take("voice.micTest\t")
            #expect(listenBench.microphone.starts == 1 && listenBench.microphone.stops == 0)
            await listenBench.assembly.startListening()
            #expect(listenBench.microphone.isOpen)
            #expect(listenBench.microphone.starts == 2)
            #expect(listenBench.microphone.stops == 1)

            // Calling by name also closes an open microphone test first and resets the UI without error.
            let wakeBench = try await ContentionBench(enableWake: true)
            defer { wakeBench.end() }
            await wakeBench.take("voice.micTest\t")
            #expect(wakeBench.microphone.starts == 1 && wakeBench.microphone.stops == 0)
            let wakeOpened = await wakeBench.assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: nil))
            #expect(wakeOpened)
            #expect(wakeBench.microphone.stops == 1)
            var wakeStoppedInUI = false
            for _ in 0..<60 {
                if await wakeBench.settings.lines.contains(.button("voice.micTest", "Testar microfone")) {
                    wakeStoppedInUI = true
                    break
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(wakeStoppedInUI)
            #expect(await !wakeBench.settings.lines.contains { if case .status(.bad, _) = $0 { true } else { false } })
        }
    }

    @Test func clickingMicrophoneTestDuringARequestLeavesTheRequestAndWakeIntact() async throws {
        try await withinOneMinute {
            let bench = try await ContentionBench(enableWake: true)
            defer { bench.end() }

            let listened = await bench.assembly.listenForTheBar()
            #expect(listened)
            #expect(bench.microphone.isOpen)
            #expect(bench.microphone.starts == 1)
            #expect(bench.microphone.stops == 0)
            #expect(await bench.assembly.wakeStateForTest().busy == true)

            await bench.take("voice.micTest\t")

            #expect(bench.microphone.isOpen, "the real request's microphone must stay open")
            #expect(bench.microphone.stops == 0, "the failed test must not stop the request's microphone")
            #expect(bench.microphone.startAttempts == 1, "should not try to open the microphone while busy")
            #expect(await bench.assembly.currentSession()?.state == .listening)
            #expect(await bench.assembly.wakeStateForTest().busy == true, "WakeController must still know the request is running")
            let lines = await bench.settings.lines
            #expect(lines.contains(.button("voice.micTest", "Testar microfone")))
            #expect(lines.contains(.status(.plain, "O Versailles já está ouvindo.")))
            #expect(!lines.contains(.status(.bad, "Não foi possível testar o microfone.")))
        }
    }

    @Test func aFailedMicrophoneTestCaptureNeverCallsStopOnTheSharedMicrophone() async throws {
        let device = ExclusiveAudioInput()
        let tail = MicrophoneTail(now: { WindowsAudioInput.hostTimeNanos() })
        let shared = SharedMicrophone(device, tail: tail)
        let config = AudioInputConfiguration(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), voiceProcessing: false)

        let requestStream = try await shared.requests.start(config)
        _ = requestStream
        #expect(device.isOpen)
        #expect(device.starts == 1)
        #expect(device.stops == 0)

        let capture = MicrophoneTestCapture(input: shared.requests)
        var didThrow = false
        do {
            try await capture.start(onLevel: { _ in }, onEnded: { _ in })
        } catch {
            didThrow = true
        }
        #expect(didThrow)
        await capture.stop()

        #expect(device.isOpen, "a capture whose start failed must never stop the active request's SharedMicrophone")
        #expect(device.stops == 0)

        await shared.requests.stop()
        #expect(device.stops == 1)
    }

    @Test func spokenTestDuringARequestLeavesTheRequestAndWakeIntact() async throws {
        try await withinOneMinute {
            let bench = try await ContentionBench(enableWake: true)
            defer { bench.end() }

            let listened = await bench.assembly.listenForTheBar()
            #expect(listened)
            #expect(bench.microphone.isOpen)
            #expect(bench.microphone.starts == 1)
            #expect(bench.microphone.stops == 0)
            #expect(await bench.assembly.wakeStateForTest().busy == true)

            let problem = await bench.assembly.beginSpokenTestListening(onWords: { _ in })

            #expect(problem != nil)
            #expect(bench.microphone.isOpen, "spoken test must not close the active request's microphone")
            #expect(bench.microphone.stops == 0)
            #expect(bench.microphone.startAttempts == 1, "spoken test must not try to open the microphone while busy")
            #expect(await bench.assembly.currentSession()?.state == .listening)
            #expect(await bench.assembly.wakeStateForTest().busy == true, "spoken test failure must not tell WakeController the request ended")
        }
    }

    @Test func aRealRequestClosesAnOpenSpokenTest() async throws {
        try await withinOneMinute {
            let bench = try await ContentionBench(welcomeStep6: true)
            defer { bench.end() }

            await bench.settings.handleSpokenShortcut(.pressed, held: nil)
            #expect(bench.microphone.starts == 1)
            #expect(bench.microphone.stops == 0)
            guard case .listening = await bench.settings.welcomeState.spokenPhase else {
                Issue.record("expected spokenPhase .listening before request")
                return
            }

            let listened = await bench.assembly.listenForTheBar()
            #expect(listened, "real request must close the open spoken test and take the microphone")
            #expect(bench.microphone.isOpen)
            #expect(bench.microphone.starts == 2)
            #expect(bench.microphone.stops == 1)

            var reset = false
            for _ in 0..<60 {
                if await bench.settings.welcomeState.spokenPhase == .waiting {
                    reset = true
                    break
                }
                try await Task.sleep(for: .milliseconds(15))
            }
            #expect(reset, "step 6 should leave .listening cleanly when a real request takes over")
        }
    }

    /// The test's microphone, still on its way, opened in the middle of the request and closed the request's as it went. So did the one
    /// of a test the person had just left.
    @Test(arguments: [false, true], [false, true])
    func aRequestThatBeginsWhileATestOpensTheMicrophoneIsHeard(isSpokenTest: Bool, personLeft: Bool) async throws {
        try await withinOneMinute {
            let bench = try await ContentionBench(enableWake: true)
            defer { bench.end() }
            let gate = bench.microphone.holdTheNextOpening()
            let test = Task {
                if isSpokenTest { _ = await bench.assembly.beginSpokenTestListening(onWords: { _ in }) } else { await bench.take("voice.micTest\t") }
            }
            while bench.microphone.startAttempts == 0, !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            if personLeft {
                let assembly = bench.assembly
                func leavings() -> UInt64 {
                    assembly.stateLock.withLock { assembly.voiceState.microphoneTestGeneration &+ assembly.voiceState.spokenTestGeneration }
                }
                let before = leavings()
                Task { if isSpokenTest { await assembly.cancelSpokenTestListening() } else { await assembly.stopMicrophoneTest() } }
                while leavings() == before, !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            }

            let request = Task { await bench.assembly.listenForTheBar() }
            while await !bench.assembly.requests.isRunning, !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
            gate.finish()
            await test.value

            #expect(await request.value, "the request must open the microphone")
            #expect(bench.microphone.isOpen, "the test on its way out must not close the request's microphone")
            #expect(bench.microphone.starts == 2 && bench.microphone.stops == 1)
            #expect(await bench.assembly.currentSession()?.state == .listening)
            #expect(await bench.assembly.wakeStateForTest().busy, "the end of the test is not the end of the request")
            #expect(await !bench.settings.lines.contains { if case .status(.bad, _) = $0 { true } else { false } })
        }
    }
}

// Start the minute inside each test case, after the runner has finished queuing it.
private func withinOneMinute(_ body: @escaping @Sendable () async throws -> Void) async throws {
    let deadline = ContinuousClock.now + .seconds(60)
    try await withThrowingTaskGroup(of: Bool.self) { group in
        defer { group.cancelAll() }
        group.addImmediateTask {
            try await Task.sleep(until: deadline, clock: .continuous)
            return false
        }
        group.addImmediateTask {
            try await body()
            return ContinuousClock.now < deadline
        }
        if try await group.next() == false {
            Issue.record("Microphone test body exceeded 60 seconds")
        }
    }
}

private struct ContentionBench {
    let microphone = ExclusiveAudioInput()
    let assembly: WindowsSessionAssembly
    let settings: WindowsSettings
    let levels = Asked()
    private let bench: Bench
    private let folder: URL

    init(enableWake: Bool = false, welcomeStep6: Bool = false) async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("contention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: microphone,
            voicesFolder: folder.appendingPathComponent("voz-assembly", isDirectory: true),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) }
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = FakeSpeechToText()
        assembly.use(hooks)
        await assembly.ensureSession()
        if enableWake {
            await assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        }
        self.assembly = assembly

        let recordedLevels = self.levels
        bench = try Bench(languages: ["pt-BR"]) {
            $0.microphone = { .granted }
            $0.computer = {
                HardwareInfo(
                    chip: "Test", architecture: "x86_64",
                    physicalMemoryBytes: 16 * 1_073_741_824,
                    hasNeuralEngine: false, osName: "Windows",
                    osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)
                )
            }
            $0.showLevel = { recordedLevels.note("\($0)") }
            $0.prepareSpokenTest = { await assembly.prepareSpokenTest() }
            $0.beginSpokenTestListening = { onWords, onCancelled in
                await assembly.beginSpokenTestListening(onWords: onWords, onCancelled: onCancelled)
            }
            $0.finishSpokenTestListening = { await assembly.finishSpokenTestListening() }
            $0.cancelSpokenTestListening = { await assembly.cancelSpokenTestListening() }
            $0.beginMicrophoneTest = { onLevel, onEnded in
                await assembly.beginMicrophoneTest(onLevel: onLevel, onEnded: onEnded)
            }
            $0.stopMicrophoneTest = { await assembly.stopMicrophoneTest() }
        }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        settings = bench.settings
        await settings.start()
        if welcomeStep6 {
            await settings.show(welcome: true)
            await bench.take("welcome.next\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t")
            await settings.welcomeState.spokenPrepareTask?.value
        } else {
            await settings.show(welcome: false)
        }
        _ = levels.take()
    }

    func take(_ changes: String...) async {
        for change in changes { await bench.take(change) }
    }

    func end() {
        Task { await assembly.stop() }
        bench.end()
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Simulated exclusive microphone backing the real `SharedMicrophone`: refuses a second concurrent `start` while open.
private final class ExclusiveAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var attemptCount = 0
    private var openCount = 0
    private var closeCount = 0
    private var activeChunks: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var openingGate: AsyncStream<Void>?

    /// The next `start` opens nothing until what comes back is finished.
    func holdTheNextOpening() -> AsyncStream<Void>.Continuation {
        let gate = AsyncStream<Void>.makeStream()
        lock.withLock { openingGate = gate.stream }
        return gate.continuation
    }
    var isOpen: Bool { lock.withLock { open } }
    var startAttempts: Int { lock.withLock { attemptCount } }
    var starts: Int { lock.withLock { openCount } }
    var stops: Int { lock.withLock { closeCount } }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (alreadyOpen, gate) = lock.withLock { () -> (Bool, AsyncStream<Void>?) in
            attemptCount += 1
            defer { openingGate = nil }
            return (open, openingGate)
        }
        if alreadyOpen {
            throw VersaillesError.system(operation: "audio.input.start", code: 2)
        }
        if let gate { for await _ in gate {} }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock {
            open = true
            openCount += 1
            activeChunks = continuation
        }
        continuation.onTermination = { [weak self] _ in self?.closed() }
        return stream
    }

    func stop() async {
        let active = lock.withLock { () -> AsyncThrowingStream<AudioChunk, Error>.Continuation? in
            defer { activeChunks = nil }
            return activeChunks
        }
        active?.finish()
        closed()
    }

    private func closed() {
        lock.withLock {
            if open { closeCount += 1 }
            open = false
            activeChunks = nil
        }
    }

    var level: AsyncStream<Float> { AsyncStream { _ in } }
    var latency: Duration { .zero }
}
