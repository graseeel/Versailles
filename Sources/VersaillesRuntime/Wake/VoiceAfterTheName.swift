import VersaillesCore

/// Whether the voice went on after the name, told from the sound. A recognizer that writes only the name often gives that
/// one word all it heard, the request included, so its times cannot tell.
enum VoiceAfterTheName {
    /// The silence between the name and a request said in one breath is longer than this, and the ones inside a name shorter.
    static let shortestPause = 0.08
    /// A click, a bump and a short breath are shorter than any request.
    static let shortestRequest = 0.2
    /// How long each letter of the names takes, at least and at most.
    static let letter = (fastest: 0.035, slowest: 0.1)
    private static let window = 0.02

    /// The first sound of the call. Nil when nobody went on talking after `names`, the text written of it.
    static func startOfTheCall(in chunks: [AudioChunk], after names: String, voiceAbove level: Float) -> UInt64? {
        var windows: [(start: UInt64, isVoice: Bool)] = []
        for chunk in chunks {
            let samples = ChunkRMSLevel.samples(of: chunk), seconds = WakePreRollBuffer.seconds(of: chunk)
            let count = max(1, Int((seconds / window).rounded()))
            let began = chunk.hostTimeNanos - min(chunk.hostTimeNanos, UInt64(seconds * 1e9))
            for index in 0..<count {
                let part = samples[index * samples.count / count..<(index + 1) * samples.count / count]
                windows.append((began + UInt64(Double(index) * window * 1e9), ChunkRMSLevel.rms(of: part) > level))
            }
        }
        guard let first = windows.firstIndex(where: \.isVoice) else { return nil }
        let letters = Double(names.count(where: \.isLetter)), quiet = Int((shortestPause / window).rounded())
        func isPause(_ index: Int) -> Bool {
            index + quiet <= windows.count && !windows[index..<index + quiet].contains(where: \.isVoice)
        }
        // The name ends at its first silence, or, with none, as over music, where the slowest one would.
        var end = first + Int(letters * letter.fastest / window)
        let latest = first + Int(letters * letter.slowest / window)
        while end < latest, !isPause(end) { end += 1 }
        guard end < windows.count else { return nil }
        // The longest stretch of voice: clicks one after the other are no request.
        var stretch = 0, longest = 0
        for index in windows.indices[end...] {
            stretch = isPause(index) ? 0 : stretch + (windows[index].isVoice ? 1 : 0)
            longest = max(longest, stretch)
        }
        return Double(longest) * window > shortestRequest - 0.001 ? windows[first].start : nil
    }
}
