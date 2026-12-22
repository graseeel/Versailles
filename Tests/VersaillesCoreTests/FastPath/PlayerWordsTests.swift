import Foundation
import Testing
@testable import VersaillesCore

@Suite("Words for a player: a bare pause, the end of the media, positions in time")
struct PlayerWordsTests {
    private func normalized(_ text: String) -> String { TextNormalizer.normalize(text) }

    @Test(arguments: ["pausa", "Pausa.", "para", "pare", "pari", "stop", "pause", "Versailles, pausa", "para, por favor", "pausa agora"])
    func aWordAloneIsABarePause(text: String) {
        #expect(StopPhrases.isBarePause(normalized: normalized(text), config: .default))
    }

    @Test(arguments: ["para tudo", "pare com isso", "cancela", "espera", "pode parar", "pausa a música",
                      "para mim abre o Safari", "para a aba"])
    func anythingElseIsNot(text: String) {
        #expect(!StopPhrases.isBarePause(normalized: normalized(text), config: .default))
    }

    private func intent(_ text: String) -> ScreenIntent? {
        MediaCommands.intent(words: TextNormalizer.words(normalized(text)))
    }

    @Test func theEndOfTheMediaIsASeek() {
        for text in ["vai para o final da música", "vai pro fim do vídeo", "skip to the end of the song"] {
            #expect(intent(text) == .seek(fraction: 1), "\(text)")
        }
        #expect(intent("vai para o final da página") == nil)
        #expect(intent("go to the end") == nil)
    }

    private func asks(_ text: String) -> Bool {
        let now = Date(timeIntervalSince1970: 0)
        return FastPathEngine().asksForRelativeMediaPosition(Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"))
    }

    @Test(arguments: ["adianta", "adianta um pouco", "volta 10 segundos", "30 segundos", "avança 2 minutos",
                      "skip 30 seconds", "rewind", "avança o vídeo", "por favor volta 15 segundos do vídeo"])
    func positionsSaidInTime(text: String) {
        #expect(asks(text))
    }

    @Test(arguments: ["volta", "volta pra página anterior", "cria um timer de 30 segundos", "avança para a próxima etapa", "avança", "forward",
                      "abre o terminal"])
    func otherRequests(text: String) {
        #expect(!asks(text))
    }
}
