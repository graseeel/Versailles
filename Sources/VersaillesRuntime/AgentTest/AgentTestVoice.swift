import Foundation
import VersaillesCore

/// What a recorded-audio run measured. All instants are milliseconds into the recording.
public struct AgentTestAudioReport: Hashable, Codable, Sendable {
    public struct Heard: Hashable, Codable, Sendable {
        public var atMs: Int
        public var isFinal: Bool
        public var text: String
    }

    /// One utterance. `firstPartialMs` counts from its start; the other three count from its end, and are
    /// negative when that happened while the person was still talking.
    public struct Utterance: Hashable, Codable, Sendable {
        public var startMs: Int
        public var endMs: Int
        public var firstPartialMs: Int?
        public var finalMs: Int?
        public var routeMs: Int?
        public var firstActionMs: Int?
    }

    /// The shortcut coming up, in a run that held it, with the time from there to what followed. The request ends at the
    /// release and not where the voice stopped: what the recording goes on with after the voice is the person still
    /// holding the key, and is no delay of the app's. Nil where nothing came after it (an early clause had already run).
    public struct Release: Hashable, Codable, Sendable {
        public var atMs: Int
        public var finalMs: Int?
        public var routeMs: Int?
        public var firstActionMs: Int?
    }

    /// An interruption, with the time from the end of the latest utterance to it.
    public struct Stop: Hashable, Codable, Sendable {
        public var atMs: Int
        public var source: String
        public var afterSpeechEndMs: Int?
    }

    public var file: String
    public var mode: AgentTestAudioMode
    public var releaseAfterMs: Int
    public var durationMs: Int
    public var utterances: [Utterance]
    public var transcripts: [Heard]
    public var stops: [Stop]
    public var microphone: [AgentTestSpeechSpan]
    /// Nil when the shortcut was not held.
    public var release: Release?

    /// The last utterance goes on to the end of the file: a sound as loud as a voice (music) may hide where it stopped,
    /// and a time counted from there says little.
    public var endOfSpeechMayBeHidden: Bool { utterances.last.map { durationMs - $0.endMs < 40 } ?? false }

    /// One line per utterance, and one for the release, for `log.txt`.
    public var summary: [String] {
        func text(_ value: Int?) -> String { value.map { "\($0)" } ?? "-" }
        var lines = utterances.enumerated().map { index, item in
            "audio utterance \(index + 1): \(item.startMs)-\(item.endMs) ms"
                + " firstPartial=+\(text(item.firstPartialMs))(from start)"
                + " final=\(text(item.finalMs)) route=\(text(item.routeMs))"
                + " firstAction=\(text(item.firstActionMs)) (from end)"
        }
        if let release {
            lines.append("audio release: \(release.atMs) ms final=\(text(release.finalMs)) route=\(text(release.routeMs))"
                + " firstAction=\(text(release.firstActionMs)) (from release)")
        }
        if endOfSpeechMayBeHidden { lines.append("audio end of speech: the sound goes on to the end of the file and may hide it") }
        return lines
    }
}

/// Collects what happens during a recorded-audio run. An event belongs to the latest utterance that had
/// started when it happened.
public struct AgentTestVoiceTimeline: Sendable {
    public private(set) var transcripts: [AgentTestAudioReport.Heard] = []
    private var routes: [Int] = []
    private var actions: [Int] = []
    private var interruptions: [(atMs: Int, source: String)] = []

    public init() {}

    public var routed: Bool { !routes.isEmpty }

    public mutating func heard(_ text: String, isFinal: Bool, atMs: Int) {
        transcripts.append(.init(atMs: atMs, isFinal: isFinal, text: text))
    }

    public mutating func record(_ timing: LoopTimingEvent, atMs: Int) {
        switch timing.stage {
        case .routeDecided: routes.append(atMs)
        case .actionStarted: actions.append(atMs)
        default: break
        }
    }

    public mutating func record(_ event: AgentEvent, atMs: Int) {
        guard case let .interrupted(source) = event else { return }
        interruptions.append((atMs, source.rawValue))
    }

    public func report(options: AgentTestAudioOptions, recording: AgentTestWAV,
                       microphone: [AgentTestSpeechSpan]) -> AgentTestAudioReport {
        let spans = recording.speechSpans()
        let utterances = spans.enumerated().map { index, span in
            let next = index + 1 < spans.count ? spans[index + 1].startMs : Int.max
            let window = span.startMs..<next
            let heard = transcripts.filter { window.contains($0.atMs) }
            return AgentTestAudioReport.Utterance(
                startMs: span.startMs, endMs: span.endMs,
                firstPartialMs: heard.first { !$0.isFinal }.map { $0.atMs - span.startMs },
                finalMs: heard.first { $0.isFinal }.map { $0.atMs - span.endMs },
                routeMs: routes.first { window.contains($0) }.map { $0 - span.endMs },
                firstActionMs: actions.first { window.contains($0) }.map { $0 - span.endMs })
        }
        let stops = interruptions.map { stop in
            AgentTestAudioReport.Stop(atMs: stop.atMs, source: stop.source,
                                      afterSpeechEndMs: spans.last { $0.startMs <= stop.atMs }
                                          .map { stop.atMs - $0.endMs })
        }
        // In a run that holds the shortcut, the microphone closes when it comes up.
        let release = (options.mode == .hold ? microphone.last?.endMs : nil).map { up in
            AgentTestAudioReport.Release(
                atMs: up, finalMs: transcripts.first { $0.isFinal && $0.atMs >= up }.map { $0.atMs - up },
                routeMs: routes.first { $0 >= up }.map { $0 - up }, firstActionMs: actions.first { $0 >= up }.map { $0 - up })
        }
        return AgentTestAudioReport(
            file: options.file.lastPathComponent, mode: options.mode,
            releaseAfterMs: AgentTestAudioInput.milliseconds(options.releaseAfter),
            durationMs: recording.durationMs, utterances: utterances, transcripts: transcripts,
            stops: stops, microphone: microphone, release: release)
    }
}

/// The app's shortcut and pill, as the recorded-audio script uses them.
@MainActor
public protocol AgentTestVoiceSurface: AnyObject {
    func pressShortcut()
    func releaseShortcut()
    /// The menu's "Ativar escuta": listening with no key held.
    func activateListening()
    /// Nothing open and nothing being prepared.
    var isIdle: Bool { get }
    /// Open but with no request running.
    func isQuiet() async -> Bool
    func close()
}

/// Presses, waits and releases around the recording, as a person would.
@MainActor
public struct AgentTestVoiceScript {
    /// Quiet time after the end of the file before a pill that is still only listening is closed.
    static let settle = Duration.seconds(4)
    private static let poll = Duration.milliseconds(20)

    private let options: AgentTestAudioOptions
    private let input: AgentTestAudioInput
    private let pause: @Sendable (Duration) async throws -> Void

    public init(options: AgentTestAudioOptions, input: AgentTestAudioInput,
                pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.options = options
        self.input = input
        self.pause = pause
    }

    /// Returns `false` when the microphone never opened.
    public func run(on surface: any AgentTestVoiceSurface) async throws -> Bool {
        let end = Duration.milliseconds(input.recording.durationMs)
        switch options.mode {
        case .hold:
            surface.pressShortcut()
            while !input.hasStarted {
                if surface.isIdle { return false }
                try await pause(Self.poll)
            }
            while input.position < end + options.releaseAfter, !surface.isIdle { try await pause(Self.poll) }
            surface.releaseShortcut()
            try await waitUntilIdle(surface, end: end + options.releaseAfter)
        case .open:
            // Once, as a person would: the listening stays open by itself. Were the pill to close halfway, the rest
            // of the file goes unheard, and the report shows it.
            surface.activateListening()
            try await waitUntilIdle(surface, end: end)
            if !input.hasStarted { return false }
        }
        return true
    }

    private func waitUntilIdle(_ surface: any AgentTestVoiceSurface, end: Duration) async throws {
        var quietSince: Duration?
        while !surface.isIdle {
            let now = input.position
            if now >= end, await surface.isQuiet() {
                let since = quietSince ?? now
                quietSince = since
                if now - since >= Self.settle {
                    surface.close()
                    quietSince = nil
                }
            } else {
                quietSince = nil
            }
            try await pause(Self.poll)
        }
    }
}
