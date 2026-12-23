import Foundation
import VersaillesCore

/// What became of each utterance of a run that is called by name (`AgentTestAudioMode.wake`).
///
/// What the app does is told apart by whose words it came from and not by when it happened: an action of the first
/// request may start with the second one being said already. The words are placed in the recording by their own times
/// (`Transcript.wordTimes`) or, without them, by the moment they were written.
///
/// The words stay here and in the report's `result.json`. None of this goes to the log.
public struct AgentTestCallTimeline: Sendable {
    private enum Note: Sendable {
        case called(String, brings: Bool, opened: Bool)
        case heard(String, isFinal: Bool)
        case refused(String, reason: String)
        /// A line of the listening's own log.
        case listening(String)
        case routed
        case proposed(UUID)
        case acted
        case answered
        case asked(String)
        case failed(String)
    }

    private var notes: [(atMs: Int, saidMs: Int, note: Note)] = []
    /// When the words being carried out were said.
    private var saidMs = 0
    /// The call brought its request, and the panel says it again without its times.
    private var repeatsTheCall = false

    public init() {}

    /// The listening for the name called the app. `lastWordMs`: when its last word ended.
    public mutating func called(phrase: String?, request: String?, opened: Bool, lastWordMs: Int?, atMs: Int) {
        saidMs = lastWordMs ?? atMs
        repeatsTheCall = opened && request != nil
        let words = [phrase, request].compactMap { $0 }.joined(separator: ", ")
        notes.append((atMs, saidMs, .called(words, brings: request != nil, opened: opened)))
    }

    /// The request's microphone wrote something.
    public mutating func heard(_ text: String, isFinal: Bool, lastWordMs: Int?, atMs: Int) {
        if isFinal, repeatsTheCall {
            repeatsTheCall = false
            return
        }
        let said = lastWordMs ?? atMs
        if isFinal { saidMs = said }
        notes.append((atMs, said, .heard(text, isFinal: isFinal)))
    }

    /// The listening for the name heard words and left them out.
    public mutating func refused(_ text: String, reason: String, atMs: Int) {
        notes.append((atMs, atMs, .refused(text, reason: reason)))
    }

    public mutating func listening(_ line: String, atMs: Int) { notes.append((atMs, atMs, .listening(line))) }
    public mutating func answered(atMs: Int) { notes.append((atMs, saidMs, .answered)) }
    /// What the panel showed instead of doing it.
    public mutating func failed(_ message: String, atMs: Int) { notes.append((atMs, saidMs, .failed(message))) }

    public mutating func record(_ timing: LoopTimingEvent, atMs: Int) {
        switch timing.stage {
        case .routeDecided: notes.append((atMs, saidMs, .routed))
        case .actionStarted: notes.append((atMs, saidMs, .acted))
        default: break
        }
    }

    public mutating func record(_ event: AgentEvent, atMs: Int) {
        switch event {
        case let .stepProposed(step): notes.append((atMs, saidMs, .proposed(step.id)))
        case let .confirmationRequested(request): notes.append((atMs, saidMs, .asked(request.summary)))
        default: break
        }
    }

    /// One entry per utterance of the recording. `journal`: where the action's line, already without what was typed, is.
    public func utterances(of spans: [AgentTestSpeechSpan], journal: [JournalEntry]) -> [AgentTestAudioReport.Utterance] {
        spans.enumerated().map { index, span in
            let from = index == 0 ? Int.min : span.startMs
            let window = from..<(index + 1 < spans.count ? spans[index + 1].startMs : Int.max)
            return Self.utterance(span, notes.filter { window.contains($0.saidMs) }, journal)
        }
    }

    private static func utterance(_ span: AgentTestSpeechSpan, _ notes: [(atMs: Int, saidMs: Int, note: Note)],
                                  _ journal: [JournalEntry]) -> AgentTestAudioReport.Utterance {
        var result = AgentTestAudioReport.Utterance(startMs: span.startMs, endMs: span.endMs)
        var finals: [String] = [], call: String?, partial: String?, refusal: String?
        var question: String?, failure: String?, refusedBy: String?, turnedDown: String?, ended: String?
        var steps: [UUID] = [], opened = false, acted: Int?, answered: Int?
        for (atMs, _, note) in notes {
            let afterEnd = atMs - span.endMs
            switch note {
            case let .called(words, brings, didOpen):
                call = call ?? words
                opened = opened || didOpen
                if brings { result.finalMs = result.finalMs ?? afterEnd }
            case let .heard(text, isFinal):
                if isFinal {
                    result.finalMs = result.finalMs ?? afterEnd
                    if !text.isEmpty { finals.append(text) }
                } else {
                    result.firstPartialMs = result.firstPartialMs ?? atMs - span.startMs
                    partial = text
                }
            case let .refused(text, reason): (refusal, refusedBy) = (text, reason)
            case let .listening(line):
                if turnsDown(line) { turnedDown = line } else if line.contains(" ended by=") { ended = line }
            case .routed: result.routeMs = result.routeMs ?? afterEnd
            case let .proposed(step): steps.append(step)
            case .acted: acted = acted ?? afterEnd
            case .answered: answered = answered ?? afterEnd
            case let .asked(summary): question = question ?? summary
            case let .failed(message): failure = failure ?? message
            }
        }
        let heard = ([call].compactMap { $0 } + finals).joined(separator: " ")
        result.heard = (heard.isEmpty ? refusal ?? partial : heard).map(AgentTestRedaction.clean)
        result.openedPill = opened
        result.question = question.map(AgentTestRedaction.clean)
        let entries = steps.compactMap { step in journal.first { $0.stepID == step } }
        let failed = entries.lazy.compactMap { entry -> String? in
            if case let .failed(why) = entry.outcome { why } else { nil }
        }.first
        if acted != nil || !entries.isEmpty {
            result.actions = entries.map { AgentTestRedaction.clean($0.redactedLine ?? "<unrecorded>") }
            result.action = result.actions?.first ?? "<unrecorded>"
            result.firstActionMs = acted
        } else if answered != nil {
            (result.action, result.firstActionMs) = (AgentTestAudioReport.Utterance.answer, answered)
        }
        if let failed {
            result.reason = AgentTestRedaction.clean(failure ?? failed)
        } else if result.action == nil, question == nil {
            let reason = failure ?? turnedDown ?? refusedBy.map { "the listening left the words out: \($0)" }
                ?? (heard.isEmpty ? ended ?? "the listening heard no voice" : "nothing was done with the words")
            result.reason = AgentTestRedaction.clean(reason)
        }
        return result
    }

    /// The lines with which the listening for the name says that a call goes no further.
    private static func turnsDown(_ line: String) -> Bool {
        ["call refused", "not for the assistant", "not a call", "cannot listen", "microphone unavailable"]
            .contains { line.contains($0) }
    }
}

public extension WakeSettings {
    /// These choices with the listening for the name and the open window on, for one run and never saved.
    func listeningForThisRun() -> WakeSettings {
        var settings = self
        settings.isEnabled = true
        settings.followUpEnabled = true
        return settings
    }
}
