import Foundation
import VersaillesRuntime

/// What macOS does when Fn (🌐) is pressed on its own: System Settings › Keyboard › "Press 🌐 key to".
/// Read only. Versailles explains the conflict and never changes the setting.
enum FnKeyUsage: Equatable {
    case inputSource, emoji, dictation, nothing
    /// Never set, so macOS picks a default that depends on the keyboard and the input sources.
    case unknown

    init(preference: Int?) {
        switch preference {
        case 0: self = .nothing
        case 1: self = .inputSource
        case 2: self = .emoji
        case 3: self = .dictation
        default: self = .unknown
        }
    }

    static func current() -> FnKeyUsage {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        return FnKeyUsage(preference: CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int)
    }

    /// Shown with a shortcut that uses Fn. Menu names match macOS.
    var notice: String? {
        let conflict: String
        switch self {
        case .nothing: return nil
        case .inputSource: conflict = appText("O macOS usa a tecla 🌐 (Fn) para alterar o layout de teclado.", "macOS uses the 🌐 (Fn) key to change the input source.")
        case .emoji: conflict = appText("O macOS usa a tecla 🌐 (Fn) para mostrar emojis e símbolos.", "macOS uses the 🌐 (Fn) key to show emoji and symbols.")
        case .dictation: conflict = appText("O macOS usa a tecla 🌐 (Fn) duas vezes para iniciar o ditado.", "macOS uses the 🌐 (Fn) key pressed twice to start Dictation.")
        case .unknown: conflict = appText("O macOS pode usar a tecla 🌐 (Fn) para emojis, ditado ou troca de idioma.", "macOS may use the 🌐 (Fn) key for emoji, Dictation, or switching languages.")
        }
        return conflict + appText(
            " Se atrapalhar, abra Ajustes do Sistema › Teclado e, em “Pressionar a tecla 🌐 para”, escolha “Não Fazer Nada”.",
            " If it gets in the way, open System Settings › Keyboard and, under “Press 🌐 key to”, choose “Do Nothing”.")
    }
}
