import Foundation
import VersaillesCore

/// Writes what was heard, and the text each stage received, to the app's local log: only on a machine where the
/// `UserDefaults` bool `Versailles.debug.logTranscripts` is true. There is no switch for it on the screen.
///
/// Off (the default), nothing of what the person said is written: every other log line keeps carrying sizes,
/// kinds and times only. On, the lines go to the same local sink as the rest of the app's log (standard error and
/// the unified log of this Mac): nothing leaves the machine, nothing is sent with a failure report.
///
/// Turn it on: `defaults write dev.versailles.app Versailles.debug.logTranscripts -bool true`.
public struct TranscriptDebugLog: Sendable {
    /// The `UserDefaults` key.
    public static let defaultsKey = "Versailles.debug.logTranscripts"
    /// The log category of these lines.
    public static let category = "transcript"

    /// Where a text went.
    public enum Stage: String, Sendable, CaseIterable {
        /// The final text of one utterance, as the recognizer wrote it.
        case final
        /// A clause said while the shortcut was held, run as a turn of its own.
        case clause
        /// The text the local grammar (FastPath) read for a turn.
        case grammar
        /// Words of an open conversation that were not taken for a request.
        case discarded
        /// The request text that went to the planner.
        case planner
        /// What the listening for the name heard and did not take for a call.
        case wake
    }

    private let isEnabled: @Sendable () -> Bool
    private let write: @Sendable (Stage, _ text: String, _ reason: String?) -> Void

    /// - Parameters:
    ///   - isEnabled: read at every line, so turning the key on or off applies to the next utterance.
    ///   - write: the app's local log.
    public init(isEnabled: @escaping @Sendable () -> Bool, write: @escaping @Sendable (String) -> Void) {
        self.isEnabled = isEnabled
        self.write = { write(Self.line($0, $1, reason: $2)) }
    }

    /// The same switch, with the stage and reason separate so a platform can keep counts without the words.
    public init(isEnabled: @escaping @Sendable () -> Bool,
                writing: @escaping @Sendable (Stage, _ text: String, _ reason: String?) -> Void) {
        self.isEnabled = isEnabled
        self.write = writing
    }

    /// Hands each text over instead of writing it (the agent test mode, with a recording for a microphone).
    public init(handingOver: @escaping @Sendable (Stage, _ text: String, _ reason: String?) -> Void) {
        isEnabled = { true }
        write = handingOver
    }

    /// Reads the switch from `defaults` and writes to `sink` under `category`.
    public init(defaults: UserDefaults = .standard, sink: any LogSink) {
        let box = DefaultsBox(defaults)
        self.init(isEnabled: { box.bool(forKey: Self.defaultsKey) },
                  write: { sink.log(.notice, category: Self.category, $0) })
    }

    /// Never writes.
    public static let disabled = TranscriptDebugLog(isEnabled: { false }, write: { _ in })

    /// Whether lines are written now.
    public var enabled: Bool { isEnabled() }

    /// Writes one line for `text` at `stage`, when the switch is on; nothing otherwise.
    /// `reason`: why it went there, a word of the code and never of the person.
    public func record(_ stage: Stage, _ text: String, reason: String? = nil) {
        guard isEnabled() else { return }
        write(stage, text, reason)
    }

    /// `transcript stage=planner chars=24 text="abre as notas no meu Mac"`: the text on one line, quotes and line
    /// breaks escaped, so one utterance is always one line of the log.
    public static func line(_ stage: Stage, _ text: String, reason: String? = nil) -> String {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "transcript stage=\(stage.rawValue)\(reason.map { " by=\($0)" } ?? "") chars=\(text.count) text=\"\(escaped)\""
    }
}

/// `UserDefaults` is documented as thread-safe; it is only read here.
private final class DefaultsBox: @unchecked Sendable {
    private let defaults: UserDefaults

    init(_ defaults: UserDefaults) {
        self.defaults = defaults
    }

    func bool(forKey key: String) -> Bool {
        defaults.bool(forKey: key)
    }
}
