import Foundation
import VersaillesCore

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
    /// Past it nobody can tell: the person is waiting. About 60 ms are enough for 3 s of audio, and 180 ms for 8 s.
    var limit: Duration = .milliseconds(300)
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

extension PlayedSpeech {
    /// With the recognizer the person chose, while its model is loaded.
    static func parakeet(_ provider: ParakeetSpeechToTextProvider) -> PlayedSpeech {
        PlayedSpeech { samples in await provider.readNow(samples) }
    }
}
