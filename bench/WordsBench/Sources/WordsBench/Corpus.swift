import AVFoundation
import Foundation

/// One sentence of `frases.tsv`. `words`: which of the listed words are said in it; none in the sentences that check
/// for inventions. `spoken`: what the voice is given to read.
struct Sentence: Sendable {
    let text: String
    let spoken: String
    let words: [String]
}

/// Rows of `frases.tsv`: word and sentence; no word, a sentence without any; no sentence, a word on the list that nobody
/// says; a word and, in the third column, how a Brazilian says it, written the Portuguese way.
struct Corpus: Sendable {
    let words: [String]
    let sentences: [Sentence]

    init(_ url: URL) throws {
        let rows = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map {
            // A word alone on its line is on the list and nobody says it.
            let row = $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return row.count > 1 ? row : row + [""]
        }
        var words: [String] = []
        for row in rows where !row[0].isEmpty && !words.contains(row[0]) { words.append(row[0]) }
        self.words = words
        let said = rows.filter { $0.count > 2 }.map { (word: $0[0], sound: $0[2]) }
        sentences = rows.filter { !$0[1].isEmpty }.flatMap { row in
            // "Coloca Go Easy no Spotify" says two of them, whichever one its row is there for.
            let present = words.filter { says($0, in: row[1]) }
            let spoken = said.reduce(row[1]) { text, name in says(name.word, in: text) ? text.replacingOccurrences(of: name.word, with: name.sound) : text }
            return (spoken == row[1] ? [row[1]] : [row[1], spoken]).map { Sentence(text: row[1], spoken: $0, words: present) }
        }
    }
}

/// Lowercase words without accents or punctuation.
func plainWords(_ text: String) -> [String] {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
}

/// Whether `text` has `word` as whole words.
func says(_ word: String, in text: String) -> Bool {
    let wanted = plainWords(word), heard = plainWords(text)
    guard !wanted.isEmpty, heard.count >= wanted.count else { return false }
    return (0...(heard.count - wanted.count)).contains { Array(heard[$0..<($0 + wanted.count)]) == wanted }
}

/// Who reads the sentences. This Mac lists ten Brazilian voices and has one: asked for any other, `say` and
/// AVSpeechSynthesizer answer with Luciana and no error (macOS 27.3). So the variety is made here.
struct Speaker: Sendable {
    let name: String
    let voice: String
    /// Words per minute.
    var rate = 175
    /// Plays the recording this much faster, which raises the voice as a smaller person's.
    var size = 1.0
    /// Background noise under the voice, in dB below it; none when nil.
    var noise: Double?

    static let all = [
        Speaker(name: "luciana", voice: "Luciana"), Speaker(name: "luciana-fast", voice: "Luciana", rate: 235),
        Speaker(name: "luciana-deep", voice: "Luciana", rate: 235, size: 0.84), Speaker(name: "luciana-small", voice: "Luciana", size: 1.15),
        Speaker(name: "luciana-noise", voice: "Luciana", noise: 12), Speaker(name: "luciana-deep-noise", voice: "Luciana", rate: 235, size: 0.88, noise: 10),
        Speaker(name: "joana", voice: "Joana"), Speaker(name: "joana-deep-noise", voice: "Joana", size: 0.86, noise: 12),
    ]
}

func fileName(_ text: String, _ speaker: Speaker) -> String {
    "\(speaker.name)-\(text)".unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
}

/// The recording of `text`, made the first time.
func record(_ text: String, _ speaker: Speaker, folder: URL) throws -> [Float] {
    let url = folder.appendingPathComponent(fileName(text, speaker) + ".wav")
    if FileManager.default.fileExists(atPath: url.path) { return try samples(url) }
    // One reading serves every speaker with the same voice and rate.
    let raw = folder.appendingPathComponent("raw-\(speaker.rate)-" + fileName(text, Speaker(name: speaker.voice, voice: speaker.voice)) + ".wav")
    if !FileManager.default.fileExists(atPath: raw.path) {
        // Under another name until it is whole; now and then `say` leaves an empty file.
        let partial = raw.deletingPathExtension().appendingPathExtension("part.wav")
        for _ in 0..<3 {
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", speaker.voice, "-r", "\(speaker.rate)", "-o", partial.path, "--file-format=WAVE", "--data-format=LEF32@22050", text]
            try say.run()
            say.waitUntilExit()
            if try AVAudioFile(forReading: partial).length > 4_000 { break }
        }
        try FileManager.default.moveItem(at: partial, to: raw)
    }
    // Read as if it had been recorded at another speed.
    let file = try AVAudioFile(forReading: raw)
    guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw CocoaError(.fileReadCorruptFile) }
    try file.read(into: input)
    guard let faster = AVAudioFormat(standardFormatWithSampleRate: 22_050 * speaker.size, channels: 1),
          let relabeled = AVAudioPCMBuffer(pcmFormat: faster, frameCapacity: input.frameLength) else { throw CocoaError(.fileReadCorruptFile) }
    relabeled.frameLength = input.frameLength
    relabeled.floatChannelData![0].update(from: input.floatChannelData![0], count: Int(input.frameLength))
    var voice = try mono16k(relabeled)
    guard voice.contains(where: { abs($0) > 0.01 }) else { throw CocoaError(.fileWriteUnknown) }
    if let noise = speaker.noise {
        let level = (voice.reduce(0) { $0 + $1 * $1 } / Float(voice.count)).squareRoot() * Float(pow(10, -noise / 20))
        var seed = UInt64(truncatingIfNeeded: text.utf8.reduce(5381) { $0 &* 33 &+ Int($1) }) | 1, low: Float = 0
        voice = Array(repeating: 0, count: 4_800) + voice + Array(repeating: 0, count: 4_800)
        for index in voice.indices {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            // More low than high, as a room.
            low = 0.9 * low + Float(Int64(bitPattern: seed)) / Float(Int64.max)
            voice[index] += low * level * 0.75
        }
    }
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(voice.count)) else { throw CocoaError(.fileWriteUnknown) }
    buffer.frameLength = AVAudioFrameCount(voice.count)
    buffer.floatChannelData![0].update(from: voice, count: voice.count)
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return voice
}

/// Mono 16 kHz samples.
func samples(_ url: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw CocoaError(.fileReadCorruptFile) }
    try file.read(into: input)
    return try mono16k(input)
}

func mono16k(_ input: AVAudioPCMBuffer) throws -> [Float] {
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
          let converter = AVAudioConverter(from: input.format, to: format),
          let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(input.frameLength) * 16_000 / input.format.sampleRate) + 64)
    else { throw CocoaError(.fileReadCorruptFile) }
    converter.primeMethod = .none
    nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
    var failure: NSError?
    converter.convert(to: output, error: &failure) { _, status in
        defer { pending = nil }
        status.pointee = pending == nil ? .endOfStream : .haveData
        return pending
    }
    if let failure { throw failure }
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}
