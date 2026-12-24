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
