import Foundation

/// When the samples of an utterance were heard, from the chunks they came in. Not a start and a rate: chunks are held,
/// split and lost on the way (`MicrophoneLane`).
struct UtteranceClock: Sendable {
    let rate: Double
    /// Samples up to the end of each chunk, and the stamp of its last one.
    private var marks: [(samples: Int, end: UInt64)] = []

    init(rate: Double) { self.rate = rate }

    /// `end`: `AudioChunk.hostTimeNanos`, stamped once the chunk is whole.
    mutating func append(_ samples: Int, endingAt end: UInt64) {
        marks.append(((marks.last?.samples ?? 0) + samples, end))
    }

    mutating func removeAll() { marks = [] }

    /// Nil when there is nothing to say: no samples, or one that is not of this utterance. The count of all of them is
    /// its end.
    func times(ofSamples samples: [Int]) -> [UInt64]? {
        guard !samples.isEmpty else { return nil }
        var times: [UInt64] = []
        for sample in samples {
            // Asked for every new word of a microphone that may be open for minutes.
            var low = 0, high = marks.count
            while low < high {
                let middle = (low + high) / 2
                if marks[middle].samples > sample { high = middle } else { low = middle + 1 }
            }
            guard sample >= 0, let mark = low < marks.count ? marks[low] : marks.last, mark.samples >= sample else { return nil }
            times.append(mark.end - min(mark.end, UInt64(Double(mark.samples - sample) / rate * 1e9)))
        }
        return times
    }
}
