import Foundation
import VersaillesCore
import VersaillesRuntime

/// Redacted diagnostic lines (planner calls, blocked steps, interrupts, timings).
/// Ids, times and tags only — redaction, stderr output and writes to the bounded `trace.log`
/// in `%LOCALAPPDATA%\Versailles` all happen on a background utility queue so audio and
/// keyboard paths never block.
enum WindowsTrace {
    private static let file = open(in: FailureLogStore.defaultDirectory())

    /// `suite`: whose settings have the privacy option, read again at each line. Nil: the app's.
    static func open(in directory: URL, suite: String? = nil) -> TraceLogFile {
        TraceLogFile(directoryURL: directory, isEnabled: {
            (suite.flatMap { UserDefaults(suiteName: $0) } ?? .standard).bool(forKey: FailureLogStore.defaultsKey)
        })
    }

    static func log(_ line: String) {
        file.append(line) { formatted in
            // A GUI launch has no stderr: `write(_:)` traps there, the throwing form only fails.
            try? FileHandle.standardError.write(contentsOf: Data("[versailles] \(formatted)\n".utf8))
        }
    }

    /// What the Mac writes as a request goes: its states, the verb of each action and why it stopped. Never the words.
    static func line(of event: AgentEvent) -> String? {
        func verb(_ step: ActionStep) -> Substring { (try? step.action.line)?.split(separator: " ").first ?? "?" }
        return switch event {
        case let .stateChanged(state): "session state=\(state.rawValue)"
        case let .stepProposed(step): "step start action=\(verb(step)) origin=\(step.loggedOrigin)"
        case let .failure(error): "session failure kind=\(TextModelCallReport.kind(of: error))"
        case let .stepFinished(step, .failed(reason)):
            "step failed action=\(verb(step)) origin=\(step.loggedOrigin) reason=\(reason.prefix(200))"
        default: nil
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
