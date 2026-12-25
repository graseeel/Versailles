import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite("Unwritten call cutting")
struct UnwrittenCallCuttingTests {
    @Test("what the microphone hears of a call by the sound is cut as the call is", arguments: [
        ("Nessa abre o Safari", "abre o Safari" as String?), ("Versalhes, abre o Safari", "abre o Safari"), ("Nessa fica na França", nil),
        ("Versailles fica na França", nil),
    ])
    func theRestOfACallByTheSound(written: String, asked: String?) {
        let names = WakePhraseDetector(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        var call = UnwrittenCall(names: names, isInTheSound: { true }, requestWithoutTheName: {
            NameInTheSound.request(in: $0.text, score: 1, actsAtOnce: { $0 == "abre o Safari" })
        })
        let now = Date()
        let heard = call.take(.transcript(Transcript(id: UUID(), text: written, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                                     providerID: "apple"))).compactMap { if case .transcript(let said) = $0 { said.text } else { nil } }
        #expect(heard == (asked.map { [$0] } ?? []))
    }

    @Test func stripsWakePhraseTrimsTimesAndUsesSoundFallback() {
        let names = WakePhraseDetector(settings: WakeSettings(isEnabled: true, phrases: ["Versailles"], preferredLanguages: ["pt-BR"]))
        var call = UnwrittenCall(names: names, isInTheSound: { true }, requestWithoutTheName: {
            $0.text.hasPrefix("Ver sales") ? "abre a Calculadora" : nil
        })
        let now = Date()
        func transcript(_ text: String, final: Bool, times: [UInt64]? = nil) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                       providerID: "test", wordTimes: times)
        }
        #expect(call.take(.transcript(transcript("Versailles", final: false))).isEmpty)
        #expect(call.take(.endpointReached).isEmpty)
        let stripped = call.take(.transcript(transcript("Versailles, para", final: true, times: [10, 20, 30])))
        #expect(stripped.count == 3)
        if case let .transcript(heard) = stripped[1] {
            #expect(heard.text == "para")
            #expect(heard.wordTimes == [20, 30])
        } else {
            Issue.record("expected stripped transcript")
        }

        var bySound = UnwrittenCall(names: names, isInTheSound: { true }, requestWithoutTheName: {
            $0.text.hasPrefix("Ver sales") ? "abre a Calculadora" : nil
        })
        let fallback = bySound.take(.transcript(transcript("Ver sales abre a Calculadora", final: true)))
        #expect(fallback.count == 2)
        if case let .transcript(heard) = fallback[1] {
            #expect(heard.text == "abre a Calculadora")
        } else {
            Issue.record("expected fallback transcript")
        }

        var outside = UnwrittenCall(names: names, isInTheSound: { false })
        let untouched = outside.take(.transcript(transcript("abre a Calculadora", final: true)))
        #expect(untouched.count == 1)
    }
}
