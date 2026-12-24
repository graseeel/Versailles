import Testing
@testable import VersaillesCore

/// A talk about a post is no order to repost it, however close it sounds.
@Suite("\"Dá RT\": what people say of a post is not it")
struct HeardRepostNearMissTests {
    @Test(arguments: [
        "Tá errado esse post", "Tá horrendo esse post", "Tá irreal esse post", "Tá ardendo esse post", "Tá arretado esse post", "Tá correto esse post",
        "Tá rendendo esse post", "Tá hilário esse post", "Tá aí nesse post", "Dá arrepio nesse post", "Dá risada desse post", "Dá ré nesse post",
        "Da Rute nesse post", "Dá receita nesse post", "Tá certo esse post", "Tá inédito esse post", "Tá aberto esse post", "Dá direito nesse post",
    ])
    func aTalkAboutAPost(_ said: String) {
        #expect(ItemRequest.read(said) == nil)
        #expect(!ConfirmationCategoryPolicy.requestedCategories(in: said).contains(.sendOrPublish))
    }
}
