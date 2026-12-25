import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The answers in the voices of `WindowsVoiceModel.answers`, made on this computer: a sentence of 3 s takes some 0.3 s. What they
/// cannot say, for the language or because they did not open, eSpeak says.
final class LinuxAnswerVoice: TextToSpeechProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "linux-piper")
    let kind = ProviderKind.textToSpeech
    let displayName = "Piper"
    let capabilities: Set<Capability> = [.textToSpeech]

    let folder: URL
    private let idle: DispatchTimeInterval
    private let other = WindowsSapiTextToSpeechProvider()
    private let queue = DispatchQueue(label: "versailles.answers", qos: .userInitiated)
    // On the queue only. One that did not open is there as nil.
    private var voices: [String: PiperVoice?] = [:]
    private var leaving: DispatchWorkItem?

    /// `idle`: how long after the last answer the voices, 150 MB each, leave the memory.
    init(folder: URL, idle: DispatchTimeInterval = .seconds(300)) { (self.folder, self.idle) = (folder, idle) }

    /// There may be an answer soon: the voice, which takes a second to open, does it out of the way.
    func prepare(_ locale: String) {
        guard let language = Self.language(of: locale) else { return }
        queue.async { [self] in
            _ = voice(language)
            leaveLater()
        }
    }

    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        guard let language = Self.language(of: locale) else { return other.synthesize(text, voice: voice, locale: locale) }
        return AsyncThrowingStream { continuation in
            // One sentence at a time, so that the first is heard while the others are made.
            let work = Task {
                do {
                    for sentence in Self.sentences(of: text) {
                        try Task.checkCancellation()
                        if let sound = await say(sentence, in: language) {
                            continuation.yield(sound)
                        } else {
                            for try await sound in other.synthesize(sentence, voice: voice, locale: locale) { continuation.yield(sound) }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private static func language(of locale: String) -> String? {
        let language = locale.prefix(2).lowercased()
        return ["pt", "en"].contains(language) ? language : nil
    }

    /// "Dr. Ana" ends none.
    static func sentences(of text: String) -> [String] {
        text.replacingOccurrences(of: #"([!?…]|(?<!\b\p{Lu}\p{L}{0,3})\.)\s+"#, with: "$1\n", options: .regularExpression)
            .split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private func say(_ sentence: String, in language: String) async -> AudioChunk? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                defer { leaveLater() }
                continuation.resume(returning: voice(language)?.say(sentence))
            }
        }
    }

    private func voice(_ language: String) -> PiperVoice? {
        if let known = voices[language] { return known }
        let started = Date(), voice = PiperVoice(language, in: folder)
        voices[language] = .some(voice)
        WindowsTrace.log(voice == nil ? "answers: could not open the voice" : "answers: voice ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return voice
    }

    private func leaveLater() {
        leaving?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.voices = [:] }
        leaving = item
        queue.asyncAfter(deadline: .now() + idle, execute: item)
    }
}

/// One voice of Piper: eSpeak writes how a sentence sounds, and the model says those sounds. For one thread at a time.
final class PiperVoice {
    /// What comes with a model: how it is spoken, and the number each sound has in it.
    struct Description: Decodable {
        struct Audio: Decodable { let sample_rate: Int }
        struct Pronunciation: Decodable { let voice: String }
        struct Inference: Decodable { let noise_scale: Float, length_scale: Float, noise_w: Float }
        let audio: Audio, espeak: Pronunciation, inference: Inference, phoneme_id_map: [String: [Int64]]
    }

    private let description: Description
    /// The folder with the pronunciation it learned from. Nil: it is the system's.
    private let pronunciation: String?
    private let model: UnsafeMutableRawPointer

    init?(_ language: String, in folder: URL) {
        guard let text = try? Data(contentsOf: folder.appendingPathComponent("\(language).json")),
              let description = try? JSONDecoder().decode(Description.self, from: text),
              let model = versailles_linux_voice_load(folder.path, folder.appendingPathComponent("\(language).onnx").path) else { return nil }
        (self.description, self.model) = (description, model)
        pronunciation = language == "pt" ? folder.appendingPathComponent("piper_tts").path : nil
    }

    deinit { versailles_linux_voice_unload(model) }

    func say(_ sentence: String) -> AudioChunk? {
        let clauses = Self.clauses(of: sentence)
        guard let written = nativeString(versailles_linux_sounds(clauses.joined(separator: "\n"), description.espeak.voice, pronunciation)) else { return nil }
        let sounds = Self.numbers(of: Self.phrase(written, clauses: clauses), in: description.phoneme_id_map), how = description.inference
        var samples: UnsafeMutablePointer<Int16>?, count = 0
        guard versailles_linux_voice_say(model, sounds, sounds.count, how.noise_scale, how.length_scale, how.noise_w, &samples, &count) == 1,
              let samples else { return nil }
        defer { versailles_win_free(samples) }
        return AudioChunk(format: AudioFormat(sampleRate: Double(description.audio.sample_rate), channelCount: 1, encoding: .pcmInt16),
                          data: Data(bytes: samples, count: count * 2), hostTimeNanos: WindowsAudioInput.nowNanos())
    }

    /// eSpeak answers one line for each, and the marks are not in its answer.
    static func clauses(of sentence: String) -> [String] {
        sentence.replacingOccurrences(of: #"\s+[–—-]\s+"#, with: ", ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[,;:])\s+"#, with: "\n", options: .regularExpression)
            .split(separator: "\n").map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// The sounds with the marks of `clauses`, which the model learned as pauses. Where eSpeak stopped by itself, as in "Dr. Ana",
    /// there is one line more and the voice goes on; only the end is told.
    static func phrase(_ written: String, clauses: [String]) -> String {
        let marks = clauses.map { clause -> String in
            guard let last = clause.last(where: { !"\"'”’)]»".contains($0) }) else { return "" }
            return last == "…" ? "." : ".,;:!?".contains(last) ? String(last) : ""
        }
        // "(en)": the word is of another language.
        var lines = written.replacingOccurrences(of: #"\([^)]+\)"#, with: "", options: .regularExpression)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.count == marks.count { lines = zip(lines, marks).map { $0 + $1 } } else { lines[lines.endIndex - 1] += marks.last ?? "" }
        return lines.joined(separator: " ")
    }

    /// 1 begins, 2 ends and 0 goes between every two, the first included: without it the first sound is cut.
    static func numbers(of sounds: String, in map: [String: [Int64]]) -> [Int64] {
        let letters = Array(sounds.decomposedStringWithCanonicalMapping.unicodeScalars)
        var numbers: [Int64] = [1, 0], at = 0
        while at < letters.count {
            // Some voices know a diphthong as one sound.
            let pair = at + 1 < letters.count ? map[String(letters[at]) + String(letters[at + 1])] : nil
            if let number = (pair ?? map[String(letters[at])])?.first { numbers += [number, 0] }
            at += pair == nil ? 1 : 2
        }
        return numbers + [2]
    }
}
