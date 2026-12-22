import ApplicationServices
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// A reading for hidden texts that was cut short goes on from where it stopped.
struct HiddenTextSweepTests {
    private static func query(_ sweep: UUID?) -> AccessibilityQuery {
        var query = AccessibilityQuery(
            app: FakePageBrowser.app, maxElements: 3_000, maxDepth: 64, interactiveOnly: false, includeOffscreen: true)
        query.record = .nothing
        query.sweep = sweep
        return query
    }

    /// As many texts as other elements: blocks of a group, a text, and a link with its text.
    private func page(_ browser: FakePageBrowser, nodes: Int) {
        browser.open([browser.node("AXWebArea", "Page", (0..<nodes / 4).map { index in
            browser.node("AXGroup", [
                browser.node("AXStaticText", "text \(index)"),
                browser.node("AXLink", "link \(index)", [browser.node("AXStaticText", "of link \(index)")]),
            ])
        })])
    }

    private func titles(_ snapshot: AccessibilitySnapshot) -> [String] { snapshot.elements.compactMap(\.title) }

    @Test(arguments: [3_000, 20_000]) func aLongPageIsReadToItsEndInParts(nodes: Int) async throws {
        let browser = FakePageBrowser(), whole = FakePageBrowser()
        browser.microsecondsPerRequest = 60
        whole.microsecondsPerRequest = 0
        for browser in [browser, whole] { page(browser, nodes: nodes) }
        let reader = browser.reader(), sweep = UUID()
        var parts = 0, before = 0
        var read: AccessibilitySnapshot
        repeat {
            read = try await reader.snapshot(Self.query(sweep))
            parts += 1
            // No part costs more than one reading may.
            #expect(browser.requests - before <= 2_060)
            before = browser.requests
        } while read.truncated && parts < 40
        #expect(!read.truncated && parts == (nodes + 2 + 1_999) / 2_000)
        // Once each, and the few requests around them.
        #expect(browser.requests <= nodes + 40 * parts)
        #expect(read.elements.count == nodes + 2)
        // In the order of the page, though the texts were read ahead.
        let expected = (0..<nodes / 4).flatMap { ["text \($0)", "link \($0)", "of link \($0)"] }
        #expect(Array(titles(read).dropFirst(2)) == expected)
    }

    @Test func whoeverNeedsTheApplicationStopsItAndNothingIsLost() async throws {
        let browser = FakePageBrowser()
        page(browser, nodes: 400)
        let reader = browser.reader(), sweep = UUID()
        let stopped = try await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader.snapshot(Self.query(sweep))
        }.value
        #expect(stopped.truncated && browser.requests < 20)
        let read = try await reader.snapshot(Self.query(sweep))
        #expect(!read.truncated && read.elements.count == 402)
    }

    @Test func anotherSweepStartsFromTheBeginning() async throws {
        let browser = FakePageBrowser()
        // Cut by the count of nodes: two requests at a time, the time never runs out at the same one twice.
        browser.microsecondsPerRequest = 0
        page(browser, nodes: 3_000)
        let reader = browser.reader()
        let first = try await reader.snapshot(Self.query(UUID()))
        let other = try await reader.snapshot(Self.query(UUID()))
        #expect(first.truncated && other.elements.count == first.elements.count)
    }

    @Test func whatNeverAnswersIsAskedTwiceAndLeavesThePageUnread() async throws {
        let browser = FakePageBrowser()
        page(browser, nodes: 40)
        browser.window.children[0].children[3].isSilent = true
        let reader = browser.reader(), sweep = UUID()
        let read = try await reader.snapshot(Self.query(sweep))
        // The block and its link are missing; the search still gives their texts.
        #expect(read.truncated && read.elements.count == 40 + 2 - 2)
        let asked = browser.requests
        #expect(try await reader.snapshot(Self.query(sweep)).truncated)
        // Only the window, its name and the focus.
        #expect(browser.requests - asked < 20)
    }
}
