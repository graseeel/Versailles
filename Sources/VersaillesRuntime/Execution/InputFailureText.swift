import Foundation

/// The plain reasons input did not happen, in the language of the person.
public enum InputFailureText: Sendable {
    public static func windowsAsksForPassword(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O Windows está pedindo uma senha ou uma permissão, e só você pode responder.",
                "Windows is asking for a password or a permission, and only the person can answer.",
                preferredLanguages: preferredLanguages)
    }

    public static func administratorWindow(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("Esse programa foi aberto como administrador, e o Versailles não alcança ele.",
                "That program was opened as administrator, and Versailles cannot reach it.",
                preferredLanguages: preferredLanguages)
    }

    public static func textDidNotAppear(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O texto foi enviado, mas o campo não mostrou ele.",
                "The text was sent but the field did not show it.",
                preferredLanguages: preferredLanguages)
    }
}
