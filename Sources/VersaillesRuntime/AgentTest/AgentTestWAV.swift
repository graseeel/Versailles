import Foundation
import VersaillesCore

/// How a recording takes the microphone's place.
public enum AgentTestAudioMode: String, Hashable, Codable, Sendable {
    /// Like holding the shortcut: pressed at the start of the file, released at its end.
    case hold
    /// Like the microphone opened by itself: silence ends each request, and the file may hold several.
    case open
    /// The room of an ordinary day: the app waits for its name, and the file may call it, go on without the name in the
    /// window that stays open, or say what is not for it.
    case wake
}

public struct AgentTestAudioOptions: Hashable, Sendable {
    public var file: URL
    public var mode: AgentTestAudioMode
    /// Hold only: how long after the end of the file the shortcut is released.
    public var releaseAfter: Duration
    /// The voice that writes the requests, for this run; nil is the one chosen in the settings.
    public var voice: SpeechEngineOption?

    public init(file: URL, mode: AgentTestAudioMode, releaseAfter: Duration = .zero, voice: SpeechEngineOption? = nil) {
        self.voice = voice
        self.file = file
        self.mode = mode
        self.releaseAfter = releaseAfter
    }
}

/// One stretch of sound in the recording, found by its energy.
public struct AgentTestSpeechSpan: Hashable, Codable, Sendable {
    public var startMs: Int
    public var endMs: Int

    public init(startMs: Int, endMs: Int) {
        self.startMs = startMs
        self.endMs = endMs
    }
}

/// A WAV file as the microphone would hand it over: 16 kHz mono PCM16.
public struct AgentTestWAV: Hashable, Sendable {
    public static let sampleRate = 16_000
    public static let maximumSeconds = 600

    public var samples: [Int16]

    public init(samples: [Int16]) {
        self.samples = samples
    }

    public var durationMs: Int { samples.count * 1000 / Self.sampleRate }

    public static func load(_ url: URL) throws -> AgentTestWAV {
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw refused("cannot read the file")
        }
        return try decode(data)
    }

    private static func refused(_ reason: String) -> VersaillesError {
        .invalidInput("audio file is not a readable PCM WAV: \(reason)")
    }

    public static func decode(_ data: Data) throws -> AgentTestWAV {
        let bytes = [UInt8](data)
        func tag(_ at: Int) -> String { String(decoding: bytes[at..<at + 4], as: UTF8.self) }
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 12, tag(0) == "RIFF", tag(8) == "WAVE" else { throw refused("no RIFF/WAVE header") }

        var format: (code: Int, channels: Int, rate: Int, bits: Int)?
        var body: Range<Int>?
        var at = 12
        while at + 8 <= bytes.count {
            let id = tag(at), size = u32(at + 4), start = at + 8
            guard size <= bytes.count - start else { throw refused("the \(id) chunk is cut short") }
            if id == "fmt " {
                guard size >= 16 else { throw refused("short fmt chunk") }
                var code = u16(start)
                // WAVE_FORMAT_EXTENSIBLE keeps the real code in the first two bytes of the subformat.
                if code == 0xFFFE, size >= 40 { code = u16(start + 24) }
                format = (code, u16(start + 2), u32(start + 4), u16(start + 14))
            } else if id == "data" {
                body = start..<start + size
            }
            at = start + size + (size & 1)
        }
        guard let format else { throw refused("no fmt chunk") }
        guard let body else { throw refused("no data chunk") }
        let integer = format.code == 1 && [16, 24, 32].contains(format.bits)
        let float = format.code == 3 && format.bits == 32
        guard integer || float else {
            throw refused("only PCM 16/24/32-bit and float 32-bit are accepted")
        }
        guard (1...16).contains(format.channels), (8_000...192_000).contains(format.rate) else {
            throw refused("unsupported channel count or sample rate")
        }
        let width = format.bits / 8, frameSize = width * format.channels
        let frames = body.count / frameSize
        guard frames > 0 else { throw refused("no audio in the file") }
        guard frames / format.rate < maximumSeconds else { throw refused("longer than 10 minutes") }

        var mono = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<format.channels {
                let offset = body.lowerBound + frame * frameSize + channel * width
                var raw: UInt32 = 0
                for index in 0..<width { raw |= UInt32(bytes[offset + index]) << (8 * index) }
                if float {
                    let value = Float(bitPattern: raw)
                    sum += value.isFinite ? max(-1, min(1, value)) : 0
                } else {
                    // Left-aligned in 32 bits, so the sign comes out right for every width.
                    sum += Float(Int32(bitPattern: raw << (32 - format.bits))) / 2_147_483_648
                }
            }
            mono[frame] = sum / Float(format.channels)
        }
        let resampled = resample(mono, from: format.rate, to: sampleRate)
        return AgentTestWAV(samples: resampled.map { Int16(max(-32768, min(32767, ($0 * 32768).rounded()))) })
    }

    /// Windowed-sinc resampling, with the low-pass the lower of the two rates asks for.
    private static func resample(_ input: [Float], from: Int, to: Int) -> [Float] {
        guard from != to else { return input }
        let step = Double(from) / Double(to)
        let cutoff = min(1, Double(to) / Double(from))
        let half = 12 / cutoff
        return (0..<Int(Double(input.count) / step)).map { index in
            let center = Double(index) * step
            var sum = 0.0, weights = 0.0
            for source in max(0, Int(center - half))...min(input.count - 1, Int(center + half)) {
                let x = Double(source) - center
                let sinc = x == 0 ? 1 : sin(.pi * cutoff * x) / (.pi * cutoff * x)
                let weight = sinc * (0.5 + 0.5 * cos(.pi * x / (half + 1)))
                sum += Double(input[source]) * weight
                weights += weight
            }
            return weights == 0 ? 0 : Float(sum / weights)
        }
    }

    /// The utterances of the file: 20 ms frames above a fraction of the loudest one and above twice the background
    /// (its quietest tenth), so the end of a quiet voice is found where it is, with pauses shorter
    /// than 500 ms kept inside the same utterance and clicks under 100 ms left out.
    public func speechSpans() -> [AgentTestSpeechSpan] {
        let frame = Self.sampleRate / 50
        let levels: [Double] = stride(from: 0, to: samples.count, by: frame).map { start in
            let slice = samples[start..<min(samples.count, start + frame)]
            let sum = slice.reduce(0.0) { $0 + pow(Double($1) / 32768, 2) }
            return (sum / Double(slice.count)).squareRoot()
        }
        let loudest = levels.max() ?? 0
        let background = levels.isEmpty ? 0 : levels.sorted()[levels.count / 10]
        let threshold = max(0.0003, loudest * 0.06, min(background * 2, loudest * 0.25))
        var spans: [AgentTestSpeechSpan] = []
        for (index, level) in levels.enumerated() where level > threshold {
            let start = index * 20, end = min(durationMs, start + 20)
            if let last = spans.last, start - last.endMs < 500 {
                spans[spans.count - 1].endMs = end
            } else {
                spans.append(.init(startMs: start, endMs: end))
            }
        }
        return spans.filter { $0.endMs - $0.startMs >= 100 }
    }
}
