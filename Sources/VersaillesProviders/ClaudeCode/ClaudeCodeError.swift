import Foundation
import VersaillesCore

/// Why a request that uses the person's own Claude plan, through the Claude Code they installed, could not go ahead.
///
/// The app never sees the Claude login: these cases come from what the `claude` program itself says (its exit, its
/// `auth status`, the `error` field of its stream), never from reading a credential.
public enum ClaudeCodeError: Error, Hashable, Sendable {
    /// The person has not accepted the risk notice: the provider does not run at all.
    case riskNotAccepted
    /// No `claude` program was found in the usual places nor in the login shell's PATH.
    case notInstalled
    /// Claude Code is installed but not signed in, or its login expired.
    case signInRequired
    /// The plan's usage limit was reached.
    case usageLimitReached
    /// Anthropic's service failed or was overloaded; the login is still good.
    case temporarilyUnavailable
    /// The `claude` process ended (crashed, was killed or closed its output) before the answer was complete.
    case processEnded
    /// The answer stopped before its end, or came in a shape that could not be read.
    case incompleteResponse
    /// Claude Code refused this request (an unknown model, for example); repeating it cannot help.
    case requestRejected

    /// Message for the pill and the settings, in the system language (Portuguese or English).
    public func message(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        let pt = preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
        let settings = SystemNames.on(system).settings
        switch self {
        case .riskNotAccepted:
            if system == .windows {
                return pt
                    ? "Para usar a sua assinatura do Claude, ligue o Claude em \(settings) › Provedores e aceite o aviso."
                    : "To use your Claude subscription, turn on Claude in Settings › Providers and accept the notice."
            }
            return pt
                ? "Para usar a sua assinatura do Claude, aceite antes o aviso em \(settings) › Provedores."
                : "To use your Claude subscription, first accept the notice in Settings › Providers."
        case .notInstalled:
            return pt
                ? "O Claude Code não está instalado. Instale com o comando que está em claude.com/claude-code e tente de novo."
                : "Claude Code is not installed. Install it with the command shown at claude.com/claude-code and try again."
        case .signInRequired:
            if system == .windows {
                return pt
                    ? "O Claude Code não está conectado. Abra o Terminal ou o PowerShell, rode claude uma vez e entre na sua conta."
                    : "Claude Code is not signed in. Open Terminal or PowerShell, run claude once and sign in to your account."
            }
            return pt
                ? "O Claude Code não está conectado. Abra o Terminal, rode claude uma vez e entre na sua conta."
                : "Claude Code is not signed in. Open Terminal, run claude once and sign in to your account."
        case .usageLimitReached:
            return pt
                ? "Você chegou ao limite de uso do seu plano do Claude. Espere o limite renovar ou use outro provedor."
                : "You reached your Claude plan's usage limit. Wait for it to reset or use another provider."
        case .temporarilyUnavailable:
            return pt
                ? "O Claude está indisponível agora. Tente de novo em instantes."
                : "Claude is unavailable right now. Try again in a moment."
        case .processEnded:
            return pt
                ? "O Claude Code fechou antes de terminar a resposta. Tente de novo."
                : "Claude Code closed before finishing the answer. Try again."
        case .incompleteResponse:
            return pt
                ? "O Claude interrompeu a resposta antes do fim. Tente de novo."
                : "Claude stopped the answer before the end. Try again."
        case .requestRejected:
            return pt
                ? "O Claude Code recusou o pedido. Confira o modelo escolhido em \(settings) › Provedores."
                : "Claude Code refused the request. Check the chosen model in Settings › Providers."
        }
    }

    /// Whether the next text model in the person's list may take the request: true for every case that says this
    /// provider cannot answer now. A cancellation is never one of these.
    public var movesToNextProvider: Bool { true }
}

extension ClaudeCodeError: LocalizedError, CustomStringConvertible {
    /// The session loop shows errors it does not know through `String(describing:)`.
    public var description: String { message() }
    public var errorDescription: String? { message() }
}
