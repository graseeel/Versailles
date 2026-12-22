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

    /// One line per utterance, for `log.txt`.
    public var summary: [String] {
        utterances.enumerated().map { index, item in
            func text(_ value: Int?) -> String { value.map { "\($0)" } ?? "-" }
            return "audio utterance \(index + 1): \(item.startMs)-\(item.endMs) ms"
                + " firstPartial=+\(text(item.firstPartialMs))(from start)"
                + " final=\(text(item.finalMs)) route=\(text(item.routeMs))"
                + " firstAction=\(text(item.firstActionMs)) (from end)"
        }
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
        return AgentTestAudioReport(
            file: options.file.lastPathComponent, mode: options.mode,
            releaseAfterMs: AgentTestAudioInput.milliseconds(options.releaseAfter),
            durationMs: recording.durationMs, utterances: utterances, transcripts: transcripts,
            stops: stops, microphone: microphone)
    }
}

/// The app's shortcut and pill, as the recorded-audio script uses them.
@MainActor
public protocol AgentTestVoiceSurface: AnyObject {
    func pressShortcut()
    func releaseShortcut()
    /// Opens the pill listening with no key held ("Ativar escuta").
    func openByTap()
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
            let spans = input.recording.speechSpans()
            // A request ends the pill: while the file still has speech to come, it is called again.
            for _ in 0..<(spans.count * 3 + 3) {
                surface.openByTap()
                try await waitUntilIdle(surface, end: end)
                if !input.hasStarted { return false }
                let now = AgentTestAudioInput.milliseconds(input.position)
                guard spans.contains(where: { $0.endMs > now }) else { break }
            }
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
