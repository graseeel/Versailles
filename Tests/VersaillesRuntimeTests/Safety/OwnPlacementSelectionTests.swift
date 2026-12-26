import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Text that goes on a line of its own (`TextPlacement`) leaves what the person had selected where it is, and the question must not
/// say that it takes its place.
@Suite("The question about text that has its own place")
struct OwnPlacementSelectionTests {
    /// The question about typing in a document with a word selected; nil when none is asked.
    private func question(_ placement: TextPlacement?) async -> String? {
        let screen = StepScreen.page([
            StepScreen.text("t", "Relatório", at: 0, 90),
            StepScreen.box("doc", "Conteúdo do documento", "Primeira frase", at: 0, 110, width: 1_000, height: 590).with { $0.isFocused = true },
        ])
        var context = StepGateContext(snapshot: screen.snapshot, focusedApp: screen.app, screenTextInPrompt: true,
                                      url: URL(string: "https://site.example/inicio"), speaker: .anyone, isWebPage: true)
        context.again = StepReread(selectedText: .something("Primeira"))
        // Over a field of a page the line break makes the gate ask.
        var step = ActionStep(id: UUID(), action: .typeText(text: "Fim\n", into: nil), origin: .planner)
        step.textPlacement = placement
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        guard case let .confirm(request, _, _, _) = await gate.evaluate(step: step, context: context) else { return nil }
        return request.onScreen
    }

    private static let replaces = localizedText("Trocar o texto selecionado", "Replace the selected text")

    @Test("what stays is not said to be replaced", arguments: [TextPlacement.ownLine, .after("Outro texto"), .unlessThere("Fim")])
    func theSelectionStays(placement: TextPlacement) async {
        #expect(await question(placement)?.contains(Self.replaces) == false)
    }

    /// Typed where the cursor is, it does take the place of what is selected.
    @Test("where the cursor is, it is replaced", arguments: [nil, TextPlacement.beside("Outro texto")])
    func theSelectionGoes(placement: TextPlacement?) async {
        #expect(await question(placement)?.contains(Self.replaces) == true)
    }

    /// Put in the place of another text, it is the other one that goes, and the question says which.
    @Test("in the place of a text, the question says which one goes")
    func theTextThatGoesIsNamed() async {
        let asked = await question(.replacing("Primeira"))
        #expect(asked?.contains("“Primeira”") == true && asked?.contains("“Fim”") == true, "\(asked ?? "nothing asked")")
    }
}
