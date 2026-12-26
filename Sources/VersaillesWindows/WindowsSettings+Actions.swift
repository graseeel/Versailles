import Foundation
import VersaillesCore
import VersaillesRuntime

/// Actions: how it types, and where it acts.
extension WindowsSettings {
    func takeActions(_ id: String, _ value: String) -> Taken {
        switch id {
        case "typing": TypingMode(rawValue: value).map { TypingSettings(mode: $0).save(to: defaults) }
        case "visibility": ActionVisibility(rawValue: value).map { ActionVisibilitySettings(visibility: $0).save(to: defaults) }
        default: return .elsewhere
        }
        return .shown
    }

    var actionsPage: [SettingsLine] {
        let typing = TypingSettings.load(from: defaults).mode, visibility = ActionVisibilitySettings.load(from: defaults).visibility
        return [
            .page(.actions, title: text("Ações", "Actions")),
            .group(text("Como escrever", "How to type")),
            option("typing", TypingMode.fastTyping, now: typing, factory: TypingSettings.defaultMode, text("Digitar rápido", "Type quickly"),
                   text("Escreve na tela em ritmo rápido para você acompanhar o texto aparecendo.",
                        "Types on screen at a fast pace so you can watch the text appear.")),
            option("typing", TypingMode.paste, now: typing, factory: TypingSettings.defaultMode, text("Só colar", "Paste only"),
                   text("Insere o texto de uma vez, sem digitar nem alterar sua área de transferência.",
                        "Inserts the text all at once, without typing or changing your clipboard.")),
            .note(text("Textos acima de 800 caracteres e programas que bloqueiam a inserção entram de uma vez pelo teclado.",
                       "Text longer than 800 characters, and programs that block insertion, get the text all at once from the keyboard.")),
            .group(text("Onde agir", "Where to act")),
            option("visibility", ActionVisibility.foreground, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Agir na frente da tela", "Act in the foreground"),
                   text("Traz o programa para a frente e mostra o cursor azul antes de clicar.",
                        "Brings the program to the front and shows the blue pointer before clicking.")),
            option("visibility", ActionVisibility.background, now: visibility, factory: ActionVisibilitySettings.defaultVisibility,
                   text("Preferir segundo plano", "Prefer the background"),
                   text("Age sem tirar o foco da sua janela nem mostrar o cursor sempre que possível.",
                        "Acts without taking focus from your window or showing the pointer whenever possible.")),
            .note(text("Se a ação precisar de teclado ou mouse, o programa vem para a frente. Mexer no mouse ou teclado pausa o Versailles.",
                       "If an action needs the keyboard or mouse, the program comes to the front. Using the mouse or keyboard pauses Versailles.")),
        ]
    }
}
