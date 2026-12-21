import Testing
@testable import VersaillesMac

@Suite("DemoFailurePresentation")
struct DemoFailurePresentationTests {
    @Test func everyFailureHasDistinctActionablePortugueseMessage() {
        #expect(DemoFailurePresentation.missingShortcut.contains("Salve o atalho"))
        #expect(DemoFailurePresentation.missingPermissions.contains("Ajustes do Sistema"))
        #expect(DemoFailurePresentation.message(for: .actionDidNotRun)?.hasPrefix("A ação não rodou.") == true)
        #expect(DemoFailurePresentation.message(for: .actionFailed)?.hasPrefix("A ação rodou, mas a Calculadora não abriu.") == true)
        #expect(DemoFailurePresentation.message(for: .succeeded) == nil)
    }

    @Test func failureMessagesDoNotBlendCauses() {
        let messages = [
            DemoFailurePresentation.missingShortcut,
            DemoFailurePresentation.missingPermissions,
            DemoFailurePresentation.message(for: .actionDidNotRun) ?? "",
            DemoFailurePresentation.message(for: .actionFailed) ?? "",
        ]
        #expect(Set(messages).count == 4)
        #expect(!messages.contains("Teste interrompido ou indisponível. Confira as permissões e tente de novo."))
    }
}
