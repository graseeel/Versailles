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

/// "Coloca o vídeo a partir do minuto 2" and "toca de novo essa música" are of the media that plays, and name nothing to look for.
extension SpokenScrollAndSeekTests {
    private func intent(_ text: String, typed: Bool) -> ScreenIntent? {
        let decision = evaluate(text, typed: typed)
        #expect(decision.stop == false, "\(text)")
        return decision.route == .local && decision.actions.isEmpty ? decision.intent : nil
    }

    @Test("a time to go on from", arguments: [
        ("Coloca o vídeo a partir do minuto 2.", 120), ("coloca o vídeo desde o minuto 2", 120), ("toca a partir do minuto 2", 120), ("toca a música a partir de 1:30", 90),
        ("bota o vídeo nos 2 minutos", 120), ("vai aos 3 minutos", 180), ("começa do minuto 2", 120), ("começa o vídeo no minuto 2", 120), ("coloca o vídeo a partir dos 2 minutos", 120),
        ("play the video from minute 2", 120), ("play from 1:30", 90), ("start the video at minute 2", 120), ("play the song starting at 2 minutes", 120), ("put the video at minute 2", 120),
    ])
    func fromATime(_ text: String, _ seconds: Int) {
        for typed in [false, true] { #expect(intent(text, typed: typed) == .seekTo(seconds: seconds), "\(text) typed=\(typed)") }
    }

    @Test("a part of it to go on from, and once more from the start", arguments: [
        ("coloca o vídeo a partir da metade", 0.5), ("toca a música desde o começo", 0), ("toca a música do início", 0), ("play the video from the beginning", 0), ("play the song from the middle", 0.5),
        ("toca de novo essa música", 0), ("toca a música de novo", 0), ("coloca de novo esse vídeo", 0), ("toca essa música outra vez", 0), ("toca essa música novamente", 0), ("toca mais uma vez essa música", 0),
        ("recomeça o vídeo", 0), ("reinicia a música", 0), ("play this song again", 0), ("play again this song", 0), ("play the video once more", 0), ("restart the video", 0),
    ])
    func fromAPart(_ text: String, _ fraction: Double) {
        for typed in [false, true] { #expect(intent(text, typed: typed) == .seek(fraction: fraction), "\(text) typed=\(typed)") }
    }

    @Test("a time that tells when, a name, or another one is no place to go to", arguments: [
        "toca em 2 minutos", "começa em 2 minutos", "start at 2:30", "toca 4 minutos", "play 4 Minutes", "toca Evidências a partir do minuto 2", "coloca o vídeo do Djavan desde o começo",
        "coloca o vídeo a partir de 30", "toca de novo", "toca aquela música de novo", "play that song again", "toca outra música de novo", "toca uma música de novo", "recomeça a reunião", "restart the computer",
        "começa a música", "toca a música", "play the video from the end", "coloca o timer em 2 minutos", "resume o vídeo desde o começo",
    ])
    func noneOfThem(_ text: String) {
        for typed in [false, true] {
            switch intent(text, typed: typed) {
            case .seek?, .seekTo?, .skip?: Issue.record("\(text) typed=\(typed) moved the media")
            default: break
            }
        }
    }

    @Test("what is a time, and what is a name with one in it", arguments: [
        ("a partir do minuto 2", true), ("a partir de 1:30", true), ("desde o começo", true), ("a partir da metade", true), ("nos 2 minutos", true), ("a partir do minuto 2 em diante", true),
        ("from minute 2", true), ("from the beginning", true), ("at 2 minutes", true), ("in 10 minutes", true),
        ("4 Minutes", false), ("2 minutos pro fim do mundo", false), ("desde 1989", false), ("no começo", false), ("Evidências a partir do minuto 2", false), ("from Nerd Cabuloso", false), ("minuto 2", false),
    ])
    func times(_ text: String, _ isOne: Bool) {
        #expect(FastPathEngine.isATimeOfTheMedia(text) == isOne)
    }
}

/// Which one of several, how loud, and the time of day are no point of the media.
extension SpokenScrollAndSeekTests {
    @Test("a number right after what plays says which of them, and never how far into it", arguments: [
        "Coloca o episódio 5.", "coloca o vídeo 3", "bota a música 22", "volta pra música 2", "vai pro episódio 4", "põe a faixa 7", "coloca o vídeo número 3",
        "go to episode 5", "skip to track 4", "jump to song 12", "put the video 3",
    ])
    func whichOfThem(_ text: String) {
        for typed in [false, true] { #expect(intent(text, typed: typed) == nil, "\(text) typed=\(typed)") }
    }

    @Test("how far into it, in hundredths", arguments: [
        ("vai para 30% do vídeo", 0.3), ("vai pra 30 do vídeo", 0.3), ("coloca o vídeo em 30", 0.3), ("coloca o episódio em 5 por cento", 0.05), ("vai para 5% da música", 0.05),
        ("go to 40 of the video", 0.4), ("skip to 75 percent", 0.75), ("take the video to 20 percent", 0.2),
    ])
    func inHundredths(_ text: String, _ fraction: Double) {
        for typed in [false, true] { #expect(intent(text, typed: typed) == .seek(fraction: fraction), "\(text) typed=\(typed)") }
    }

    @Test("the sound once more, and an hour of the day, leave the media where it is", arguments: [
        "coloca o áudio de novo", "bota o som de novo", "põe o áudio outra vez", "put the audio on again", "put the sound on again",
        "start the movie at 8:30", "start the video at 9 30", "start the movie at 8",
    ])
    func noPointOfIt(_ text: String) {
        for typed in [false, true] {
            switch intent(text, typed: typed) {
            case .seek?, .seekTo?, .skip?: Issue.record("\(text) typed=\(typed) moved the media")
            default: break
            }
        }
    }
}
