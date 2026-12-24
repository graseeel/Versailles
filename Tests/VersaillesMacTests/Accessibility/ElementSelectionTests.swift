import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// What the reading of the screen does not say is asked of the application, of one element and only when a step needs it.
@Suite("What is selected and what is written around are asked of the application itself", .serialized)
struct ElementSelectionTests {
    private typealias Node = FakePageBrowser.Node

    private static func read(_ browser: FakePageBrowser, _ nodes: [Node]) async throws -> (reader: AXAccessibilityReader, screen: AccessibilitySnapshot) {
        browser.open(nodes)
        let reader = browser.reader()
        return (reader, try await reader.snapshot(FakePageBrowser.observation))
    }

    private static func element(_ rawRole: String, in screen: AccessibilitySnapshot) throws -> ScreenElement {
        try #require(screen.elements.first { $0.rawRole == rawRole }, "\(rawRole)")
    }

    // MARK: In a text

    private static func note(_ browser: FakePageBrowser, _ role: String = "AXTextArea", selected: String?, subrole: String? = nil) -> Node {
        let note = browser.node(role, "Editor de nota", subrole: subrole, frame: Rect(x: 0, y: 100, width: 600, height: 400))
        note.attributes["AXValue"] = "Era uma vez um rei" as CFString
        note.attributes["AXSelectedText"] = selected.map { $0 as CFString }
        return note
    }

    @Test("the text selected, now")
    func text() async throws {
        for role in ["AXTextArea", "AXTextField", "AXComboBox"] {
            let browser = FakePageBrowser(), note = Self.note(browser, role, selected: "Era uma vez"), (reader, screen) = try await Self.read(browser, [note])
            let field = try Self.element(role, in: screen)
            #expect(await reader.selection(in: field) == .text("Era uma vez"), "\(role)")
            note.attributes["AXSelectedText"] = "" as CFString
            #expect(await reader.selection(in: field) == .text(""), "the cursor alone")
            note.attributes["AXSelectedText"] = nil
            #expect(await reader.selection(in: field) == nil, "it does not say")
        }
        let browser = FakePageBrowser(), (reader, screen) = try await Self.read(browser, [Self.note(browser, selected: String(repeating: "a", count: 9_000))])
        #expect(await reader.selection(in: try Self.element("AXTextArea", in: screen)) == .text(String(repeating: "a", count: 1_000)))
    }

    @Test("never of a password, nor of a field that is not the one approved")
    func secret() async throws {
        for (subrole, selected) in [("AXSecureTextField", "inventada"), (nil, "••••••")] as [(String?, String)] {
            let browser = FakePageBrowser(), (reader, screen) = try await Self.read(browser, [Self.note(browser, "AXTextField", selected: selected, subrole: subrole)])
            if let field = screen.elements.first(where: { $0.rawRole == "AXTextField" }) { #expect(await reader.selection(in: field) == nil, "\(selected)") }
        }
        for change in ["gone", "silent", "renamed", "unknown", "button"] {
            let browser = FakePageBrowser(), note = Self.note(browser, selected: "Era"), button = browser.node("AXButton", "Era", actions: ["AXPress"])
            let (reader, screen) = try await Self.read(browser, [note, button])
            var asked = try Self.element(change == "button" ? "AXButton" : "AXTextArea", in: screen)
            switch change {
            case "gone": note.isGone = true
            case "silent": note.isSilent = true
            case "renamed": note.attributes["AXTitle"] = "Outro campo" as CFString
            case "unknown": asked.id = ElementID(rawValue: "never")
            default: break
            }
            #expect(await reader.selection(in: asked) == nil, "\(change)")
        }
    }

    // MARK: In a list

    /// Rows as the list of the Finder has them: the name in a field, and the date in a text.
    private static func files(_ browser: FakePageBrowser, _ role: String = "AXOutline") -> (list: Node, rows: [Node]) {
        let rows = ["contrato.pdf", "convite.png", "lista.txt"].enumerated().map { index, name in
            let y = 100 + Double(index) * 20
            let field = browser.node("AXTextField", frame: Rect(x: 20, y: y, width: 200, height: 20)), day = browser.node("AXStaticText", frame: Rect(x: 300, y: y, width: 90, height: 20))
            field.attributes["AXValue"] = name as CFString
            day.attributes["AXValue"] = "Hoje 10:32" as CFString
            return browser.node("AXRow", frame: Rect(x: 0, y: y, width: 600, height: 20), [
                browser.node("AXCell", frame: Rect(x: 0, y: y, width: 290, height: 20), [field]), browser.node("AXCell", frame: Rect(x: 300, y: y, width: 290, height: 20), [day]),
            ])
        }
        return (browser.node(role, "visualização como lista", frame: Rect(x: 0, y: 100, width: 600, height: 60), rows), rows)
    }

    @Test("how many items, and how the first is called")
    func items() async throws {
        let browser = FakePageBrowser(), (list, rows) = Self.files(browser), far = browser.node("AXRow", frame: Rect(x: 0, y: 9_000, width: 600, height: 20))
        let (reader, screen) = try await Self.read(browser, [list]), asked = try Self.element("AXOutline", in: screen)
        #expect(await reader.selection(in: asked) == nil, "it does not say")
        list.attributes["AXSelectedRows"] = [rows[1], rows[2], far].map(\.handle) as CFArray
        #expect(await reader.selection(in: asked) == .items(3, first: "convite.png"), "one is out of sight")
        list.attributes["AXSelectedRows"] = [] as CFArray
        #expect(await reader.selection(in: asked) == .items(0, first: nil))
        // A part of the first one does not answer: it has no name to give, and still counts.
        list.attributes["AXSelectedRows"] = [rows[1].handle] as CFArray
        rows[1].children[0].children[0].isSilent = true
        #expect(await reader.selection(in: asked) == .items(1, first: nil))
    }

    @Test("a list of pictures says it of what it holds")
    func pictures() async throws {
        let browser = FakePageBrowser(), (list, rows) = Self.files(browser, "AXList")
        list.attributes["AXSelectedChildren"] = [rows[0].handle, rows[1].handle] as CFArray
        let (reader, screen) = try await Self.read(browser, [list])
        #expect(await reader.selection(in: try Self.element("AXList", in: screen)) == .items(2, first: "contrato.pdf"))
    }

    // MARK: The fields around

    private static func box(_ browser: FakePageBrowser, _ value: String?, y: Double, visible: Bool = true) -> Node {
        let box = browser.node("AXTextArea", "Resposta", frame: Rect(x: 0, y: y, width: 400, height: 60), visible: visible)
        box.attributes["AXValue"] = value.map { $0 as CFString }
        return box
    }

    /// A page with a button in sight, a box far below it, and a page inside the page with another, held by a group as browsers do.
    private struct Page {
        let browser = FakePageBrowser(), far: Node, inner: Node, frame: Node

        init() {
            far = ElementSelectionTests.box(browser, "Que lindo", y: 4_000, visible: false)
            inner = ElementSelectionTests.box(browser, "", y: 500)
            frame = browser.node("AXWebArea", "Editor", frame: Rect(x: 0, y: 480, width: 500, height: 100), [inner])
        }

        func read() async throws -> (reader: AXAccessibilityReader, button: ScreenElement) {
            let button = browser.node("AXButton", "Responder", frame: Rect(x: 0, y: 200, width: 90, height: 30), actions: ["AXPress"])
            let bar = browser.node("AXTextField", "Endereço", frame: Rect(x: 200, y: 10, width: 400, height: 30))
            bar.attributes["AXValue"] = "site.example" as CFString
            let (reader, screen) = try await ElementSelectionTests.read(browser, [
                bar, browser.node("AXWebArea", "Página", frame: Rect(x: 0, y: 60, width: 1_200, height: 740), [
                    button, far, browser.node("AXGroup", frame: Rect(x: 0, y: 480, width: 500, height: 100), [frame]),
                ]),
            ])
            return (reader, try #require(screen.elements.first { $0.title == "Responder" }))
        }
    }

    @Test("every field of the page, in sight or not, and none of the browser's own")
    func fields() async throws {
        for entersFrames in [true, false] {
            let page = Page()
            page.browser.entersFrames = entersFrames
            let (reader, button) = try await page.read()
            let found = try #require(await reader.textFields(around: button))
            #expect(found.compactMap(\.value).sorted() == ["", "Que lindo"], "once each: \(entersFrames)")
        }
    }

    @Test("a part that does not answer may be the one with the text")
    func unanswered() async throws {
        for change in ["far", "inner", "frame", "search", "button"] {
            let page = Page(), (reader, button) = try await page.read()
            switch change {
            case "far": page.far.isSilent = true
            case "inner": page.inner.isSilent = true
            case "frame": page.frame.isSilent = true
            case "search": page.browser.search = .fails
            default: page.browser.microsecondsPerRequest = 200_000
            }
            // Drawn by another process, the search of the page does not say that it is there.
            page.browser.entersFrames = change != "frame"
            #expect(await reader.textFields(around: button) == nil, "\(change)")
        }
        // One that left the page has nothing written any more.
        let page = Page(), (reader, button) = try await page.read()
        page.far.isGone = true
        #expect(await reader.textFields(around: button)?.map(\.value) == [""])
    }

    @Test("without a search of its own, the page is walked; a window of an application too")
    func walked() async throws {
        let page = Page(), (reader, button) = try await page.read()
        page.browser.search = .missing
        #expect(await reader.textFields(around: button)?.compactMap(\.value).sorted() == ["", "Que lindo"])

        let browser = FakePageBrowser(), reply = browser.node("AXButton", "Responder", actions: ["AXPress"])
        let hidden = browser.node("AXGroup", frame: Rect(x: 0, y: 3_000, width: 600, height: 300), [Self.box(browser, "Oi", y: 3_000)])
        let (own, screen) = try await Self.read(browser, [reply, hidden])
        #expect(await own.textFields(around: try Self.element("AXButton", in: screen))?.map(\.value) == ["Oi"])
    }

    // MARK: Where it goes

    private actor Asked {
        var steps: [Action] = []
        func add(_ step: Action) { steps.append(step) }
    }

    @Test("each step is asked about once, and the answer goes with it to the gate")
    func enrichment() async throws {
        let browser = FakePageBrowser(), (_, screen) = try await Self.read(browser, [Self.note(browser, selected: "Era uma vez")])
        let asked = Asked(), step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete")), origin: .planner)
        let facts = await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in nil }, readDeclaration: { _ in nil }, readAgain: { action, on in
            #expect(on == screen)
            await asked.add(action)
            return StepReread(selectedText: .something("Era"))
        }).enrichment(for: step, snapshot: screen)
        #expect(facts.again == StepReread(selectedText: .something("Era")))
        #expect(await asked.steps == [step.action])
        #expect(await SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in nil }, readDeclaration: { _ in nil }).enrichment(for: step, snapshot: screen).again == nil)
    }

    @Test @MainActor func theAppAsksItsOwnReader() async throws {
        let browser = FakePageBrowser(), (list, rows) = Self.files(browser)
        list.attributes["AXSelectedRows"] = rows.map(\.handle) as CFArray
        browser.focused = list
        let (reader, screen) = try await Self.read(browser, [list])
        let assembly = SessionAssembly(
            screen: FakeScreenSource(), accessibility: reader, input: FakeInputDriver(), applications: FakeApplicationController(),
            microphone: FakeAudioInput(), speakers: FakeAudioOutput(), overlay: FakeOverlay(),
            confirmationPreferences: InMemoryConfirmationPreferencesStore(), mediaPlayback: FakeMediaPlayback(playing: false))
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "delete", modifiers: [.command])), origin: .planner)
        #expect(await assembly.gateEnrichment.enrichment(for: step, snapshot: screen).again?.selectedItems
            == .init(count: 3, firstName: "contrato.pdf", isNameHidden: true))
    }

    @Test("a copied text with more than one line says so")
    func lineBreak() async {
        let paste = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "v", modifiers: [.command])), origin: .planner)
        for (text, hasOne) in [("Uma linha", false), ("Uma\nDuas", true), ("Uma\r\nDuas", true), ("Uma\u{2028}Duas", true)] {
            let facts = await SessionGateEnrichment(readClipboard: { text }, readPage: { _ in nil }, readDeclaration: { _ in nil }).enrichment(for: paste, snapshot: nil)
            #expect(facts.clipboard?.hasLineBreak == hasOne)
        }
    }
}
