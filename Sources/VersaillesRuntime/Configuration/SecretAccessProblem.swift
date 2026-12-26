import Foundation
import VersaillesCore

/// Why a saved key could not be read. A read failure is never the same as "no key saved":
/// the person has to see the reason and what to do.
///
/// Built from the `VersaillesError.system(operation:code:)` the platform store throws: a macOS keychain `OSStatus` under
/// `keychain.*`, a Windows Credential Manager error under `credential.*`. The first are negative and the second are not,
/// so a code says by itself which it is. They carry no secret material.
public enum SecretAccessProblem: Hashable, Sendable {
    /// The key was saved by another build of the app and macOS ties it to that build
    /// (`errSecAuthFailed` -25293, `errSecInvalidOwnerEdit` -25244).
    case savedByAnotherBuild(code: Int32)
    /// The system refused to ask now: keychain locked or a session without a screen
    /// (`errSecInteractionNotAllowed` -25308, `errSecNoDefaultKeychain` -25307), or, on Windows, a logon session with no
    /// Credential Manager (`ERROR_NO_SUCH_LOGON_SESSION` 1312).
    case keychainUnavailable(code: Int32)
    /// The person cancelled the request (`errSecUserCanceled` -128, `ERROR_CANCELLED` 1223).
    case cancelled(code: Int32)
    /// Any other failure.
    case other(code: Int32)

    public init?(error: any Error) {
        guard case let .system(operation, code) = error as? VersaillesError,
              operation.hasPrefix("keychain.") || operation.hasPrefix("credential.") else { return nil }
        self.init(code: code)
    }

    public init(code: Int32) {
        switch code {
        case -25293, -25244: self = .savedByAnotherBuild(code: code)
        case -25308, -25307, 1312: self = .keychainUnavailable(code: code)
        case -128, 1223: self = .cancelled(code: code)
        default: self = .other(code: code)
        }
    }

    public var code: Int32 {
        switch self {
        case let .savedByAnotherBuild(code), let .keychainUnavailable(code), let .cancelled(code), let .other(code):
            return code
        }
    }

    /// Short label for a provider row.
    public var shortLabelPtBR: String { shortLabel() }

    public func shortLabel(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        func say(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: preferredLanguages) }
        switch self {
        case .savedByAnotherBuild: return say("Chave de outra versão", "Key from another version")
        case .keychainUnavailable:
            return system == .mac ? say("Chaves trancadas", "Keychain locked") : say("Cofre fechado", "Vault closed")
        case .cancelled, .other: return say("Sem acesso à chave", "No access to the key")
        }
    }

    /// Full explanation with what to do. Never contains the key.
    public var messagePtBR: String { message() }

    public func message(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        func say(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: preferredLanguages) }
        switch system {
        case .mac: return messageOnAMac(say)
        case .windows: return messageOnWindows(say)
        case .linux: return messageOnLinux(say)
        }
    }

    private func messageOnAMac(_ say: (String, String) -> String) -> String {
        switch self {
        case .savedByAnotherBuild:
            return say(
                "A chave está salva nas Chaves do macOS, mas foi gravada por outra versão do Versailles, "
                    + "e o macOS não deixa esta versão lê-la sem a sua senha. Cole a chave de novo em Ajustes › "
                    + "Provedores: ela passa a valer para esta versão. (Chaves, código \(code))",
                "The key is saved in the macOS keychain, but another version of Versailles saved it, and macOS "
                    + "won't let this version read it without your password. Paste the key again in Settings › "
                    + "Providers to use it with this version. (Keychain, code \(code))")
        case .keychainUnavailable:
            return say(
                "O macOS não liberou as Chaves agora (Chaves trancadas ou sessão sem tela). Desbloqueie o "
                    + "Mac e abra o Versailles de novo; a chave salva continua lá. (Chaves, código \(code))",
                "macOS didn't allow access to the keychain right now (it's locked, or the session has no screen). "
                    + "Unlock your Mac and open Versailles again; the saved key is still there. (Keychain, code \(code))")
        case .cancelled:
            return say(
                "O pedido de acesso às Chaves foi cancelado; a chave salva continua lá. Abra o Versailles "
                    + "de novo para tentar outra vez. (Chaves, código \(code))",
                "The keychain access request was canceled; the saved key is still there. Open Versailles again "
                    + "to retry. (Keychain, code \(code))")
        case .other:
            return say(
                "Não foi possível ler a chave nas Chaves do macOS; ela pode continuar salva. "
                    + "(Chaves, código \(code))",
                "The key couldn't be read from the macOS keychain; it may still be saved. (Keychain, code \(code))")
        }
    }

    /// The keyring of the desktop keeps the key for the person, not for a build of the app, and opens when they sign in.
    private func messageOnLinux(_ say: (String, String) -> String) -> String {
        switch self {
        case .savedByAnotherBuild, .other:
            return say("Não foi possível ler a chave no chaveiro do sistema; ela pode continuar salva. (código \(code))",
                       "The key couldn't be read from the system keyring; it may still be saved. (code \(code))")
        case .keychainUnavailable:
            return say(
                "O chaveiro do sistema não abriu agora. Desbloqueie-o e abra o Versailles de novo; a chave salva continua lá. (código \(code))",
                "The system keyring didn't open right now. Unlock it and open Versailles again; the saved key is still there. (code \(code))")
        case .cancelled:
            return say(
                "O pedido de acesso ao chaveiro foi cancelado; a chave salva continua lá. Abra o Versailles de novo para tentar outra vez. (código \(code))",
                "The request to open the keyring was canceled; the saved key is still there. Open Versailles again to retry. (code \(code))")
        }
    }

    /// Windows keeps a credential for its account, not for a build of the app.
    private func messageOnWindows(_ say: (String, String) -> String) -> String {
        switch self {
        case .savedByAnotherBuild:
            return say("Não foi possível ler a chave salva. Cole a chave de novo em Configurações › Provedores. (código \(code))",
                       "The saved key couldn't be read. Paste the key again in Settings › Providers. (code \(code))")
        case .keychainUnavailable:
            return say(
                "O Windows não liberou o Gerenciador de Credenciais agora. Saia da sua conta do Windows, entre de novo e abra o "
                    + "Versailles; a chave salva continua lá. (código \(code))",
                "Windows didn't allow access to Credential Manager right now. Sign out of Windows, sign in again and open "
                    + "Versailles; the saved key is still there. (code \(code))")
        case .cancelled:
            return say(
                "O pedido de acesso ao Gerenciador de Credenciais foi cancelado; a chave salva continua lá. Abra o Versailles "
                    + "de novo para tentar outra vez. (código \(code))",
                "The request to Credential Manager was canceled; the saved key is still there. Open Versailles again to retry. (code \(code))")
        case .other:
            return say(
                "Não foi possível ler a chave no Gerenciador de Credenciais; ela pode continuar salva. (código \(code))",
                "The key couldn't be read from Credential Manager; it may still be saved. (code \(code))")
        }
    }
}
