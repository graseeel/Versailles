import Foundation

/// The severity of a portable log entry.
public enum LogLevel: String, CaseIterable, Hashable, Codable, Sendable {
    case debug
    case info
    case notice
    case warning
    case error
}

/// A destination for portable structured-by-category log messages.
public protocol LogSink: Sendable {
    /// Writes one message at a level and category.
    func log(_ level: LogLevel, category: String, _ message: String)
}

/// A portable log sink that writes one UTF-8 line per entry to standard error.
public struct StderrLogSink: LogSink, Hashable, Sendable {
    public init() {}

    public func log(_ level: LogLevel, category: String, _ message: String) {
        let line = Self.formattedLine(level: level, category: category, message: message)
        if let data = line.data(using: .utf8) {
            #if os(Windows)
            // A program with windows has no standard error there, and `write(_:)` would end it.
            try? FileHandle.standardError.write(contentsOf: data)
            #else
            FileHandle.standardError.write(data)
            #endif
        }
    }

    /// Formats one single-line entry, redacting common secrets and escaping embedded line breaks.
    static func formattedLine(level: LogLevel, category: String, message: String) -> String {
        "[\(level.rawValue)] [\(escapedLogField(category))] \(escapedLogField(message))\n"
    }

    private static func escapedLogField(_ text: String) -> String {
        Redactor.redact(text)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

/// Redacts credentials and truncates HTTP bodies before they can enter logs or errors.
public enum Redactor: Sendable {
    /// Redacts common credential and secret shapes without truncating the input.
    public static func redact(_ text: String) -> String {
        rules.reduce(text) { text, rule in
            rule.shape.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: rule.template)
        }
    }

    /// Applied in this order. Built once: every log line goes through all of them, often on the main thread.
    private static let rules: [(shape: NSRegularExpression, template: String)] = [
        (#"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#,
         "<redacted-private-key>"),
        (#"\b([a-z][a-z0-9+.\-]*)://[^\s:/@]+:[^\s@]+@"#,
         "$1://<redacted>@"),
        (#"(?i)\"([^\"]*(?:api[_\-]?key|key|token|secret|password|passwd|pwd|authorization|auth|cookie|bearer|basic)[^\"]*)\"\s*:\s*(\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'|-?[0-9]+(?:\.[0-9]+)?|true|false|null)"#,
         "\"$1\":\"<redacted>\""),
        (#"(?i)'([^']*(?:api[_\-]?key|key|token|secret|password|passwd|pwd|authorization|auth|cookie|bearer|basic)[^']*)'\s*:\s*(\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'|-?[0-9]+(?:\.[0-9]+)?|true|false|null)"#,
         "'$1':'<redacted>'"),
        (#"(?i)(^|[\s?&;,{\[\(])([A-Za-z0-9_.\-]*(?:api[_\-]?key|key|token|secret|password|passwd|pwd|authorization|auth|cookie|bearer|basic)[A-Za-z0-9_.\-]*)\s*=\s*(\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'|[^\s&;,}\]\)]+)"#,
         "$1$2=<redacted>"),
        (#"(?i)\b(Bearer|Basic|Token)(?!\s*=)\s+[A-Za-z0-9._~+/=\-]+"#,
         "$1 <redacted>"),
        (#"(?i)(^|[\s{,;\[\(])([A-Za-z0-9_.\-]*(?:authorization|auth))\s*:(?!\s*(?:Bearer|Basic|Token)\s+<redacted>)[^\r\n]+"#,
         "$1$2: <redacted>"),
        (#"(?i)(^|[\s{,;\[\(])([A-Za-z0-9_.\-]*(?:api[_\-]?key|key|token|secret|password|passwd|pwd|cookie|bearer|basic)[A-Za-z0-9_.\-]*)\s*:\s*(\"(?:[^\"\\]|\\.)*\"|'(?:[^'\\]|\\.)*'|[^\s,;\]\)}]+)"#,
         "$1$2: <redacted>"),
        (#"\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\b"#,
         "<redacted-jwt>"),
        (#"(sk-ant-[A-Za-z0-9_\-]{8,}|sk-or-[A-Za-z0-9_\-]{8,}|sk-proj-[A-Za-z0-9_\-]{8,}|sk-live-[A-Za-z0-9_\-]{8,}|sk_live_[A-Za-z0-9]{8,}|rk_live_[A-Za-z0-9]{8,}|sk-[A-Za-z0-9_\-]{8,}|github_pat_[A-Za-z0-9_]{8,}|gh[opusra]_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_\-]{8,}|hf_[A-Za-z0-9]{8,}|npm_[A-Za-z0-9]{8,}|pypi-[A-Za-z0-9_\-]{8,}|AIza[0-9A-Za-z_\-]{8,}|(?:AKIA|ASIA)[0-9A-Z]{8,}|xox[baprs]-[A-Za-z0-9\-]{8,}|gsk_[A-Za-z0-9_\-]{8,}|xai-[A-Za-z0-9_\-]{8,})"#,
         "<redacted>"),
    ].compactMap { pattern, template in (try? NSRegularExpression(pattern: pattern)).map { ($0, template) } }

    /// Redacts common secret shapes, then truncates the body to the requested character limit.
    public static func httpBodyPreview(_ body: String, limit: Int = 300) -> String {
        String(redact(body).prefix(max(0, limit)))
    }
}
