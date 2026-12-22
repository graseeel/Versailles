import Foundation
import Testing
@testable import VersaillesCore

/// How people say a scroll or a seek, beyond the fixed phrases (voice test, 21/12/2026):
/// - "Role a página para baixo" was set aside as side conversation (`notAddressed`) three times on a social site:
///   the formal imperative "role" did not count as a command, and "rola a página para baixo" matched no scroll phrase.
/// - "Coloque a música no meio" and "Coloque a duração da música no meio" reached the planner, which pressed space
///   (a pause) or asked a question back: a seek said with "coloque" and "duração" was no screen command.
@Suite("Spoken scroll and seek")
struct SpokenScrollAndSeekTests {
    let engine = FastPathEngine()

    private func evaluate(_ text: String, typed: Bool) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: typed ? FastPathEngine.typedProviderID : "parakeet-local"
        )
        return engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    // MARK: - Scroll

    @Test(arguments: [
        "Role a página para baixo.", "rola a página para baixo", "Rolar a página para baixo.", "role a tela pra baixo",
        "Desça a página.", "desce a tela", "role para baixo", "rola o feed para baixo, por favor", "scroll the page down",
        "role pra baixo",
    ])
    func aScrollDownSaidAnyWayScrollsDown(text: String) {
        for typed in [false, true] {
            let decision = evaluate(text, typed: typed)
            #expect(decision.addressed, "\(text) typed=\(typed): \(decision.reason)")
            #expect(decision.route == .local, "\(text) typed=\(typed): \(decision.route) \(decision.reason)")
            #expect(decision.actions == [.scroll(target: .focused, dx: 0, dy: -400)], "\(text) typed=\(typed)")
        }
    }

    @Test(arguments: [
        "Role a página para cima.", "suba a página", "Suba a tela.", "rola a página pra cima", "scroll the page up",
    ])
    func aScrollUpSaidAnyWayScrollsUp(text: String) {
        for typed in [false, true] {
            let decision = evaluate(text, typed: typed)
            #expect(decision.route == .local, "\(text) typed=\(typed): \(decision.route) \(decision.reason)")
            #expect(decision.actions == [.scroll(target: .focused, dx: 0, dy: 400)], "\(text) typed=\(typed)")
        }
    }

    /// A scroll said next to another thing, or about something that is no place to scroll, is not one scroll.
    @Test(arguments: [
        "role a página para baixo e clica no primeiro", "rola a página até o comentário do João",
        "role a bola para baixo da mesa e depois volta",
    ])
    func aScrollWithMoreToItIsNoLocalScroll(text: String) {
        let decision = evaluate(text, typed: false)
        #expect(!(decision.route == .local && decision.actions.count == 1
                  && { if case .scroll = decision.actions[0] { true } else { false } }()), "\(text): \(decision.actions)")
    }

    // MARK: - Seek

    @Test(arguments: [
        "Coloque a música no meio.", "Coloque a duração da música no meio.", "Coloque no meio da música.",
        "coloca o vídeo na metade", "ponha o vídeo no meio", "bota a música no meio, por favor",
        "deixe o vídeo na metade da duração",
    ])
    func aSeekSaidWithPutGoesToTheMiddle(text: String) {
        for typed in [false, true] {
            let decision = evaluate(text, typed: typed)
            #expect(decision.route == .local, "\(text) typed=\(typed): \(decision.route) \(decision.reason)")
            #expect(decision.intent == .seek(fraction: 0.5), "\(text) typed=\(typed): \(String(describing: decision.intent))")
        }
    }

    /// Putting a thing that is no media in the middle is no seek.
    @Test(arguments: ["coloque a janela no meio", "coloca o texto no meio", "ponha a imagem no meio da página"])
    func puttingSomethingElseInTheMiddleIsNoSeek(text: String) {
        #expect(evaluate(text, typed: false).intent == nil, "\(text)")
    }

    /// The end of the media is a local seek too: left to the model, with the controls hidden, it clicked the
    /// playlist beside the player (field test of 21/12/2026).
    @Test func theEndOfTheSongIsALocalSeek() {
        #expect(evaluate("Pule para o final da música.", typed: false).intent == .seek(fraction: 1))
    }
}
