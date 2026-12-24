import Foundation
import Testing
@testable import VersaillesCore

private struct Catalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

private func decide(_ text: String) -> FastPathDecision {
    let now = Date()
    return FastPathEngine(appResolver: Catalog()).evaluate(
        transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                               providerID: FastPathEngine.typedProviderID),
        sessionOpen: true, snapshot: nil, lastActionLine: nil)
}

@Suite("Player commands: closed without a model")
struct PlayerCommandWordsTests {
    @Test(arguments: [
        ("dá play na música", ScreenIntent.media(.play)), ("dá um play no vídeo", .media(.play)),
        ("aperta o play no vídeo", .media(.play)), ("dá pause no vídeo", .media(.pause)),
        ("próximo vídeo", .media(.next)), ("próxima música", .media(.next)), ("próximo", .media(.next)),
        ("pula essa música", .media(.next)), ("vai para o próximo vídeo", .media(.next)), ("next song", .media(.next)),
        ("toca a próxima", .media(.next)), ("anterior", .media(.previous)), ("música anterior", .media(.previous)),
        ("volta para o vídeo anterior", .media(.previous)), ("previous track", .media(.previous)),
        ("aumenta o volume", .volume(steps: 2)), ("abaixa o volume", .volume(steps: -2)),
        ("aumenta um pouco o som", .volume(steps: 1)), ("abaixa bastante o volume do vídeo", .volume(steps: -4)),
        ("turn the volume up", .volume(steps: 2)), ("turn down the volume", .volume(steps: -2)),
        ("muta", .mute), ("muta o som", .mute), ("tira o som", .mute), ("coloca no mudo", .mute),
        ("mute the sound", .mute),
        ("pula 10 segundos", .skip(seconds: 10)), ("volta 30 segundos", .skip(seconds: -30)),
        ("avança 15 segundos", .skip(seconds: 15)), ("volta dez segundos no vídeo", .skip(seconds: -10)),
        ("pula um minuto", .skip(seconds: 60)), ("skip back 10 seconds", .skip(seconds: -10)),
        ("go back 30 seconds", .skip(seconds: -30)), ("vai 10 segundos pra frente", .skip(seconds: 10)),
        // Said roughly, it is that number.
        ("volta uns vinte segundos", .skip(seconds: -20)), ("Avança uns dois minutos", .skip(seconds: 120)), ("volta mais ou menos um minuto", .skip(seconds: -60)),
        ("go back about ten seconds", .skip(seconds: -10)), ("skip like 30 seconds", .skip(seconds: 30)), ("uns dez segundos pra frente", .skip(seconds: 10)), ("avança tipo uns trinta segundos", .skip(seconds: 30)),
        ("aumenta o volume uns dez por cento", .volume(steps: 2)), ("abaixa o som vinte por cento", .volume(steps: -3)), ("turn the volume up about 10 percent", .volume(steps: 2)),
    ])
    func theCommandIsLocal(_ text: String, _ intent: ScreenIntent) {
        let decision = decide(text)
        #expect(decision.route == .local)
        #expect(decision.intent == intent)
        #expect(decision.actions.isEmpty)
    }

    @Test(arguments: [
        "muta a conversa", "muta o microfone", "vai para o próximo", "próximo passo do projeto", "próxima página",
        "baixa a música", "o volume está muito alto", "espera um segundo", "30 segundos", "vai 10 segundos",
        "volta a música", "baixa o áudio", "baixa o áudio do vídeo",
        "mais uns dez segundos", "faltam uns vinte segundos", "volta umas três músicas", "aumenta uns dez por cento", "abaixa o volume pra uns 20 por cento", "like ten seconds",
    ])
    func otherRequestsAreNotPlayerCommands(_ text: String) {
        #expect(decide(text).intent == nil)
    }

    @Test(arguments: [
        ("volta para o Notas e pausa a música", ScreenIntent.media(.pause)),
        ("pausa o vídeo e volta para o Notas", .media(.pause)),
        ("abre o Notas e depois aumenta o volume", .volume(steps: 2)),
        ("volta pro Notas e muta", .mute),
    ])
    func openingAnAppAndASystemKeyCloseTogether(_ text: String, _ intent: ScreenIntent) {
        let decision = decide(text)
        #expect(decision.route == .local)
        #expect(decision.intent == intent)
        #expect(decision.actions.count == 1)
        guard case .openApplication = decision.actions.first else {
            Issue.record("expected the app to open, got \(decision.actions)")
            return
        }
    }

    @Test(arguments: [
        "volta para o Notas e coloca em tela cheia", "abre o Notas e dá play na música",
        "volta para o Notas e pula 10 segundos", "abre o Notas e escreve uma lista",
    ])
    func whatNeedsTheNewScreenStaysWithThePlanner(_ text: String) {
        #expect(decide(text).intent == nil)
    }
}
