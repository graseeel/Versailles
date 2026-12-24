import Foundation
import Testing
@testable import VersaillesCore

/// The question draws the message that goes, and whoever is beside the person reads it too. All of the data is invented.
@Suite("A secret written in words is hidden too")
struct SecretInTheQuestionTests {
    @Test(arguments: [
        ("senha: Girassol2026", "Girassol2026"), ("A senha do cofre é Girassol2026", "Girassol2026"), ("password: Sunflower2026", "Sunflower2026"),
        ("The password of the safe is Sunflower2026", "Sunflower2026"), ("482913 é o seu código de verificação", "482913"),
        ("482913 is your verification code", "482913"),
    ])
    func isNotDrawn(text: String, secret: String) {
        #expect(ConfirmationQuestion.excerpt(text, limit: 200)?.contains(secret) != true, "\(text)")
    }

    /// On the pill all of it is one line, and the secret may be alone in the next one.
    @Test(arguments: [
        ("Segue a senha:\nGirassol2026", "Girassol2026"), ("A senha do cofre é\nabacate", "abacate"), ("Here is the password:\nSunflower2026", "Sunflower2026"),
        ("The password of the safe is\navocado", "avocado"), ("Oi, Ana\nA senha é abacate\nBeijo", "abacate"), ("Hi, Ana\nThe password is avocado\nThanks", "avocado"),
    ])
    func isNotDrawnFromAnotherLine(text: String, secret: String) {
        #expect(ConfirmationQuestion.excerpt(text, limit: 200)?.contains(secret) == false, "\(text)")
    }

    /// The same words with no secret after them.
    @Test(arguments: [
        "Esqueci a senha do portal", "Qual é a senha?", "A reunião é às 10", "Li 482913 linhas do relatório",
        "I forgot the password", "What is the password?", "The meeting is at 10", "I read 482913 lines of the report",
        "O pedido 482913 é o seu", "A senha é obrigatória", "Order 482913 is yours", "The password is required",
    ])
    func theRestIsDrawnWhole(text: String) {
        #expect(ConfirmationQuestion.excerpt(text, limit: 200) == text)
    }
}
