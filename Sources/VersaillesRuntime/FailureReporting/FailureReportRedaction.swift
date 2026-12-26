import Foundation
import VersaillesCore

/// Conservative, single-line redaction for failure logs and user-supplied report text.
///
/// This builds on `Redactor` and `PrivacyRedactor`; it never accepts speech transcripts,
/// screen contents or accessibility values as input. Callers must supply only a short,
/// non-sensitive error summary. Free text is additionally truncated and stripped of
/// control characters so one entry cannot forge another log line.
public enum FailureReportRedaction: Sendable {
    public static let maximumMessageCharacters = 500
    public static let maximumCommentCharacters = 2_000

    private static let longNumberPattern = #"(?<![A-Za-z0-9])[0-9][0-9 .()\/\-]{5,}[0-9](?![A-Za-z0-9])"#
    private static let homePathPattern = #"(?i)(?<![A-Za-z0-9_:])(?:~/|[A-Za-z]:[\\/]|/|\\\\)[^\s]*"#
    private static let fileURLPattern = #"(?i)\bfile://[^\s]+"#
    private static let fileNamePattern = #"(?i)(?<![A-Za-z0-9_])[^\s/\\:]+\.[A-Z][A-Z0-9]{1,9}\b"#
    private static let longTokenPattern = #"(?<![A-Za-z0-9])[A-Za-z0-9_\-]{24,}={0,2}(?![A-Za-z0-9])"#
    private static let sensitiveContentPattern = #"(?i)\b(?:speech|spoken|transcript|transcription|typed|typing|user[ _-]?input|window[ _-]?title|screen[ _-]?content|screen[ _-]?text|file[ _-]?name|filename|file[ _-]?path|fala|transcrição|digitado|digitação|digitei|texto digitado|título da janela|titulo da janela|conteúdo da tela|conteudo da tela|nome do arquivo|caminho do arquivo)\b\s*(?::|=|\b(?:senha|password|texto|text|conteúdo|conteudo|title|título|titulo|arquivo|file)\b)\s*[^\n\r]*"#
    private static let assignedSecretPattern = #"(?i)(\b(?:senha|password|chave|segredo|secret|token|api[_-]?key)\b\s*(?::|=|\b(?:é|is|era|was)\b)\s*)(\"[^\"]*\"|'[^']*'|[^\s,;]+)"#
    private static let directSecretPattern = #"(?i)(\b(?:senha|password|chave|segredo|secret|token)\b\s+)(?!(?:é|is|era|was)\b)(\"[^\"]*\"|'[^']*'|[^\s,;]+)"#
    private static let macModelPattern = #"^(?:Mac|MacBook|MacBookAir|MacBookPro|Macmini|MacPro|iMac|iMacPro|MacStudio|Xserve)[0-9]{1,2},[0-9]{1,4}$"#

    /// Home folders from the environment (`USERPROFILE` on Windows, `HOME` everywhere else), longest first.
    public static func currentHomeDirectories(environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        var seen: Set<String> = []
        return ["USERPROFILE", "HOME"]
            .compactMap { environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.replacingOccurrences(of: #"[\\/]+$"#, with: "", options: .regularExpression) }
            .filter { $0.count >= 4 && seen.insert($0.lowercased()).inserted }
            .sorted { $0.count > $1.count }
    }

    /// Redacts a short diagnostic message and makes it safe for one log line.
    public static func message(_ text: String) -> String {
        message(text, homeDirectories: currentHomeDirectories())
    }

    /// Redacts a short diagnostic message using explicit home folders (for tests).
    public static func message(_ text: String, homeDirectories: [String]) -> String {
        if contains(pattern: sensitiveContentPattern, in: text) {
            return "<redacted-content>"
        }
        return sanitized(text, limit: maximumMessageCharacters, homeDirectories: homeDirectories)
    }

    /// Redacts the optional comment shown to and sent by the person.
    public static func comment(_ text: String) -> String {
        comment(text, homeDirectories: currentHomeDirectories())
    }

    /// Redacts the optional comment using explicit home folders (for tests).
    public static func comment(_ text: String, homeDirectories: [String]) -> String {
        if contains(pattern: sensitiveContentPattern, in: text) {
            return "<redacted-content>"
        }
        return sanitized(text, limit: maximumCommentCharacters, homeDirectories: homeDirectories)
    }

    /// Redacts a stable area or error-code label without accepting arbitrary prose.
    public static func label(_ text: String, limit: Int = 80) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let allowed = singleLine.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-" || scalar == "_"
                ? Character(scalar)
                : "_"
        }
        return String(String(allowed).prefix(max(0, limit)))
    }

    /// Accepts only a hardware model identifier such as `Mac16,1`, never a serial number.
    public static func macModel(_ text: String) -> String? {
        contains(pattern: macModelPattern, in: text) ? text : nil
    }

    /// Replaces real home folder paths first, because the generic path regex stops at a space (e.g. `C:\Users\Ana Maria`).
    private static func replacingHomeDirectories(_ text: String, homeDirectories: [String]) -> String {
        var working = text
        for home in homeDirectories.sorted(by: { $0.count > $1.count }) {
            let trimmed = home.replacingOccurrences(of: #"[\\/]+$"#, with: "", options: .regularExpression)
            guard trimmed.count >= 4 else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            guard !parts.isEmpty else { continue }
            let leading = (trimmed.hasPrefix("/") || trimmed.hasPrefix("\\")) ? #"(?:[/\\]|%2F)"# : ""
            let joined = parts.map { part in
                NSRegularExpression.escapedPattern(for: part)
                    .replacingOccurrences(of: " ", with: #"(?: |%20)"#)
            }.joined(separator: #"(?:[/\\]|%2F)"#)
            let pattern = "(?i)" + leading + joined + #"(?:(?:[/\\]|%2F)[^\s"'<>|]*)?"#
            working = replacing(pattern: pattern, template: "~/<redacted>", in: working)
        }
        return working
    }

    private static func sanitized(_ text: String, limit: Int, homeDirectories: [String]) -> String {
        guard !contains(pattern: sensitiveContentPattern, in: text) else { return "<redacted-content>" }
        var working = text
        working = working.replacingOccurrences(of: "\r", with: " ")
        working = working.replacingOccurrences(of: "\n", with: " ")
        working = String(working.unicodeScalars.map { scalar -> Character in
            scalar == "\t" ? " " : (CharacterSet.controlCharacters.contains(scalar) ? "\u{FFFD}" : Character(scalar))
        })
        working = replacingHomeDirectories(working, homeDirectories: homeDirectories)
        working = replacing(pattern: fileURLPattern, template: "<redacted-file-url>", in: working)
        working = replacing(pattern: homePathPattern, template: "~/<redacted>", in: working)
        working = replacing(pattern: fileNamePattern, template: "<redacted-file>", in: working)
        working = replacing(pattern: assignedSecretPattern, template: "$1<redacted>", in: working)
        working = replacing(pattern: directSecretPattern, template: "$1<redacted>", in: working)
        working = Redactor.redact(working)

        var configuration = PrivacyRedactionConfiguration.default
        configuration.enabledCategories.formUnion([
            .emailAddress, .phoneNumber, .postalAddress, .governmentID, .monetaryAmount, .personName,
        ])
        working = PrivacyRedactor(configuration: configuration).redactText(working).text
        working = replacing(pattern: longNumberPattern, template: "<redacted-number>", in: working)
        working = replacing(pattern: longTokenPattern, template: "<redacted-token>", in: working)
        working = working.replacingOccurrences(of: "  ", with: " ")
        return String(working.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max(0, limit)))
    }

    private static func replacing(pattern: String, template: String, in text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return "<redacted>"
        }
        return regex.stringByReplacingMatches(
            in: text,
            range: NSRange(text.startIndex..<text.endIndex, in: text),
            withTemplate: template
        )
    }

    private static func contains(pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return true }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text)) != nil
    }
}
