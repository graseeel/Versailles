import Foundation
import VersaillesCore

/// What this computer plays, taken out of what a microphone hears, and who said the words left in it: the canceller and the
/// proof of the Mac layer, joined here as its `MusicFilter` joins them there. The blocks come from one thread.
final class PlayedSound: @unchecked Sendable {
    static let block = EchoCanceller.blockSize
    private static let nanosPerBlock = UInt64(Double(block) / EchoCanceller.sampleRate * 1e9)

    /// Made when something plays for the first time.
    private lazy var room = EchoRoom(EchoCanceller())
    private let evidence = VoiceEvidence()
    /// While something plays.
    private var speech: CleanSpeech?
    private var loudspeaker = 0
    /// Zeros are only silence after a sound.
    private var hasPlayed = false

    /// One block of the microphone, and what comes out for it: itself with nothing playing, and otherwise one of some blocks
    /// before, clean. `reference`, `volume` and `loudspeaker`: ``versailles_linux_audio_compared_callback``.
    func take(_ heard: UnsafeBufferPointer<Int16>, reference: (left: [Float], right: [Float])?, volume: Float, loudspeaker: Int,
              now: UInt64) -> [Float] {
        let samples = heard.map { Float($0) / 32_768 }
        guard loudspeaker != 0 else {
            guard let last = speech?.finish() else { return samples }
            speech = nil
            evidence.sent(last.count, endingAt: Double(now - Self.nanosPerBlock))
            return last.flatMap(\.samples) + samples
        }
        if loudspeaker != self.loudspeaker {
            if self.loudspeaker != 0 { room.forget() }
            self.loudspeaker = loudspeaker
        }
        if !hasPlayed, let reference { hasPlayed = reference.left.contains { $0 != 0 } || reference.right.contains { $0 != 0 } }
        let speech = speech ?? CleanSpeech(room: room, rehearses: false, evidence: evidence)
        self.speech = speech
        let ready = speech.take(.init(microphone: samples, reference: reference, referenceWorks: hasPlayed, volume: volume))
        evidence.sent(ready.count, endingAt: Double(now))
        return ready.flatMap(\.samples)
    }

    /// Who said `words`, heard over what this computer plays, by when each was (`Transcript.wordTimes`): first what the sound shows,
    /// and when that is not enough, whether they are the words that were playing, which `read` writes down. The rules are the ones
    /// of `MusicFilter.whoSaid` in the Mac layer. Nil when nobody can tell.
    func whoSaid(_ words: String, at times: [UInt64]?, read: ParakeetHearing?) async -> MeasuredVoice? {
        guard let times, !times.isEmpty else { return nil }
        let reading = evidence.reading(ofWordsAt: times), knowsTheDelay = evidence.knowsTheDelay(ofWordsAt: times)
        // Of a sound that comes out later than the canceller follows, what is left is all of it.
        if let measured = reading.origin.measured, knowsTheDelay || measured == .silence { return measured }
        let known = knowsTheDelay ? reading.rhythm : nil
        let found = known == nil ? evidence.delay(ofWordsAt: times) : nil
        let late = knowsTheDelay ? 0 : found?.seconds, rhythm = known ?? found?.rhythm
        let before = late == nil ? PlayedWords.beforeWhenLate : PlayedWords.before
        guard let read, let played = evidence.played(around: times.map { $0 - min($0, UInt64((late ?? 0) * 1e9)) }, lead: before + Self.margin,
                                                     trail: PlayedWords.after, needsTheLead: late == nil),
              let said = try? await read(played.samples) else { return nil }
        let spoken = said.text.isEmpty ? [] : SpokenWord.words(
            of: said.text, times: said.wordMarks.map { played.start + (late ?? 0) + Double($0) / EchoCanceller.sampleRate })
        guard let comparison = PlayedWords.compare(SpokenWord.words(of: words, times: times.map { Double($0) / 1e9 }), played: spoken,
                                                   before: before) else { return nil }
        WindowsTrace.log("voice: words compared=\(comparison.compared) origin=\(comparison.origin) rhythm=\(rhythm.map { String(format: "%.2f", $0) } ?? "?")")
        switch comparison.origin {
        case .loudspeaker: return .loudspeaker
        case .partly: return .partly
        // One word may be the played one written another way ("OK" for "Okay").
        case .room where comparison.compared < 2 && !comparison.isOneClearWord && !spoken.isEmpty: return .partly
        // Asked over what has no words too, unlike on the Mac: this reader wrote nothing of some pieces of a film, whose own words
        // had a rhythm of 0.7 to 0.9 with it. Nobody's over music went above 0.3.
        case .room: return VoiceEvidence.isSomebody(rhythm: rhythm, knowsTheDelay: knowsTheDelay, words: comparison.compared) ? .room : .partly
        }
    }

    /// Seconds more of what played: a word that starts right at its edge is not understood.
    private static let margin = 0.2
}
