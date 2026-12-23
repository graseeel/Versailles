import Foundation
import VersaillesCore

/// What OpenCode asks of a text request besides the key.
public enum OpenCodeSession {
    public static let header = "x-opencode-session"
    /// Random for each launch: it says nothing about the person or the Mac, and is never saved or logged.
    static let id = UUID().uuidString

    static func headers(for url: URL) -> [String: String] {
        OpenCodeRefusal.isOpenCode(url) ? [header: id] : [:]
    }
}

/// OpenCode's refusals that have an explanation of their own. The raw value takes the place of the server's text,
/// whose link carries the person's account number.
public enum OpenCodeRefusal: String, CaseIterable, Sendable {
    case noBalance = "OpenCode: no API balance"
    case goLimit = "OpenCode: Go plan limit reached"
    case modelOff = "OpenCode: model turned off in the account"

    private static let modelOffMark = "Model access is disabled"

    static func isOpenCode(_ url: URL) -> Bool { url.host?.lowercased() == "opencode.ai" }

    public init?(status: Int, body: String, url: URL) {
        guard Self.isOpenCode(url) else { return nil }
        let isGo = url.path.lowercased().hasPrefix("/inference/go/")
        switch status {
        case 402: self = isGo ? .goLimit : .noBalance
        case 429 where isGo: self = .goLimit
        case 403 where body.contains(Self.modelOffMark): self = .modelOff
        default: return nil
        }
    }

    /// The refusal behind an error that `explaining` already went through.
    public init?(_ error: any Error) {
        guard case let .http(_, preview)? = error as? VersaillesError else { return nil }
        self.init(rawValue: preview)
    }

    /// `error` from a request to `url`, without the account address and with a known refusal named.
    static func explaining(_ error: any Error, from url: URL) -> any Error {
        guard isOpenCode(url), let known = error as? VersaillesError else { return error }
        switch known {
        case let .http(status, preview):
            let refusal = OpenCodeRefusal(status: status, body: preview, url: url)
            return VersaillesError.http(status: status, bodyPreview: refusal?.rawValue ?? withoutAccount(preview))
        case let .providerUnavailable(detail):
            // An error sent in the middle of the answer has no status.
            if detail.contains(modelOffMark) { return VersaillesError.http(status: 403, bodyPreview: Self.modelOff.rawValue) }
            return VersaillesError.providerUnavailable(withoutAccount(detail))
        default:
            return error
        }
    }

    private static func withoutAccount(_ text: String) -> String {
        text.replacingOccurrences(of: #"opencode\.ai/console/[^\s"]*"#, with: "opencode.ai/console", options: .regularExpression)
    }
}
