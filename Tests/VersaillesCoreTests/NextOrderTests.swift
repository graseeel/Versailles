import Foundation
import Testing
@testable import VersaillesCore

@Suite("Where the next order begins")
struct NextOrderTests {
    @Test(arguments: [
        ("entra no youtube, pesquisa gatos e clica no primeiro", "entra no youtube, pesquisa gatos", "clica no primeiro"),
        ("pesquisa gatos e depois abre o segundo", "pesquisa gatos", "abre o segundo"),
        ("pesquisa gatos, aí toca o primeiro", "pesquisa gatos", "toca o primeiro"),
        ("pesquisa gatos e rola pra baixo", "pesquisa gatos", "rola pra baixo"),
        ("pesquisa gatos e então coloca em tela cheia", "pesquisa gatos", "coloca em tela cheia"),
        ("search cats and then click the first video", "search cats", "click the first video"),
        ("search cats and scroll down", "search cats", "scroll down"),
        ("entra no youtube, pesquisa gatos, clica no primeiro", "entra no youtube, pesquisa gatos", "clica no primeiro"),
        ("Pesquisa gatos. Clica no primeiro.", "Pesquisa gatos", "Clica no primeiro"),
        ("pesquisa gatos, clica no primeiro, me manda o link", "pesquisa gatos", "clica no primeiro, me manda o link"),
    ])
    func theSearchEndsWhereTheOrderBegins(text: String, head: String, orders: String) {
        let split = NextOrder.split(text)
        #expect(split?.head == head)
        #expect(split?.orders == orders)
    }

    @Test(arguments: [
        "pesquisa Romeu e Julieta", "pesquisa como abrir e fechar arquivo", "pesquisa sobe e desce",
        "pesquisa aperta o play música", "pesquisa bolo, abre e fecha", "pesquisa gatos, cachorros e passarinhos",
    ])
    func whatOnlySoundsLikeAnOrderStaysSearched(text: String) {
        #expect(NextOrder.split(text) == nil)
    }

    @Test(arguments: [
        ("entra no youtube, pesquisa gatos e clica no primeiro", "https://www.youtube.com/results?search_query=gatos"),
        ("go to youtube and search cats and then play the first one", "https://www.youtube.com/results?search_query=cats"),
        ("entra no youtube, pesquisa gatos, clica no primeiro", "https://www.youtube.com/results?search_query=gatos"),
        ("Entra no YouTube. Pesquisa gatos. Clica no primeiro.", "https://www.youtube.com/results?search_query=gatos"),
        ("entra no youtube e pesquisa como abrir e fechar arquivo",
         "https://www.youtube.com/results?search_query=como%20abrir%20e%20fechar%20arquivo"),
    ])
    func aSiteSearchTakesOnlyItsOwnWords(text: String, page: String) throws {
        let request = SearchSites.request(words: TextNormalizer.words(TextNormalizer.normalize(text)), original: text)
        #expect(try #require(request).action == .openURL(#require(URL(string: page))))
    }

    @Test func coordinatedInfinitivesAreOneSearchWithNoSiteNamed() {
        let text = "pesquisa como abrir e fechar arquivo"
        #expect(SearchSites.webSearchQuery(words: TextNormalizer.words(TextNormalizer.normalize(text)), original: text)
            == "como abrir e fechar arquivo")
    }
}
