import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

/// Use of 22/12/2026: 2.9 s of Portuguese came out as "Ouais mais c'est bon.", went to the model, and the pill closed
/// without a word.
@Suite("Words in a language the person does not use")
struct HeardLanguageTests {
    private let brazilian = HeardLanguage.spoken(preferredLanguages: ["pt-BR"], locale: "pt-BR")

    @Test(arguments: [
        "Ouais mais c'est bon.", "Oh mais non", "Das ist aber gut.", "Va bene così", "Baja la página", "Да, конечно", "Ναι", "Versailles, c'est pas vrai",
    ])
    func anotherLanguageIsSeen(text: String) {
        #expect(HeardLanguage.isForeign(text, spoken: brazilian), "\(text)")
    }

    @Test(arguments: [
        "Role a página para baixo.", "Olhe a página para baixo.", "Uma dez segundos.", "Abre o Spotify", "Vai pro GitHub", "Fecha a aba", "Fecha o Notas",
        "Tela cheia", "aba número 2", "Toca La Vie en Rose", "Coloca Clair de Lune pra tocar", "Pesquisa croissant au beurre no Google", "Merci beaucoup",
        "Não, a outra", "Sim, pode mandar", "Scroll the page down", "Open Les Misérables", "Versailles, me mostra o tempo", "ok", "", "42", "10 000",
        "Resume esse artigo pra mim", "Escreve merci beaucoup pour tout",
    ])
    func whatThePersonSaysIsTheirs(text: String) {
        #expect(!HeardLanguage.isForeign(text, spoken: brazilian), "\(text)")
    }

    @Test func aLanguageOfThisMacIsThePersons() {
        let withFrench = HeardLanguage.spoken(preferredLanguages: ["pt-BR", "fr-FR"], locale: "pt-BR")
        #expect(!HeardLanguage.isForeign("Ouais mais c'est bon.", spoken: withFrench))
        #expect(HeardLanguage.isForeign("Das ist aber gut.", spoken: withFrench))
    }
}
