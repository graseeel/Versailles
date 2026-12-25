import ApplicationServices
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// What stands around one button, read again and whole when the reading of the screen was cut short.
@Suite("What is around a button", .serialized)
struct AccessibilityNeighborhoodTests {
    /// A long page with a box to write in: the button is at 700, 430, and the window is 800 high.
    private final class Page: @unchecked Sendable {
        let browser = FakePageBrowser()
        let button: FakePageBrowser.Node, box: FakePageBrowser.Node

        /// `make` adds what else is in the form, and what is beside it in the page.
        init(form: Rect = Rect(x: 200, y: 400, width: 600, height: 200), subrole: String? = nil, wrappers: Int = 0,
             make: (FakePageBrowser) -> (inside: [FakePageBrowser.Node], beside: [FakePageBrowser.Node]) = { _ in ([], []) }) {
            let draft = browser.node("AXStaticText", "rascunho", frame: Rect(x: 220, y: 420, width: 100, height: 20))
            button = browser.node("AXButton", "Postar", frame: Rect(x: 700, y: 430, width: 80, height: 30), actions: ["AXPress"])
            box = browser.node("AXTextArea", "Texto do post", frame: Rect(x: 220, y: 420, width: 460, height: 60), [draft])
            let made = make(browser)
            var group = browser.node("AXGroup", nil, subrole: subrole, frame: form, [box, button] + made.inside)
            for _ in 0..<wrappers { group = browser.node("AXGroup", nil, frame: form, [group]) }
            browser.open([browser.node("AXWebArea", "Página", frame: Rect(x: 0, y: 60, width: 1200, height: 740), [group] + made.beside)])
        }

        func read() async throws -> (reader: AXAccessibilityReader, screen: AccessibilitySnapshot, button: ScreenElement) {
            let reader = browser.reader(), screen = try await reader.snapshot(FakePageBrowser.observation)
            return (reader, screen, try #require(screen.elements.first { $0.role == .button && $0.title == "Postar" }))
        }

        func around() async throws -> AccessibilitySnapshot? {
            let (reader, _, target) = try await read()
            return await reader.surroundings(of: target)
        }
    }

    private static func names(_ piece: AccessibilitySnapshot?) -> [String]? { piece?.elements.map { $0.title ?? $0.rawRole } }

    private static func text(_ browser: FakePageBrowser, _ words: String, y: Double) -> FakePageBrowser.Node {
        browser.node("AXStaticText", words, frame: Rect(x: 220, y: y, width: 400, height: 20))
    }

    @Test func theFormInTheOrderOfTheTree() async throws {
        let page = Page { browser in
            let news = browser.node("AXGroup", "Notícias", frame: Rect(x: 200, y: 700, width: 600, height: 80), [Self.text(browser, "Longe", y: 720)])
            return ([Self.text(browser, "Todos podem ver", y: 500)], [news])
        }
        let (reader, screen, button) = try await page.read(), piece = try #require(await reader.surroundings(of: button))
        // The text being written is not read, nor what is in a group far from the button.
        #expect(Self.names(piece) == ["Window", "Página", "AXGroup", "Texto do post", "Postar", "Todos podem ver", "Notícias"])
        #expect(!piece.truncated && piece.app == screen.app)
        #expect(piece.elements.map(\.depth) == [0, 1, 2, 3, 3, 3, 2])
        var places: [ElementID: Int] = [:]
        for (index, element) in piece.elements.enumerated() {
            #expect(places.updateValue(index, forKey: element.id) == nil, "each id once")
            #expect(element.parent.flatMap { places[$0] }.map { piece.elements[$0].depth } == (element.depth == 0 ? nil : element.depth - 1))
        }
        let itself = try #require(piece.elements.first { $0.id == button.id })
        #expect(itself.role == .button && itself.title == "Postar")
    }

    @Test func aFormShorterThanTheWindowIsReadToItsEnd() async throws {
        func isRead(_ height: Double) async throws -> Bool {
            let page = Page(form: Rect(x: 200, y: 400, width: 600, height: height)) { browser in
                ([browser.node("AXGroup", nil, frame: Rect(x: 200, y: 700, width: 600, height: 60), [Self.text(browser, "Ao postar, você aceita o regulamento", y: 710)])], [])
            }
            return try #require(Self.names(try await page.around())).contains("Ao postar, você aceita o regulamento")
        }
        #expect(try await isRead(390))
        // Taller than the window, it is the page by another name, and only what is beside the button matters.
        #expect(try await !isRead(3_000))
    }

    @Test func whatIsBesideTheButtonIsReadFourGroupsUp() async throws {
        for (wrappers, isRead) in [(0, true), (2, true), (3, false)] {
            let page = Page(wrappers: wrappers) { browser in ([], [browser.node("AXGroup", nil, frame: Rect(x: 200, y: 610, width: 600, height: 40), [Self.text(browser, "Ao lado", y: 615)])]) }
            #expect(try #require(Self.names(try await page.around())).contains("Ao lado") == isRead, "\(wrappers)")
        }
    }

    @Test func aDialogIsReadWhole() async throws {
        for subrole in ["AXApplicationDialog", nil] {
            let page = Page(form: Rect(x: 200, y: 400, width: 600, height: 3_000), subrole: subrole, wrappers: 0) { browser in
                let far = Rect(x: 200, y: 700, width: 600, height: 60)
                return ([
                    browser.node("AXGroup", nil, frame: far, [Self.text(browser, "Será cobrado R$ 50,00", y: 710)]), browser.node("AXRow", nil, frame: far, [Self.text(browser, "Mensagem de Ana", y: 710)]),
                    browser.node("AXGroup", nil, subrole: "AXDocumentArticle", frame: far, [Self.text(browser, "Post de Ana", y: 710)]),
                ], [])
            }
            let names = try #require(Self.names(try await page.around()))
            #expect(names.contains("Será cobrado R$ 50,00") == (subrole != nil))
            #expect(!names.contains("Mensagem de Ana") && !names.contains("Post de Ana"), "far from the button, a row or a post says nothing of it")
        }
    }

    @Test func aDialogIsReadToItsEdge() async throws {
        let page = Page(wrappers: 5) { browser in ([], [Self.text(browser, "Fora do diálogo", y: 640)]) }
        // The form is deep in it, and what it charges is said right at its end.
        var dialog = try #require(page.box.parent)
        while let outer = dialog.parent, outer.role == "AXGroup" { dialog = outer }
        dialog.attributes["AXSubrole"] = "AXApplicationDialog" as CFString
        let price = Self.text(page.browser, "Será cobrado R$ 50,00", y: 610)
        price.parent = dialog
        dialog.children.append(price)
        let names = try #require(Self.names(try await page.around()))
        #expect(names.contains("Será cobrado R$ 50,00"))
        #expect(!names.contains("Fora do diálogo"))
    }

    /// With nothing in it, a page inside the page counts as not read: so it is read to the end before that is said of it.
    @Test func aPageInsideThePageIsReadToItsEnd() async throws {
        let page = Page { browser in
            let far = browser.node("AXGroup", nil, frame: Rect(x: 200, y: 760, width: 600, height: 40), [Self.text(browser, "Pré-visualização", y: 770)])
            return ([], [browser.node("AXWebArea", "Outro site", frame: Rect(x: 200, y: 610, width: 600, height: 190), [far])])
        }
        #expect(try #require(Self.names(try await page.around())).contains("Pré-visualização"))
    }

    @Test func whatIsOutOfSightIsLeftOutAndWhatItHoldsIsNot() async throws {
        let page = Page { browser in
            let holder = browser.node("AXGroup", "Sem tamanho", frame: Rect(x: 200, y: 500, width: 600, height: 0), [Self.text(browser, "À vista", y: 500)])
            return ([holder, browser.node("AXStaticText", "Escondido", frame: Rect(x: 200, y: 500, width: 0, height: 0))], [])
        }
        let piece = try #require(try await page.around()), shown = try #require(piece.elements.first { $0.title == "À vista" })
        #expect(!piece.elements.contains { ["Sem tamanho", "Escondido"].contains($0.title) })
        #expect(piece.elements.first { $0.id == shown.parent }?.rawRole == "AXGroup", "it stays inside the form")
    }

    @Test func aPasswordIsNotKept() async throws {
        let page = Page { browser in
            let secret = browser.node("AXTextField", "Senha", subrole: "AXSecureTextField", frame: Rect(x: 220, y: 500, width: 200, height: 20))
            secret.attributes["AXValue"] = "abc" as CFString
            let open = browser.node("AXTextField", "Assunto", frame: Rect(x: 220, y: 530, width: 200, height: 20))
            open.attributes["AXValue"] = "Convite" as CFString
            return ([secret, open], [])
        }
        let piece = try #require(try await page.around())
        #expect(piece.elements.first { $0.title == "Senha" }.map { $0.value == nil } == true)
        #expect(piece.elements.first { $0.title == "Assunto" }?.value == "Convite")
    }

    // MARK: Whole or none

    @Test func whatDidNotAnswerInTimeIsNoReading() async throws {
        for change in ["gone", "renamed", "silent beside", "slow", "nothing"] {
            var beside: FakePageBrowser.Node?
            let page = Page { browser in
                beside = Self.text(browser, "Todos podem ver", y: 500)
                return ([beside!], [])
            }
            let (reader, _, button) = try await page.read()
            switch change {
            case "gone": page.button.isGone = true
            case "renamed": page.button.attributes["AXTitle"] = "Comprar" as CFString
            case "silent beside": beside?.isSilent = true
            case "slow": page.browser.microsecondsPerRequest = 20_000
            default: break
            }
            #expect((await reader.surroundings(of: button) == nil) == (change != "nothing"), "\(change)")
        }
        #expect(await FakePageBrowser().reader().surroundings(of: ScreenElement(id: ElementID(rawValue: "never"), role: .button, rawRole: "AXButton", app: FakePageBrowser.app)) == nil)
    }

    @Test func aFormWithTooMuchInItIsNoReading() async throws {
        for (count, isRead) in [(300, true), (700, false)] {
            let page = Page { browser in ((0..<count).map { Self.text(browser, "Linha \($0)", y: 500) }, []) }
            page.browser.microsecondsPerRequest = 1
            let (reader, _, button) = try await page.read()
            #expect((await reader.surroundings(of: button) != nil) == isRead, "\(count)")
        }
    }

    /// A page takes things away all the time: what left while it was being read is not missing.
    @Test func whatLeftMeanwhileIsNotMissing() async throws {
        var leaving: FakePageBrowser.Node?
        let page = Page { browser in
            leaving = Self.text(browser, "Some", y: 500)
            return ([leaving!], [])
        }
        let (reader, _, button) = try await page.read()
        // Asked for the children of the form, the browser still names it; asked about it, the browser says it is gone.
        let form = page.box.parent!
        page.browser.afterListing = { if $0 === form { leaving?.isGone = true } }
        #expect(Self.names(await reader.surroundings(of: button)) == ["Window", "Página", "AXGroup", "Texto do post", "Postar"])
    }

    // MARK: From the page to the gate

    @MainActor private static func posts(on page: Page, missing: Set<String> = [], wired: Bool = true) async throws -> Bool {
        let (reader, whole, button) = try await page.read()
        var screen = whole
        screen.truncated = true
        screen.elements.removeAll { $0.title.map(missing.contains) == true }
        let context = StepGateContext(
            snapshot: screen, focusedApp: screen.app, url: URL(string: "https://site.example/home"), userRequestText: "clica em postar", turnID: UUID(), speaker: .anyone, isWebPage: true)
        let preferences = ConfirmationPreferences(asksBefore: ConfirmationPreferences.default.asksBefore, asksWithoutShortcut: false)
        let gate = SessionAssembly(
            screen: FakeScreenSource(), accessibility: wired ? reader : FakePageBrowser().reader(), input: FakeInputDriver(), applications: FakeApplicationController(),
            microphone: FakeAudioInput(), speakers: FakeAudioOutput(), overlay: FakeOverlay(), confirmationPreferences: InMemoryConfirmationPreferencesStore(preferences),
            mediaPlayback: FakeMediaPlayback(playing: false)).makeGate()
        return await gate.evaluate(step: ActionStep(id: UUID(), action: .performElementAction(button.id, name: "AXPress"), origin: .fastPath), context: context) == .allow
    }

    @Test("a cut reading is made whole beside the button, by the app's own reader")
    @MainActor func aCutReading() async throws {
        let feed: (FakePageBrowser) -> [FakePageBrowser.Node] = { browser in
            (0..<40).map { index in
                let place = Rect(x: 200, y: 620 + 120 * Double(index), width: 600, height: 110)
                return browser.node("AXGroup", "Post \(index)", subrole: "AXDocumentArticle", frame: place, [browser.node("AXStaticText", "Palavras", frame: place)])
            }
        }
        #expect(try await Self.posts(on: Page { ([], feed($0)) }))
        #expect(try await !Self.posts(on: Page { ([], feed($0)) }, wired: false), "nobody could read it")
        let terms = "Ao postar, você aceita o regulamento"
        #expect(try await !Self.posts(on: Page { ([Self.text($0, terms, y: 500)], feed($0)) }, missing: [terms]))
        #expect(try await !Self.posts(on: Page { ([$0.node("AXWebArea", "Pagamento", frame: Rect(x: 220, y: 500, width: 400, height: 60))], feed($0)) }, missing: ["Pagamento"]))
        // The same silent frame among the posts is somebody's advertisement.
        #expect(try await Self.posts(on: Page { browser in ([], feed(browser) + [browser.node("AXWebArea", "Anúncio", frame: Rect(x: 820, y: 400, width: 300, height: 250))]) }, missing: ["Anúncio"]))
    }
}
