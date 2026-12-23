import Foundation
import os
import VersaillesCore
import VersaillesRuntime

/// Diagnostic lines for the global shortcut and the invocation it opens.
///
/// Written to standard error and to the unified log (subsystem `dev.versailles.app`, one category per area), so
/// `log show --predicate 'subsystem == "dev.versailles.app"'` still has them when macOS reopened the app itself
/// (after a permission prompt) and its standard error went nowhere. Nothing is written to a file of ours.
///
/// Callers pass fixed descriptions and state names. Never what the person said or typed, never a key they
/// pressed other than the shortcut's own modifiers, never an error's text (it can carry paths or input).
/// That is why the unified log entry is marked public.
public enum ShortcutTrace {
    public static let subsystem = "dev.versailles.app"
    private static let sink: any LogSink = StderrLogSink()
    private static let loggers = OSAllocatedUnfairLock(initialState: [String: Logger]())

    /// Who also gets each line, without its time: the agent test mode, for its report. Nobody otherwise.
    private static let observer = OSAllocatedUnfairLock<(@Sendable (_ message: String, _ category: String) -> Void)?>(initialState: nil)
    public static func observe(_ line: (@Sendable (_ message: String, _ category: String) -> Void)?) {
        observer.withLock { $0 = line }
    }

    public static func log(_ message: String, level: LogLevel = .info, category: String = "shortcut") {
        let uptime = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        let line = "t=\(uptime) \(message)"
        sink.log(level, category: category, line)
        observer.withLock { $0 }?(message, category)
        let logger = loggers.withLock { cache in
            if let logger = cache[category] { return logger }
            let logger = Logger(subsystem: subsystem, category: category)
            cache[category] = logger
            return logger
        }
        // `info` is kept in memory only and is gone by the time anyone runs `log show`: everything but the
        // per-keystroke debug lines goes out at the default level, which is stored.
        logger.log(level: osLogType(level), "\(line, privacy: .public)")
    }

    static func osLogType(_ level: LogLevel) -> OSLogType {
        switch level {
        case .debug: .debug
        case .info, .notice, .warning: .default
        case .error: .error
        }
    }

    /// The opt-in transcript lines (`TranscriptDebugLog`): written only when `Versailles.debug.logTranscripts` is
    /// true on this Mac, through `log`, so they land in the same local log. The one exception to "never what the
    /// person said" above, and only by the owner's choice on their own machine.
    public static let transcripts = TranscriptDebugLog(
        isEnabled: { UserDefaults.standard.bool(forKey: TranscriptDebugLog.defaultsKey) },
        write: { line in log(line, level: .notice, category: TranscriptDebugLog.category) }
    )

    /// The error's type and, for `VersaillesError`, its case name. Never its associated text.
    public static func describe(_ error: any Error) -> String {
        if let error = error as? VersaillesError {
            let mirror = Mirror(reflecting: error)
            return "VersaillesError.\(mirror.children.first?.label ?? String(describing: error))"
        }
        return String(describing: type(of: error))
    }
}
