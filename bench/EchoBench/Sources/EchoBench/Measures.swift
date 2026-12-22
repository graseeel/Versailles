import Foundation

/// What the canceller did to one scene, using the parts the simulation knows apart.
struct Measures {
    /// Music taken out before the voice and during it, in dB.
    var before: Float
    var during: Float
    /// Blocks with `personSpeaking` while there was only music, and while there was a voice (0...1).
    var falseVoice: Float
    var foundVoice: Float
    /// Seconds of music until 10 dB came out and stayed out for 0.3 s (nil: never).
    var learned: Double?

    init(scene: Scene, result: Cancelled) {
        let count = result.reports.count * 256
        // What is left of the music: the output without the voice and the room's noise.
        var left = [Float](repeating: 0, count: count)
        for i in 0..<count { left[i] = result.output[i] - (scene.microphone[i] - scene.echo[i]) }
        let speech = scene.speech.lowerBound..<min(scene.speech.upperBound, count)
        let ahead = max(0, speech.lowerBound - 8_000)..<speech.lowerBound
        before = decibels(rms(scene.echo[ahead]), over: rms(left[ahead]))
        during = decibels(rms(scene.echo[speech]), over: rms(left[speech]))
        let first = speech.lowerBound / 256, last = speech.upperBound / 256
        let quiet = result.reports[..<first], talking = result.reports[(first + 4)..<last]
        falseVoice = Float(quiet.count { $0.personSpeaking }) / Float(max(1, quiet.count))
        foundVoice = Float(talking.count { $0.personSpeaking }) / Float(max(1, talking.count))
        let window = 4_800
        learned = stride(from: 0, to: max(1, speech.lowerBound - window), by: 800).first { at in
            decibels(rms(scene.echo[at..<at + window]), over: rms(left[at..<at + window])) > 10
        }.map { Double($0) / 16_000 }
    }
}
