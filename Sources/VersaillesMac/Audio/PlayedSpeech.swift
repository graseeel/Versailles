import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Writes down what this Mac was playing, to compare it with the words of the microphone (``PlayedWords``). The audio
/// stays in memory, and the words go nowhere.
struct PlayedSpeech: Sendable {
    /// `times`: the seconds from the start of the audio where each word starts, and then where the last one ends.
    struct Reading: Sendable {
        var text: String
        var times: [Double]
    }

    /// Nil when it cannot be read now.
    var read: @Sendable (_ samples: [Float]) async -> Reading?
    /// Whether questions may come from now on: a recognizer that takes long to get ready waits prepared.
    var keepReady: @Sendable (Bool) -> Void = { _ in }
    /// Fewer words that say something than these, though not among the played ones, are no proof of somebody near, except one
    /// long word (``PlayedWords/Comparison/isOneClearWord``).
    var wordsForProof = 1
    /// Past it nobody can tell. The person is waiting, but would rather wait than not be heard: about 90 ms are enough
    /// for 3 s of audio, and a busy Mac takes some times that.
    var limit: Duration = .milliseconds(600)
    /// A word that starts right at the edge of the audio is not understood: seconds more of it.
    static let margin = 0.2

    /// With `start`, the seconds of the first sample on the clock of the words. Empty when nobody speaks in it.
    func words(in samples: [Float], startingAt start: Double) async -> [SpokenWord]? {
        // Not a task group: it would wait for a reading that cannot be stopped.
        let (answers, answer) = AsyncStream<Reading?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reading = Task(priority: .userInitiated) { [read] in
            answer.yield(await read(samples))
            answer.finish()
        }
        let waiting = Task { [limit] in
            try? await Task.sleep(for: limit)
            answer.finish()
        }
        defer {
            reading.cancel()
            waiting.cancel()
        }
        for await said in answers {
            guard let said else { return nil }
            return said.text.isEmpty ? [] : SpokenWord.words(of: said.text, times: said.times.map { start + $0 })
        }
        return nil
    }
}

/// A recognizer of this computer that also reads what is only in memory.
protocol PlayedSpeechReading: SpeechToTextProvider {
    /// 16 kHz audio, only if the model is loaded: a comparison is not worth loading it. Nil if it is not, or on a failure.
    func readNow(_ samples: [Float]) async -> PlayedSpeech.Reading?
}

extension PlayedSpeech {
    static func parakeet(_ provider: any PlayedSpeechReading) -> PlayedSpeech {
        PlayedSpeech { samples in await provider.readNow(samples) }
    }
}

#if canImport(Speech)
extension ParakeetSpeechToTextProvider: PlayedSpeechReading {}

extension PlayedSpeech {
    /// `words`: what the recognizer of the microphone leans toward.
    static func apple(leaningToward words: @escaping @Sendable () -> [String]) -> PlayedSpeech? {
        guard #available(macOS 26, *) else { return nil }
        let speech = ApplePlayedSpeech(locale: { WakeSettings.recognizerLocale() }, words: words)
        // Of what the canceller leaves of a video it often makes a "Sim." or a "Não.", which would answer a question.
        return PlayedSpeech(read: { await speech.read($0) }, keepReady: { speech.keepReady($0) }, wordsForProof: 2)
    }
}
#endif
