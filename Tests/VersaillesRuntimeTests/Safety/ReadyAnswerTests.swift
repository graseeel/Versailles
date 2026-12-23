import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What would go out with no question if a label were read by its first words alone.
@Suite("Buttons that send their own words, or do a second thing, still ask")
struct ReadyAnswerTests {
    private func runs(_ label: String, value: String? = nil, _ speaker: RequestSpeaker, opensAReply: Bool = false) async -> Bool {
        var button = PostScreens.button("b", label, at: 500, 300)
        button.value = value
        let screen = PostScreens.screen("Página", [button])
        var step = LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/b"), name: "AXPress"), origin: .fastPath)
        step.opensAReply = opensAReply
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: step,
            context: StepGateContext(
                snapshot: screen, focusedApp: PostScreens.app, injectionProbability: nil, url: URL(string: "https://site.example/"),
                userRequestText: "comenta nesse post: oi", turnID: UUID(), speaker: speaker, isWebPage: true))
        return decision == .allow
    }

    @Test(arguments: ["Reply: Thanks!", "Responder: Obrigado!", "Reply · Sounds good", "Responder (Parabéns)", "Reply, thanks a lot"])
    func anAnswerReadyToGoAsksAndOpensNothing(_ label: String) async throws {
        for way in [RequestSpeaker.caller, .loudspeaker] { #expect(await !runs(label, way, opensAReply: true), "\(label) \(way)") }
        let screen = PostScreens.screen("t", [PostScreens.group("item", Rect(x: 0, y: 100, width: 800, height: 200), subrole: "AXDocumentArticle", [
            PostScreens.text("t", "Hoje choveu bastante", at: 10, 110), PostScreens.button("quick", label, at: 10, 200),
        ])])
        let request = try #require(ItemRequest.read("Comenta nesse post: oi"))
        #expect(ItemButtonFinder(screen).find(request) == .none)
    }

    @Test func anAnswerInTheValueOfTheButtonAsks() async { #expect(await !runs("Responder", value: "Obrigado!", .caller, opensAReply: true)) }

    @Test(arguments: ["Save and post", "Salvar e publicar", "Post reply", "Save post & schedule", "Save post + go live", "Save post, submit", "Salvar post / agendar",
                      "Show post to everyone", "Exibir post no perfil"])
    func aSecondOrderAsks(_ label: String) async {
        for way in [RequestSpeaker.caller, .loudspeaker] { #expect(await !runs(label, way), "\(label) \(way)") }
    }

    @Test(arguments: ["Salvar post", "Save this post", "Show post", "Salvar post de Débora Lima"])
    func oneOrderAboutAPostDoesNot(_ label: String) async { #expect(await runs(label, .caller)) }

    @Test func openingAReplyStillDoesNot() async {
        #expect(await runs("10 Respostas. Responder", .caller, opensAReply: true))
        #expect(await runs("Reply", .loudspeaker, opensAReply: true))
    }
}
