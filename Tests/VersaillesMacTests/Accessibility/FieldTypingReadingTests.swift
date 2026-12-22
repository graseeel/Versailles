import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac
@testable import VersaillesRuntime

/// What the light reading of the controls has to bring for a request to type into a named field, against a browser that is not
/// there: the fields with what tells one from another, and the signs of a page that sells.
@Suite(.serialized)
struct FieldTypingReadingTests {
    /// A page as long as an ordinary one: 60 rows on screen of 210, two fields and a bar over it.
    private func page(_ browser: FakePageBrowser, title: String = "Receitas", _ fields: [FakePageBrowser.Node]) {
        let rows = (0..<210).map { index in
            browser.node("AXGroup", visible: index < 60, [
                browser.node("AXStaticText", "text \(index)", visible: index < 60),
                browser.node("AXButton", "button \(index)", actions: ["AXPress"], visible: index < 60),
            ])
        }
        let bar = browser.node("AXTextField", "Search field", frame: Rect(x: 200, y: 10, width: 600, height: 30))
        browser.open([browser.node("AXToolbar", [bar]),
                      browser.node("AXWebArea", title, frame: Rect(x: 0, y: 60, width: 1200, height: 740), fields + rows)])
        browser.window.attributes["AXTitle"] = title as CFString
    }

    private func field(_ browser: FakePageBrowser, _ label: String?, subrole: String? = nil, placeholder: String? = nil, y: Double = 120) -> FakePageBrowser.Node {
        let field = browser.node("AXTextField", nil, subrole: subrole, frame: Rect(x: 100, y: y, width: 300, height: 28))
        field.attributes["AXDescription"] = label.map { $0 as CFString }
        field.attributes["AXPlaceholderValue"] = placeholder.map { $0 as CFString }
        return field
    }

    private static var controls: AccessibilityQuery {
        var query = FakePageBrowser.observation
        query.controlsOnly = true
        return query
    }

    private func transcript(_ text: String) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "keyboard")
    }

    private func settles(_ text: String, _ snapshot: AccessibilitySnapshot) -> Bool {
        TurnRouterEngine().settles(transcript(text), on: snapshot, context: RoutingContext(sessionOpen: true))
    }

    @Test func theControlsAreEnoughToFindTheField() async throws {
        let browser = FakePageBrowser(), whole = FakePageBrowser()
        for each in [browser, whole] {
            page(each, [field(each, "Pesquisar", subrole: "AXSearchField"), field(each, nil, placeholder: "Nome", y: 200),
                        field(each, "Apelido", subrole: "AXSecureTextField", y: 240)])
        }
        let read = try await browser.reader().snapshot(Self.controls)
        #expect(settles("digita bolo no campo de busca", read), "the address bar, a search field too, does not count")
        #expect(settles("escreve Ana no campo Nome", read))
        #expect(!settles("escreve Ana no campo Apelido", read), "a password by its role, whatever its label")
        #expect(!settles("escreve Ana no campo Cidade", read))
        _ = try await whole.reader().snapshot(FakePageBrowser.observation)
        let clock = ContinuousClock()
        let decision = clock.measure { for _ in 0..<20 { _ = settles("digita bolo no campo de busca", read) } } / 20
        print("FIELD-READING controls=\(browser.requests) tree=\(whole.requests) nodes=\(read.elements.count) decision=\(decision)")
        #expect(browser.requests * 2 < whole.requests)
    }

    @Test("the signs of a page that sells are in the controls too", arguments: [
        ("Finalizar compra - pagamento", nil), ("Loja", "Número do cartão"),
    ])
    func flows(_ title: String, card: String?) async throws {
        let browser = FakePageBrowser()
        page(browser, title: title, [field(browser, "Nome"), field(browser, card ?? "Cidade", y: 200)])
        let read = try await browser.reader().snapshot(Self.controls)
        let name = try #require(read.elements.first { $0.label == "Nome" })
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in nil }, readDeclaration: { _ in nil })
        let found = await enrichment.enrichment(
            for: ActionStep(id: UUID(), action: .typeText(text: "Ana", into: .element(name.id)), origin: .fastPath), snapshot: read)
        #expect(found.sensitiveFlows.contains(.checkout))
        #expect(found.isWebPage)
    }
}
