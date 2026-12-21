import Foundation
import VersaillesCore

/// Why a saved key could not be read. A read failure is never the same as "no key saved":
/// the person has to see the reason and what to do.
///
/// Built from the `VersaillesError.system(operation: "keychain.*", code:)` the platform store
/// throws. The codes are macOS keychain `OSStatus` values; they carry no secret material.
public enum SecretAccessProblem: Hashable, Sendable {
    /// The key was saved by another build of the app and macOS ties it to that build
    /// (`errSecAuthFailed` -25293, `errSecInvalidOwnerEdit` -25244).
    case savedByAnotherBuild(code: Int32)
    /// macOS refused to ask now: keychain locked or a session without a screen
    /// (`errSecInteractionNotAllowed` -25308, `errSecNoDefaultKeychain` -25307).
    case keychainUnavailable(code: Int32)
    /// The person cancelled a keychain request (`errSecUserCanceled` -128).
    case cancelled(code: Int32)
    /// Any other keychain failure.
    case other(code: Int32)

    public init?(error: any Error) {
        guard case let .system(operation, code) = error as? VersaillesError,
              operation.hasPrefix("keychain.") else { return nil }
        self.init(code: code)
    }

    public init(code: Int32) {
        switch code {
        case -25293, -25244: self = .savedByAnotherBuild(code: code)
        case -25308, -25307: self = .keychainUnavailable(code: code)
        case -128: self = .cancelled(code: code)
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
    public var shortLabelPtBR: String {
        switch self {
        case .savedByAnotherBuild: return "Chave de outra versão"
        case .keychainUnavailable: return "Chaves trancadas"
        case .cancelled, .other: return "Sem acesso à chave"
        }
    }

    /// Full explanation with what to do. Never contains the key.
    public var messagePtBR: String {
        switch self {
        case .savedByAnotherBuild:
            return "A chave está salva nas Chaves do macOS, mas foi gravada por outra versão do Versailles, "
                + "e o macOS não deixa esta versão lê-la sem a sua senha. Cole a chave de novo em Ajustes › "
                + "Provedores: ela passa a valer para esta versão. (Chaves, código \(code))"
        case .keychainUnavailable:
            return "O macOS não liberou as Chaves agora (Chaves trancadas ou sessão sem tela). Desbloqueie o "
                + "Mac e abra o Versailles de novo; a chave salva continua lá. (Chaves, código \(code))"
        case .cancelled:
            return "O pedido de acesso às Chaves foi cancelado; a chave salva continua lá. Abra o Versailles "
                + "de novo para tentar outra vez. (Chaves, código \(code))"
        case .other:
            return "Não foi possível ler a chave nas Chaves do macOS; ela pode continuar salva. "
                + "(Chaves, código \(code))"
        }
    }
}
