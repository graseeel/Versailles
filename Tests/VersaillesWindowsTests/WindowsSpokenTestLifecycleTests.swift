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
        await bench.take("window.closed\t")
        #expect(testing.take() == ["false"])
        #expect(levels.take() == ["0"])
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
            $0.beginSpokenTestListening = { onWords in await assembly.beginSpokenTestListening(onWords: onWords) }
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
    private var startedBeforeGate = false
    private var openCount = 0
    private var closeCount = 0
    private var isOpen = false

    init(gateBeforeOpen: AsyncStream<Void>? = nil) {
        self.gateBeforeOpen = gateBeforeOpen
    }

    var enteredStart: Bool { lock.withLock { startedBeforeGate } }
    var starts: Int { lock.withLock { openCount } }
    var stops: Int { lock.withLock { closeCount } }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        lock.withLock { startedBeforeGate = true }
        if let gateBeforeOpen {
            for await _ in gateBeforeOpen { break }
        }
        lock.withLock {
            if !isOpen { openCount += 1 }
            isOpen = true
        }
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in self?.closed() }
        }
    }

    func stop() async { closed() }

    private func closed() {
        lock.withLock {
            if isOpen { closeCount += 1 }
            isOpen = false
        }
    }

    var level: AsyncStream<Float> { AsyncStream { _ in } }
    var latency: Duration { .zero }
}
