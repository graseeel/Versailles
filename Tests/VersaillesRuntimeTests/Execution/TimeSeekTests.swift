import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)
private let barFrame = Rect(x: 20, y: 816, width: 1500, height: 5)

/// A player as a real page shows it: the bar says only a number, and the time is the name of a button beside it.
private func player(
    time: String = "1 Minutos 0 Segundos de 5 Minutos 0 Segundos", value: String = "60", extra: [ScreenElement] = []
) -> AccessibilitySnapshot {
    let bar = ScreenElement(id: ElementID(rawValue: "bar"), role: .slider, rawRole: "AXSlider",
                            label: "Botão deslizante de busca", value: value, frame: barFrame)
    let clock = ScreenElement(id: ElementID(rawValue: "clock"), role: .button, rawRole: "AXButton", label: time,
                              frame: Rect(x: 225, y: 828, width: 61, height: 37), actions: ["AXPress"])
    return AccessibilitySnapshot(app: app, elements: [bar] + (time.isEmpty ? [] : [clock]) + extra,
                                 capturedAt: Date())
}

private func clickAt(second: Double, of total: Double = 300) -> ScreenIntentResolution {
    .actions([.click(target: .point(Point(x: min(max(20 + second / total * 1500, 21), 1519), y: 818.5)),
                     button: .left, count: 1)])
}

private func intent(_ text: String) -> ScreenIntent? {
    FastPathEngine().evaluate(transcript: typed(text), sessionOpen: true, snapshot: nil, lastActionLine: nil).intent
}

private func typed(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                      providerID: FastPathEngine.typedProviderID)
}

@Suite("Times said to the player")
struct SpokenTimeTests {
    @Test(arguments: [
        ("pula 10 segundos", 10), ("avança trinta segundos", 30), ("adianta 2 minutos", 120),
        ("volta quinze segundos", -15), ("volta meio minuto", -30), ("pula um minuto e meio", 90),
        ("avança quarenta e cinco segundos", 45), ("pula 1 minuto e 20 segundos", 80),
        ("pula pra frente 1 minuto", 60), ("skip 30 seconds", 30), ("go back a minute", -60),
        ("skip half a minute", 30), ("rewind a minute and a half", -90),
    ])
    func skips(_ said: String, _ seconds: Int) {
        #expect(intent(said) == .skip(seconds: seconds))
    }

    @Test(arguments: [
        ("vai para 1:30", 90), ("vai para o minuto 2", 120), ("vai para 1 minuto e 20", 80),
        ("volta pro minuto 3", 180), ("pula para 2 minutos", 120), ("go to 1:30", 90), ("jump to minute 2", 120),
        ("go to 1 minute 20", 80), ("vai para o minuto 1 e 5 segundos do vídeo", 65),
    ])
    func goes(_ said: String, _ seconds: Int) {
        #expect(intent(said) == .seekTo(seconds: seconds))
    }

    @Test(arguments: ["pula 10 linhas", "volta 2 abas", "vai para a aba 2", "vai 10 segundos",
                      "espera 10 segundos", "vai para o Notas"])
    func neitherSkipsNorGoes(_ said: String) {
        switch intent(said) {
        case .skip, .seekTo: Issue.record("\(said) became \(String(describing: intent(said)))")
        default: break
        }
    }
}

@Suite("Skip and go to a time on the progress bar")
struct SeekByTimeTests {
    private let resolver = ScreenIntentResolver()

    @Test func theTimeBesideTheBarPutsTheClick() {
        #expect(resolver.resolve(.skip(seconds: 10), on: player()) == clickAt(second: 70))
        #expect(resolver.resolve(.seekTo(seconds: 90), on: player()) == clickAt(second: 90))
        #expect(resolver.resolve(.skip(seconds: -600), on: player()) == clickAt(second: 0))
        #expect(resolver.resolve(.seekTo(seconds: 999), on: player()) == clickAt(second: 300))
    }

    @Test(arguments: ["1:00 / 5:00", "1:00 de 5:00", "1 minuto de 5 minutos", "60 seconds of 5 minutes"])
    func otherWaysToWriteIt(_ time: String) {
        #expect(resolver.resolve(.skip(seconds: 10), on: player(time: time)) == clickAt(second: 70))
    }

    @Test func aNumberBetweenItsEndsSaysIt() {
        var page = player(time: "")
        page.elements[0].minValue = 0
        page.elements[0].maxValue = 300
        #expect(resolver.resolve(.skip(seconds: 10), on: page) == clickAt(second: 70))
    }

    @Test func aTitleWithALengthIsNotTheClock() {
        #expect(resolver.resolve(.skip(seconds: 10), on: player(time: "Avançar: Canção 6 minutos e 7 segundos"))
            == .notScreenResolvable)
    }

    @Test func theSkipButtonsAreForWhenNoTimeIsRead() {
        let button = ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton",
                                   label: "Avançar 10 segundos", frame: Rect(x: 60, y: 828, width: 40, height: 37),
                                   actions: ["AXPress"])
        #expect(resolver.resolve(.skip(seconds: 20), on: player(time: "", extra: [button]))
            == .actions([.performElementAction(button.id, name: "AXPress"),
                         .performElementAction(button.id, name: "AXPress")]))
        #expect(resolver.resolve(.skip(seconds: 10), on: player(extra: [button])) == clickAt(second: 70))
    }
}

/// The page under the pointer: the bar answers with the next of `values`, keeping the last.
private final class BarReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    private let lock = NSLock()
    private var values: [String]

    init(base: FakeAccessibilityReader, values: [String]) {
        self.base = base
        self.values = values
    }

    func element(at point: Point) async throws -> ScreenElement? {
        let value = lock.withLock { values.count > 1 ? values.removeFirst() : values[0] }
        return ScreenElement(id: ElementID(rawValue: "hit"), role: .slider, rawRole: "AXSlider", value: value,
                             frame: barFrame)
    }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }
    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement { approved }
    func perform(_ actionName: String, on element: ElementID) async throws {
        try await base.perform(actionName, on: element)
    }
    func setValue(_ value: String, on element: ElementID) async throws {
        try await base.setValue(value, on: element)
    }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

@Suite("The bar is read back after the click")
struct SeekConfirmationTests {
    private func run(_ values: [String]) async -> (clicks: Int, failure: String?) {
        let page = player()
        let action = Action.click(target: .point(Point(x: 370, y: 818.5)), button: .left, count: 1)
        var step = LoopTestFixtures.step(action)
        step.rationale = ScreenIntentResolver.seekRationale(for: .skip(seconds: 10), on: page)
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(),
            accessibility: BarReader(base: FakeAccessibilityReader(snapshots: [page], frontmost: app), values: values),
            clock: RecordingClock()
        )
        let result = await executor.executeStep(step, approvedTarget: page.elements[0])
        let clicks = input.recordedPrimitives().filter { if case .click = $0 { true } else { false } }.count
        guard case let .failed(reason) = result.outcome else { return (clicks, nil) }
        return (clicks, reason)
    }

    @Test func oneClickWhenTheBarShowsTheTime() async {
        let done = await run(["71"])
        #expect(done.clicks == 1 && done.failure == nil, "\(done)")
    }

    @Test func oneMoreClickWhenItDoesNot() async {
        let done = await run(Array(repeating: "60", count: 20) + ["70"])
        #expect(done.clicks == 2 && done.failure == nil, "\(done)")
    }

    @Test func noThirdClick() async {
        let done = await run(["60"])
        #expect(done.clicks == 2 && done.failure?.contains("did not move") == true, "\(done)")
    }
}
