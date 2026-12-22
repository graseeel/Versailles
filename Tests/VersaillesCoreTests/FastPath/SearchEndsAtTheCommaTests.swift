import Foundation
import Testing
@testable import VersaillesCore

/// Three orders said in a row come written with commas, and only the last one, if any, with "e".
@Suite("What is searched ends where the next order begins")
struct SearchEndsAtTheCommaTests {
    private func opened(_ text: String) -> [String] {
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast, providerID: "")
        return FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).actions.map {
            if case let .openURL(url) = $0 { url.absoluteString } else { "other" }
        }
    }

    @Test(arguments: [
        "entra no youtube, pesquisa gatos, clica no primeiro", "entra no youtube, pesquisa gatos, abre o primeiro vídeo",
        "entra no youtube e pesquisa gatos, clica no primeiro", "entra no youtube. Pesquisa gatos. Clica no primeiro.",
        "entra no youtube, pesquisa gatos, clica no primeiro e pausa o vídeo",
    ])
    func anOrderAfterACommaIsNotSearched(_ text: String) {
        withKnownIssue("Only a joining word ends the search, so the order is searched for as text.") {
            #expect(opened(text).allSatisfy { $0 == "https://www.youtube.com/results?search_query=gatos" })
        }
    }

    @Test(arguments: ["entra no youtube, pesquisa gatos e clica no primeiro", "entra no youtube, pesquisa gatos, depois clica no primeiro"])
    func aJoiningWordEndsIt(_ text: String) {
        #expect(opened(text) == ["https://www.youtube.com/results?search_query=gatos"])
    }

    @Test func aCommaInsideWhatIsSearchedStays() {
        #expect(opened("entra no youtube e pesquisa pão, queijo e vinho") == ["https://www.youtube.com/results?search_query=p%C3%A3o,%20queijo%20e%20vinho"])
    }
}
