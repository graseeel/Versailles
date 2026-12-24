import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

@Suite("WakeListener: the sound of a sentence goes with it")
struct SentenceHeardAgainTests {
    private final class Handler: WakeActivationHandler, @unchecked Sendable {
        let calls = Box<[WakeActivation]>([]), wasCancelled = Box(false), mentions = Box<[WakeActivation]>([]), dismissed = Box(0)
        func prepareVoiceMode(_ call: WakeActivation) async {}
        func dismissPreparedVoiceMode() async { dismissed.update { $0 += 1 } }
        func openVoiceMode(_ activation: WakeActivation) async {
            wasCancelled.value = Task.isCancelled
            calls.update { $0.append(activation) }
        }
        func followUpWindowChanged(isOpen: Bool, until: ContinuousClock.Instant?) async {}
        func hearAgain(_ mention: WakeActivation) async { mentions.update { $0.append(mention) } }
    }

    private let audio = FakeWakeAudio(), handler = Handler(), recognizer = FakeWakeRecognizer(), clock = ManualWakeClock()

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + SignalWait.limit
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return await condition()
    }

    private func listening(
        isHeardAgain: Bool?, gate: WakeVoiceGateConfiguration = WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero)
    ) async -> WakeListener {
        var hearsAgain: (@Sendable () async -> Bool)?
        if let isHeardAgain { hearsAgain = { isHeardAgain } }
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), audio: audio,
            recognizer: recognizer, handler: handler, locale: "pt-BR",
            configuration: WakeListenerConfiguration(gate: gate, tickInterval: nil),
            clock: clock, hearsAgain: hearsAgain)
        await listener.start()
        _ = await eventually { audio.isOpen }
        return listener
    }

    private func speak() async throws -> FakeWakeSession {
        #expect(await eventually { audio.send(level: 0.3, marker: 7); return !recognizer.sessions.value.isEmpty })
        return try #require(recognizer.sessions.value.first)
    }

    @Test("the call takes all the audio its recognizer had", arguments: [true, false, nil])
    func theWholeSound(isHeardAgain: Bool?) async throws {
        let listener = await listening(isHeardAgain: isHeardAgain), session = try await speak()
        for marker in 1...50 { audio.send(level: 0.3, marker: UInt8(marker + 100)) }
        #expect(await eventually { session.appended.value.last?.data.first == 150 })
        session.say("Versailles, manda oi pra Ana", isFinal: true)
        #expect(await eventually { handler.calls.value.count == 1 })
        let call = try #require(handler.calls.value.first)
        #expect(call.sound == (isHeardAgain == true ? session.appended.value : nil))
        #expect(!handler.wasCancelled.value, "the app may wait for something before it opens")
        #expect(call.written == (isHeardAgain == true ? "Versailles, manda oi pra Ana" : ""))
        await listener.shutdown()
    }

    @Test func aMentionIsHeardToItsEnd() async throws {
        let listener = await listening(isHeardAgain: true), session = try await speak()
        session.say("Versailles", isFinal: false)
        session.say("Versailles recebeu dez milhões", isFinal: false)
        #expect(await eventually { handler.dismissed.value == 1 })
        #expect(await listener.state == .recognizing)
        #expect(!session.cancelled.value && handler.mentions.value.isEmpty)
        session.say("Versailles recebeu dez milhões", isFinal: true, wordTimes: [1, 2, 3, 4, 5])
        #expect(await eventually { handler.mentions.value.count == 1 })
        let mention = try #require(handler.mentions.value.first)
        #expect(mention.isMention && mention.phrase == "Versailles" && mention.request == "recebeu dez milhões")
        #expect(mention.sound?.isEmpty == false && mention.wordTimes == [1, 2, 3, 4, 5])
        #expect(await listener.state != .busy, "the listening goes on")
        #expect(handler.calls.value.isEmpty && handler.dismissed.value == 1)
        await listener.shutdown()
    }

    @Test("with nobody to hear it again, a mention ends at once as always; other talk always does", arguments: [
        (false, "Versailles recebeu dez milhões"), (true, "O jogo de ontem"), (false, "Nessa abre"),
    ])
    func endsAtOnce(isHeardAgain: Bool, text: String) async throws {
        let listener = await listening(isHeardAgain: isHeardAgain), session = try await speak()
        session.say(text, isFinal: false)
        #expect(await eventually { session.cancelled.value })
        #expect(handler.mentions.value.isEmpty)
        await listener.shutdown()
    }

    @Test func aNameRewrittenIsHeardToItsEndToo() async throws {
        let listener = await listening(isHeardAgain: true), session = try await speak()
        session.say("Versailles, fecha", isFinal: false)
        session.say("Versil fecha o", isFinal: false)
        #expect(await eventually { handler.dismissed.value == 1 })
        session.say("Versil fecha o YouTube", isFinal: true)
        #expect(await eventually { handler.mentions.value.count == 1 })
        #expect(handler.mentions.value.first?.written == "Versil fecha o YouTube" && handler.calls.value.isEmpty)
        await listener.shutdown()
    }

    @Test func aSentenceThatMayHoldTheNameIsHeardToItsEnd() async throws {
        let listener = await listening(isHeardAgain: true), session = try await speak()
        session.say("Nessa abre", isFinal: false)
        // Longer than a sentence with no name is heard.
        for text in ["Nessa abre o", "Nessa abre o app", "Nessa abre o app do", "Nessa abre o app do Safari"] {
            clock.advance(by: .seconds(1))
            await listener.tick()
            session.say(text, isFinal: false)
            #expect(await eventually { await listener.state == .recognizing && !session.cancelled.value })
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await listener.state == .recognizing && !session.cancelled.value)
        session.say("Nessa abre o Safari", isFinal: true, wordTimes: [1, 2, 3, 4, 5])
        #expect(await eventually { handler.mentions.value.count == 1 })
        let call = try #require(handler.mentions.value.first)
        #expect(call.mayHoldTheName && !call.isMention && call.phrase == nil && call.written == "Nessa abre o Safari")
        #expect(call.sound?.isEmpty == false && call.wordTimes == [1, 2, 3, 4, 5])
        #expect(handler.calls.value.isEmpty && handler.dismissed.value == 0)
        await listener.shutdown()
    }

    @Test func twoPartsOfASentenceAreHeardAgainAsOne() async throws {
        let listener = await listening(isHeardAgain: true), piece: UInt64 = 20_000_000
        var pieces: UInt64 = 100
        func hear(_ level: Float, marker: UInt8) {
            pieces += 1
            audio.send(level: level, marker: marker, at: pieces * piece)
        }
        #expect(await eventually { hear(0.3, marker: 7); return !recognizer.sessions.value.isEmpty })
        let first = try #require(recognizer.sessions.value.first)
        first.say("Nessa abre", isFinal: false, wordTimes: [1, 2, 3])
        try await Task.sleep(for: .milliseconds(30))
        // The voice ends, and goes on before the final text.
        #expect(await eventually { clock.advance(by: .milliseconds(20)); hear(0.0001, marker: 20); return first.finished.value })
        #expect(await eventually { clock.advance(by: .milliseconds(20)); hear(0.3, marker: 30); return recognizer.sessions.value.count == 2 })
        let second = try #require(recognizer.sessions.value.last)
        second.say("o Safari", isFinal: false)
        second.say("o Safari", isFinal: true, wordTimes: [4, 5, 6])
        #expect(await eventually { handler.mentions.value.contains { $0.written == "Nessa abre o Safari" } })
        let whole = try #require(handler.mentions.value.last)
        #expect(whole.mayHoldTheName && whole.wordTimes == [1, 2, 4, 5, 6] && first.cancelled.value)
        let sound = whole.sound ?? []
        #expect(sound.first?.data.first == 7 && sound.last?.data.first == 30)
        #expect(zip(sound, sound.dropFirst()).allSatisfy { $0.hostTimeNanos < $1.hostTimeNanos }, "nothing is in it twice")
        await listener.shutdown()
    }

    @Test func whoeverCallsAfterSomebodyLouderHasTheirOwnLevel() async throws {
        // The gate as the app has it: a short silence does not end the voice, and the second one is heard inside the first.
        let listener = await listening(isHeardAgain: true, gate: WakeVoiceGateConfiguration())
        var pieces: UInt64 = 100
        func hear(_ level: Float, _ count: Int) async {
            for _ in 0..<count {
                clock.advance(by: .milliseconds(20))
                pieces += 1
                audio.send(level: level, marker: 7, at: pieces * 20_000_000)
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
        await hear(0.002, 100)
        await hear(0.4, 40)
        #expect(await eventually { recognizer.sessions.value.count == 1 })
        recognizer.sessions.value.last?.say("Nessa abre", isFinal: false)
        try await Task.sleep(for: .milliseconds(30))
        await hear(0.4, 10)
        await hear(0.002, 16)
        let since = clock.now
        await hear(0.05, 40)
        #expect(await eventually { recognizer.sessions.value.count == 2 })
        recognizer.sessions.value.last?.say("Versailles", isFinal: true)
        #expect(await eventually { handler.calls.value.count == 1 })
        let call = try #require(handler.calls.value.first)
        #expect(try #require(call.voiceLevel) < 0.1)
        #expect(try #require(call.voiceSince) > since - .milliseconds(300))
        await listener.shutdown()
    }

    @Test func aMentionThatTurnsIntoACallIsOne() async throws {
        let listener = await listening(isHeardAgain: true), session = try await speak()
        session.say("Versailles recebeu dez milhões", isFinal: false)
        session.say("Versailles, abre o Safari", isFinal: true)
        #expect(await eventually { handler.calls.value.count == 1 })
        #expect(handler.calls.value.first?.request == "abre o Safari" && handler.mentions.value.isEmpty)
        await listener.shutdown()
    }
}
