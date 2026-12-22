import Foundation
import Testing
@testable import VersaillesCore

/// Use of 22/12/2026: "Role a página para baixo" came out "Olhe a página para baixo." and "Pula dez segundos" came out
/// "Uma dez segundos.": both went to the model, and one ended in a wrong click. The verb is put back by its sound.
@Suite("Misheard verbs")
struct MisheardVerbTests {
    let engine = FastPathEngine()

    private func evaluate(
        _ text: String, origin: RequestOrigin = .shortcut, conversation: ConversationSound? = nil, soundWhileSaid: Bool? = nil
    ) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return engine.evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: "parakeet-local", origin: origin, conversation: conversation,
                                   soundWhileSaid: soundWhileSaid),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static let down = Action.scroll(target: .focused, dx: 0, dy: -400)
    private static let up = Action.scroll(target: .focused, dx: 0, dy: 400)

    @Test(arguments: [
        ("Olhe a página para baixo.", down), ("Hole a página para baixo", down), ("Bola a tela pra baixo.", down),
        ("Ola a página para cima", up), ("Olha a tela pra cima.", up), ("Dessa a página para baixo.", down),
        ("Stroll the page down.", down), ("Skroll the page up", up), ("Versailles, olhe a página para baixo", down),
    ])
    func aScrollWithItsVerbHeardWrongScrolls(text: String, action: Action) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route) \(String(describing: decision.reason))")
        #expect(decision.actions == [action], "\(text)")
    }

    @Test(arguments: [
        ("Uma dez segundos.", 10), ("Ula dez segundos", 10), ("Bula 30 segundos.", 30), ("Olta dez segundos.", -10),
        ("Ship ten seconds.", 10), ("Kip 10 seconds", 10),
    ])
    func aJumpWithItsVerbHeardWrongJumps(text: String, seconds: Int) {
        let decision = evaluate(text)
        #expect(decision.intent == .skip(seconds: seconds), "\(text): \(decision.route) \(String(describing: decision.reason))")
    }

    @Test(arguments: [
        // About a time, not an order.
        "Faltam dez segundos.", "Falta dez segundos", "Dura dez segundos.", "Uns dez segundos.", "Mais dez segundos", "Só dez segundos",
        "Espera dez segundos.", "Last ten seconds", "It takes ten seconds", "Keep ten seconds",
        // A clear order of its own, and verbs with a consequence.
        "Corta dez segundos.", "Apaga dez segundos", "Envia a página para baixo", "Fecha a página para baixo", "Compra a página para baixo",
        "Paga a página para baixo.",
        // The rest is not what the verb takes.
        "Olhe a página do banco.", "Uma dez segundos de silêncio no fim do vídeo", "Olhe para mim", "Uma dúzia de ovos",
        "Olhe a página para baixo e me diz o preço", "Não olhe a página para baixo", "Uma dez segundos?",
        // Up and down take the same words: never guessed.
        "Encaixa o som.", "Comenta o volume.", "Baixo o som",
        // Far by ear.
        "Mostra a página para baixo", "Rolou a página para baixo", "Conta dez segundos", "Grava dez segundos", "Imprime a tela para cima", "Quero dez segundos",
    ])
    func otherSentencesAreLeftAsTheyAre(text: String) {
        let decision = evaluate(text)
        #expect(decision.actions.isEmpty, "\(text): \(decision.actions)")
        #expect(decision.intent == nil, "\(text): \(String(describing: decision.intent))")
    }

    @Test func anOpenMicrophoneNeedsTheScreenNamedAndSilence() {
        #expect(evaluate("Olhe a página para baixo.", origin: .openMicrophone).actions == [Self.down])
        #expect(evaluate("Olhe a página para baixo.", origin: .openMicrophone, conversation: .silence).actions == [Self.down])
        #expect(evaluate("Olha pra baixo", origin: .openMicrophone).actions.isEmpty)
        #expect(evaluate("Uma dez segundos", origin: .openMicrophone).intent == nil)
        // What a loudspeaker may have said is never guessed.
        #expect(evaluate("Olhe a página para baixo.", origin: .openMicrophone, conversation: .playing).actions.isEmpty)
        #expect(evaluate("Olhe a página para baixo.", origin: .openMicrophone, soundWhileSaid: true).actions.isEmpty)
    }

    @Test func noVerbWithAConsequenceIsEverPutBack() {
        let verbs = Set(MisheardVerb.verbs.map(\.verb))
        #expect(verbs.isDisjoint(with: ["envia", "manda", "apaga", "exclui", "fecha", "sai", "paga", "compra", "send", "delete", "close", "quit",
                                        "pay", "buy", "abre", "open"]))
    }
}
