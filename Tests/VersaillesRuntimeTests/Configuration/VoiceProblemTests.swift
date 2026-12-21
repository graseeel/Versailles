import Testing
import VersaillesCore
@testable import VersaillesRuntime

struct VoiceProblemTests {
    private static let all: [VoiceProblem] = [
        .noVoiceChosen,
        .permissionMissing(.microphone), .permissionMissing(.speechRecognition), .permissionMissing(.inputMonitoring),
        .appleRequiresNewerMacOS, .appleLanguageUnsupported("pt-BR"),
        .appleModelNotDownloaded("pt-BR"), .appleModelDownloadFailed("pt-BR"),
        .parakeetNotReady, .providerKeyMissing("OpenAI Speech-to-Text"), .providerDisabled("OpenAI Speech-to-Text"),
        .preparationFailed,
    ]

    @Test func everyProblemHasItsOwnShortSentenceInBothLanguages() {
        for languages in [["pt-BR"], ["en-US"]] {
            let messages = Self.all.map { $0.message(preferredLanguages: languages) }
            #expect(Set(messages).count == messages.count)
            for message in messages {
                #expect(message.count <= 130, "\(message)")
                // The old catch-all listed three suspects at once.
                #expect(!message.contains("a chave do provedor e o Monitoramento"))
            }
        }
    }

    @Test func aPermissionIsNamedInTheSystemLanguage() {
        #expect(VoiceProblem.permissionMissing(.inputMonitoring).message(preferredLanguages: ["pt-BR"])
            .contains("Monitoramento de Entrada"))
        #expect(VoiceProblem.permissionMissing(.speechRecognition).message(preferredLanguages: ["pt-BR"])
            .contains("Reconhecimento de Fala"))
        #expect(VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: ["en-US"])
            .contains("Microphone"))
    }

    @Test func theProviderIsNamedForAMissingKey() {
        let message = VoiceProblem.providerKeyMissing("Gemini").message(preferredLanguages: ["pt-BR"])
        #expect(message.contains("Gemini"))
        #expect(message.contains("chave"))
    }

    @Test func otherErrorsBecomeTheNeutralProblemAndLogReasonsAreFixedTokens() {
        #expect(VoiceProblem.describing(VersaillesError.timeout) == .preparationFailed)
        #expect(VoiceProblem.describing(VoiceProblem.parakeetNotReady) == .parakeetNotReady)
        // The log never carries a provider's name or text, only a fixed token.
        #expect(VoiceProblem.providerKeyMissing("Minha chave secreta").logReason == "provider-key-missing")
        #expect(VoiceProblem.permissionMissing(.inputMonitoring).logReason == "permission-missing:inputMonitoring")
    }
}
