import Foundation
import Testing
@testable import VersaillesCore

/// "Pesquisa" and "search for" ask for the web by themselves, unless the words say where to look. "Nos meus e-mails" says it as
/// much as "no e-mail" does, and the words of the person must not go to a search engine then.
@Suite("A search in the person's own things is not for the web")
struct SearchInMyOwnThingsTests {
    @Test(arguments: [
        "pesquisa nota fiscal nos e-mails", "pesquisa nota fiscal nos meus e-mails", "pesquisa nota fiscal no meu e-mail",
        "pesquisa nota fiscal na minha caixa de entrada", "pesquisa praia nas minhas fotos", "pesquisa Ana nos meus contatos",
        "pesquisa reembolso neste fórum", "search for the invoice in my e-mail", "look up the invoice in my e-mails",
        "search for the beach in my photos", "search for refunds in this forum", "pesquisa nota fiscal no meu e mail",
        "pesquisa nota fiscal nos meus e mails", "pesquisa recibo na minha área de trabalho", "pesquisa o boleto dentro dos meus arquivos antigos",
    ])
    func whereToLookIsSaid(_ text: String) {
        #expect(SearchSites.webSearchPage(forUtterance: text) == nil, "\(text)")
    }

    /// The same words, saying what to search and not where. A time is no place either.
    @Test(arguments: [
        "pesquisa como criar um e-mail", "pesquisa o melhor serviço de e-mail", "pesquisa nota fiscal eletrônica", "pesquisa shows nesta semana",
        "search for free e-mail services", "look up photo printing", "search for concerts this weekend", "pesquisa shows neste ano", "pesquisa shows nesta quinzena",
        "pesquisa pizzaria no meu bairro", "pesquisa cinema na minha cidade", "search for plumbers in my area", "pesquisa farmácia perto de mim",
    ])
    func whatToSearchIsStillForTheWeb(_ text: String) {
        #expect(SearchSites.webSearchPage(forUtterance: text) != nil, "\(text)")
    }
}
