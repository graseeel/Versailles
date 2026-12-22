import Testing
@testable import VersaillesCore

@Suite("The key at the end of a name is not part of the name")
struct ShortcutHintTests {
    @Test(arguments: [
        "Tela cheia (f)", "Tela cheia (F)", "Tela cheia(f)", "Tela cheia ( f )", "Tela cheia atalho do teclado f", "Tela cheia, atalho do teclado: f",
        "Tela cheia keyboard shortcut f", "Tela cheia Keyboard Shortcut SHIFT+n", "Tela cheia atalho do teclado SHIFT+n", "Tela cheia (SHIFT+n)",
        "Tela cheia (Ctrl + Shift + F)", "Tela cheia (cmd+f)", "Tela cheia ⌃⌘F", "Tela cheia (⌃⌘F)", "Tela cheia ⌘ F", "Tela cheia ⇧⌘→", "Tela cheia ⌘Delete",
        "Tela cheia Ctrl+F", "Tela cheia (espaço)", "Tela cheia (barra de espaço)", "Tela cheia (Space)", "Tela cheia (esc)", "Tela cheia (Enter)", "Tela cheia (←)",
        "Tela cheia (seta para a direita)", "Tela cheia (left arrow)", "Tela cheia (F1)", "Tela cheia (F12)", "Tela cheia (0)", "Tela cheia (>)", "Tela cheia (/)",
        "Tela cheia (⌘+)", "Tela cheia (f) (F11)", "Tela cheia (f) ", "Tela cheia",
    ])
    func aKeyGoes(name: String) {
        #expect(ShortcutHint.removed(from: name).trimmingCharacters(in: .whitespaces) == "Tela cheia")
    }

    @Test(arguments: [
        "Fechar (e enviar)", "Continuar (comprar)", "Reproduzir (pago)", "Continuar ($)", "Continuar (R$)", "Fechar (delete)", "Voltar (end)", "Abrir (18)", "Tocar (F13)",
        "Continuar (Ctrl+comprar)", "Continuar (⌘ comprar)", "Fechar atalho do teclado enviar", "Fechar keyboard shortcut send", "Atalho do teclado",
        "Fechar (f) e enviar", "Fechar f", "Vitamina C", "Plano A+", "Alt", "Novoctrl+f", "Fechar (e) (enviar)", "Reproduzir (HD)", "",
    ])
    func textStays(name: String) {
        #expect(ShortcutHint.removed(from: name) == name)
    }

    @Test(arguments: ["(k)", "⌘W", "Atalho do teclado k"])
    func aNameThatIsOnlyAKeySaysNothing(name: String) {
        #expect(ShortcutHint.removed(from: name).isEmpty)
    }
}
