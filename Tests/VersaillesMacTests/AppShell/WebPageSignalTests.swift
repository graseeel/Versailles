import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// (orquestrador, 20/12/2026): `SessionGateEnrichment` says "this is a web page" whenever the
/// detection sees a browser, even when the page address cannot be read.
@Suite("Web page signal")
struct WebPageSignalTests {
    private func enrich(_ app: AppRef, elements: [ScreenElement] = [], page: WebPageFacts?) async -> StepGateContextEnrichment {
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Página", elements: elements, capturedAt: Date())
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in page })
        let step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        return await enrichment.enrichment(for: step, snapshot: snapshot)
    }

    @Test func aBrowserIsAWebPageEvenWithoutAnAddress() async {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 601)
        let result = await enrich(safari, page: nil)
        #expect(result.isWebPage)
        #expect(result.url == nil)
    }

    @Test func anAppShowingAWebAreaIsAWebPage() async {
        let shell = AppRef(bundleID: "com.example.webshell", name: "WebShell", pid: 602)
        let area = ScreenElement(id: ElementID(rawValue: "w1"), role: .group, rawRole: "AXWebArea", app: shell)
        #expect(await enrich(shell, elements: [area], page: nil).isWebPage)
    }

    @Test func aNativeAppIsNot() async {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 603)
        #expect(await !enrich(notes, page: nil).isWebPage)
    }
}
