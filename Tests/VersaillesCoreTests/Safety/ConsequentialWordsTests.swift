import Testing
@testable import VersaillesCore

@Suite("Words only a certain text may ask for")
struct ConsequentialWordsTests {
    @Test(arguments: [
        ("abre o Mail e envia", "abre o Mail", true), ("pausa o vídeo e apaga tudo", "pausa o vídeo", true),
        ("abre a Amazon e compra", "abre a Amazon", true), ("escreve oi e publica", "escreve oi", true),
        ("abre o boleto e paga", "abre o boleto", true), ("abre o Notas e fecha", "abre o Notas", true),
        ("abre o Notas e sai", "abre o Notas", true), ("open Mail and send it", "open Mail", true),
        ("open Notes and quit", "open Notes", true), ("abre o Safari", "abre", false), ("fecha o Safari", "fecha", false),
        ("open Safari and read the page", "open Safari", false), ("seleciona o texto e copia", "seleciona o texto", false),
    ])
    func added(longer: String, shorter: String, are: Bool) {
        #expect(ConsequentialWords.are(in: longer, beyond: shorter) == are)
    }
}
