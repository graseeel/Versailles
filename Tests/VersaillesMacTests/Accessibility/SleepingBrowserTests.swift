import ApplicationServices
import Foundation
import os
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// Reading a browser nobody has read yet, or whose page went away. It is not there: its page shows after so many slices
/// of a wait that takes no time.
@Suite("A browser whose page is not built")
struct SleepingBrowserTests {
    private struct Counts {
        var slices = 0
        var rolesRead = 0
        var sets: [String] = []
    }

    private final class Bench: Sendable {
        let browser = FakePageBrowser()
        let counts = OSAllocatedUnfairLock(initialState: Counts())
        /// The page shows at this slice, counted from the first.
        let wakesAt: OSAllocatedUnfairLock<Int?>

        let engine: WebEngineAccessibility.Engine

        init(wakesAt slice: Int?, engine: WebEngineAccessibility.Engine = .chromium) {
            wakesAt = OSAllocatedUnfairLock(initialState: slice)
            self.engine = engine
            browser.open([browser.node("AXToolbar", [browser.node("AXButton", "Reload", actions: ["AXPress"])])])
            browser.asleep = browser.node("AXWebArea", "Page", [browser.node("AXButton", "Subscribe")])
        }

        var engines: WebEngineAccessibility {
            WebEngineAccessibility(environment: .init(
                processStart: { _ in 1 }, bundleURL: { _ in URL(fileURLWithPath: "/Browser.app") }, engine: { _ in self.engine },
                setTrue: { _, attribute in
                    self.counts.withLock { $0.sets.append(attribute) }
                    return attribute == WebEngineAccessibility.enhancedAttribute ? .notImplemented : .attributeUnsupported
                },
                treeSize: { _ in 14 },
                sleep: { _ in
                    let slices = self.counts.withLock { counts in
                        counts.slices += 1
                        return counts.slices
                    }
                    if let wakes = self.wakesAt.withLock({ $0 }), slices >= wakes { self.browser.wake() }
                },
                showsPage: { _ in self.browser.isShowingItsPage },
                readRole: { _ in self.counts.withLock { $0.rolesRead += 1 } },
                isOn: { _, attribute in self.counts.withLock { $0.sets.contains(attribute) } }))
        }

        var slices: Int { counts.withLock { $0.slices } }
        var readings: [String] { browser.log.filter { $0.hasPrefix("reading ") } }
    }

    private static let slicesOfAWait = 6

    private func hasThePage(_ snapshot: AccessibilitySnapshot) -> Bool { snapshot.elements.contains { $0.title == "Subscribe" } }

    @Test func theFirstReadingHasThePage() async throws {
        let bench = Bench(wakesAt: 2)
        let read = try await bench.browser.reader(webEngines: bench.engines).snapshot(FakePageBrowser.observation)
        #expect(hasThePage(read))
        #expect(bench.slices == 2 && bench.readings.count == 1)
    }

    @Test func aPageThatComesLateIsReadOnTheSecondTryAndTheLogSaysSo() async throws {
        let bench = Bench(wakesAt: Self.slicesOfAWait + 2)
        let reader = bench.browser.reader(webEngines: bench.engines)
        #expect(!hasThePage(try await reader.snapshot(FakePageBrowser.observation)))
        #expect(bench.slices == Self.slicesOfAWait, "one wait for each reading")
        #expect(hasThePage(try await reader.snapshot(FakePageBrowser.observation)))
        #expect(bench.slices == Self.slicesOfAWait + 2)
        #expect(bench.readings.last?.contains("reason=secondTry") == true)
        #expect(hasThePage(try await reader.snapshot(FakePageBrowser.observation)))
        #expect(bench.readings.last?.contains("reason=none") == true)
        #expect(bench.slices == Self.slicesOfAWait + 2)
    }

    @Test func aWindowWithNoPageIsWaitedForOnlyOnce() async throws {
        let bench = Bench(wakesAt: nil)
        let reader = bench.browser.reader(webEngines: bench.engines)
        for _ in 0..<2 { _ = try await reader.snapshot(FakePageBrowser.observation) }
        let slices = bench.slices
        #expect(slices == 2 * Self.slicesOfAWait)
        for _ in 0..<3 { _ = try await reader.snapshot(FakePageBrowser.observation) }
        #expect(bench.slices == slices)

        // It had a page after all: if that one goes away, it is waited for.
        bench.browser.wake()
        #expect(hasThePage(try await reader.snapshot(FakePageBrowser.observation)))
        bench.browser.window.children.removeLast()
        _ = try await reader.snapshot(FakePageBrowser.observation)
        #expect(bench.slices == slices + Self.slicesOfAWait)
    }

    @Test func theShortCheckNeverWaitsForAPage() async throws {
        let bench = Bench(wakesAt: nil)
        let reader = bench.browser.reader(webEngines: bench.engines)
        _ = try await reader.snapshot(FakePageBrowser.observation)
        let slices = bench.slices
        for _ in 0..<3 { _ = try await reader.snapshot(AccessibilityQuery(shortCheckOf: FakePageBrowser.app)) }
        #expect(bench.slices == slices)
    }

    /// Two elements are all it asks for: they do not say that the window is nearly empty.
    @Test func theShortCheckOfAnyOtherApplicationSwitchesNothingOn() async throws {
        let bench = Bench(wakesAt: nil, engine: .other)
        let reader = bench.browser.reader(webEngines: bench.engines)
        _ = try await reader.snapshot(AccessibilityQuery(shortCheckOf: FakePageBrowser.app))
        #expect(bench.counts.withLock { $0.sets }.isEmpty)
        _ = try await reader.snapshot(FakePageBrowser.observation)
        #expect(bench.counts.withLock { $0.sets } == [WebEngineAccessibility.manualAttribute], "the reading still has its one try")
    }

    @Test func aBrowserPreparedAheadIsReadWithoutAWait() async throws {
        let bench = Bench(wakesAt: 2)
        let reader = bench.browser.reader(webEngines: bench.engines)
        await reader.prepareApplicationInFront()
        #expect(bench.slices == 2 && bench.browser.requests == 0, "nothing is read ahead")
        #expect(hasThePage(try await reader.snapshot(FakePageBrowser.observation)))
        #expect(bench.slices == 2)
    }

    @Test func nothingIsPreparedWithVersaillesInFront() async {
        let bench = Bench(wakesAt: 2)
        let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: ProcessInfo.processInfo.processIdentifier)
        await bench.browser.reader(webEngines: bench.engines, front: own).prepareApplicationInFront()
        #expect(bench.counts.withLock { $0.sets.isEmpty && $0.rolesRead == 0 && $0.slices == 0 })
    }

    /// The light tree names no press. Its elements are still those of the whole one: the words inside a button are not
    /// something else to click.
    @Test func theWordsOfAButtonAreNotAControlInTheLightTree() async throws {
        let browser = FakePageBrowser()
        browser.open([browser.node("AXWebArea", "Page", [
            browser.node("AXButton", "Subscribe", [browser.node("AXStaticText", "Subscribe", actions: ["AXShowMenu"])]),
            browser.node("AXStaticText", "Loose words", actions: ["AXShowMenu"]),
        ])])
        let read = try await browser.reader().snapshot(FakePageBrowser.observation)
        let texts = read.elements.filter { $0.rawRole == "AXStaticText" }
        #expect(texts.map(\.actions) == [[], ["AXShowMenu"]])
    }
}
