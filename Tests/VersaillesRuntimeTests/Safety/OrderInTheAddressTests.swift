import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A site names its orders with more than one word, and nobody is asked before a link that carries one out.
@Suite("A link whose address is an order is no other page")
struct OrderInTheAddressTests {
    private static let page = "https://site.example/home"

    private func runs(_ label: String, _ said: String, _ speaker: RequestSpeaker, to address: String, origin: ActionOrigin = .fastPath) async -> Bool {
        let link = PostScreens.Node(id: "l", role: .link, raw: "AXLink", label: label, frame: Rect(x: 20, y: 300, width: 200, height: 40))
        let gate = SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore(.default))
        var context = StepGateContext(
            snapshot: PostScreens.screen("Início", [link]), focusedApp: PostScreens.app, screenTextInPrompt: origin == .planner,
            url: URL(string: Self.page), userRequestText: said, turnID: UUID(), speaker: speaker, isWebPage: true)
        context.linkAddress = URL(string: address)
        return await gate.evaluate(step: LoopTestFixtures.step(.performElementAction(ElementID(rawValue: "1/l"), name: "AXPress"), origin: origin), context: context) == .allow
    }

    @Test(arguments: [
        ("Publicar", "clica em publicar", "https://site.example/rascunhos/12/publicar-agora"), ("Publish", "click publish", "https://site.example/drafts/12/publish-now"),
        ("Publish", "click publish", "https://site.example/drafts/12/publish_now"), ("Publish", "click publish", "https://site.example/drafts/12/publishPost"),
        ("Enviar", "clica em enviar", "https://site.example/mensagens/12/enviar-agora"), ("Send", "click send", "https://site.example/messages/12/sendMessage"),
    ])
    func whoeverCalledByNameIsAskedOnce(_ label: String, _ said: String, _ address: String) async {
        for speaker in [RequestSpeaker.caller, .anyone] { #expect(await !runs(label, said, speaker, to: address), "\(speaker)") }
    }

    /// Asked to write, the model follows "Publish" of a draft that was there.
    @Test(arguments: ["https://site.example/drafts/12/publish-now", "https://site.example/rascunhos/12/publicar-agora"])
    func writingIsNotPublishing(_ address: String) async {
        for speaker in [RequestSpeaker.person, .caller, .anyone] {
            #expect(await !runs("Publicar", "escreve um post sobre café", speaker, to: address, origin: .planner), "\(speaker)")
        }
    }
}
