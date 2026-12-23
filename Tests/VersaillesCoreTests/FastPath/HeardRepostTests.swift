import Foundation
import Testing
@testable import VersaillesCore

@Suite("\"Dá RT\" as recognizers write it")
struct HeardRepostTests {
    private func intent(_ text: String) -> ScreenIntent? {
        let now = Date(timeIntervalSince1970: 1_000)
        var said = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test-stt")
        said.origin = .shortcut
        return FastPathEngine().evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
    }

    /// The gate reads the words for itself: if it did not hear the same, the menu would ask even with the shortcut.
    @Test(arguments: [
        ("Da RT nesse post.", ItemRequest(action: .repost)), ("Da irrete nesse post.", ItemRequest(action: .repost)),
        ("Tá, irritendo esse post.", ItemRequest(action: .repost)), ("Tá irritei nesse post", ItemRequest(action: .repost)),
        ("Dá um Rter nesse post.", ItemRequest(action: .repost)), ("WRT nesse post", ItemRequest(action: .repost)),
        ("Tá RT nesse post", ItemRequest(action: .repost)), ("Dá um RT nesse poço.", ItemRequest(action: .repost)),
        ("Dá o errete nesse push", ItemRequest(action: .repost)), ("Dar irrite no post do Davi", ItemRequest(action: .repost, which: .of(["davi"]))),
        ("Da irrete no segundo post.", ItemRequest(action: .repost, which: .position(2))),
    ])
    func itIsARepostForTheGrammarAndForTheGate(said: String, wanted: ItemRequest) {
        #expect(ItemRequest.read(said) == wanted)
        #expect(intent(said) == .item(wanted))
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: said).contains(.sendOrPublish))
    }

    @Test(arguments: [
        "Tá irritado esse post", "Tá irritada nesse post", "Tá irritando esse post", "Dá pra entender esse post", "A Rita nesse post", "Da Rita nesse post.",
        "Dá uma irritada", "Dá um entender nesse post", "Dá um push", "Dayane tem esse post.", "Dayer tem esse post.", "Dá erro nesse post", "Dá raiva nesse post",
        "Derrete esse post", "Me irritei nesse post", "Da irrete", "Dá irrete nesse vídeo novo", "Tá irritei nesse post?", "Tá. Irritei nesse post",
        "Não dá irrete nesse post", "Dá rede nesse post", "Dá um print nesse post", "WRT", "Da irrete nesse post e fecha a aba",
    ])
    func theseAreNot(_ said: String) {
        #expect(ItemRequest.read(said) == nil)
        #expect(!ConfirmationCategoryPolicy.requestedCategories(in: said).contains(.sendOrPublish))
    }
}
