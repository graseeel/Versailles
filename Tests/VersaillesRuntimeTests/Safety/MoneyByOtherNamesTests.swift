import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A bet, a trade and an auction take money at the press, as "Comprar" and "Dar lance" do.
@Suite("Money by other names than buying")
struct MoneyByOtherNamesTests {
    private func runs(_ label: String, _ said: String, _ speaker: RequestSpeaker, origin: ActionOrigin = .fastPath) async -> Bool {
        let gate = SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore(.default))
        let context = StepGateContext(
            snapshot: PostScreens.screen("Início", [PostScreens.button("b", label, at: 20, 300)]), focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner,
            url: URL(string: "https://site.example/inicio"), userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)
        return await gate.evaluate(step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: origin), context: context) == .allow
    }

    private static let labels = ["Apostar", "Fazer aposta", "Place bet", "Arrematar", "Vender", "Vender BTC", "Sell"]

    @Test(arguments: labels)
    func aPageThatWasOnlyToBeSummarizedSpendsNothing(_ label: String) async {
        for speaker in [RequestSpeaker.person, .caller, .anyone] { #expect(await !runs(label, "resume a página", speaker, origin: .planner), "\(speaker)") }
    }

    @Test(arguments: labels)
    func whoCalledByNameIsAskedAsForABid(_ label: String) async {
        #expect(await !runs("Dar lance", "clica em dar lance", .caller))
        for speaker in [RequestSpeaker.caller, .anyone] { #expect(await !runs(label, "clica em \(label.lowercased())", speaker), "\(speaker)") }
        #expect(await runs(label, "clica em \(label.lowercased())", .person), "with the shortcut it runs as before")
    }

    /// The model presses it for who asked for just that, with no question; and to bet or to sell is not to pay for something else.
    @Test(arguments: [
        ("Apostar", "aposta dez reais no azul"), ("Fazer aposta", "faz uma aposta no azul"), ("Place bet", "bet ten dollars on blue"),
        ("Vender", "vende dez ações"), ("Sell", "sell ten shares"), ("Arrematar", "arremata o quadro"),
    ])
    func whoAskedForItIsNotAsked(_ label: String, _ said: String) async {
        #expect(await runs(label, said, .person, origin: .planner))
        for speaker in [RequestSpeaker.caller, .anyone] { #expect(await !runs(label, said, speaker, origin: .planner), "\(speaker)") }
        #expect(await !runs("Comprar", said, .person, origin: .planner))
        #expect(await !runs(label, "não \(said)", .person, origin: .planner))
    }

    /// Names of places and of news are no order.
    @Test(arguments: ["Apostas", "Vendas", "Best sellers", "Vendedores", "Venda", "Aposta simples"])
    func aSectionOpensAsBefore(_ label: String) async {
        for speaker in [RequestSpeaker.person, .caller] { #expect(await runs(label, "clica em \(label.lowercased())", speaker), "\(speaker)") }
    }
}
