import Foundation
import Testing
@testable import VersaillesCore

/// "Avança" in a form means its own button. Read as the browser's way forward, it may leave the form and lose what was filled in.
@Suite("Going forward in a form")
struct StepForwardInAFormTests {
    /// Something of the page, at `y` of a window that shows 80 to 800 of it.
    private struct Thing {
        var name: String
        var role = ElementRole.button
        var rawRole = "AXButton"
        var value: String?
        var y = 400.0
        var size = Size(width: 200, height: 30)
    }

    /// A page longer than its window: what is scrolled out of sight is read with its place too.
    private static func page(_ things: [Thing]) -> AccessibilitySnapshot {
        func holder(_ id: String, _ rawRole: String, _ role: ElementRole, _ frame: Rect, parent: String? = nil) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, parent: parent.map(ElementID.init(rawValue:)))
        }
        let holders = [
            holder("w", "AXWindow", .window, Rect(x: 0, y: 0, width: 1_000, height: 800)),
            holder("s", "AXScrollArea", .scrollArea, Rect(x: 0, y: 80, width: 1_000, height: 720), parent: "w"),
            holder("p", "AXWebArea", .group, Rect(x: 0, y: 80, width: 1_000, height: 3_000), parent: "s"),
        ]
        let elements = things.enumerated().map { index, thing in
            ScreenElement(id: ElementID(rawValue: "t\(index)"), role: thing.role, rawRole: thing.rawRole, title: thing.name, value: thing.value,
                          frame: Rect(origin: Point(x: 100, y: thing.y), size: thing.size), parent: ElementID(rawValue: "p"))
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1), windowTitle: "Página",
                                     elements: holders + elements, capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// Whether going forward is something of the page: its only step in view is pressed, and with one out of sight the model reads
    /// the page. If not, the browser's own way forward is pressed.
    private func isForThePage(_ things: [Thing]) -> Bool {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return ["avança", "go forward"].allSatisfy { text in
            let typed = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                   providerID: FastPathEngine.typedProviderID)
            let decision = FastPathEngine().evaluate(transcript: typed, sessionOpen: true, snapshot: Self.page(things), lastActionLine: nil)
            guard let step = things.last, step.y < 800 else { return decision.route == .decision && decision.actions.isEmpty }
            return decision.actions == [.click(target: .element(ElementID(rawValue: "t\(things.count - 1)")), button: .left, count: 1)]
        }
    }

    /// "Tempo", "duração" and "time" are in the name of a player's bar, and in the ones of many forms.
    @Test(arguments: [
        ("Tempo de financiamento", "Continuar"), ("Duração do contrato", "Próximo"), ("Loan duration", "Continue"), ("Delivery time", "Next"),
    ])
    func aSliderToFillInIsNoPlayer(slider: String, button: String) {
        #expect(isForThePage([Thing(name: slider, role: .slider, rawRole: "AXSlider", value: "24", y: 200), Thing(name: button)]))
    }

    @Test(arguments: [("Tempo", "Pausar", "Próximo"), ("Time", "Pause", "Next"), ("Barra de progresso", "Reproduzir", "Continuar"), ("Seek slider", "Play", "Continue")])
    func thePlayerIsStillOne(slider: String, control: String, button: String) {
        #expect(!isForThePage([Thing(name: slider, role: .slider, rawRole: "AXSlider", value: "24", y: 200), Thing(name: control, y: 240), Thing(name: button)]))
    }

    /// A video hides its buttons and keeps its bar. A picture of the same shape above a form is no video.
    @Test func theBarOfAVideoStillCountsWithNoButtons() {
        let picture = Thing(name: "", role: .group, rawRole: "AXGroup", y: 100, size: Size(width: 640, height: 360))
        func bar(y: Double) -> Thing { Thing(name: "Tempo", role: .slider, rawRole: "AXSlider", value: "24", y: y) }
        #expect(!isForThePage([picture, bar(y: 430), Thing(name: "Próximo", y: 600)]))
        #expect(isForThePage([picture, bar(y: 700), Thing(name: "Próximo", y: 600)]))
    }

    private static func field(_ name: String) -> Thing { Thing(name: name, role: .textField, rawRole: "AXTextField", value: "Ana Luz", y: 200) }

    /// With something to fill in, the step after it may be drawn as a link, or be below what is seen.
    @Test(arguments: [("Nome completo", "Próximo", "Continuar"), ("Full name", "Next", "Continue")])
    func aFormGoesOnWithItsOwnStep(name: String, link: String, button: String) {
        #expect(isForThePage([Self.field(name), Thing(name: link, role: .link, rawRole: "AXLink")]), "a link")
        #expect(isForThePage([Self.field(name), Thing(name: button, y: 1_500)]), "out of sight")
    }

    /// A search is nothing to fill in: there the link is the next page of the results.
    @Test(arguments: [("Buscar", "Próximo", "Continuar"), ("Search", "Next", "Continue")])
    func withNothingToFillInItIsTheBrowsers(search: String, link: String, button: String) {
        for others in [[], [Self.field(search)]] {
            #expect(!isForThePage(others + [Thing(name: link, role: .link, rawRole: "AXLink")]), "a link")
            #expect(!isForThePage(others + [Thing(name: button, y: 1_500)]), "out of sight")
        }
    }
}
