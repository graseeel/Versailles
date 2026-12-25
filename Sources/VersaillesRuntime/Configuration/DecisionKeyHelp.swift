import Foundation
import VersaillesCore
import VersaillesProviders

/// What Settings says while no key decides: where one comes from, and what works without it.
public enum DecisionKeyHelp {
    public enum Missing: Equatable, Sendable { case key, keyBesideText }

    /// Where a decision key comes from.
    public static let sources: [(name: String, entry: ConfiguredProvider)] = [
        ("Jev", .jev()), ("Gemini", .geminiDecision()), ("OpenCode", .openCodeDecision()), ("QuebraGalho", .quebraGalhoDecision()),
    ]

    /// What the tab says about the decision key, or nil when there is one, or when a saved one could not be read
    /// (that has its own message).
    public static func missing(in group: ProviderFunctionGroup, keyPresent: Bool, keyUnreadable: Bool) -> Missing? {
        guard !keyPresent, !keyUnreadable else { return nil }
        switch group {
        case .decision: return .key
        case .text: return .keyBesideText
        case .voice: return nil
        }
    }

    public static func text(
        _ missing: Missing, preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        // An app that is always there, by the name the person sees.
        let app = system == .windows ? ("Bloco de Notas", "Notepad") : ("Notas", "Notes")
        return switch missing {
        case .key:
            appText("Para entender pedidos, o Versailles precisa de uma chave do Jev, Gemini, OpenCode ou QuebraGalho. Sem ela, só comandos simples funcionam, como “abre o \(app.0)”.",
                    "To understand requests, Versailles needs a key from Jev, Gemini, OpenCode, or QuebraGalho. Without one, only simple commands work, like “open \(app.1)”.",
                    preferredLanguages: preferredLanguages)
        case .keyBesideText:
            appText("Um modelo de texto sozinho não basta: falta a chave de decisão, do Jev, Gemini, OpenCode ou QuebraGalho.",
                    "A text model alone is not enough: the decision key, from Jev, Gemini, OpenCode, or QuebraGalho, is missing.",
                    preferredLanguages: preferredLanguages)
        }
    }

    public static func geminiFreeTier(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        appText("O Gemini tem nível grátis. Nele, o Google pode usar o que você envia, inclusive imagens da tela, para melhorar os produtos dele.",
                "Gemini has a free tier. On it, Google may use what you send, including screen images, to improve its products.",
                preferredLanguages: preferredLanguages)
    }
}
