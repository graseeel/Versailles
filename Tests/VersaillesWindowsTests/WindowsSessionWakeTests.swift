import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite("Wake: the session connection on Windows", .timeLimit(.minutes(2)))
struct WindowsSessionWakeTests {
    @Test @MainActor func aCallWithARequestReachesTheSessionAndTheListeningComesBack() async throws {
        let router = RecordingRouter()
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600))),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = router
        // A busy computer takes longer to read the real screen than these tests wait.
        hooks.observer = NotepadInFront()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "Versailles, abre a Calculadora" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()

        let opened = await assembly.openWakeCall(WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre a Calculadora"))
        #expect(opened)
        let heard = try #require(router.heard)
        #expect(heard.text == "abre a Calculadora")
        #expect(heard.origin == .wakePhrase)
        // The end of the request is told to the listening a moment after it.
        await waitWhile { await !assembly.wakeIsAtRest() }
        #expect(await assembly.wakeIsAtRest())
        await assembly.stop()
    }

    @Test @MainActor func theRoomCallsTheSessionThroughTheRealController() async throws {
        let router = RecordingRouter()
        let tone = (0..<16_000).map { Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) }
        let recording = AgentTestAudioInput(recording: AgentTestWAV(samples: [Int16](repeating: 0, count: 1_600) + tone + [Int16](repeating: 0, count: 16_000)))
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: recording,
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        defer { assembly.stopWake() }
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.router = router
        // A busy computer takes longer to read the real screen than these tests wait.
        hooks.observer = NotepadInFront()
        hooks.recognizer = WindowsParakeetProvider(hear: { _ in "Versailles, abre a Calculadora" }, reserve: nil)
        assembly.use(hooks)
        assembly.applyWakeNow(WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        await assembly.start()
        func isIdle() async -> Bool { await MainActor.run { assembly.wakeStateForTest().idle } }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(2))
                throw CancellationError()
            }
            group.addTask {
                while await isIdle() { try await Task.sleep(for: .milliseconds(20)) }
            }
            try await group.next()
            group.cancelAll()
        }
        #expect(!assembly.wakeStateForTest().idle)
        #expect(assembly.wakeStateForTest().observing)

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                throw CancellationError()
            }
            group.addTask {
                while router.heard == nil { try await Task.sleep(for: .milliseconds(20)) }
            }
            try await group.next()
            group.cancelAll()
        }
        #expect(router.heard?.text == "abre a Calculadora")
        #expect(router.heard?.origin == .wakePhrase)
        await assembly.stop()
    }

    @Test func aWakeRefusalLogKeepsTheReasonAndCountButNeverTheWords() {
        let secret = "frase particular que não pode vazar"
        let line = ShortcutTrace.transcriptLine(.wake, secret, reason: "notARequest")
        #expect(line == "transcript stage=wake by=notARequest chars=\(secret.count)")
        #expect(!line.contains(secret))
        #expect(!line.contains("text="))
        let other = ShortcutTrace.transcriptLine(.planner, secret, reason: nil)
        #expect(other.contains(secret), "other stages keep their existing diagnostic form")
    }

    @Test @MainActor func offByDefaultMakesNoControllerAndOpensNoMicrophone() async throws {
        let assembly = WindowsSessionAssembly(
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
            microphone: AgentTestAudioInput(recording: AgentTestWAV(samples: [])),
            presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        #expect(assembly.wakeListeningProblem() == nil)
        // The end of the request is told to the listening a moment after it.
        await waitWhile { await !assembly.wakeIsAtRest() }
        #expect(await assembly.wakeIsAtRest())
        #expect(!assembly.hasWakeController)
        assembly.stopWake()
    }
}

private final class RecordingRouter: TurnRouter, @unchecked Sendable {
    private let lock = NSLock()
    private var transcript: Transcript?
    var heard: Transcript? { lock.withLock { transcript } }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        lock.withLock { self.transcript = transcript }
        return .local(steps: [])
    }
}

private extension WindowsSessionAssembly {
    var hasWakeController: Bool {
        MainActor.assumeIsolated { storedWake?.controller != nil }
    }
}
