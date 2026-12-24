import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// The picture stays home only when the list alone settles the target.
@Suite("Planner picture policy", .timeLimit(.minutes(5)))
struct PlannerPicturePolicyTests {
    private typealias Fixtures = PlannerTestFixtures

    private func needs(_ text: String, _ elements: [ScreenElement]) -> Bool {
        PlannerPromptBuilder.needsPicture(text, snapshot: Fixtures.snapshot(elements: elements))
    }

    private func prompt(_ text: String, _ elements: [ScreenElement]) -> String {
        PlannerPromptBuilder().makeRequest(
            transcript: Fixtures.transcript(text), snapshot: Fixtures.snapshot(elements: elements), canTurnThinkingOff: true
        ).messages[1].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    /// More rows than the list can hold.
    private func manyRows(_ count: Int = 600) -> [ScreenElement] {
        (0..<count).map { Fixtures.element("r\($0)", role: .row, label: "Relatório mensal número \($0)") }
    }

    private static func child(_ id: String, of parent: String, role: ElementRole = .staticText, value: String) -> ScreenElement {
        var element = PlannerTestFixtures.element(id, role: role, value: value, actions: role == .staticText ? [] : ["AXPress"])
        element.parent = ElementID(rawValue: parent)
        return element
    }

    @Test func oneUsableElementWithTheNameSaid() {
        let screen = [
            Fixtures.element("e1", role: .button, label: "Tela cheia (f)"),
            Fixtures.element("e2", role: .link, label: "Histórico"),
            Fixtures.element("e3", role: .button, label: "Avançar", enabled: false),
            Fixtures.element("e4", role: .staticText, label: "Resumo", actions: []),
            Fixtures.element("e5", role: .button, label: "OK"),
            Fixtures.element("e6", role: .button, label: "Exportar", frame: nil),
        ]
        #expect(!needs("coloca em tela cheia", screen))
        #expect(!needs("abre o historico", screen))
        #expect(needs("avançar", screen), "it cannot be used now")
        #expect(needs("resumo", screen), "a text, not a control")
        #expect(needs("ok", screen), "too short to be a name")
        #expect(needs("exportar", screen), "not on screen")
        #expect(needs("abre as preferências", screen), "nothing has the name")
        #expect(needs("apaga o histórico", screen), "deleting thinks, and sees")
        #expect(needs("", screen))
    }

    @Test(arguments: [ElementRole.button, .staticText, .image, .row])
    func anotherOfTheSameNameSendsThePicture(_ role: ElementRole) {
        let one = Fixtures.element("e1", role: .button, label: "Compartilhar")
        #expect(!needs("compartilhar", [one]))
        #expect(needs("compartilhar", [one, Fixtures.element("e2", role: role, label: "Compartilhar")]))
        #expect(needs("compartilhar", [one, Fixtures.element("e2", role: role, label: "Compartilhar", enabled: false)]))
        #expect(needs("compartilhar", [one, Fixtures.element("e2", role: role, label: "Compartilhar", frame: nil)]))
    }

    @Test func anotherOfTheSameNameLeftOutOfTheListSendsThePicture() {
        // Two dozen with the name: more than the list puts first, so some are cut.
        let twins = (0..<24).map { Fixtures.element("t\($0)", role: .button, label: "Compartilhar") }
        let rows = manyRows()
        let listed = prompt("compartilhar", twins + rows)
        #expect(listed.contains("not listed: "))
        #expect(needs("compartilhar", [twins[0]] + rows + [twins[1]]))
        #expect(needs("compartilhar", [twins[0]] + rows + [Fixtures.element("e9", role: .staticText, value: "Compartilhar", actions: [])]))
        #expect(!needs("compartilhar", [twins[0]] + rows))
    }

    @Test(arguments: ["Compartilhar", "Tudo", "Abrir"])
    func theOneItStaysHomeForIsAlwaysListed(_ name: String) {
        // "Tudo" and "Abrir" are words the ranking does not read as names.
        let screen = manyRows(2_000) + [Fixtures.element("alvo", role: .button, label: name)]
        let request = "\(name.lowercased()) relatório mensal"
        #expect(!needs(request, screen))
        let text = prompt(request, screen)
        #expect(text.contains("not listed: "))
        #expect(text.contains("@alvo button \"\(name)\""))
    }

    @Test(arguments: [
        "clica no compartilhar vermelho", "o compartilhar azul", "compartilhar, o de cima", "o compartilhar de baixo",
        "o compartilhar da esquerda", "o compartilhar no canto", "o segundo compartilhar", "o último compartilhar",
        "o ícone de compartilhar", "a setinha de compartilhar", "o compartilhar maior", "the red compartilhar",
        "the compartilhar on the left", "the compartilhar icon", "the top compartilhar",
    ])
    func aLookOrAPlaceSendsThePicture(_ request: String) {
        #expect(needs(request, [Fixtures.element("e1", role: .button, label: "Compartilhar")]))
    }

    @Test func aLookOrAPlaceInsideTheNameItselfDoesNotCount() {
        let screen = [
            Fixtures.element("e1", role: .checkbox, label: "Alinhar à direita"),
            Fixtures.element("e2", role: .button, label: "Verde"),
        ]
        #expect(!needs("alinhar à direita", screen))
        #expect(!needs("muda a cor pra verde", screen))
        #expect(needs("o verde da esquerda", screen))
    }

    @Test func theCaptionInsideTheControlIsNotASecondOne() {
        let row = Fixtures.element("e1", role: .row, label: "Trabalho")
        #expect(!needs("abre trabalho", [row, Self.child("e2", of: "e1", value: "Trabalho")]))
        #expect(needs("abre trabalho", [row, Self.child("e2", of: "outro", value: "Trabalho")]), "a text elsewhere")
        var button = Self.child("e2", of: "e1", role: .button, value: "")
        button.label = "Trabalho"
        #expect(needs("abre trabalho", [row, button]), "it can be used on its own")
    }
}
