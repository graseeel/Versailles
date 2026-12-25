import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Nos meus e-mails" says where to look, not what to type: the words went whole into the search box of the page.
@Suite("Where to look is not typed into the search field")
struct WhereToLookIsNotTypedTests {
    private let page = OrdinalFixtures.page([OrdinalFixtures.element("f1", .textField, "Pesquisar", x: 300, y: 100)])

    @Test(arguments: [
        "pesquisa nota fiscal nos meus e-mails", "pesquisa nos meus e-mails a nota fiscal", "search for the invoice in my e-mails from last March",
    ])
    func theModelReadsThePage(_ text: String) {
        #expect(SearchFieldTargeting().actions(for: text, on: page) == nil, "\(text)")
    }

    @Test(arguments: ["pesquisa nota fiscal eletrônica", "search for free e-mail services"])
    func whatToSearchIsStillTyped(_ text: String) {
        #expect(SearchFieldTargeting().actions(for: text, on: page)?.count == 2, "\(text)")
    }
}
