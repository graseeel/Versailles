import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// -38 dBFS: somebody who speaks low, or a microphone with little gain.
private let lowVoice: Float = 0.0126

@Suite("Wake: a low voice")
struct LowVoiceTests {
    /// Whether `level` opens a gate that heard two seconds of `noise`, in buffers of 85 ms.
    private func opens(_ level: Float, noise: Float, known: Float? = nil,
                       configuration: WakeVoiceGateConfiguration = WakeVoiceGateConfiguration()) -> Bool {
        var gate = WakeVoiceGate(configuration: configuration)
        gate.knownVoiceLevel = known
        var now = ContinuousClock.now
        for _ in 0..<24 {
            if gate.process(level: noise, at: now) != nil { return false }
            now += .milliseconds(85)
        }
        for _ in 0..<4 {
            if gate.process(level: level, at: now) == .voiceStarted { return true }
            now += .milliseconds(85)
        }
        return false
    }

    @Test("a low voice is heard in a quiet room", arguments: [Float(0.0005), 0.0015, 0.0025])
    func inAQuietRoom(noise: Float) {
        #expect(opens(noise < 0.002 ? 0.0063 : 0.0105, noise: noise))
        #expect(!opens(noise * 2, noise: noise), "its own noise never opens it")
    }

    @Test("where the noise is ordinary nothing changes", arguments: [Float(0.0031), 0.0068, 0.012])
    func inAnOrdinaryRoom(noise: Float) {
        var gate = WakeVoiceGate(), before = WakeVoiceGate(configuration: .init(quietRoomFactor: .infinity))
        var now = ContinuousClock.now
        for _ in 0..<24 {
            _ = gate.process(level: noise, at: now)
            _ = before.process(level: noise, at: now)
            now += .milliseconds(85)
        }
        #expect(gate.levels == before.levels)
    }

    @Test func aKnownVoiceIsWaitedForAtItsOwnLevel() {
        #expect(!opens(0.0095, noise: 0.0045))
        #expect(opens(0.0095, noise: 0.0045, known: 0.02))
        #expect(!opens(0.0085, noise: 0.0045, known: 0.001), "never below twice the noise")
        #expect(opens(lowVoice, noise: 0.0045, known: 0.3), "a loud one does not raise the minimum")
    }

    @Test func theLevelOfARequestIsThatOfItsVoice() {
        var level = HeldVoiceLevel()
        #expect(level.level == nil)
        for _ in 0..<50 { level.hear(0.002, for: .milliseconds(100)) }
        level.hear(0.6, for: .milliseconds(20)) // a click
        for voice in [Float(0.02), 0.03, 0.025, 0.04, 0.03, 0.01] { level.hear(voice, for: .milliseconds(100)) }
        #expect(level.level == 0.025)
        var short = HeldVoiceLevel()
        short.hear(0.1, for: .milliseconds(200))
        #expect(short.level == nil, "too little to tell")
    }
}

@Suite("WakeListener: failures and what the screen is told")
struct WakeListenerSignalsTests {
    private struct Broken: LocalizedError { var errorDescription: String? { "heard: abre o banco" } }

    private final class FailingRecognizer: WakeRecognizer, @unchecked Sendable {
        let isOnDevice = true
        let asked = Box(0), fails = Box(true), sessions = Box<[FakeWakeSession]>([])
        func makeWakeSession(locale: String, format: AudioFormat, contextualPhrases: [String]) async throws -> any SpeechToTextSession {
            asked.update { $0 += 1 }
            if fails.value { throw Broken() }
            let session = FakeWakeSession()
            sessions.update { $0.append(session) }
            return session
        }
    }

    private final class Screen: WakeActivationHandler, @unchecked Sendable {
        let told = Box<[WakeHearing]>([]), minimum = Box<Float?>(nil), opened = Box(0)
        let call = Box<WakeActivation?>(nil)
        func prepareVoiceMode(_ call: WakeActivation) async {}
        func dismissPreparedVoiceMode() async {}
        func openVoiceMode(_ activation: WakeActivation) async { opened.update { $0 += 1 }; call.value = activation }
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
        func hearingChanged(_ hearing: WakeHearing, minimumLevel: Float?) async {
            told.update { $0.append(hearing) }
            minimum.value = minimumLevel
        }
    }

    private let audio = FakeWakeAudio(), clock = ManualWakeClock(), screen = Screen(), recognizer = FailingRecognizer()
    private let reports = Box<[WakeListenerReport]>([])

    private func start() async -> WakeListener {
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], followUpEnabled: true, preferredLanguages: ["pt-BR"]),
            audio: audio, recognizer: recognizer, handler: screen, locale: "pt-BR",
            configuration: WakeListenerConfiguration(gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero),
                                                     tickInterval: nil),
            clock: clock, onReport: { [reports] report in reports.update { $0.append(report) } })
        await listener.start()
        await until { audio.isOpen }
        return listener
    }

    private func until(_ condition: () async -> Bool) async {
        let end = ContinuousClock.now + SignalWait.limit
        while ContinuousClock.now < end, !Task.isCancelled, await !condition() { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// Speaks until the recognizer was asked for the `count`th time.
    private func speak(until count: Int) async {
        await until {
            audio.send(level: 0.001)
            audio.send(level: 0.3)
            clock.advance(by: .milliseconds(20))
            return recognizer.asked.value >= count
        }
    }

    /// The recognizer is on, and all that was said reached it.
    private func heard() async {
        await until { !recognizer.sessions.value.isEmpty }
        audio.send(level: 0.001)
        var count = -1
        await until {
            defer { count = recognizer.sessions.value.last?.appended.value.count ?? 0 }
            try? await Task.sleep(for: .milliseconds(20))
            return count == recognizer.sessions.value.last?.appended.value.count
        }
    }

    @Test func aFailureIsToldByItsKindAndNeverByItsText() async {
        let listener = await start()
        await speak(until: 1)
        await until { reports.value.contains { if case .recognizerFailed = $0 { true } else { false } } }
        let said = reports.value.compactMap { if case .recognizerFailed(let error) = $0 { "\(error)" } else { nil } }
        #expect(said.first == "type=Broken domain=\((Broken() as NSError).domain) code=\((Broken() as NSError).code)")
        #expect(!said.joined().contains("banco"))
        recognizer.fails.value = false
        await speak(until: recognizer.asked.value + 1)
        await heard()
        recognizer.sessions.value.last?.say("oi", isFinal: false)
        await until { reports.value.contains(.recognizerWorks) }
        #expect(reports.value.contains(.recognizerWorks))
        await listener.shutdown()
    }

    @Test func atRestNobodyIsTold() async {
        recognizer.fails.value = false
        let listener = await start()
        await speak(until: 1)
        await heard()
        recognizer.sessions.value.last?.say("o jogo de ontem", isFinal: true)
        await until { await listener.state != .recognizing }
        #expect(screen.told.value.isEmpty)
        await listener.shutdown()
    }

    @Test func theOpenWindowTellsTheVoiceThenTheWords() async {
        recognizer.fails.value = false
        let listener = await start()
        await listener.requestStarted()
        await listener.requestFinished()
        await until { audio.isOpen }
        await speak(until: 1)
        await heard()
        recognizer.sessions.value.last?.say("abre", isFinal: false)
        await until { screen.told.value.last == .words("abre") }
        #expect(screen.told.value == [.voice(level: 0.3), .words("abre")])
        #expect(screen.minimum.value != nil)
        await listener.endFollowUp()
        #expect(screen.told.value.last == .quiet)
        #expect(screen.minimum.value == nil, "nobody looks any more")
        await listener.shutdown()
    }

    @Test("in the test the words with the name stay, with the window open too", arguments: [false, true])
    func theTestKeepsTheWordsWithTheName(window: Bool) async {
        recognizer.fails.value = false
        let listener = await start()
        if window {
            await listener.requestStarted()
            await listener.requestFinished()
            await until { audio.isOpen }
        }
        await listener.setTesting(true)
        await speak(until: 1)
        await heard()
        recognizer.sessions.value.last?.say("Versailles, abre o YouTube", isFinal: true)
        await until { screen.opened.value == 1 }
        #expect(screen.told.value.last == .words("Versailles, abre o YouTube"))
        await listener.shutdown()
    }

    @Test func aCallSaysWhenItBeganAndHowLoudItWas() async {
        recognizer.fails.value = false
        let listener = await start()
        let before = clock.now
        await until {
            audio.send(level: 0.2)
            clock.advance(by: .milliseconds(20))
            return !recognizer.sessions.value.isEmpty && clock.now - before > .seconds(1)
        }
        await until { await listener.levels.loudestVoice == 0.2 }
        try? await Task.sleep(for: .milliseconds(50))
        recognizer.sessions.value.last?.say("Versailles, abre o YouTube", isFinal: true)
        await until { screen.call.value != nil }
        #expect(screen.call.value?.voiceLevel == 0.2)
        #expect(screen.call.value?.voiceSince.map { $0 >= before && $0 <= clock.now } == true)
        await listener.shutdown()
    }

    @Test func aNoiseBeforeTheLastWordsAreWrittenIsNotTheirVoice() async {
        recognizer.fails.value = false
        let listener = await start()
        func hear(_ level: Float, for steps: Int) async {
            for _ in 0..<steps {
                audio.send(level: level)
                try? await Task.sleep(for: .milliseconds(1))
                clock.advance(by: .milliseconds(20))
            }
        }
        await until {
            audio.send(level: 0.2)
            clock.advance(by: .milliseconds(20))
            return !recognizer.sessions.value.isEmpty
        }
        await hear(0.2, for: 40)
        let said = clock.now
        await hear(0.001, for: 30)
        await hear(0.03, for: 10)
        recognizer.sessions.value.last?.say("Versailles, abre o YouTube", isFinal: true)
        await until { screen.call.value != nil }
        #expect(screen.call.value?.voiceSince.map { $0 < said } == true)
        #expect(screen.call.value?.voiceLevel == 0.2)
        await listener.shutdown()
    }

    @Test func aVoiceThatBecomesNoWordsSaysSo() async {
        recognizer.fails.value = false
        let listener = await start()
        await listener.setTesting(true)
        await speak(until: 1)
        await heard()
        recognizer.sessions.value.last?.say("", isFinal: true)
        await until { screen.told.value.last == .setAside("", .noWords) }
        #expect(screen.told.value.last == .setAside("", .noWords))
        await listener.shutdown()
    }

    @Test func theTestAlsoShowsTheVoiceThatIsTooLowAndTheNameWrittenOtherwise() async {
        recognizer.fails.value = false
        let listener = await start()
        await listener.setTesting(true)
        #expect(screen.minimum.value != nil)
        // A key, then a voice.
        for level in [0.009, 0.009, 0.001, 0.001, 0.001, 0.001, 0.001, 0.001] as [Float] { audio.send(level: level) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!screen.told.value.contains(.voice(level: 0.01)), "one key is no low voice")
        for _ in 0..<8 { audio.send(level: 0.009) }
        await until { screen.told.value.last == .voice(level: 0.01) }
        #expect(screen.told.value.last == .voice(level: 0.01))
        #expect(recognizer.asked.value == 0)
        await speak(until: 1)
        await heard()
        recognizer.sessions.value.last?.say("Marcelo", isFinal: true)
        await until { screen.told.value.contains(.setAside("Marcelo", .nameNotRecognized)) }
        #expect(screen.told.value.contains(.setAside("Marcelo", .nameNotRecognized)))
        #expect(screen.told.value.last == .setAside("Marcelo", .nameNotRecognized), "it stays until the next voice")
        await listener.setTesting(false)
        #expect(screen.told.value.last == .quiet)
        await listener.shutdown()
    }
}
