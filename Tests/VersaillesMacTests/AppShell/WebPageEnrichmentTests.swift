import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Production-shaped context: what `SessionGateEnrichment` hands the gate for a page in a browser,
/// built from an accessibility snapshot and an injected page reader (no live AX in tests).
@Suite("Web page gate enrichment")
struct WebPageEnrichmentTests {
    private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 4242)

    private func snapshot(
        app: AppRef? = nil,
        title: String?,
        fields: [(ElementRole, String)] = [],
        extra: [ScreenElement] = []
    ) -> AccessibilitySnapshot {
        let app = app ?? safari
        var elements = fields.enumerated().map { index, field in
            ScreenElement(
                id: ElementID(rawValue: "f\(index)"), role: field.0,
                rawRole: field.0 == .textArea ? "AXTextArea" : "AXTextField",
                label: field.1, isFocused: index == 0, app: app)
        }
        elements += extra
        return AccessibilitySnapshot(
            app: app, windowTitle: title, elements: elements, capturedAt: Date(),
            focusedElement: elements.first?.id)
    }

    private func enrich(
        _ snapshot: AccessibilitySnapshot,
        page: WebPageFacts?
    ) async -> StepGateContextEnrichment {
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in page })
        let step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        return await enrichment.enrichment(for: step, snapshot: snapshot)
    }

    @Test func messageComposerOnTheWebIsMessaging() async {
        let result = await enrich(
            snapshot(title: "Conversas", fields: [(.textArea, "Escreva uma mensagem")]),
            page: WebPageFacts(url: URL(string: "https://chat.example.org/t/1")))
        #expect(result.sensitiveFlows.contains(.messaging))
        #expect(result.url?.host == "chat.example.org")
    }

    @Test func englishReplyBoxIsMessaging() async {
        let result = await enrich(
            snapshot(title: "Thread", fields: [(.textArea, "Reply to this thread")]),
            page: WebPageFacts(url: URL(string: "https://forum.example.org/t/9")))
        #expect(result.sensitiveFlows.contains(.messaging))
    }

    @Test func checkoutByAddressTitleOrCardFields() async {
        let byURL = await enrich(
            snapshot(title: "Loja", fields: [(.textField, "Nome")]),
            page: WebPageFacts(url: URL(string: "https://shop.example.com/checkout/step-2")))
        #expect(byURL.sensitiveFlows.contains(.checkout))

        let byTitle = await enrich(
            snapshot(title: "Seu carrinho", fields: []),
            page: WebPageFacts(url: URL(string: "https://shop.example.com/")))
        #expect(byTitle.sensitiveFlows.contains(.checkout))

        let byCardField = await enrich(
            snapshot(title: "Finish", fields: [(.textField, "Número do cartão")]),
            page: nil)
        #expect(byCardField.sensitiveFlows.contains(.checkout))
        #expect(byCardField.url == nil)
    }

    @Test func bankByHostOrByTitleWithAccountWords() async {
        let byHost = await enrich(
            snapshot(title: "Início", fields: []),
            page: WebPageFacts(url: URL(string: "https://www.meubanco.example.com.br/")))
        #expect(byHost.sensitiveFlows.contains(.banking))

        let byTitle = await enrich(
            snapshot(title: "Internet Banking | Entrar", fields: []),
            page: nil)
        #expect(byTitle.sensitiveFlows.contains(.banking))

        let news = await enrich(
            snapshot(title: "Bank rates rise again", fields: []),
            page: WebPageFacts(url: URL(string: "https://news.example.com/economy")))
        #expect(!news.sensitiveFlows.contains(.banking))
    }

    @Test func ordinaryPageGetsNoFlowButKeepsItsURL() async {
        let result = await enrich(
            snapshot(title: "Receitas de bolo", fields: [(.textField, "Pesquisar")]),
            page: WebPageFacts(url: URL(string: "https://recipes.example.com/bolo")))
        #expect(result.sensitiveFlows.isEmpty)
        #expect(result.url?.absoluteString == "https://recipes.example.com/bolo")
    }

    @Test func browserWithoutAXURLLeavesTheURLNil() async {
        let result = await enrich(snapshot(title: "Receitas de bolo", fields: []), page: nil)
        #expect(result.url == nil)
        #expect(result.sensitiveFlows.isEmpty)
    }

    @Test func queryStringAndTypedValuesAreNotSignals() async {
        let typed = ScreenElement(
            id: ElementID(rawValue: "v"), role: .textField, rawRole: "AXTextField",
            label: "Pesquisar", value: "checkout mensagem cvv", app: safari)
        let result = await enrich(
            snapshot(title: "Resultados", fields: [], extra: [typed]),
            page: WebPageFacts(url: URL(string: "https://search.example.com/q?term=checkout+payment")))
        #expect(result.sensitiveFlows.isEmpty)
    }

    @Test func unknownBrowserIsRecognisedByItsWebArea() async {
        let other = AppRef(bundleID: "org.example.newbrowser", name: "NewBrowser", pid: 77)
        let web = ScreenElement(id: ElementID(rawValue: "w"), role: .group, rawRole: "AXWebArea", app: other)
        let result = await enrich(
            snapshot(app: other, title: "Seu carrinho", fields: [], extra: [web]),
            page: WebPageFacts(url: URL(string: "https://x.example.com/")))
        #expect(result.sensitiveFlows.contains(.checkout))
    }

    @Test func nativeAppsDoNotTriggerAPageRead() async {
        let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 5)
        let counter = Counter()
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in
            counter.bump(); return nil
        })
        let step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        let result = await enrichment.enrichment(
            for: step, snapshot: snapshot(app: notes, title: "Nota", fields: [(.textArea, "Mensagem")]))
        #expect(counter.value == 0)
        #expect(result.url == nil)
        #expect(result.sensitiveFlows == [.plainReturn])
    }

    @Test func browserStepReadsThePageExactlyOnce() async {
        let counter = Counter()
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in
            counter.bump(); return nil
        })
        let step = ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "return")), origin: .planner)
        _ = await enrichment.enrichment(for: step, snapshot: snapshot(title: "x"))
        #expect(counter.value == 1)
    }

    @Test(arguments: [
        ("example.com/a", "https://example.com/a"),
        ("https://example.com/a", "https://example.com/a"),
        ("localhost:3000", "https://localhost:3000"),
    ])
    func addressBarTextBecomesAURL(raw: String, expected: String) {
        #expect(WebPageReader.address(fromBarText: raw)?.absoluteString == expected)
    }

    @Test(arguments: ["", "  ", "como fazer bolo", "bolo", "search with spaces.com"])
    func textBeingTypedIsNotAnAddress(raw: String) {
        #expect(WebPageReader.address(fromBarText: raw) == nil)
    }

    /// Cost guard: classification is pure string work on the snapshot already in memory.
    /// The median rejects a systematic slowdown without letting one descheduled call fail the suite.
    @Test func classificationCostIsNegligible() {
        let fields = (0..<300).map { ScreenElement(
            id: ElementID(rawValue: "t\($0)"), role: .textField, rawRole: "AXTextField",
            label: "Campo \($0) de entrada", app: safari) }
        let tree = AccessibilitySnapshot(app: safari, windowTitle: "Página", elements: fields, capturedAt: Date())
        let url = URL(string: "https://example.com/a/b/c")
        for _ in 0..<10 { _ = WebPageClassifier.flows(url: url, title: "Página", snapshot: tree) }
        let samples = (0..<101).map { _ -> Duration in
            let start = ContinuousClock.now
            _ = WebPageClassifier.flows(url: url, title: "Página", snapshot: tree)
            return start.duration(to: .now)
        }.sorted()
        let median = samples[samples.count / 2]
        let medianMs = Double(median.components.seconds) * 1_000
            + Double(median.components.attoseconds) / 1e15
        print("web page classification, 300 fields: median \(medianMs) ms per call")
        #expect(median < .milliseconds(100)) // generous ceiling for a loaded debug runner; typical pages have few inputs
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
