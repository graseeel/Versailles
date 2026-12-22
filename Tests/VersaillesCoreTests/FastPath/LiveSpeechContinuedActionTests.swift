import Foundation
import Testing
@testable import VersaillesCore

/// A sentence cut in the middle, with its words held still for 300 ms: what may run there, and what the final asks for
/// when more words come after it.
@Suite("Live speech: an action the sentence goes on with")
struct LiveSpeechContinuedActionTests {
    private final class Clock: @unchecked Sendable { var instant = ContinuousClock.now }

    private enum Ending: Equatable {
        case handled
        /// `continues`: the turn is marked, and does not repeat what ran.
        case turn(String, continues: Bool)
        case other
    }

    private static func speak(_ said: String, then whole: String, held: Duration = .milliseconds(300)) -> (ran: [String], final: [Ending]) {
        let clock = Clock()
        var live = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { clock.instant })
        func transcript(_ text: String, final: Bool = false) -> Transcript {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: now, updatedAt: now,
                              providerID: "test", origin: .shortcut)
        }
        _ = live.ingest(transcript(said))
        clock.instant += held
        let ran = live.poll().compactMap { if case let .immediate(done) = $0.kind { done.text } else { nil } }
        let final = live.ingest(transcript(whole, final: true)).map { request -> Ending in
            switch request.kind {
            case .finalHandled: .handled
            case let .finalTurn(turn): .turn(turn.text, continues: turn.continuesLastAction)
            default: .other
            }
        }
        return (ran, final)
    }

    @Test(arguments: [
        ("toca a música", "toca a música Go Easy"), ("toca o vídeo", "toca o vídeo da Adele"), ("play the song", "play the song Go Easy"),
        ("continua o vídeo", "continua o vídeo de ontem"), ("volta o vídeo dez", "volta o vídeo dez segundos"),
        ("avança o vídeo dez", "avança o vídeo dez segundos"), ("pula para a metade", "pula para a metade do texto"),
        ("tela cheia", "tela cheia não"), ("coloca em tela cheia", "coloca em tela cheia o segundo vídeo"),
        ("sobe", "sobe o arquivo para o Drive"), ("desce", "desce o volume"), ("desce a janela", "desce a janela para o canto"),
        ("up", "up next"), ("down", "down payment calculator"),
    ])
    func whatTheNextWordsMayChangeWaits(said: String, whole: String) {
        let result = Self.speak(said, then: whole)
        #expect(result.ran.isEmpty)
        #expect(result.final == [.turn(whole, continues: false)])
    }

    @Test(arguments: ["pausa", "pause", "pausa a música", "pausa o vídeo", "pause the video", "rola para baixo", "scroll down",
                      "vai para o topo", "vai para o fim", "desce até o fim"])
    func aPauseAndAScrollWithItsDirectionRunAtOnce(said: String) {
        let result = Self.speak(said, then: said)
        #expect(result.ran.count == 1, "\(result.ran)")
        #expect(result.final == [.handled])
    }

    /// Never a rest with no verb: the whole request, marked.
    @Test(arguments: [
        ("pausa o vídeo", "pausa o vídeo daqui a dez minutos"), ("pausa a música", "pausa a música quando acabar"),
        ("pausa a música", "pausa a música. Quando acabar."), ("pausa", "pausa o alarme das dez"),
        ("pause the video", "pause the video in ten minutes"), ("vai para o fim", "vai para o fim do mês"),
        ("vai para o topo", "vai para o topo da lista de compras"),
        ("vai para o início", "vai para o início do documento e apaga tudo"),
    ])
    func whatCompletesItTakesTheWholeSentence(said: String, whole: String) {
        let result = Self.speak(said, then: whole)
        #expect(result.ran.count == 1, "\(result.ran)")
        #expect(result.final == [.turn(whole, continues: true)])
    }

    /// The whole sentence asks for what already ran, and nothing else.
    @Test(arguments: [("pausa", "pausa o vídeo"), ("pausa", "pausa a música"), ("rola para baixo", "rola para baixo no menu")])
    func aLongerWayToSayTheSameIsDone(said: String, whole: String) {
        let result = Self.speak(said, then: whole)
        #expect(result.ran.count == 1)
        #expect(result.final == [.handled])
    }

    @Test(arguments: [("pausa a música", "pausa a música e abre as notas", "e abre as notas"),
                      ("rola para baixo", "rola para baixo. Fecha a janela.", "Fecha a janela.")])
    func anotherRequestAfterItGoesAlone(said: String, whole: String, rest: String) {
        #expect(Self.speak(said, then: whole).final == [.turn(rest, continues: false)])
    }

    @Test func playingRunsOnceThePersonStops() {
        let result = Self.speak("toca a música", then: "toca a música", held: LiveSpeechSegmenter.pauseDelay)
        #expect(result.ran == ["toca a música"])
        #expect(result.final == [.handled])
    }
}
