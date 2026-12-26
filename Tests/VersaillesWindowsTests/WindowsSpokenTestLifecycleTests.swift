import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite struct WindowsSpokenTestLifecycleTests {
    @Test func preparingAndEveryExitOfTheFinalPageLeaveTheMicrophoneClosed() async throws {
        let entering = try await SpokenLifeBench()
        defer { entering.end() }
        #expect(entering.microphone.starts == 0)
        #expect(entering.microphone.stops == 0)

        // Hold and release closes the device.
        let release = try await SpokenLifeBench()
        defer { release.end() }
        await release.settings.handleSpokenShortcut(.pressed, held: nil)
        #expect(release.microphone.starts == 1)
        #expect(release.microphone.stops == 0)
        await release.settings.handleSpokenShortcut(.released, held: .seconds(1))
        #expect(release.microphone.stops == 1)

        // Short tap closes immediately.
        let tap = try await SpokenLifeBench()
        defer { tap.end() }
        await tap.settings.handleSpokenShortcut(.pressed, held: nil)
        #expect(tap.microphone.starts == 1)
        await tap.settings.handleSpokenShortcut(.released, held: .milliseconds(80))
        #expect(tap.microphone.stops == 1)

        // Cancelled press closes immediately.
        let cancelled = try await SpokenLifeBench()
        defer { cancelled.end() }
        await cancelled.settings.handleSpokenShortcut(.pressed, held: nil)
        #expect(cancelled.microphone.starts == 1)
        await cancelled.settings.handleSpokenShortcut(.cancelled, held: nil)
        #expect(cancelled.microphone.stops == 1)

        // Every exit while listening closes the device and releases shortcut ownership.
        for exit in ["welcome.demo", "welcome.skip", "welcome.back", "window.closed", "welcome.close"] {
            let bench = try await SpokenLifeBench(demoResult: .actionFailed)
            defer { bench.end() }
            await bench.settings.handleSpokenShortcut(.pressed, held: nil)
            #expect(bench.microphone.starts == 1, "open before \(exit)")
            #expect(bench.microphone.stops == 0, "open before \(exit)")
            await bench.take(exit + "\t")
            await bench.settings.welcomeState.demoTask?.value
            #expect(bench.microphone.stops == 1, "closed by \(exit)")
            #expect(bench.microphone.starts == bench.microphone.stops, "balanced after \(exit)")
            if exit != "welcome.demo" {
                #expect(bench.settings.takesTheShortcut == false, "shortcut released by \(exit)")
            }
        }
    }

    @Test func cancellingWhileTheMicrophoneIsStillOpeningClosesIt() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let microphone = CountingAudioInput(gateBeforeOpen: gate.stream)
        let bench = try await SpokenLifeBench(microphone: microphone)
        defer { bench.end() }

        let opening = Task { await bench.assembly.beginSpokenTestListening(onWords: { _ in }) }
        for _ in 0..<100 where !microphone.enteredStart {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(microphone.enteredStart)

        let cancelling = Task { await bench.assembly.cancelSpokenTestListening() }
        gate.continuation.yield()
        gate.continuation.finish()
        _ = await opening.value
        await cancelling.value

        #expect(microphone.starts == 1)
        #expect(microphone.stops == 1)
    }

    @Test func closingSettingsStopsTheVoicePageWakeTest() async throws {
        let testing = Asked()
        let levels = Asked()
        let bench = try Bench(languages: ["pt-BR"]) {
            $0.wakeTest = { WindowsWakeTestSnapshot(isTesting: true, canTest: true) }
            $0.setWakeTesting = { testing.note("\($0)") }
            $0.showLevel = { levels.note("\($0)") }
        }
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        _ = levels.take()
        await bench.take("window.closed\t")
        #expect(testing.take() == ["false"])
        #expect(levels.take().last == "0")
    }

    @Test(.timeLimit(.minutes(1))) func microphoneTestDrivesLevelsAndClosesOnEveryExit() async throws {
        // Opening Voice settings or Welcome step 3 never opens the microphone by itself.
        let entering = try await MicTestBench(welcome: false)
        defer { entering.end() }
        #expect(entering.microphone.starts == 0)
        #expect(entering.microphone.stops == 0)

        let welcomeEntering = try await MicTestBench(welcome: true)
        defer { welcomeEntering.end() }
        #expect(welcomeEntering.microphone.starts == 0)
        #expect(welcomeEntering.microphone.stops == 0)

        // Starting emits normalized levels and stopping via button closes the device and resets level to 0.
        let toggle = try await MicTestBench(welcome: false)
        defer { toggle.end() }
        await toggle.take("voice.micTest\t")
        #expect(toggle.microphone.starts == 1)
        #expect(toggle.microphone.stops == 0)
        #expect(await toggle.settings.lines.contains(.button("voice.micTest", "Parar teste")))
        toggle.microphone.emitLevel(0.06)
        let expected = MicrophoneTestCapture.percent(for: 0.06)
        #expect(expected > 0)
        var seen: [String] = []
        while !seen.contains("\(expected)"), !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(15))
            seen += toggle.levels.take()
        }
        #expect(seen.contains("\(expected)"))
        await toggle.take("voice.micTest\t")
        #expect(toggle.microphone.stops == 1)
        #expect(toggle.levels.take().last == "0")
        #expect(await toggle.settings.lines.contains(.button("voice.micTest", "Testar microfone")))

        // Every Settings exit (tab switch, starting wake test, revoking permission, closing window) closes the device.
        for exit in ["window.section\tgeneral", "wake.test\t", "window.closed\t"] {
            let bench = try await MicTestBench(welcome: false)
            defer { bench.end() }
            await bench.take("voice.micTest\t")
            #expect(bench.microphone.starts == 1, "open before \(exit)")
            #expect(bench.microphone.stops == 0, "open before \(exit)")
            await bench.take(exit)
            #expect(bench.microphone.stops == 1, "closed by \(exit)")
            #expect(bench.microphone.starts == bench.microphone.stops, "balanced after \(exit)")
            #expect(bench.levels.take().contains("0"), "level reset by \(exit)")
        }

        // Revoking microphone permission while testing stops on window.activated.
        let revoked = try await MicTestBench(welcome: false)
        defer { revoked.end() }
        await revoked.take("voice.micTest\t")
        #expect(revoked.microphone.starts == 1 && revoked.microphone.stops == 0)
        revoked.setPermission(.denied)
        await revoked.take("window.activated\t")
        #expect(revoked.microphone.stops == 1)
        #expect(revoked.levels.take().contains("0"))
        #expect(await revoked.settings.lines.contains(.status(.plain, "Microfone sem permissão")))

        // Every Welcome step 3 exit closes the device.
        for exit in ["welcome.next\t", "welcome.back\t", "welcome.skip\t", "welcome.close\t", "window.closed\t"] {
            let bench = try await MicTestBench(welcome: true)
            defer { bench.end() }
            await bench.take("voice.micTest\t")
            #expect(bench.microphone.starts == 1, "open before \(exit)")
            #expect(bench.microphone.stops == 0, "open before \(exit)")
            await bench.take(exit)
            #expect(bench.microphone.stops == 1, "closed by \(exit)")
            #expect(bench.microphone.starts == bench.microphone.stops, "balanced after \(exit)")
            #expect(bench.levels.take().contains("0"), "level reset by \(exit)")
        }

        // Starting spoken test or stopping assembly also closes an open microphone test.
        let stopped = try await MicTestBench(welcome: false)
        defer { stopped.end() }
        await stopped.take("voice.micTest\t")
        #expect(stopped.microphone.starts == 1 && stopped.microphone.stops == 0)
        await stopped.assembly.stop()
        #expect(stopped.microphone.stops == 1)
    }

    @Test func cancellingMicrophoneTestMidOpenClosesIt() async throws {
        let gate = AsyncStream<Void>.makeStream()
        let microphone = CountingAudioInput(gateBeforeOpen: gate.stream)
        let bench = try await MicTestBench(welcome: false, microphone: microphone)
        defer { bench.end() }

        let opening = Task { await bench.assembly.beginMicrophoneTest(onLevel: { _ in }, onEnded: { _ in }) }
        for _ in 0..<100 where !microphone.enteredStart {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(microphone.enteredStart)

        let cancelling = Task { await bench.assembly.stopMicrophoneTest() }
        gate.continuation.yield()
        gate.continuation.finish()
        let started = await opening.value
        await cancelling.value

        #expect(started != .started)
        #expect(microphone.starts == 1)
        #expect(microphone.stops == 1)
    }

    @Test(.timeLimit(.minutes(1))) func microphoneTestHandlesDeniedFailureAndAutoStop() async throws {
        // Denied permission never opens the microphone and hides the button.
        let denied = try await MicTestBench(welcome: false, permission: .denied)
        defer { denied.end() }
        #expect(await denied.settings.lines.contains(.status(.plain, "Microfone sem permissão")))
        #expect(await !denied.settings.lines.contains { $0.id == "voice.micTest" })
        await denied.take("voice.micTest\t")
        #expect(denied.microphone.starts == 0)

        // Open failure reports a plain message, resets level and allows retry.
        let failing = try await MicTestBench(welcome: false, microphone: CountingAudioInput(failStart: true))
        defer { failing.end() }
        await failing.take("voice.micTest\t")
        #expect(await failing.settings.lines.contains(.status(.bad, "Não foi possível testar o microfone.")))
        #expect(await failing.settings.lines.contains(.button("voice.micTest", "Testar microfone")))
        #expect(failing.microphone.starts == failing.microphone.stops)

        // Reaching the timeout automatically closes the device and resets the UI.
        let short = try await MicTestBench(welcome: false, limit: .milliseconds(60))
        defer { short.end() }
        await short.take("voice.micTest\t")
        #expect(short.microphone.starts == 1)
        while short.microphone.stops < 1, !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(short.microphone.stops == 1)
        while await !short.settings.lines.contains(.button("voice.micTest", "Testar microfone")), !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(short.levels.take().contains("0"))
    }
}

private struct MicTestBench {
    let microphone: CountingAudioInput
    let assembly: WindowsSessionAssembly
    let settings: WindowsSettings
    let levels = Asked()
    private let bench: Bench
    private let folder: URL
    private let permissionBox: PermissionBox

    init(
        welcome: Bool,
        permission: PermissionStatus = .granted,
        microphone: CountingAudioInput = CountingAudioInput(),
        limit: Duration = .seconds(60)
    ) async throws {
        self.microphone = microphone
        self.permissionBox = PermissionBox(permission)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("mic-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: microphone,
            voicesFolder: folder.appendingPathComponent("voz-assembly", isDirectory: true),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) }
        )
        self.assembly = assembly
        let box = self.permissionBox
        let recordedLevels = self.levels
        bench = try Bench(languages: ["pt-BR"]) {
            $0.microphone = { box.status }
            $0.computer = {
                HardwareInfo(
                    chip: "Test", architecture: "x86_64",
                    physicalMemoryBytes: 16 * 1_073_741_824,
                    hasNeuralEngine: false, osName: "Windows",
                    osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)
                )
            }
            $0.showLevel = { recordedLevels.note("\($0)") }
            $0.beginMicrophoneTest = { onLevel, onEnded in
                await assembly.beginMicrophoneTest(limit: limit, onLevel: onLevel, onEnded: onEnded)
            }
            $0.stopMicrophoneTest = { await assembly.stopMicrophoneTest() }
        }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        settings = bench.settings
        await settings.start()
        if welcome {
            await settings.show(welcome: true)
            await bench.take("welcome.next\t", "welcome.next\t")
        } else {
            await settings.show(welcome: false)
        }
        _ = levels.take()
    }

    func setPermission(_ status: PermissionStatus) { permissionBox.set(status) }

    func take(_ changes: String...) async {
        for change in changes { await bench.take(change) }
    }

    func end() {
        Task { await assembly.stop() }
        bench.end()
        try? FileManager.default.removeItem(at: folder)
    }
}

private final class PermissionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: PermissionStatus
    init(_ status: PermissionStatus) { current = status }
    var status: PermissionStatus { lock.withLock { current } }
    func set(_ next: PermissionStatus) { lock.withLock { current = next } }
}

extension WindowsSpokenTestLifecycleTests {
    /// The person leaves before the new test has its capture, while the test before it is still closing.
    @Test(.timeLimit(.minutes(1))) func leavingBeforeTheSpokenTestHasItsCaptureOpensNothing() async throws {
        let microphone = CountingAudioInput()
        let bench = try await SpokenLifeBench(microphone: microphone)
        defer { bench.end() }
        #expect(await bench.assembly.beginMicrophoneTest(onLevel: { _ in }, onEnded: { _ in }) == .started)
        let gate = microphone.holdTheNextClose()

        let opening = Task { await bench.assembly.beginSpokenTestListening(onWords: { _ in }) }
        while !microphone.enteredStop { try await Task.sleep(for: .milliseconds(10)) }
        await bench.assembly.cancelSpokenTestListening()
        gate.finish()
        _ = await opening.value

        #expect(microphone.starts == 1)
        #expect(microphone.stops == 1)
    }

    @Test(.timeLimit(.minutes(1))) func stoppingBeforeTheMicrophoneTestHasItsCaptureOpensNothing() async throws {
        let microphone = CountingAudioInput()
        let bench = try await MicTestBench(welcome: false, microphone: microphone)
        defer { bench.end() }
        #expect(await bench.assembly.beginMicrophoneTest(onLevel: { _ in }, onEnded: { _ in }) == .started)
        let gate = microphone.holdTheNextClose()

        let again = Task { await bench.assembly.beginMicrophoneTest(onLevel: { _ in }, onEnded: { _ in }) }
        while !microphone.enteredStop { try await Task.sleep(for: .milliseconds(10)) }
        await bench.assembly.stopMicrophoneTest()
        gate.finish()

        #expect(await again.value != .started)
        #expect(microphone.starts == 1)
        #expect(microphone.stops == 1)
    }
}

private struct SpokenLifeBench {
    let microphone: CountingAudioInput
    let assembly: WindowsSessionAssembly
    let settings: WindowsSettings
    private let bench: Bench
    private let folder: URL

    init(microphone: CountingAudioInput = CountingAudioInput(), demoResult: CalculatorDemoResult = .succeeded) async throws {
        self.microphone = microphone
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("spoken-life-\(UUID().uuidString)", isDirectory: true)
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
        self.assembly = assembly

        bench = try Bench(languages: ["pt-BR"]) {
            $0.microphone = { .granted }
            $0.computer = {
                HardwareInfo(
                    chip: "Test", architecture: "arm64",
                    physicalMemoryBytes: 16 * 1_073_741_824,
                    hasNeuralEngine: false, osName: "Windows",
                    osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)
                )
            }
            $0.openCalculator = { demoResult }
            $0.prepareSpokenTest = { await assembly.prepareSpokenTest() }
            $0.beginSpokenTestListening = { onWords, onCancelled in
                await assembly.beginSpokenTestListening(onWords: onWords, onCancelled: onCancelled)
            }
            $0.finishSpokenTestListening = { await assembly.finishSpokenTestListening() }
            $0.cancelSpokenTestListening = { await assembly.cancelSpokenTestListening() }
        }
        for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
        settings = bench.settings
        await settings.start()
        await settings.show(welcome: true)
        await bench.take("welcome.next\t", "welcome.next\t", "welcome.next\t", "welcome.skip\t", "welcome.next\t")
        await settings.welcomeState.spokenPrepareTask?.value
        #expect(await settings.welcomeState.spokenPhase == .waiting)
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

private final class CountingAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private let gateBeforeOpen: AsyncStream<Void>?
    private let failStart: Bool
    private var startedBeforeGate = false
    private var closeGate: AsyncStream<Void>?
    private var heldAtClose = false
    private var openCount = 0
    private var closeCount = 0
    private var isOpen = false
    private var activeChunks: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var levelContinuations: [AsyncStream<Float>.Continuation] = []

    init(gateBeforeOpen: AsyncStream<Void>? = nil, failStart: Bool = false) {
        self.gateBeforeOpen = gateBeforeOpen
        self.failStart = failStart
    }

    var enteredStart: Bool { lock.withLock { startedBeforeGate } }
    var enteredStop: Bool { lock.withLock { heldAtClose } }
    /// The next `stop` waits until what comes back is finished.
    func holdTheNextClose() -> AsyncStream<Void>.Continuation {
        let gate = AsyncStream<Void>.makeStream()
        lock.withLock { closeGate = gate.stream }
        return gate.continuation
    }
    var starts: Int { lock.withLock { openCount } }
    var stops: Int { lock.withLock { closeCount } }

    func emitLevel(_ rms: Float) {
        let targets = lock.withLock { levelContinuations }
        for target in targets { target.yield(rms) }
    }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        lock.withLock { startedBeforeGate = true }
        if let gateBeforeOpen {
            for await _ in gateBeforeOpen { break }
        }
        if failStart {
            throw VersaillesError.system(operation: "audio.input.start", code: 1)
        }
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock {
            if !isOpen { openCount += 1 }
            isOpen = true
            activeChunks = continuation
        }
        continuation.onTermination = { [weak self] _ in self?.closed() }
        return stream
    }

    func stop() async {
        let gate = lock.withLock { () -> AsyncStream<Void>? in
            defer { closeGate = nil }
            heldAtClose = heldAtClose || closeGate != nil
            return closeGate
        }
        if let gate { for await _ in gate {} }
        let active = lock.withLock { () -> AsyncThrowingStream<AudioChunk, Error>.Continuation? in
            defer { activeChunks = nil }
            return activeChunks
        }
        active?.finish()
        closed()
    }

    private func closed() {
        lock.withLock {
            if isOpen { closeCount += 1 }
            isOpen = false
            activeChunks = nil
        }
    }

    var level: AsyncStream<Float> {
        AsyncStream { continuation in
            lock.withLock { levelContinuations.append(continuation) }
        }
    }
    var latency: Duration { .zero }
}
