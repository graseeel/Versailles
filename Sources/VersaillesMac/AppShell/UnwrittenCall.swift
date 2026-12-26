import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the request's microphone hears of a call whose request the wake listening did not write: all of it, from the name on.
/// The words are read as that listening reads them (`WakePhraseDetector.evaluate`), so the same sentence is a request, or a
/// mention, whoever wrote it. Without a request in them nothing is said and the pill goes on waiting; what is said next is
/// heard as always. When the sound of the call did not reach this microphone, everything is.
public struct UnwrittenCall: Sendable {
    private enum Stage { case call, request, late, over }
    private let names: WakePhraseDetector
    private let isInTheSound: @Sendable () -> Bool
    private let requestWithoutTheName: (@Sendable (Transcript) -> String?)?
    private var stage: Stage?

    /// `isInTheSound`: whether the microphone started inside the call (`MicrophoneTail.gaveTheCall`); asked at the first words.
    /// `requestWithoutTheName`: for a call by the sound of the name, which may be written as something else here too.
    public init(names: WakePhraseDetector, isInTheSound: @escaping @Sendable () -> Bool,
                requestWithoutTheName: (@Sendable (Transcript) -> String?)? = nil) {
        self.requestWithoutTheName = requestWithoutTheName
        self.names = names
        self.isInTheSound = isInTheSound
    }

    mutating func take(_ event: VoiceEvent) -> [VoiceEvent] {
        switch event {
        case .transcript, .userSpeechStarted, .endpointReached: if stage == nil { stage = isInTheSound() ? .call : .over }
        default: return [event]
        }
        guard stage != .over else { return [event] }
        switch event {
        case let .transcript(transcript):
            guard transcript.isFinal || stage != .late else { return [] }
            guard let request = request(in: transcript) else { return [] }
            let before = stage
            // The recognizer closed the utterance first, and its final text came after.
            stage = before == .late ? .over : .request
            return (before == .request ? [] : [.userSpeechStarted]) + [.transcript(request)] + (before == .late ? [.endpointReached] : [])
        case .userSpeechStarted:
            // The name is no request yet. After the end of the call, somebody speaks.
            guard stage == .late else { return [] }
            stage = .over
            return [event]
        case .endpointReached:
            defer { stage = stage == .request ? .over : .late }
            return stage == .request ? [event] : []
        default:
            return [event]
        }
    }

    /// What `transcript` asks, as the voice will read it; nil when it brings no request of a call, or the call is not in this sound.
    func words(of transcript: Transcript) -> String? { isInTheSound() ? request(in: transcript)?.text : nil }

    private func request(in transcript: Transcript) -> Transcript? {
        var said = transcript
        if case .match(_, let request?) = names.evaluate(transcript.text, isFinal: transcript.isFinal) {
            said.text = withoutTheName(transcript.text) ?? request
        } else if transcript.isFinal, !names.onlyMentionsTheName(transcript.text), let request = requestWithoutTheName?(transcript) {
            said.text = request
        } else {
            return nil
        }
        // Of the words that are left, and the end of the last.
        let left = said.text.split(whereSeparator: \.isWhitespace).count
        if let times = said.wordTimes, times.count > left + 1 { said.wordTimes = times.suffix(left + 1) }
        return said
    }

    /// The name goes as it does from any request; nil for one said twice, or that only the settings know.
    private func withoutTheName(_ text: String) -> String? {
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: .default)
        guard stripped.hasWakeWord, let rest = stripped.originalRemainder, names.evaluate(rest, isFinal: true) == .noMatch else { return nil }
        return rest
    }
}
