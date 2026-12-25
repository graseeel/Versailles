import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The address of a link that says it publishes: asked of that link alone, when it is pressed, and believed by the gate only
/// when it is another page.
@Suite("The address of a link that says it publishes", .serialized)
struct LinkAddressTests {
    private static let home = "https://site.example/home"

    /// A page with a "Post" on the side, another link, and a box to write in with its button.
    private struct Page {
        let browser: FakePageBrowser
        let post: FakePageBrowser.Node

        init(address: String? = "https://site.example/compose/post") {
            let browser = FakePageBrowser()
            func node(_ role: String, _ title: String, _ y: Double) -> FakePageBrowser.Node {
                browser.node(role, title, frame: Rect(x: 20, y: y, width: 200, height: 40), actions: ["AXPress"])
            }
            post = node("AXLink", "Post", 300)
            let news = node("AXLink", "Notícias", 200)
            let button = node("AXButton", "Post", 400)
            let box = browser.node("AXTextArea", "Escreva um comentário", frame: Rect(x: 230, y: 400, width: 500, height: 40))
            post.attributes["AXURL"] = address.flatMap { URL(string: $0) }.map { $0 as CFURL }
            news.attributes["AXURL"] = URL(string: "https://site.example/news")! as CFURL
            browser.open([browser.node("AXWebArea", "Início", frame: Rect(x: 0, y: 60, width: 1200, height: 740), [news, post, box, button])])
            self.browser = browser
        }

        func read() async throws -> (reader: AXAccessibilityReader, screen: AccessibilitySnapshot) {
            let reader = browser.reader()
            return (reader, try await reader.snapshot(FakePageBrowser.observation))
        }
    }

    private static func element(_ role: ElementRole, _ name: String, in screen: AccessibilitySnapshot) throws -> ScreenElement {
        try #require(screen.elements.first { $0.role == role && $0.title == name })
    }

    // MARK: The reader

    @Test func theAddressIsReadNowFromTheLinkItself() async throws {
        let page = Page(), (reader, screen) = try await page.read()
        let link = try Self.element(.link, "Post", in: screen)
        #expect(await reader.address(of: link)?.absoluteString == "https://site.example/compose/post")
        // The page changed it after the reading.
        page.post.attributes["AXURL"] = URL(string: Self.home + "#")! as CFURL
        #expect(await reader.address(of: link)?.absoluteString == Self.home + "#")
        page.post.attributes["AXURL"] = nil
        #expect(await reader.address(of: link) == nil)
        #expect(await reader.address(of: try Self.element(.button, "Post", in: screen)) == nil)
    }

    @Test func aLinkThatIsNoLongerTheOneApprovedSaysNothing() async throws {
        for change in ["gone", "silent", "renamed", "unknown"] {
            let page = Page(), (reader, screen) = try await page.read()
            var link = try Self.element(.link, "Post", in: screen)
            switch change {
            case "gone": page.post.isGone = true
            case "silent": page.post.isSilent = true
            case "renamed": page.post.attributes["AXTitle"] = "Comprar" as CFString
            default: link.id = ElementID(rawValue: "never")
            }
            #expect(await reader.address(of: link) == nil, "\(change)")
        }
    }

    // MARK: What asks for it

    private actor Asked {
        var names: [String] = []
        func add(_ name: String?) { names.append(name ?? "-") }
    }

    @Test("only the link pressed, only when its name publishes, only on a page")
    func onlyTheTargetIsAsked() async throws {
        let (_, screen) = try await Page().read()
        let post = try Self.element(.link, "Post", in: screen).id
        func asked(_ action: Action, on screen: AccessibilitySnapshot) async -> [String] {
            let asked = Asked()
            let enrichment = SessionGateEnrichment(
                readClipboard: { nil }, readPage: { _ in WebPageFacts(url: URL(string: Self.home)) }, readDeclaration: { _ in nil },
                readAddress: { await asked.add($0.title); return URL(string: "https://site.example/compose/post") })
            let facts = await enrichment.enrichment(for: ActionStep(id: UUID(), action: action, origin: .fastPath), snapshot: screen)
            let names = await asked.names
            #expect((facts.linkAddress != nil) == !names.isEmpty)
            return names
        }
        #expect(await asked(.click(target: .element(post), button: .left, count: 1), on: screen) == ["Post"])
        #expect(await asked(.performElementAction(post, name: "AXPress"), on: screen) == ["Post"])
        #expect(await asked(.performElementAction(post, name: "AXShowMenu"), on: screen).isEmpty)
        #expect(await asked(.press(try KeyCombo(key: "return")), on: screen).isEmpty)
        // A text sent to the link clicks it first; in a box it only puts the cursor.
        #expect(await asked(.typeText(text: "oi", into: .element(post)), on: screen) == ["Post"])
        #expect(await asked(.typeText(text: "oi", into: .element(try Self.element(.textArea, "Escreva um comentário", in: screen).id)), on: screen).isEmpty)
        #expect(await asked(.performElementAction(try Self.element(.link, "Notícias", in: screen).id, name: "AXPress"), on: screen).isEmpty)
        #expect(await asked(.performElementAction(try Self.element(.button, "Post", in: screen).id, name: "AXPress"), on: screen).isEmpty)
        // Return follows the link in focus, and the space bar only scrolls.
        var focused = screen
        focused.focusedElement = post
        #expect(await asked(.press(try KeyCombo(key: "return")), on: focused) == ["Post"])
        #expect(await asked(.press(try KeyCombo(key: "space")), on: focused).isEmpty)
        focused.focusedElement = try Self.element(.link, "Notícias", in: screen).id
        #expect(await asked(.press(try KeyCombo(key: "return")), on: focused).isEmpty)
        // Not a page: an application with a link in it.
        var native = screen
        native.app = AppRef(bundleID: "com.example.app", name: "App", pid: 900_000)
        native.elements.removeAll { $0.rawRole == "AXWebArea" }
        #expect(await asked(.performElementAction(post, name: "AXPress"), on: native).isEmpty)
    }

    @Test @MainActor func theAppAsksItsOwnReader() async throws {
        let (reader, screen) = try await Page().read()
        let assembly = SessionAssembly(
            screen: FakeScreenSource(), accessibility: reader, input: FakeInputDriver(), applications: FakeApplicationController(),
            microphone: FakeAudioInput(), speakers: FakeAudioOutput(), overlay: FakeOverlay(),
            confirmationPreferences: InMemoryConfirmationPreferencesStore(), mediaPlayback: FakeMediaPlayback(playing: false))
        let step = ActionStep(id: UUID(), action: .performElementAction(try Self.element(.link, "Post", in: screen).id, name: "AXPress"), origin: .fastPath)
        #expect(await assembly.gateEnrichment.enrichment(for: step, snapshot: screen).linkAddress?.absoluteString == "https://site.example/compose/post")
    }

    // MARK: From the page to the gate

    private static func runs(_ role: ElementRole, address: String?, speaker: RequestSpeaker = .anyone, byReturn: Bool = false) async throws -> Bool {
        let page = try await Page(address: address).read(), reader = page.reader
        var screen = page.screen
        let target = try element(role, "Post", in: screen).id
        if byReturn { screen.focusedElement = target }
        let step = ActionStep(id: UUID(), action: byReturn ? .press(try KeyCombo(key: "return")) : .performElementAction(target, name: "AXPress"), origin: .fastPath)
        let facts = await SessionGateEnrichment(
            readClipboard: { nil }, readPage: { _ in WebPageFacts(url: URL(string: home)) }, readDeclaration: { _ in nil },
            readAddress: { await reader.address(of: $0) }).enrichment(for: step, snapshot: screen)
        var context = StepGateContext(
            snapshot: screen, focusedApp: screen.app, url: facts.url, sensitiveFlows: facts.sensitiveFlows, userRequestText: byReturn ? "Aperta o enter" : "Clique em post",
            turnID: UUID(), speaker: speaker, isWebPage: facts.isWebPage)
        context.linkAddress = facts.linkAddress
        return await GateScreen.gate().evaluate(step: step, context: context) == .allow
    }

    @Test func theLinkOfTheSideBarOpensWithNoQuestion() async throws {
        #expect(try await Self.runs(.link, address: "https://site.example/compose/post"))
        for address in [nil, Self.home, Self.home + "#", "javascript:void(0)"] {
            #expect(try await !Self.runs(.link, address: address), "\(address ?? "-")")
        }
        #expect(try await !Self.runs(.link, address: "https://site.example/compose/post", speaker: .loudspeaker))
        #expect(try await !Self.runs(.button, address: "https://site.example/compose/post"))
    }

    @Test func returnOnTheLinkInFocusIsTheClickOnIt() async throws {
        #expect(try await Self.runs(.link, address: "https://site.example/compose/post", byReturn: true))
        for address in [nil, Self.home + "#", "https://site.example/posts/12/publish"] {
            #expect(try await !Self.runs(.link, address: address, byReturn: true), "\(address ?? "-")")
        }
        #expect(try await !Self.runs(.link, address: "https://site.example/compose/post", speaker: .loudspeaker, byReturn: true))
        #expect(try await !Self.runs(.button, address: "https://site.example/compose/post", byReturn: true))
    }
}
