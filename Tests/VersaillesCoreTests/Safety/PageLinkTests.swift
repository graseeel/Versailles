import Foundation
import Testing
@testable import VersaillesCore

/// A link is told from a control that sends by its own address.
@Suite("A link that only goes to another page")
struct PageLinkTests {
    private static let page = "https://site.example/home?tab=1"

    @Test(arguments: [
        "https://site.example/compose/post", "http://site.example/new", "https://other.example/", "https://other.example/home", "https://site.example/",
    ])
    func anotherPage(_ address: String) {
        #expect(PageLink.opensAnotherPage(URL(string: address), from: URL(string: Self.page)))
    }

    @Test(arguments: [
        // The same page, a place in it, or the page again with other words after the "?".
        "https://site.example/home", "https://SITE.example/home/", "http://www.site.example/home", "https://site.example/home#", "https://site.example/home#top",
        "https://site.example/home?send=1", "https://site.example/home?", "https://site.example/new#", "https://site.example/#/new",
        // No page at all.
        "javascript:send()", "javascript:void(0)", "mailto:ana@example.com", "tel:123", "data:text/html,oi", "file:///tmp/a.html", "about:blank", "/new", "", "https:",
        "ftp://site.example/new", "chat://site.example/new",
        // Something else rides on it.
        "https://ana:segredo@other.example/", "https://site.example/app.dmg", "https://site.example/all.zip",
    ])
    func notAnotherPage(_ address: String) {
        #expect(!PageLink.opensAnotherPage(URL(string: address), from: URL(string: Self.page)), "\(address)")
    }

    @Test("an address that is an order, or that carries the proof a site asks for", arguments: [
        "https://site.example/posts/publish/12", "https://site.example/posts/12/publish.json", "https://site.example/posts/12:publish", "https://site.example/posts/12/repost",
        "https://site.example/posts/12/excluir", "https://site.example/orders/12/confirm", "https://site.example/publish?draft=12", "https://site.example/posts/12?do=send",
        "https://site.example/posts/12?send=1", "https://site.example/posts/12?csrf_token=a1", "https://site.example/posts/12?_wpnonce=a1", "https://site.example/posts/12?_action=x",
        "https://site.example/confirm",
    ])
    func anAddressThatActs(_ address: String) {
        #expect(!PageLink.opensAnotherPage(URL(string: address), from: URL(string: Self.page)), "\(address)")
    }

    @Test("an address that only has those words in it", arguments: [
        "https://site.example/publish", "https://site.example/enviar/", "https://site.example/posts/12", "https://site.example/posts/12/reply", "https://site.example/posts/12/comments",
        "https://site.example/help/how-to-publish", "https://site.example/submit?title=oi", "https://site.example/new?text=oi", "https://site.example/publishers/12",
    ])
    func anAddressToWriteAt(_ address: String) {
        #expect(PageLink.opensAnotherPage(URL(string: address), from: URL(string: Self.page)), "\(address)")
    }

    @Test func inDoubtItIsNotAnotherPage() {
        let link = URL(string: "https://site.example/new")
        #expect(!PageLink.opensAnotherPage(nil, from: URL(string: Self.page)))
        #expect(!PageLink.opensAnotherPage(link, from: nil))
        // Read from the address bar, which may show the site alone.
        #expect(!PageLink.opensAnotherPage(link, from: URL(string: "https://site.example")))
        #expect(!PageLink.opensAnotherPage(link, from: URL(string: "file:///tmp/page.html")))
    }

    @Test func onlyALinkThatSaysItSendsIsAskedForItsAddress() {
        func element(_ role: ElementRole, _ label: String) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: "e"), role: role, rawRole: "AX", label: label)
        }
        for label in ["Post", "Postar", "Enviar", "Send", "Publicar", "Reply"] {
            #expect(PageLink.saysItSends(element(.link, label)), "\(label)")
            #expect(!PageLink.saysItSends(element(.button, label)), "\(label)")
        }
        for label in ["Notícias", "Comprar agora", "Início", ""] { #expect(!PageLink.saysItSends(element(.link, label)), "\(label)") }
        #expect(!PageLink.saysItSends(nil))
    }
}
