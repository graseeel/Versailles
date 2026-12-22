import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// The field with the focus, found from one that is gone: a page that puts another field in the place of the one it drew
/// leaves the old handle dead, with no parents to ask which window it was in.
@Suite(.serialized)
struct ReplacedFieldReadingTests {
    private static func field(_ browser: FakePageBrowser, _ role: String, subrole: String? = nil, value: String) -> FakePageBrowser.Node {
        let field = browser.node(role, "Pesquisar", subrole: subrole, frame: Rect(x: 100, y: 120, width: 300, height: 28))
        field.attributes["AXValue"] = value as CFString
        return field
    }

    /// A page with the approved field, and `other`, which has the focus once the approved one is gone.
    private static func swapped(
        _ other: (FakePageBrowser) -> FakePageBrowser.Node, inside container: String? = nil
    ) async throws -> (browser: FakePageBrowser, reader: AXAccessibilityReader, approved: ScreenElement) {
        let browser = FakePageBrowser()
        let (old, new) = (field(browser, "AXTextField", value: ""), other(browser))
        browser.open([browser.node("AXWebArea", "Artigo", frame: Rect(x: 0, y: 60, width: 1200, height: 740), [
            old, container.map { browser.node($0, [new]) } ?? new,
        ])])
        let reader = browser.reader()
        let read = try await reader.snapshot(FakePageBrowser.observation)
        let approved = try #require(read.elements.first { $0.rawRole == "AXTextField" && $0.title == "Pesquisar" })
        old.isGone = true
        browser.focused = new
        return (browser, reader, approved)
    }

    @Test func theFieldWithTheFocusIsReadThoughTheApprovedOneIsGone() async throws {
        let page = try await Self.swapped { Self.field($0, "AXComboBox", value: "cachorro") }
        let found = try #require(try await page.reader.pinFocused(inWindowOf: page.approved))
        #expect(found.rawRole == "AXComboBox" && found.value == "cachorro" && found.isFocused)
        #expect(found.id != page.approved.id)
        // It can be read again by that id, which stays the same however often it is asked for.
        #expect(try await page.reader.readWrittenField(found) == .read(value: "cachorro", isFocused: true))
        for _ in 0..<12 { #expect(try await page.reader.pinFocused(inWindowOf: found)?.id == found.id) }
    }

    @Test func aPasswordAndAMaskedValueAreNotGiven() async throws {
        for (subrole, value) in [("AXSecureTextField", "segredo"), (nil, "••••")] {
            let page = try await Self.swapped { Self.field($0, "AXTextField", subrole: subrole, value: value) }
            #expect(try await page.reader.pinFocused(inWindowOf: page.approved) == nil)
        }
    }

    @Test func aFieldOfASheetOrAPopoverIsSomewhereElse() async throws {
        for container in ["AXSheet", "AXPopover"] {
            let page = try await Self.swapped({ Self.field($0, "AXTextField", value: "cachorro") }, inside: container)
            #expect(try await page.reader.pinFocused(inWindowOf: page.approved) == nil)
        }
    }

    @Test func anElementNeverReadHasNoWindow() async throws {
        let page = try await Self.swapped { Self.field($0, "AXTextField", value: "cachorro") }
        var unknown = page.approved
        unknown.id = ElementID(rawValue: "never")
        #expect(try await page.reader.pinFocused(inWindowOf: unknown) == nil)
    }
}
