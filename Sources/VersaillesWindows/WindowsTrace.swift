import Foundation
import VersaillesRuntime

/// Redacted diagnostic lines (planner calls, blocked steps, interrupts, timings).
/// Ids, times and tags only — redaction, stderr output and writes to the bounded `trace.log`
/// in `%LOCALAPPDATA%\Versailles` all happen on a background utility queue so audio and
/// keyboard paths never block.
enum WindowsTrace {
    private static let file = TraceLogFile(directoryURL: FailureLogStore.defaultDirectory())

    static func log(_ line: String) {
        file.append(line) { formatted in
            // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
            try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(formatted)\n".utf8))
        }
    }

    static func removeAllFiles() {
        file.removeAllFiles()
    }

    /// Waits for lines already accepted, before a test report reads the raw log.
    static func flush() {
        file.flush()
    }
}
