import AVFoundation
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime
@testable import VersaillesMac

/// The recording's time, which moves only when the test says so.
private final class RoomTime: AgentTestAudioClock, @unchecked Sendable {
    /// The same time, for the limits of who listens.
    let listening = SteppedClock()
    private let lock = NSLock()
    private var time = Duration.zero
    private var sleepers: [(deadline: Duration, wake: CheckedContinuation<Void, Never>)] = []

    var now: Duration { lock.withLock { time } }

    func playABlock() {
        listening.advance(by: .milliseconds(85))
        let due = lock.withLock {
            time += .milliseconds(85)
            defer { sleepers.removeAll { $0.deadline <= time } }
            return sleepers.filter { $0.deadline <= time }
        }
        for sleeper in due { sleeper.wake.resume() }
    }

    func sleep(until deadline: Duration) async throws {
        await withCheckedContinuation { wake in
            let isDue = lock.withLock {
                guard time < deadline else { return true }
                sleepers.append((deadline, wake))
                return false
            }
            if isDue { wake.resume() }
        }
    }
}

/// The microphone of the name in a room whose recording goes at the pace of who listens: one more block each time the app asks for
/// sound, and none while it `checks` what it heard. On a slow machine nothing is said before the app listens again.
private final class PacedWakeMicrophone: WakeAudioSource, @unchecked Sendable {
    private let microphone: WakeEngineAudioSource, clock: RoomTime, checks: @Sendable () async -> Bool

    init(_ microphone: WakeEngineAudioSource, clock: RoomTime, checks: @escaping @Sendable () async -> Bool) {
        (self.microphone, self.clock, self.checks) = (microphone, clock, checks)
    }

    func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        let frames = try await microphone.startWakeListening()
        return AsyncStream(unfolding: { [clock, checks] in
            await waitWhile(checks)
            clock.playABlock()
            return await frames.first { _ in true }
        })
    }
    func stopWakeListening() async { await microphone.stopWakeListening() }
    func yieldWakeMicrophone() { microphone.yieldWakeMicrophone() }
}

/// The recording of the agent test mode, heard by the app's own microphones.
@Suite("Agent test called by name: the microphones", .serialized, .timeLimit(.minutes(3)))
@MainActor
struct AgentTestRoomWakeTests {
    private static func samples(_ chunk: AudioChunk) -> [Int16] {
        chunk.data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
    }

    /// The microphone of the name, the request's and the first one again, as in a call that brings no request: whoever
    /// listens, the recording goes by once.
    @Test func nothingIsHeardTwiceNorMissedFromOneMicrophoneToTheOther() async throws {
        // Every sample is another one, so a piece heard twice or left out shows.
        let recording = AgentTestWAV(samples: (0..<16_000 * 4).map { Int16(truncatingIfNeeded: $0 - 32_000) })
        let clock = RoomTime(), began: UInt64 = 5_000_000_000
        let room = AgentTestRoom(recording: recording, clock: clock, hostTime: { began })
        let tail = MicrophoneTail(now: { began + UInt64(clock.now / .nanoseconds(1)) })
        tail.keep(true)
        let wake = WakeEngineAudioSource(room: room, tail: tail)
        // Only the recording's time counts here.
        let shared = SharedMicrophone(AgentTestAudioInput(room: room), tail: tail,
                                      sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        var heard: [Int16] = [], moment: UInt64 = 0

        var frames = try await wake.startWakeListening().makeAsyncIterator()
        for _ in 0..<6 {
            clock.playABlock()
            let frame = try #require(await frames.next())
            #expect(frame.age == .zero)
            heard += Self.samples(frame.chunk)
            moment = frame.chunk.hostTimeNanos
        }
        // The name was heard up to here: the listener stops, and its microphone waits for the other.
        tail.begin(at: moment)
        wake.yieldWakeMicrophone()
        clock.playABlock()
        var request = try await shared.requests.start(.init(format: AgentTestRoom.format, voiceProcessing: false)).makeAsyncIterator()
        for index in 0..<8 {
            clock.playABlock()
            heard += Self.samples(try #require(try await request.next()))
            if index == 0 {
                await tail.joined()
                await wake.stopWakeListening()
            }
        }
        // And back, for the open window. What the request was given and did not read yet is still its own.
        await shared.requests.stop(leavingItFor: .nextRequest)
        while let chunk = try await request.next() { heard += Self.samples(chunk) }
        clock.playABlock()
        frames = try await wake.startWakeListening().makeAsyncIterator()
        let back = Locked(0)
        let playing = Task { @MainActor in
            while back.value < 6 {
                clock.playABlock()
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        while back.value < 6 {
            heard += Self.samples(try #require(await frames.next()).chunk)
            back.update { $0 += 1 }
        }
        _ = try await playing.value
        await wake.stopWakeListening()
        await shared.closeOrphan()

        #expect(heard.count >= 20 * AgentTestRoom.blockFrames)
        let wrong = zip(heard, recording.samples).enumerated().first { $0.element.0 != $0.element.1 }?.offset
        #expect(wrong == nil && heard.count <= recording.samples.count, "the recording is lost from sample \(wrong ?? -1)")
    }

    /// The real controller and the real listener, from the recording to the call. Only the recognizer is scripted.
    @Test func theRecordingCallsTheAppAndTheWordsLeftOutAreHandedOver() async throws {
        func tone(_ ms: Int) -> [Int16] { (0..<ms * 16).map { Int16(6_000 * sin(Double($0) * 2 * .pi * 220 / 16_000)) } }
        func silence(_ ms: Int) -> [Int16] { [Int16](repeating: 0, count: ms * 16) }
        let clock = RoomTime(), began: UInt64 = 5_000_000_000
        let room = AgentTestRoom(recording: AgentTestWAV(samples: silence(700) + tone(900) + silence(2_500) + tone(900) + silence(1_000)),
                                 clock: clock, hostTime: { began })
        let tail = MicrophoneTail(now: { began + UInt64(clock.now / .nanoseconds(1)) })
        let recognizer = ScriptedWakeRecognizer(), session = ScriptedPresence()
        let app = Locked<WakeController?>(nil)
        let controller = WakeController(status: WakeStatusModel(), environment: .init(
            makeAudio: {
                PacedWakeMicrophone(WakeEngineAudioSource(room: room, tail: tail), clock: clock,
                                    checks: { await app.value?.listenerForTesting?.state == .recognizing })
            }, makeRecognizer: { recognizer },
            unavailability: { _ in nil }, requestMicrophoneOpened: {}, assistantIsSpeaking: { false },
            soundPlaying: { false }, clock: clock.listening, tail: tail), presence: session.presence)
        app.value = controller
        let refused = Locked<[String]>([])
        controller.transcripts = TranscriptDebugLog(handingOver: { stage, text, reason in
            refused.update { $0.append("\(stage.rawValue)|\(text)|\(reason ?? "-")") }
        })
        var called: [WakeActivation] = []
        controller.open = { called.append($0); return true }
        let settings = WakeSettings(isEnabled: false, phrases: ["Versailles"], preferredLanguages: ["pt-BR"])
        controller.apply(settings.listeningForThisRun())

        await waitWhile { recognizer.sessions.value.isEmpty }
        #expect((700...1_600).contains(room.positionMs), "the voice of the recording started it")
        try #require(recognizer.sessions.value.first, "The first voice did not start recognition").hear("vamos jantar mais tarde")
        await waitWhile { refused.value.isEmpty }
        #expect(refused.value.first?.hasPrefix("wake|vamos jantar mais tarde|") == true)
        #expect(called.isEmpty)
        await waitWhile { recognizer.sessions.value.count < 2 }
        #expect((4_100...5_000).contains(room.positionMs), "and so did the next one")
        try #require(recognizer.sessions.value.dropFirst().first, "The second voice did not start recognition").hear("Versailles, abre a Calculadora")
        await waitWhile { called.isEmpty }
        #expect(called.first?.request == "abre a Calculadora")
        controller.shutdown()
        await controller.settleForTesting()
        app.value = nil
    }

    @Test func theVoiceOfARunIsNeverSaved() async throws {
        let suite = "agent-test-voice-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shortcut = GlobalShortcut {}
        defer {
            shortcut.unregister()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        func files() throws -> [String: Data] {
            guard let names = try? FileManager.default.subpathsOfDirectory(atPath: directory.path) else { return [:] }
            return names.reduce(into: [:]) { $0[$1] = try? Data(contentsOf: directory.appendingPathComponent($1)) }
        }
        let progress = OnboardingStateStore(fileURL: directory.appendingPathComponent("onboarding.json"))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try progress.save(OnboardingState(locale: .ptBR, currentStep: .welcome, selectedSpeechEngine: .appleSpeech))
        let before = try files()
        #expect(!before.isEmpty)
        func model() -> ShellModel {
            ShellModel(
                permissions: FakePermissionsProvider(statuses: [:]),
                hardware: FakeHardwareProfile(hardwareInfo: HardwareInfo(
                    chip: "Apple M1", architecture: "arm64", physicalMemoryBytes: 8 << 30,
                    hasNeuralEngine: true, osName: "macOS", osVersion: OSVersion(major: 27, minor: 3, patch: 0))),
                secrets: InMemorySecretStore(), transport: MockHTTPTransport(), factories: PlatformProviderFactories(),
                shortcut: shortcut, store: ConfigurationStore(fileURL: directory.appendingPathComponent("providers.json")),
                progress: progress, defaults: defaults,
                parakeetManager: ParakeetModelManager(modelDirectory: directory.appendingPathComponent("parakeet")),
                runDemo: { _ in .succeeded }, onMute: { _ in })
        }
        let run = model()
        run.voiceForThisRun = .parakeetLocal
        await run.load()
        #expect(run.state.selectedSpeechEngine == .parakeetLocal)
        await run.refreshPermissions()
        #expect(run.state.selectedSpeechEngine == .parakeetLocal, "it stays for the whole run")
        #expect(try files() == before, "byte for byte")
        #expect((defaults.persistentDomain(forName: suite) ?? [:]).isEmpty)
        let ordinary = model()
        await ordinary.load()
        #expect(ordinary.state.selectedSpeechEngine == .appleSpeech)
    }

    @Test func theLinesOfTheListeningAreSeenOnlyWhileSomebodyAsks() {
        let seen = Locked<[String]>([]), category = "test-\(UUID().uuidString)"
        ShortcutTrace.log("before", category: category)
        ShortcutTrace.observe { line, from in if from == category { seen.update { $0.append(line) } } }
        ShortcutTrace.log("during", category: category)
        ShortcutTrace.observe(nil)
        ShortcutTrace.log("after", category: category)
        #expect(seen.value == ["during"])
    }
}
