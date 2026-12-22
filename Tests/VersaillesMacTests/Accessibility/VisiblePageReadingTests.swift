import ApplicationServices
import Foundation
import os
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// Reading what a page shows through the page's own search, against a browser that is not there. One at a time: at the start of a
/// full run every test competes for the same few threads, and the pages here are long.
@Suite(.serialized)
struct VisiblePageReadingTests {
    /// What tells one reading from another, with the place of each element in the tree.
    private func shape(_ snapshot: AccessibilitySnapshot) -> [String] {
        snapshot.elements.map { element in
            [element.id.rawValue, element.rawRole, element.subrole ?? "", element.title ?? "", element.label ?? "",
             element.value ?? "", element.parent?.rawValue ?? "", String(element.depth), element.isFocused ? "focus" : "",
             element.maxValue.map { "\($0)" } ?? ""].joined(separator: "|")
        }
    }

    private func titles(_ snapshot: AccessibilitySnapshot) -> [String] { snapshot.elements.compactMap(\.title) }

    /// A toolbar with tabs, and a page with what the rest of the app looks for in the tree.
    private func richWindow(_ browser: FakePageBrowser) {
        let slider = browser.node("AXSlider", "Seek slider", actions: ["AXIncrement"])
        slider.attributes["AXValue"] = 30 as CFNumber
        slider.attributes["AXMinValue"] = 0 as CFNumber
        slider.attributes["AXMaxValue"] = 240 as CFNumber
        let field = browser.node("AXTextField", "Comment")
        browser.focused = field
        let page = browser.node("AXWebArea", "Page", [
            browser.node("AXGroup", "Player", [browser.node("AXButton", "Play", actions: ["AXPress"]), slider]),
            browser.node("AXGroup", subrole: "AXApplicationDialog", [
                browser.node("AXStaticText", "Delete the draft?"), browser.node("AXButton", "Delete", actions: ["AXPress"]),
            ]),
            browser.node("AXGroup", subrole: "AXTabPanel", [
                browser.node("AXRadioButton", "Reviews", subrole: "AXTabButton"),
                browser.node("AXRadioButton", "Details", subrole: "AXTabButton"),
            ]),
            browser.node("AXTable", [
                browser.node("AXRow", [browser.node("AXCell", [browser.node("AXStaticText", "First note")])]),
                browser.node("AXRow", [browser.node("AXCell", [browser.node("AXStaticText", "Second note")])]),
            ]),
            field,
        ])
        browser.open([
            browser.node("AXTabGroup", [browser.node("AXRadioButton", "Tab", subrole: "AXTabButton")]),
            browser.node("AXScrollArea", [page]),
            browser.node("AXToolbar", [browser.node("AXButton", "Reload", actions: ["AXPress"])]),
        ])
    }

    @Test func aPageThatFitsReadsExactlyAsItsTree() async throws {
        let searched = FakePageBrowser(), walked = FakePageBrowser()
        for browser in [searched, walked] { richWindow(browser) }
        walked.search = .missing
        let found = try await searched.reader().snapshot(FakePageBrowser.observation)
        let tree = try await walked.reader().snapshot(FakePageBrowser.observation)
        #expect(shape(found) == shape(tree))
        #expect(found.elements.count == 24)
        #expect(!found.truncated && found.offscreenLeftOut == nil)
        #expect(found.focusedElement == tree.focusedElement && found.focusedElement != nil)
    }

    /// A page of `count` paragraphs; the ones in `visible` are on screen, each with a button.
    private func longPage(_ browser: FakePageBrowser, count: Int, visible: Range<Int>) {
        let blocks = (0..<count).map { index in
            browser.node("AXGroup", visible: visible.contains(index), [
                browser.node("AXStaticText", "text \(index)", visible: visible.contains(index)),
                browser.node("AXButton", "button \(index)", actions: ["AXPress"], visible: visible.contains(index)),
            ])
        }
        browser.open([browser.node("AXWebArea", "Page", blocks), browser.node("AXButton", "Reload")])
    }

    @Test func whatIsOnScreenIsReadHoweverMuchComesBeforeIt() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 900, visible: 700..<720)
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(titles(read).contains("button 700") && titles(read).contains("button 719"))
        // The window goes on after the page, before what is out of sight.
        #expect(titles(read).contains("Reload"))
        #expect(!read.truncated)
        #expect(read.offscreenLeftOut == true)

        let before = FakePageBrowser()
        before.search = .missing
        longPage(before, count: 900, visible: 700..<720)
        let tree = try await before.reader().snapshot(FakePageBrowser.observation)
        #expect(tree.truncated && !titles(tree).contains("button 700"))
        #expect(browser.requests < before.requests)
    }

    @Test func theRestOfAShortPageTakesItsPlaceInTheTree() async throws {
        let browser = FakePageBrowser(), tree = FakePageBrowser()
        for each in [browser, tree] { longPage(each, count: 20, visible: 8..<12) }
        tree.search = .missing
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(shape(read) == shape(try await tree.reader().snapshot(FakePageBrowser.observation)))
        #expect(read.offscreenLeftOut == nil)
        #expect(browser.searches.map(\.visibleOnly) == [true, false])
    }

    @Test func theRestWaitsForNobody() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 900, visible: 0..<70)
        // 70 blocks take 420 requests: past the time given to what is out of sight, within the reading's own.
        browser.microsecondsPerRequest = 250
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(!read.truncated && read.offscreenLeftOut == true)
        #expect(titles(read).contains("button 69") && !titles(read).contains("button 70"))
        #expect(browser.searches.map(\.visibleOnly) == [true])
    }

    @Test func aCutInWhatIsOnScreenIsSaid() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 900, visible: 0..<900)
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(read.truncated)
        #expect(browser.log.contains { $0.contains("path=search") && $0.contains("cut=yes") })
    }

    @Test(arguments: [true, false])
    func aPageInsideThePageIsReadWhetherTheSearchEntersItOrNot(entersFrames: Bool) async throws {
        func fill(_ browser: FakePageBrowser) {
            let inner = browser.node("AXWebArea", "Frame", [browser.node("AXButton", "Pay", actions: ["AXPress"])])
            browser.open([browser.node("AXWebArea", "Page", [
                browser.node("AXButton", "Above"),
                browser.node("AXGroup", frame: Rect(x: 0, y: 200, width: 600, height: 400), [inner]),
                browser.node("AXButton", "Below"),
                browser.node("AXButton", "Far", visible: false),
            ])])
        }
        let browser = FakePageBrowser(), tree = FakePageBrowser()
        fill(browser)
        fill(tree)
        browser.entersFrames = entersFrames
        tree.search = .missing
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(shape(read) == shape(try await tree.reader().snapshot(FakePageBrowser.observation)))
        #expect(titles(read).contains("Pay"))
    }

    @Test(arguments: zip([FakePageBrowser.Search.missing, .fails, .empty], ["noSearch", "searchFailed", "searchEmpty"]))
    func withoutAnAnswerTheTreeIsWalked(search: FakePageBrowser.Search, reason: String) async throws {
        let browser = FakePageBrowser()
        richWindow(browser)
        browser.search = search
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(titles(read).contains("Second note") && titles(read).contains("Reload"))
        #expect(!read.truncated)
        #expect(browser.log.contains { $0.contains("path=tree") && $0.contains("reason=\(reason)") })
    }

    @Test func anElementThatLeavesWhileThePageIsReadIsNotACut() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 10, visible: 0..<10)
        let page = try #require(browser.window.children.first)
        browser.beforeRequest = { _ in if browser.searches.count == 1 { page.children[5].isGone = true } }
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(!read.truncated)
        #expect(titles(read).contains("button 4") && titles(read).contains("button 6"))
        #expect(!read.elements.contains { $0.rawRole == "AXUnknown" })
    }

    @Test func anElementThatDoesNotAnswerIsACut() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 10, visible: 0..<10)
        browser.window.children[0].children[5].isSilent = true
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        #expect(read.truncated)
        #expect(titles(read).contains("button 9"))
    }

    /// The search may leave out a box that holds something it returns: a dialog keeps its place above its buttons.
    @Test func aHolderTheSearchLeavesOutIsPutBack() async throws {
        let browser = FakePageBrowser()
        richWindow(browser)
        let dialog = try #require(browser.window.children[1].children[0].children[1] as FakePageBrowser.Node?)
        dialog.isLeftOut = true
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        let button = try #require(read.elements.first { $0.title == "Delete" })
        #expect(read.elements.first { $0.id == button.parent }?.subrole == "AXApplicationDialog")
        #expect(!read.truncated)
    }

    @Test func theReadingForHiddenInstructionsWalksTheWholeTreeAndLeavesTheOtherAlone() async throws {
        let browser = FakePageBrowser()
        let hidden = browser.node("AXStaticText", "hidden", frame: Rect(x: 0, y: 0, width: 0, height: 0), visible: false)
        browser.open([browser.node("AXWebArea", "Page", [browser.node("AXButton", "Send"), hidden])])
        let reader = browser.reader()
        let read = try await reader.snapshot(FakePageBrowser.observation)
        #expect(!titles(read).contains("hidden"))
        let searches = browser.searches.count
        var whole = FakePageBrowser.observation
        whole.includeOffscreen = true
        whole.record = .nothing
        #expect(titles(try await reader.snapshot(whole)).contains("hidden"))
        #expect(browser.searches.count == searches)
        #expect(reader.testingLatestSnapshot == read)
    }

    /// Whether `query` is answered while another reading holds the lock. A thread of its own holds it: held on one of the
    /// threads the tests share, waiting for a task queued behind all of them, it slowed every other suite down. A reading
    /// that does wait is let go in the end, and told by the answer.
    private func answersWhileTheLockIsHeld(_ reader: AXAccessibilityReader, _ query: AccessibilityQuery) async throws -> Bool {
        let answered = DispatchSemaphore(value: 0)
        let gaveUp = OSAllocatedUnfairLock(initialState: false)
        await withCheckedContinuation { held in
            Thread.detachNewThread {
                reader.testingWithSnapshotLock {
                    held.resume()
                    if answered.wait(timeout: .now() + 30) == .timedOut { gaveUp.withLock { $0 = true } }
                }
            }
        }
        defer { answered.signal() }
        _ = try await reader.snapshot(query)
        return !gaveUp.withLock { $0 }
    }

    @Test func aReadingAsideDoesNotHoldTheNextOne() async throws {
        let browser = FakePageBrowser()
        longPage(browser, count: 5, visible: 0..<5)
        let reader = browser.reader()
        var aside = FakePageBrowser.observation
        aside.record = .nothing
        #expect(try await answersWhileTheLockIsHeld(reader, aside))
    }

    // MARK: Only the controls

    private static var controls: AccessibilityQuery {
        var query = FakePageBrowser.observation
        query.controlsOnly = true
        return query
    }

    @Test func theControlsOfAPageComeWithTheWholeWindowAroundItAndInFewRequests() async throws {
        let browser = FakePageBrowser(), whole = FakePageBrowser()
        for each in [browser, whole] { longPage(each, count: 200, visible: 0..<60) }
        let read = try await browser.reader().snapshot(Self.controls)
        #expect(titles(read).contains("button 0") && titles(read).contains("button 59") && titles(read).contains("Reload"))
        #expect(!titles(read).contains("text 0") && !titles(read).contains("button 60"))
        #expect(!read.truncated && read.offscreenLeftOut == true)
        #expect(browser.searches.map(\.kind) == [.controls, .links])
        #expect(browser.log.contains { $0.contains("path=controls") })
        _ = try await whole.reader().snapshot(FakePageBrowser.observation)
        #expect(browser.requests * 2 < whole.requests)
    }

    @Test func withNoPageToSearchTheControlsAreTheWholeTree() async throws {
        let browser = FakePageBrowser(), whole = FakePageBrowser()
        for each in [browser, whole] {
            richWindow(each)
            each.search = .missing
        }
        let read = try await browser.reader().snapshot(Self.controls)
        #expect(shape(read) == shape(try await whole.reader().snapshot(FakePageBrowser.observation)))
        #expect(read.offscreenLeftOut == nil)
    }

    // MARK: The short check beside a reading

    @Test func theShortCheckNeitherWaitsForAReadingNorTakesItsElements() async throws {
        let browser = FakePageBrowser()
        richWindow(browser)
        let reader = browser.reader()
        let read = try await reader.snapshot(FakePageBrowser.observation)
        let check = AccessibilityQuery(shortCheckOf: FakePageBrowser.app)
        let beside = try await reader.snapshot(check)
        #expect(beside.elements.first?.rawRole == "AXWindow")
        #expect(Set(beside.elements.map(\.id)).isDisjoint(with: read.elements.map(\.id)))
        #expect(reader.testingLatestSnapshot == read)
        // Both can still be found by a step.
        let ids = try [#require(beside.elements.first).id, #require(read.elements.last).id]
        #expect(ids.allSatisfy(reader.testingKnows))
        #expect(try await answersWhileTheLockIsHeld(reader, check))
    }

    @Test func aPageAlreadyThereIsTold() {
        let browser = FakePageBrowser()
        richWindow(browser)
        #expect(WebEngineAccessibility.focusedWindowShowsPage(pid: FakePageBrowser.app.pid, requests: browser.answers()))
        let empty = FakePageBrowser()
        empty.open([empty.node("AXScrollArea", [empty.node("AXWebArea")]), empty.node("AXButton", "Reload")])
        #expect(!WebEngineAccessibility.focusedWindowShowsPage(pid: FakePageBrowser.app.pid, requests: empty.answers()))
        let native = FakePageBrowser()
        native.open([native.node("AXButton", "OK")])
        #expect(!WebEngineAccessibility.focusedWindowShowsPage(pid: FakePageBrowser.app.pid, requests: native.answers()))
    }

    @Test func theLogHasNumbersAndNothingFromTheScreen() async throws {
        let browser = FakePageBrowser()
        richWindow(browser)
        _ = try await browser.reader().snapshot(FakePageBrowser.observation)
        let line = try #require(browser.log.first { $0.hasPrefix("reading ") })
        #expect(line.wholeMatch(of: /reading path=search nodes=\d+ visible=\d+ ms=\d+ cut=no reason=none requests=\d+ engine=\d+/) != nil)
    }
}
