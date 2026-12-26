import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("Input failure text")
struct InputFailureTextTests {
    @Test func everyReasonIsReadInPortugueseAndEnglish() {
        let reasons = [
            InputFailureText.windowsAsksForPassword(preferredLanguages: ["pt-BR"]),
            InputFailureText.administratorWindow(preferredLanguages: ["pt-BR"]),
            InputFailureText.textDidNotAppear(preferredLanguages: ["pt-BR"]),
        ]
        #expect(reasons[0] == "O Windows está pedindo uma senha ou uma permissão, e só você pode responder.")
        #expect(reasons[1] == "Esse programa foi aberto como administrador, e o Versailles não alcança ele.")
        #expect(reasons[2] == "O texto foi enviado, mas o campo não mostrou ele.")

        let english = [
            InputFailureText.windowsAsksForPassword(preferredLanguages: ["en-US"]),
            InputFailureText.administratorWindow(preferredLanguages: ["en-US"]),
            InputFailureText.textDidNotAppear(preferredLanguages: ["en-US"]),
        ]
        #expect(english[0] == "Windows is asking for a password or a permission, and only the person can answer.")
        #expect(english[1] == "That program was opened as administrator, and Versailles cannot reach it.")
        #expect(english[2] == "The text was sent but the field did not show it.")
    }
}
