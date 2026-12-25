import Testing
@testable import VersaillesCore

/// A title changes by itself while its page stays, and two pages may differ by a number alone.
@Suite("What of a window's title lasts as long as its page")
struct LastingTitleTests {
    private static let browser = AppRef(bundleID: "com.example.navegador", name: "Navegador", pid: 1)
    private func lasts(_ one: String, _ other: String) -> Bool {
        PageName.lastingTitle(of: one, in: Self.browser) == PageName.lastingTitle(of: other, in: Self.browser)
    }

    @Test("a count, a clock and what the browser says of the sound do not make another page", arguments: [
        ("(3) Caixa de entrada - Correio", "Caixa de entrada - Correio"), ("Inbox (1,204) - Mail", "Inbox (1,205) - Mail"), ("[9+] Conversas", "[2] Conversas"),
        ("24:59 - Foco", "24:58 - Foco"), ("Aula 1:02:03", "Aula 1:02:04"), ("Enviando 45% - Arquivos", "Enviando 46% - Arquivos"),
        ("Gatos - Site", "Gatos - Site - Reproduzindo áudio"), ("Cats - Site - Navegador - Ana", "(1) Cats - Site - Audio playing - Navegador - Ana"),
    ])
    func theSamePage(_ before: String, _ now: String) { #expect(lasts(before, now)) }

    @Test("any other number does, and so does any other word", arguments: [
        ("Pedido 2", "Pedido 3"), ("Sem título", "Sem título 2"), ("2024 Contas", "2025 Contas"), ("Sala 101 - Hotel", "Sala 102 - Hotel"),
        ("(3) Caixa de entrada", "(3) Enviados"), ("Gatos - Site", "Cachorros - Site"), ("Gatos - Site", "Gatos"),
    ])
    func anotherPage(_ before: String, _ now: String) { #expect(!lasts(before, now)) }
}
