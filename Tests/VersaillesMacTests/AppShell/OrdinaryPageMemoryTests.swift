import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesMac
@testable import VersaillesRuntime

/// A word in the name of a page is enough to make the gate ask, and not to forget what was said before: that takes the page
/// showing a payment, with a field, the address of a checkout or a button that pays.
@Suite("An ordinary page forgets nothing", .timeLimit(.minutes(1)))
struct OrdinaryPageMemoryTests {
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 4_343)

    private static func element(_ id: String, _ role: ElementRole, _ label: String) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AXElement", label: label, frame: Rect(x: 0, y: 100, width: 200, height: 30),
                      isEnabled: true, actions: ["AXPress"], app: safari)
    }

    private struct Page: Observer {
        let title: String
        let elements: [ScreenElement]
        func currentObservation() async throws -> ObservationUpdate {
            ObservationUpdate(snapshot: AccessibilitySnapshot(
                app: OrdinaryPageMemoryTests.safari, windowTitle: title, elements: elements, capturedAt: Date()), generation: 1)
        }
        func reobserve(after action: Action) async throws -> ObservationUpdate { try await currentObservation() }
    }

    private struct Scroll: TurnRouter {
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            .local(steps: [ActionStep(id: UUID(), action: .scroll(target: .focused, dx: 0, dy: -400), origin: .fastPath)])
        }
    }

    private struct Allow: StepGate {
        func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision { .allow }
    }

    private actor Done: StepExecutor {
        func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
            ActionExecutionResult(step: step, outcome: .success, duration: .zero)
        }
        func resetInterruptState() async {}
        nonisolated func stopMonitoring() {}
    }

    /// What is still remembered after the page is scrolled.
    private func remembered(after title: String, at address: String?, with elements: [ScreenElement] = []) async -> [String] {
        let recent = RecentRequest()
        recent.conversation.note(.init(said: "Escreve um poema", outcome: .notDone), at: .now)
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in WebPageFacts(url: address.flatMap(URL.init(string:))) })
        let pipeline = VoicePipeline(dependencies: .init(audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
        let session = SessionCoordinator(dependencies: .init(
            router: Scroll(), gate: Allow(), executor: Done(), observer: Page(title: title, elements: elements), voice: pipeline,
            overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: enrichment,
            recentRequest: recent))
        await session.runTurn(transcript: Transcript(
            id: UUID(), text: "Rola a página", isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "test", origin: .shortcut))
        await session.lateLook?.value
        let said = recent.conversation.exchanges().map(\.said)
        await session.stop()
        return said
    }

    @Test(arguments: [
        ("Quem deve pagar o IPTU", "https://noticias.example.com/quem-deve-pagar-o-iptu"),
        ("Plano para finalizar o TCC", "https://blog.example.com/plano-para-finalizar-o-tcc"),
        ("Meu carrinho de brinquedo", "https://fotos.example.com/album"),
        ("How billing works in small teams", "https://blog.example.com/how-billing-works-in-small-teams"),
    ])
    func aWordInTheTitleIsNotEnough(title: String, address: String) async {
        let said = await remembered(after: title, at: address, with: [Self.element("a", .link, "Comentários"), Self.element("b", .textField, "Pesquisar")])
        #expect(said.contains("Escreve um poema"), "\(title): \(said)")
    }

    @Test(arguments: [
        "https://loja.example.com/checkout/step-2", "https://loja.example.com/finalizar-compra", "https://loja.example.com/carrinho",
        "https://pay.example.com/abc", "https://app.example.com/settings/billing", "https://loja.example.com/shopping-cart.html",
    ])
    func theAddressOfACheckoutForgets(_ address: String) async {
        let said = await remembered(after: "Loja", at: address)
        #expect(said.isEmpty, "\(address): \(said)")
    }

    @Test(arguments: [
        (ElementRole.textField, "Número do cartão"), (.textField, "Forma de pagamento"), (.radio, "Pix"), (.popUpButton, "Cartão de crédito"),
        (.button, "Pagar agora"), (.button, "Finalizar compra"), (.link, "Fazer pedido"), (.button, "Place order"),
    ])
    func whatThePageShowsForgets(_ role: ElementRole, _ label: String) async {
        let said = await remembered(after: "Pagamento", at: "https://loja.example.com/etapa", with: [Self.element("a", role, label)])
        #expect(said.isEmpty, "\(label): \(said)")
    }

    @Test func aBankStillForgets() async {
        let said = await remembered(after: "Início", at: "https://www.meubanco.example.com/")
        #expect(said.isEmpty, "\(said)")
    }

    /// Only the forgetting changed: the gate is still told that the page may be a checkout.
    @Test func theGateStillSeesTheWordInTheTitle() async {
        let enrichment = SessionGateEnrichment(readClipboard: { nil }, readPage: { _ in nil })
        let snapshot = AccessibilitySnapshot(app: Self.safari, windowTitle: "Quem deve pagar o IPTU", elements: [], capturedAt: Date())
        let result = await enrichment.enrichment(for: ActionStep(id: UUID(), action: .wait(milliseconds: 0), origin: .planner), snapshot: snapshot)
        #expect(result.sensitiveFlows.contains(.checkout))
    }
}
