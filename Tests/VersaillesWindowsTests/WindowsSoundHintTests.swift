import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// V41: a short notice when sound made the conversation set words aside.
@Suite struct WindowsSoundHintTests {
    private final class Source: WindowsRequestVoice, @unchecked Sendable {
        let (events, input) = AsyncStream<VoiceEvent>.makeStream()
        func setManualEndpointing(_ manual: Bool) async {}
        func finishUtterance() async {}
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        func speak(_ text: String, voice: String?, locale: String) async throws {}
        func stopSpeaking() async {}
        func say(_ text: String) {
            let now = Date()
            input.yield(.transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                               startedAt: now, updatedAt: now, providerID: "test")))
        }
    }

    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    @Test func ignoredWordsOverSoundShowOneShortcutHint() async throws {
        let source = Source(), shown = Locked<[String]>([])
        let voice = CalledVoiceIO(source, soundPlaying: { true }, isRequest: { _, _ in false },
            soundHint: { _ in "Com som tocando, segure o atalho para falar" },
            showSoundHint: { hint in shown.update { $0.append(hint) } })
        let events = voice.events
        let forwarding = Task { for await _ in events {} }
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        source.say("abre as notas")
        for _ in 0..<100 {
            if shown.value.count == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(shown.value == ["Com som tocando, segure o atalho para falar"])
        await voice.stopListening()
        forwarding.cancel()
    }

    @Test func theSameWordsInSilenceShowNothing() async throws {
        let source = Source(), shown = Locked<[String]>([])
        let voice = CalledVoiceIO(source, soundPlaying: { false }, isRequest: { _, _ in false },
            soundHint: { _ in "nao deve aparecer" }, showSoundHint: { hint in shown.update { $0.append(hint) } })
        let events = voice.events
        let forwarding = Task { for await _ in events {} }
        voice.goOn()
        try await voice.startListening(locale: "pt-BR", format: format)
        source.say("abre o navegador")
        try await Task.sleep(for: .milliseconds(30))
        #expect(shown.value.isEmpty)
        await voice.stopListening()
        forwarding.cancel()
    }

    @Test func theHintUsesTheMacRuleAndBothLanguages() {
        let fastPath = FastPathEngine(config: .default)
        let portuguese = WindowsSoundHint.text(for: "Nova aba", fastPath: fastPath, locale: "pt-BR", shortcut: "Ctrl+Alt+Espaço",
                                               preferredLanguages: ["pt-BR"])
        #expect(portuguese == "Com som tocando, segure o atalho para falar")
        let english = WindowsSoundHint.text(for: "New tab", fastPath: fastPath, locale: "en-US", shortcut: "Ctrl+Alt+Space",
                                            preferredLanguages: ["en-US"])
        #expect(english == "While sound is playing, hold the shortcut to speak")
        #expect(WindowsSoundHint.text(for: "conversa qualquer", fastPath: fastPath, locale: "pt-BR", shortcut: "Ctrl+Alt+Espaço",
                                      preferredLanguages: ["pt-BR"]) == nil)
    }
}
