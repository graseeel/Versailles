import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
import WinSDK
@testable import VersaillesWindows

/// The voice of this computer as it is, with a model that hears what is being said in the room.
private struct HearsWhatIsSaid: ParakeetTranscribing {
    let said: Locked<String>
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        (samples.contains { abs($0) > 0.03 } ? said.value : "", nil)
    }
}

/// The app's own windows, keys, session and listening for the name, in a room where everybody who listens hears the same words.
@MainActor private final class Conversation {
    let recording: AgentTestAudioInput, assembly: WindowsSessionAssembly, hands = HandsThatOnlyCount()
    private(set) var session: SessionCoordinator!
    private(set) var invocation: WindowsInvocation!
    private let host = WindowsUIHost(languages: ["pt-BR"]), time = SteppedInvocationTime(), folder = folderWithNoVoices()
    private let clock = JumpingClock(until: .zero), began = WindowsAudioInput.hostTimeNanos(), said = Locked("")
    private let suite = "versailles-win-tests-\(UUID().uuidString)"
    /// Keeps the time of the room going when no microphone is open.
    private let leave: @Sendable () -> Void
    private var escapes: Int64 = 0
    /// Up to where the room may play, in milliseconds.
    private var end = 0
    private static let turn = 2_000

    let isPortuguese = WindowsSessionAssembly.speechLocale().hasPrefix("pt")
    var request: String { isPortuguese ? "abre a calculadora" : "open the calculator" }

    init() async throws {
        // Somebody speaks from 500 to 1200 ms of every 2 s.
        let turn = (0..<Self.turn * 16).map { (500..<1_200).contains($0 / 16) ? Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) : 0 }
        let room = AgentTestRoom(recording: AgentTestWAV(samples: Array(repeatElement(turn, count: 120).joined())), clock: clock, hostTime: { [began] in began })
        leave = room.listen { _ in true }
        recording = AgentTestAudioInput(room: room)
        assembly = WindowsSessionAssembly(uiHost: host, secrets: InMemorySecretStore(),
                                          configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
                                          microphone: recording, voicesFolder: folder)
        let ears = HearsWhatIsSaid(said: said)
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(inference: ears, reserve: nil)
        hooks.stopRecognizer = WindowsOnDeviceParakeetProvider(inference: ears)
        (hooks.router, hooks.observer, hooks.executor) = (AsksBeforeQuitting(), NotepadInFront(), hands)
        (hooks.playback, hooks.silent, hooks.wakeClock) = (SoundPlaying(false), true, RoomWakeClock(clock))
        assembly.use(hooks)
        // It comes with the app's router, which this one replaces, and without it no sentence of the window is for the assistant.
        assembly.fastPath = FastPathEngine()
        assembly.applyWakeNow(WakeSettings(isEnabled: false, followUpEnabled: true, followUpSeconds: 60))
        let hints = try #require(UserDefaults(suiteName: suite))
        invocation = WindowsInvocation(host, assembly, hints: hints, clock: time, sleep: { [time] in try await time.sleep($0) })
        await assembly.start()
        session = assembly.currentSession()
    }

    func over() async {
        leave()
        clock.letGo()
        assembly.stopWake()
        await assembly.stop()
        await recording.stop()
        host.stop()
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// Says it with the shortcut held, from the press to the release. `ready`: it listens.
    func hold(_ words: String, ready: @MainActor () async -> Bool) async {
        said.value = ""
        let start = (end / Self.turn + 1) * Self.turn
        play(to: start)
        await until { self.recording.positionMs >= start - 100 }
        said.value = words
        host.onShortcut?(.pressed, moment(start))
        await until(ready)
        play(to: start + 1_300)
        await until { self.recording.positionMs >= start + 1_200 }
        host.onShortcut?(.released, moment(start + 1_300))
        play(to: start + Self.turn - 100)
    }

    /// Says it in the room, with no key, over and over until something comes of it. Nothing: the time goes by.
    func say(_ words: String = "", until heard: @MainActor () async -> Bool) async {
        said.value = words
        while await !heard(), !Task.isCancelled {
            play(to: end + 100)
            try? await Task.sleep(for: .milliseconds(5))
        }
        said.value = ""
    }

    /// Only the time limit of the test ends a wait for what never comes.
    func until(_ condition: @MainActor () async -> Bool) async {
        while await !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func play(to end: Int) {
        self.end = end
        clock.goOn(until: .milliseconds(end))
    }
    private func moment(_ ms: Int) -> UInt64 { began + UInt64(ms) * 1_000_000 }

    /// Pressed in another app, minutes after the one before: never twice in a row.
    func escape() {
        escapes += 1
        assembly.input.hub.deliver(kind: 0, x: 0, y: 0, timestampMs: escapes * 60_000)
    }

    func isListening() async -> Bool { await session.state == .listening }
    func isAsked() async -> Bool { await session.hasPendingConfirmation && invocation.situation().canAnswer }
    func answers() -> Bool { assembly.uiOverlay?.presentedHint == HeldAnswer.speakNow }
    /// The microphone is open for the next sentence, which needs no key.
    func waits() -> Bool { !assembly.wakeStateForTest().idle && !assembly.wakeStateForTest().busy }
    /// No microphone, of a request, of a question or of the window, for a while already.
    func isClosed() async -> Bool {
        let now = recording.positionMs
        return await session.state == .idle && assembly.wakeStateForTest().idle && recording.openedSpans.allSatisfy { $0.endMs < now - 300 }
    }
}

extension WindowsPillTests {
    /// From the first press to the closed microphone, as the person lives it.
    @Test(.timeLimit(.minutes(1))) @MainActor func aConversationFromThePressToTheEnd() async throws {
        let talk = try await Conversation(), isPortuguese = talk.isPortuguese
        // Said with the key held, and asked about before anything is done.
        await talk.hold(talk.request, ready: talk.isListening)
        await talk.until(talk.isAsked)
        #expect(await talk.hands.steps == 0)
        // The same key answers.
        await talk.hold(isPortuguese ? "confirmar" : "confirm", ready: talk.answers)
        await talk.until { await talk.hands.steps == 1 }
        // The next sentence needs no key, and is asked about like the first.
        await talk.say(until: talk.waits)
        await talk.say(talk.request, until: talk.isAsked)
        #expect(await talk.hands.steps == 1)
        // "Para" ends it all: no window comes after it.
        await talk.say(isPortuguese ? "para" : "stop") { await !talk.session.hasPendingConfirmation }
        await talk.say(until: talk.isClosed)
        #expect(await talk.hands.steps == 1)
        // The key starts another. Refused, there is still a window, and its pill closes it.
        await talk.hold(talk.request, ready: talk.isListening)
        await talk.until(talk.isAsked)
        await talk.hold(isPortuguese ? "não" : "no", ready: talk.answers)
        await talk.until { await !talk.session.hasPendingConfirmation }
        await talk.say(until: talk.waits)
        await talk.assembly.endOpenWindow()
        await talk.say(until: talk.isClosed)
        // From here on the room talks to nobody.
        let opened = talk.recording.openedSpans.count, silent = talk.recording.positionMs + 5_000
        await talk.say(talk.request) { talk.recording.positionMs >= silent }
        #expect(await talk.isClosed() && talk.recording.openedSpans.count == opened)
        #expect(await talk.hands.steps == 1)
        await talk.over()
    }
    /// A change in Settings makes the session again, and the window after the last request goes on listening.
    @Test(.timeLimit(.minutes(1))) @MainActor func theOpenMicrophoneIsShownWhenTheSessionIsMadeAgain() async throws {
        let talk = try await Conversation()
        func isShown() -> Bool { ownWindow("VersaillesMicrophone").map { IsWindowVisible($0) } ?? false }
        await talk.hold(talk.request, ready: talk.isListening)
        await talk.until(talk.isAsked)
        await talk.hold(talk.isPortuguese ? "não" : "no", ready: talk.answers)
        await talk.until { await !talk.session.hasPendingConfirmation }
        await talk.say { talk.waits() && isShown() }
        await talk.assembly.reloadConfiguration()
        _ = talk.assembly.uiHost?.invocationGivesWay()
        #expect(talk.waits() && isShown(), "the microphone is still open")
        await talk.assembly.endOpenWindow()
        await talk.say { talk.assembly.wakeStateForTest().idle && !isShown() }
        #expect(!isShown())
        await talk.over()
    }
    /// "Ativar escuta": "para" is about what runs, and only "pare de ouvir" is about the conversation.
    @Test(.timeLimit(.minutes(1))) @MainActor func paraStopsTheRequestAndPareDeOuvirTheConversation() async throws {
        let talk = try await Conversation(), isPortuguese = talk.isPortuguese
        let stop = isPortuguese ? "para" : "stop", end = isPortuguese ? "pare de ouvir" : "stop listening"
        await talk.assembly.startListening()
        await talk.say(talk.request, until: talk.isAsked)
        await talk.say(stop) { await !talk.session.hasPendingConfirmation }
        await talk.say(until: talk.isListening)
        // With nothing running it does nothing.
        let opened = talk.recording.openedSpans.count, long = talk.recording.positionMs + 5_000
        await talk.say(stop) { talk.recording.positionMs >= long }
        #expect(await talk.isListening() && talk.recording.openedSpans.count == opened)
        await talk.say(end, until: talk.isClosed)
        #expect(!talk.assembly.isConversing)
        // In the middle of a request it ends both.
        await talk.assembly.startListening()
        await talk.say(talk.request, until: talk.isAsked)
        await talk.say(end) { await !talk.session.hasPendingConfirmation }
        await talk.say(until: talk.isClosed)
        #expect(await talk.hands.steps == 0 && !talk.assembly.isConversing)
        await talk.over()
    }
    /// The pill has no keyboard, so Escape goes to the app in front, whichever it is, and "Ativar escuta" hears it too.
    @Test(.timeLimit(.minutes(1))) @MainActor func escapeEndsTheConversation() async throws {
        let talk = try await Conversation()
        await talk.assembly.startListening()
        await talk.say(until: talk.isListening)
        talk.escape()
        await talk.say(until: talk.isClosed)
        #expect(!talk.assembly.isConversing)
        // In the middle of a request it ends both.
        await talk.assembly.startListening()
        await talk.say(talk.request, until: talk.isAsked)
        talk.escape()
        await talk.say { await !talk.session.hasPendingConfirmation }
        await talk.say(until: talk.isClosed)
        #expect(await talk.hands.steps == 0 && !talk.assembly.isConversing)
        await talk.over()
    }
}
