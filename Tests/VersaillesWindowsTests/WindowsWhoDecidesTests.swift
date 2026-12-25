import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// With a model chosen and nothing to build it, nobody decides here, and nothing says so.
@Suite("Who decides on Windows")
struct WindowsWhoDecidesTests {
    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision(), .openCodeDecision(), .quebraGalhoDecision()])
    func theOneThatWasChosenIsAsked(_ entry: ConfiguredProvider) async throws {
        let bench = try await SessionBench([entry]), now = Date()
        #expect(bench.router.engine.decisionProvider?.id == entry.id)
        let button = ScreenElement(id: ElementID(rawValue: "enviar"), role: .button, rawRole: "Button", label: "Enviar")
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1), windowTitle: "Exemplo", elements: [button], capturedAt: now)
        let request = Transcript(id: UUID(), text: "acha o botão de enviar", isFinal: true, locale: "pt-BR",
                                 startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        _ = try await bench.router.route(transcript: request, context: RoutingContext(snapshot: screen, sessionOpen: true))
        #expect(bench.transport.recordedRequests().map(\.url.host).contains(entry.baseURL?.host))
    }

    @Test func localModeAsksNobodyAndIsNotAMissingKey() async throws {
        let models = [ConfiguredProvider.jev(), .anthropic()]
        let chosen = try JSONEncoder().encode(OnboardingState(fastPathOnlyMode: true, fastPathOnlyUserChoice: true))
        let notChosen = try JSONEncoder().encode(OnboardingState())
        let welcomes: [(Data?, asks: Bool)] = [(nil, true), (notChosen, true), (chosen, false), (Data("{".utf8), false)]
        for (welcome, asks) in welcomes {
            let engine = try await SessionBench(models, welcome: welcome).router.engine
            #expect((engine.decisionProvider != nil) == asks && (engine.generator != nil) == asks)
            #expect(engine.missingDecision == (asks ? .notConfigured : .localMode))
        }
        let noKey = try await SessionBench(models, hasKeys: false, welcome: chosen).router.engine
        #expect(noKey.decisionProvider == nil && noKey.missingDecision == .notConfigured)
    }
}
