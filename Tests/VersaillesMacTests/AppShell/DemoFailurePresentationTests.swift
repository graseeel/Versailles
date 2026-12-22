import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("DemoFailurePresentation")
struct DemoFailurePresentationTests {
    @Test func everyFailureHasDistinctActionableMessage() {
        #expect(DemoFailurePresentation.missingShortcut.contains(appText("Salve o atalho", "Save the shortcut")))
        #expect(DemoFailurePresentation.missingPermissions.contains(appText("Ajustes do Sistema", "System Settings")))
        #expect(DemoFailurePresentation.message(for: .actionDidNotRun)?.hasPrefix(appText("A ação não rodou.", "The action didn't run.")) == true)
        #expect(DemoFailurePresentation.message(for: .actionFailed)?.hasPrefix(appText("A ação rodou, mas a Calculadora não abriu.", "The action ran, but Calculator didn't open.")) == true)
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
