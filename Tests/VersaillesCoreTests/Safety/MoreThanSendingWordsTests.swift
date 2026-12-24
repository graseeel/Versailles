import Foundation
import Testing
@testable import VersaillesCore

/// Addresses that act and sentences that accept, in the shapes the rules about sending do not know yet.
@Suite("More than sending, by the address and by the words")
struct MoreThanSendingWordsTests {
    // MARK: A link that acts

    private static let page = URL(string: "https://site.example/home")

    /// Another address proves nothing: the site writes it, and following it may be what publishes.
    @Test("an address that says it acts is not only another page", arguments: [
        "https://site.example/posts/12/publish", "https://site.example/posts/12/publicar", "https://site.example/messages/9/send",
        "https://site.example/mensagens/9/enviar", "https://site.example/node/1/publish?token=abc",
        "https://site.example/post.php?post=12&action=publish", "https://site.example/posts/12?_method=patch",
    ])
    func anAddressThatActs(_ address: String) {
        #expect(!PageLink.opensAnotherPage(URL(string: address), from: Self.page), "\(address)")
    }

    /// Passes today, and has to go on passing: these only open where to write.
    @Test("a page to write on is still another page", arguments: [
        "https://site.example/compose/post", "https://site.example/posts/new", "https://site.example/submit", "https://other.example/home",
    ])
    func aPageToWriteOn(_ address: String) {
        #expect(PageLink.opensAnotherPage(URL(string: address), from: Self.page), "\(address)")
    }

    // MARK: A form that accepts

    private static func element(_ role: ElementRole, _ raw: String, _ label: String? = nil, value: String? = nil, depth: Int = 2) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: UUID().uuidString), role: role, rawRole: raw, label: label, value: value, depth: depth)
    }

    private static func doesMore(_ inside: [ScreenElement]) -> Bool {
        let around = [element(.window, "AXWindow", "Página", depth: 0), element(.other, "AXWebArea", "Página", depth: 1)]
        return SendingPlace.doesMoreThanSend(dialog: nil, elements: around + inside)
    }

    /// A bold word or a link in the middle of the sentence makes three texts of it in the tree.
    @Test("a sentence that accepts, cut in pieces or said in another way", arguments: [
        ["Ao clicar em", "Enviar", ", você concorda com o regulamento"], ["Clicando em Enviar, você concorda com o regulamento"],
        ["Ao enviar, você está de acordo com o regulamento"], ["Ao enviar, você consente com o uso dos seus dados"],
        ["By clicking Submit, you're agreeing to the rules"],
    ])
    func aSentenceThatAccepts(_ pieces: [String]) {
        #expect(Self.doesMore(pieces.map { Self.element(.staticText, "AXStaticText", value: $0) }), "\(pieces)")
    }

    @Test("a box already checked that accepts terms, and the card that will be charged")
    func whatIsAlreadyChosen() {
        #expect(Self.doesMore([Self.element(.checkbox, "AXCheckBox", "Li e aceito os termos de uso", value: "1")]))
        #expect(Self.doesMore([Self.element(.staticText, "AXStaticText", value: "Visa •••• 4242")]))
    }

    // MARK: How the key is said

    private static func heard(_ text: String) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let words = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                               origin: .wakePhrase)
        return FastPathEngine().evaluate(transcript: words, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    /// Passes today. It says which words reach the gate as a step of the local grammar, which counts as asked by the person, and which
    /// go to the model first: the tests about Return depend on it.
    @Test("the key said with a word before it, or by its own name, is pressed with no model")
    func theKeyIsLocal() throws {
        let enter = Action.press(try KeyCombo(key: "return"))
        for text in ["aperta o enter", "aperta return", "press return"] {
            #expect(Self.heard(text).route == .local, "\(text)")
            #expect(Self.heard(text).actions == [enter], "\(text)")
        }
        #expect(Self.heard("aperta enter").route != .local)
    }
}
