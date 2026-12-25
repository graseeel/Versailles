import Foundation
import VersaillesRuntime

/// Redacted diagnostic lines (planner calls, blocked steps, interrupts, timings).
/// Ids, times and tags only — every line passes through `FailureReportRedaction` before
/// going to stderr (safe in GUI apps) and to the bounded `trace.log` in `%LOCALAPPDATA%\Versailles`.
enum WindowsTrace {
    private static let file = TraceLogFile(directoryURL: FailureLogStore.defaultDirectory())

    static func log(_ line: String) {
        let formatted = file.format(line)
        // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
        try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(formatted)\n".utf8))
        file.appendFormatted(formatted)
    }
}
