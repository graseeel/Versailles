import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

@Suite("No decision key")
struct MissingDecisionKeyTests {
    private let pt = ["pt-BR"], en = ["en-US"]

    @Test func theMessageAsksForTheDecisionKeyAndNeverForATextModel() {
        let portuguese = SpokenMessages.decisionUnavailable(.notConfigured, preferredLanguages: pt)
        #expect(portuguese.contains("chave de decisão") && portuguese.contains("Jev") && portuguese.contains("Gemini"))
        #expect(!portuguese.contains("ChatGPT"))
        let english = SpokenMessages.decisionUnavailable(.notConfigured, preferredLanguages: en)
        #expect(english.contains("decision key") && !english.contains("ChatGPT"))
    }

    @Test func afterTheFirstStepWhatIsMissingIsSaidInTheRightOrder() {
        let opened = Action.openApplication(name: "Notas")
        let key = SpokenMessages.restNeedsTextModel(firstStep: opened, remainder: "escreve oi",
                                                    missingDecision: .notConfigured, preferredLanguages: pt)
        #expect(key == "Abri o Notas. " + SpokenMessages.needsDecisionKey(preferredLanguages: pt))
        let local = SpokenMessages.restNeedsTextModel(firstStep: opened, remainder: nil,
                                                      missingDecision: .localMode, preferredLanguages: en)
        #expect(local == "I opened Notas. " + SpokenMessages.localModeOnly(preferredLanguages: en))
        // With a decision model, the text model is what is missing.
        #expect(SpokenMessages.restNeedsTextModel(firstStep: opened, remainder: nil, preferredLanguages: pt)
            .contains("conecte um modelo de texto"))
    }

    @Test func theRouterSaysWhyThereIsNoDecision() async throws {
        for (reason, message) in [(SpokenMessages.DecisionProblem.notConfigured, SpokenMessages.needsDecisionKey()),
                                  (.localMode, SpokenMessages.localModeOnly())] {
            var engine = TurnRouterEngine(fastPath: FastPathEngine())
            engine.missingDecision = reason
            let now = Date()
            let request = Transcript(id: UUID(), text: "resume esse artigo em três pontos", isFinal: true, locale: "pt-BR",
                                     startedAt: now, updatedAt: now, providerID: "test")
            let decision = try await engine.route(
                transcript: request, snapshot: JevOnlyFixtures.resultsPage(), screenImage: nil, context: RouterSessionContext(sessionOpen: true),
                speculated: nil)
            guard case let .unableToDecide(said, _) = decision else {
                Issue.record("expected no decision, got \(decision)")
                continue
            }
            #expect(said == message)
        }
    }

    @Test func everyProviderWithAKeyHasAPageAndNoOtherDoes() {
        let presets = ProvidersConfiguration.defaults.providers
            + [.openAISpeechToText(), .openAITextToSpeech(), .quebraGalho(), .quebraGalhoAnthropic()]
        for entry in presets {
            let page = ProviderKeyPage.url(for: entry)
            #expect((page != nil) == (entry.secretRef != nil), "\(entry.id.rawValue)")
            #expect(page.map { $0.scheme == "https" } ?? true)
        }
        #expect(ProviderKeyPage.url(for: .chatGPTSubscription()) == nil)
        #expect(ProviderKeyPage.url(for: .openAICompatible(
            id: ProviderID(rawValue: "mine"), displayName: "Mine", baseURL: URL(fileURLWithPath: "/"), model: "m",
            secretRef: SecretRef(name: "provider.mine.apiKey"), priority: 1)) == nil)
    }

    @Test func screenRecordingCanBeLeftOff() {
        #expect(OnboardingFlow.minimumRequiredPermissions == [.accessibility, .inputMonitoring])
        #expect(OnboardingFlow.orderedPermissions.contains(.screenRecording))
    }
}
