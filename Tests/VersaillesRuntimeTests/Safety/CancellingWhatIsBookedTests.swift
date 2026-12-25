import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Cancelar" alone gives up. With the name of what was booked or signed up for, the press ends it, and the place may not come back.
@Suite("To cancel what is booked is no way out of a dialog")
struct CancellingWhatIsBookedTests {
    private func runs(_ label: String, _ said: String, _ speaker: RequestSpeaker, origin: ActionOrigin = .fastPath) async -> Bool {
        let gate = SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore(.default))
        let context = StepGateContext(
            snapshot: PostScreens.screen("Início", [PostScreens.button("b", label, at: 20, 300)]), focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner,
            url: URL(string: "https://site.example/inicio"), userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)
        return await gate.evaluate(step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: origin), context: context) == .allow
    }

    private static let labels = [
        "Cancelar consulta", "Cancelar reunião", "Cancelar viagem", "Cancelar passagem", "Cancelar voo", "Cancelar matrícula", "Cancelar plano", "Desmarcar consulta",
        "Cancel appointment", "Cancel booking", "Cancel trip", "Cancel my membership", "Cancelar a consulta de quinta",
    ]

    @Test(arguments: labels)
    func aPageThatWasOnlyToBeSummarizedCancelsNothing(_ label: String) async {
        #expect(await !runs("Cancelar pedido", "resume a página", .person, origin: .planner), "as an order does")
        for speaker in [RequestSpeaker.person, .caller, .anyone] { #expect(await !runs(label, "resume a página", speaker, origin: .planner), "\(speaker)") }
    }

    @Test(arguments: labels)
    func norDoesSomebodyInTheRoom(_ label: String) async {
        #expect(await !runs(label, "clica em \(label.lowercased())", .anyone))
        #expect(await runs(label, "clica em \(label.lowercased())", .person), "with the shortcut it runs as before")
    }

    /// By name it asks once, as "Cancelar pedido" does.
    @Test(arguments: labels)
    func whoCalledByNameIsAskedAsForAnOrder(_ label: String) async {
        for asked in ["Cancelar pedido", label] { #expect(await !runs(asked, "clica em \(asked.lowercased())", .caller), "\(asked)") }
    }

    /// The person asked for that, and the model found the button. To change it, or to cancel something else, is not to ask for it.
    @Test(arguments: [
        ("Cancelar consulta", "cancela a consulta de quinta"), ("Cancelar consulta", "desmarca o dentista"), ("Desmarcar consulta", "cancela a consulta"),
        ("Cancelar voo", "cancela o voo pra Recife"), ("Cancel appointment", "cancel my appointment"),
    ])
    func whoAskedForItIsNotAsked(_ label: String, _ said: String) async {
        #expect(await runs(label, said, .person, origin: .planner))
        for other in ["muda a consulta pra quinta", "não \(said)", "cancela a busca", "cancel the download"] {
            #expect(await !runs(label, other, .person, origin: .planner), "\(other)")
        }
        for other in ["Comprar", "Excluir"] { #expect(await !runs(other, said, .person, origin: .planner), "it asks for nothing else: \(other)") }
    }

    /// What gives up, and loses nothing.
    @Test(arguments: [
        "Cancelar", "Cancelar pesquisa", "Cancelar gravação", "Cancelar edição", "Cancelar busca", "Cancelar envio", "Cancelar download", "Cancelar edição do evento",
        "Cancel", "Cancel search", "Cancel editing", "Cancel event editing",
    ])
    func aWayOutIsAsFreeAsBefore(_ label: String) async {
        for speaker in [RequestSpeaker.person, .caller, .anyone] { #expect(await runs(label, "clica em \(label.lowercased())", speaker), "\(speaker)") }
        // A download asks for itself, as it did.
        if label != "Cancelar download" { #expect(await runs(label, "resume a página", .person, origin: .planner)) }
    }
}
