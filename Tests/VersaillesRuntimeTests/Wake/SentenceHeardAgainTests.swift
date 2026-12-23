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
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return await condition()
    }

    private func listening(isHeardAgain: Bool?) async -> WakeListener {
        var hearsAgain: (@Sendable () async -> Bool)?
        if let isHeardAgain { hearsAgain = { isHeardAgain } }
        let listener = WakeListener(
            settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]), audio: audio,
            recognizer: recognizer, handler: handler, locale: "pt-BR",
            configuration: WakeListenerConfiguration(gate: WakeVoiceGateConfiguration(minimumVoiceDuration: .zero, hangover: .zero), tickInterval: nil),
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
        (false, "Versailles recebeu dez milhões"), (true, "O jogo de ontem"),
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

    @Test func aMentionThatTurnsIntoACallIsOne() async throws {
        let listener = await listening(isHeardAgain: true), session = try await speak()
        session.say("Versailles recebeu dez milhões", isFinal: false)
        session.say("Versailles, abre o Safari", isFinal: true)
        #expect(await eventually { handler.calls.value.count == 1 })
        #expect(handler.calls.value.first?.request == "abre o Safari" && handler.mentions.value.isEmpty)
        await listener.shutdown()
    }
}
