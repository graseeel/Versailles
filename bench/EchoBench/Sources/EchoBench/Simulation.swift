import Accelerate
import AVFoundation
import Foundation

/// Repeatable noise.
struct Dice {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func uniform() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / Float(1 << 24)
    }
    mutating func normal() -> Float {
        (-2 * log(max(uniform(), 1e-7))).squareRoot() * cos(2 * .pi * uniform())
    }
}

func rms(_ samples: ArraySlice<Float>) -> Float {
    guard !samples.isEmpty else { return 0 }
    return (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
}

func decibels(_ a: Float, over b: Float) -> Float { 20 * log10(max(a, 1e-9) / max(b, 1e-9)) }

/// Two first-order high-pass filters at 300 Hz.
func highPassed(_ samples: [Float]) -> [Float] {
    let smoothing = 1 - exp(-2 * Float.pi * 300 / 16_000)
    var first: Float = 0, second: Float = 0
    return samples.map { sample in
        first += smoothing * (sample - first)
        let once = sample - first
        second += smoothing * (once - second)
        return once - second
    }
}

/// Reads any audio file as 16 kHz channels.
func readAudio(_ url: URL) throws -> [[Float]] {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
    try file.read(into: input)
    guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                     channels: format.channelCount, interleaved: false) else { return [] }
    var buffer = input
    if format.sampleRate != 16_000 {
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / format.sampleRate) + 64
        guard let converter = AVAudioConverter(from: format, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        converter.primeMethod = .none
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .endOfStream : .haveData
            return pending
        }
        if let error { throw error }
        buffer = output
    }
    guard let data = buffer.floatChannelData else { return [] }
    return (0..<Int(format.channelCount)).map { Array(UnsafeBufferPointer(start: data[$0], count: Int(buffer.frameLength))) }
}

func writeAudio(_ samples: [Float], to url: URL) throws {
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count))) else { return }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
}

/// A sentence in a system voice, rendered to a file (nothing is played) and kept in `folder`.
func spoken(_ text: String, voice: String, folder: URL) throws -> [Float] {
    let name = "\(voice)-\(text)".unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
    let url = folder.appendingPathComponent("\(name).wav")
    if !FileManager.default.fileExists(atPath: url.path) {
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", voice, "-o", url.path, "--file-format=WAVE", "--data-format=LEF32@16000", text]
        try say.run()
        say.waitUntilExit()
    }
    let samples = try readAudio(url)[0]
    // Without the silence around it.
    let first = samples.firstIndex { abs($0) > 0.005 } ?? 0
    let last = samples.lastIndex { abs($0) > 0.005 } ?? samples.count - 1
    return Array(samples[first...last])
}

/// Chords, bass, drums and somebody singing or talking over them, in stereo.
struct Song {
    var left: [Float]
    var right: [Float]

    init(seconds: Double, seed: UInt64, singer: [Float]) {
        let rate: Float = 16_000, count = Int(seconds * 16_000)
        var dice = Dice(seed)
        var left = [Float](repeating: 0, count: count), right = left
        let beat = Int(rate * (0.42 + 0.16 * dice.uniform()))
        let root: Float = 98 * pow(2, floor(dice.uniform() * 8) / 12)
        let degrees: [[Float]] = [[0, 4, 7, 12], [9, 12, 16, 21], [5, 9, 12, 17], [7, 11, 14, 19]]
        // Chords: four notes with harmonics, each one somewhere between the two speakers.
        for bar in 0...(count / (4 * beat)) {
            let start = bar * 4 * beat
            for (voice, degree) in degrees[bar % 4].enumerated() {
                let pan = 0.15 + 0.7 * Float(voice) / 3
                let pitch = 2 * root * pow(2, degree / 12)
                for harmonic in 1...10 {
                    let frequency = pitch * Float(harmonic) * (1 + 0.0007 * dice.normal())
                    guard frequency < 7000 else { break }
                    let level = 0.09 / pow(Float(harmonic), 1.1), phase = 2 * .pi * dice.uniform()
                    for i in 0..<(4 * beat) where start + i < count {
                        let t = Float(i) / rate
                        let value = level * min(1, t * 60) * exp(-0.8 * t) * sin(2 * .pi * frequency * t + phase)
                        left[start + i] += (1 - pan) * value
                        right[start + i] += pan * value
                    }
                }
            }
            let low = root / 2 * pow(2, degrees[bar % 4][0] / 12)
            for step in 0..<4 {
                for i in 0..<beat where start + step * beat + i < count {
                    let t = Float(i) / rate
                    let value = 0.16 * exp(-4 * t) * (sin(2 * .pi * low * t) + 0.5 * sin(4 * .pi * low * t))
                    left[start + step * beat + i] += value
                    right[start + step * beat + i] += value
                }
            }
        }
        // Drums: kick on 1 and 3, snare on 2 and 4, hats on the eighths.
        for eighth in 0..<(2 * count / beat) {
            let start = eighth * beat / 2
            for i in 0..<(beat / 2) where start + i < count {
                let t = Float(i) / rate
                var value = 0.07 * exp(-60 * t) * dice.normal()
                left[start + i] += 0.35 * value
                right[start + i] += 0.65 * value
                value = 0
                if eighth % 4 == 0 { value = 0.35 * exp(-18 * t) * sin(2 * .pi * (55 + 60 * exp(-40 * t)) * t) }
                if eighth % 4 == 2 { value = 0.2 * exp(-22 * t) * (dice.normal() + sin(2 * .pi * 190 * t)) }
                left[start + i] += value
                right[start + i] += value
            }
        }
        if !singer.isEmpty {
            let gain = 0.16 / max(rms(singer[...]), 1e-6)
            for i in 0..<count {
                let value = gain * singer[i % singer.count]
                left[i] += 0.55 * value
                right[i] += 0.45 * value
            }
        }
        self.left = left
        self.right = right
    }
}

/// The way from one speaker to the microphone: the delay, a few near reflections and a tail that decays.
func room(delay: Double, decay: Double, seed: UInt64) -> [Float] {
    var dice = Dice(seed)
    let start = Int(delay * 16_000), tail = Int(decay * 16_000)
    var response = [Float](repeating: 0, count: start + tail)
    response[start] = 1
    for _ in 0..<8 { response[start + 4 + Int(dice.uniform() * 300)] += 0.45 * dice.normal() }
    // 60 dB of decay in `decay` seconds.
    for i in 8..<tail { response[start + i] += 0.035 * dice.normal() * exp(-6.9 * Float(i) / Float(tail)) }
    return response
}

func convolve(_ signal: [Float], _ response: [Float]) -> [Float] {
    let padded = [Float](repeating: 0, count: response.count - 1) + signal
    var output = [Float](repeating: 0, count: signal.count)
    response.withUnsafeBufferPointer { filter in
        vDSP_conv(padded, 1, filter.baseAddress! + filter.count - 1, -1, &output, 1,
                  vDSP_Length(signal.count), vDSP_Length(response.count))
    }
    return output
}

/// One request made while a song plays, with each part of the microphone apart so the canceller can be judged.
struct Scene {
    var left: [Float]
    var right: [Float]
    var microphone: [Float]
    var echo: [Float]
    var voice: [Float]
    var speech: Range<Int>

    /// `ratio`: voice over music, in dB. `lead`: seconds of music before the voice.
    init(phrase: [Float], singer: [Float], ratio: Float, lead: Double, seed: UInt64, musicLevel: Float = 0.05) {
        let rate = 16_000.0
        let start = Int(lead * rate), total = start + phrase.count + Int(0.8 * rate)
        let song = Song(seconds: Double(total) / rate + 0.1, seed: seed, singer: singer)
        left = Array(song.left[..<total])
        right = Array(song.right[..<total])
        let peak = max(left.map(abs).max() ?? 1, right.map(abs).max() ?? 1)
        left = left.map { 0.7 * $0 / peak }
        right = right.map { 0.7 * $0 / peak }

        var dice = Dice(seed &+ 77)
        let delay = 0.03 + 0.2 * Double(dice.uniform()), decay = 0.25 + 0.15 * Double(dice.uniform())
        // Small speakers: little bass, and they saturate a little.
        func speaker(_ channel: [Float]) -> [Float] {
            var low: Float = 0
            return channel.map { sample in
                low += 0.07 * (sample - low)
                return tanh(1.2 * (sample - low)) / 1.2
            }
        }
        let a = convolve(speaker(left), room(delay: delay, decay: decay, seed: seed &+ 1))
        let b = convolve(speaker(right), room(delay: delay + 0.0004, decay: decay, seed: seed &+ 2))
        echo = zip(a, b).map { $0 + 0.8 * $1 }
        let level = musicLevel / max(rms(echo[start / 2..<total]), 1e-6)
        echo = echo.map { $0 * level }

        voice = [Float](repeating: 0, count: total)
        voice.replaceSubrange(start..<start + phrase.count, with: phrase)
        voice = convolve(voice, room(delay: 0.001, decay: 0.25, seed: seed &+ 3))
        speech = start..<start + phrase.count
        let wanted = rms(echo[speech]) * pow(10, ratio / 20) / max(rms(voice[speech]), 1e-6)
        voice = voice.map { $0 * wanted }
        microphone = zip(echo, voice).map { $0 + $1 + 0.003 * dice.normal() }
    }
}
