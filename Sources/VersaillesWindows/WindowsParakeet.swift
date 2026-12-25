import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// A Parakeet model on this computer (`WindowsVoiceModel`): what is said never leaves it. It takes 800 MB to 1.2 GB of
/// memory and 1–2 s to load, so one engine serves every session, and leaves the memory some time after the last one. The person
/// speaks meanwhile: a request is seldom over before it is loaded.
final class WindowsParakeet: @unchecked Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "versailles.parakeet", qos: .userInitiated)
    private let idle: DispatchTimeInterval
    private let keep: @Sendable () -> Bool
    // On the queue only.
    private var handle: UnsafeMutableRawPointer?
    private var cannotLoad = false
    private var leaving: DispatchWorkItem?

    /// `keep`: it stays, by choice or because somebody may call at any moment.
    init(folder: URL, idle: DispatchTimeInterval = .seconds(300),
         keep: @escaping @Sendable () -> Bool = { VoiceModelResidency.keepVoiceModelLoaded() || WakeSettings.load().isActive }) {
        (self.folder, self.idle, self.keep) = (folder, idle, keep)
        if keep() { prepare() }
    }

    deinit { versailles_win_parakeet_unload(handle) }

    /// Somebody is about to speak, or `keep` changed: loads out of the way.
    func prepare() {
        queue.async { [self] in
            cannotLoad = false
            _ = loaded()
            leaveLater()
        }
    }

    /// `keep` says no more: it leaves as if it had just been used.
    func mayLeave() { queue.async { [self] in leaveLater() } }

    private func loaded() -> UnsafeMutableRawPointer? {
        guard handle == nil, !cannotLoad else { return handle }
        let started = Date()
        // More threads spin for half a second after each reading, and nothing here can tell them not to: four took 4.9 s of
        // processor to read 3 s of sound in 0.11 s, and one takes 0.18 s for both.
        handle = versailles_win_parakeet_load(nativePath(folder), 1)
        cannotLoad = handle == nil
        WindowsTrace.log(cannotLoad ? "parakeet: could not load the model" : "parakeet: ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return handle
    }

    private func leaveLater() {
        leaving?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, handle != nil, !keep() else { return }
            versailles_win_parakeet_unload(handle)
            handle = nil
            WindowsTrace.log("parakeet: left the memory")
        }
        leaving = item
        queue.asyncAfter(deadline: .now() + idle, execute: item)
    }

    /// The words in 16 kHz samples and when each was said; empty when there are none. While the model loads, it waits: the
    /// queue is the same.
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        guard !samples.isEmpty else { return ParakeetReading(text: "") }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                defer { leaveLater() }
                guard let heard = versailles_win_parakeet_transcribe(loaded(), samples, Int32(samples.count), 16_000) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable("Parakeet gave no answer"))
                }
                defer { versailles_win_free(heard) }
                continuation.resume(returning: Self.reading(String(cString: heard), of: samples.count))
            }
        }
    }

    /// The words in `chunks`.
    func words(in chunks: [AudioChunk]) async throws -> String {
        try await read(chunks.flatMap { try ParakeetSpeechSession.convert($0) }).text
    }

    /// `heard`: the text and, in the next line, the second where each word starts.
    static func reading(_ heard: String, of count: Int) -> ParakeetReading {
        let lines = heard.split(separator: "\n", omittingEmptySubsequences: false)
        // A piece is placed about a frame (80 ms) before its sound, and nothing says where the last word ends: as on the Mac.
        let starts = (lines.dropFirst().first ?? "").split(separator: " ").compactMap { Double($0) }.map { Int($0 * 16_000) + 1_280 }
        let marks = starts.last.map { starts + [$0 + 7_200] } ?? []
        return ParakeetReading(text: (lines.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines), wordMarks: marks.map { min($0, count) })
    }

    /// It picks the language by itself, and one short word can come out in the alphabet of another: the name alone, said in
    /// Portuguese, was "Версай" in 7 of 24 readings. The sounds are right, so they are written in the letters of `locale`.
    static func inLetters(of locale: String, _ text: String) -> String {
        guard !["bg", "ru", "uk", "el"].contains(String(locale.prefix(2)).lowercased()),
              text.unicodeScalars.contains(where: { $0.properties.isAlphabetic && $0.value > 0x24F }) else { return text }
        // The transform writes "й" as "j", which is no vowel here.
        return text.replacingOccurrences(of: "й", with: "и").applyingTransform(.toLatin, reverse: false) ?? text
    }

    static func mono(_ chunks: [AudioChunk], channels: Int) -> [Float] {
        chunks.flatMap { chunk in
            chunk.data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Int16.self)
                return stride(from: 0, to: values.count - channels + 1, by: channels).map { frame in
                    (0..<channels).reduce(Float(0)) { $0 + Float(values[frame + $1]) } / Float(channels) / 32_768
                }
            }
        }
    }
}

/// Parakeet first; the recognizer set up in Settings, when there is one, takes the same audio when Parakeet fails or does
/// not know the language.
struct WindowsParakeetProvider: SpeechToTextProvider {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]
    /// The languages the model was trained on; it tells them apart by itself.
    static let languages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro",
        "sk", "sl", "es", "sv", "ru", "uk",
    ]

    let hear: ParakeetHearing
    let reserve: (any SpeechToTextProvider)?
    /// The person is about to speak.
    var prepare: @Sendable () -> Void = {}

    func supportedLocales() async -> [String] { await reserve?.supportedLocales() ?? Self.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.languages.contains(String(locale.prefix(2)).lowercased()) else {
            guard let reserve else { throw VersaillesError.unsupported(localizedText("Este modelo de voz não conhece o idioma \(locale)", "This voice model does not know the language \(locale)")) }
            return try await reserve.makeSession(locale: locale, format: format)
        }
        prepare()
        return ParakeetSpeechSession(locale: locale, format: format, providerID: id.rawValue,
                                     inference: ParakeetReader(hear: hear, reserve: reserve, locale: locale), partials: .standard)
    }
}

typealias ParakeetHearing = @Sendable ([Float]) async throws -> ParakeetReading

/// What is read while the person speaks comes from this computer or from nobody; a whole sentence may also come from the
/// other recognizer.
struct ParakeetReader: ParakeetTranscribing {
    let hear: ParakeetHearing
    let reserve: (any SpeechToTextProvider)?
    let locale: String

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        (WindowsParakeet.inLetters(of: locale, try await ParakeetOpening.read(samples, after: ParakeetOpening.words(in: locale), by: hear).text), nil)
    }

    /// What this computer plays, to compare it with the words of the microphone. After words in the language of the person it may
    /// write nothing of a video in another one, and no words there would be proof that a person said these.
    func readWhatPlayed(_ samples: [Float]) async throws -> ParakeetReading {
        let said = try await read(samples)
        return said.text.isEmpty ? try await hear(samples) : said
    }

    func read(_ samples: [Float]) async throws -> ParakeetReading {
        do {
            let began = Date()
            var reading = try await ParakeetOpening.read(samples, after: ParakeetOpening.words(in: locale), by: hear)
            reading.text = WindowsParakeet.inLetters(of: locale, reading.text)
            WindowsTrace.log("parakeet: read \(samples.count / 16) ms in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
            return reading
        } catch {
            WindowsTrace.log("parakeet: \(error); other recognizer: \(reserve != nil)")
            guard let reserve, !Task.isCancelled else { throw error }
            let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
            let session = try await reserve.makeSession(locale: locale, format: format)
            let sound = samples.map { Int16(clamping: Int(($0 * 32_768).rounded())) }.withUnsafeBufferPointer { Data(buffer: $0) }
            try await session.append(AudioChunk(format: format, data: sound, hostTimeNanos: 0))
            try await session.finishInput()
            await session.cancel()
            var text = ""
            for try await transcript in session.transcripts where transcript.isFinal { text = transcript.text }
            return ParakeetReading(text: text)
        }
    }
}

/// A sentence alone does not tell the model at once which language it is: "para" came out as "But" or "Yeah" in 11 of 24
/// readings, and the name before a request as "Versa" or "Версай" in 9 to 18. After a few words in the language of the person
/// both came out right in 20 or more, and English stayed English. So it hears those words first, some 80 ms more of work, and
/// what it writes of them is left out.
enum ParakeetOpening {
    /// Longer than this, the sound tells by itself, and nobody waits for it with one word.
    static let longest = 12 * 16_000
    /// Between the two, and how much earlier than its sound a word may be placed.
    private static let silence = 3_200

    static func words(in locale: String) -> [Float] {
        switch locale.prefix(2).lowercased() {
        case "pt": portuguese
        case "en": english
        default: []
        }
    }

    // Made once, in some 20 ms.
    private static let portuguese = said("Tudo bem, obrigado.", "pt-BR"), english = said("All good, thank you.", "en-US")

    private static func said(_ words: String, _ locale: String) -> [Float] {
        #if os(Linux)
        var sound: UnsafeMutablePointer<Int16>?, count = 0, rate: Int32 = 0
        guard versailles_win_sapi_synthesize(words, locale, &sound, &count, &rate) == 0, let sound, rate > 0 else { return [] }
        defer { versailles_win_free(sound) }
        return (0..<count * 16_000 / Int(rate)).map { Float(sound[$0 * Int(rate) / 16_000]) / 32_768 }
        #else
        // There may be no voice of this language here, and another one would tell the wrong one.
        return []
        #endif
    }

    /// In an open conversation what comes before the voice may be seconds of the room, or of what the canceller leaves of a film:
    /// slower to read, and the film's words were read with the person's, or nothing at all. Where the voice starts, less half a
    /// second; `quiet`: 30 dB below the loudest there is.
    static func beforeTheVoice(in samples: [Float]) -> Int {
        let window = 320, quiet: Float = 0.03
        let levels = stride(from: 0, to: samples.count, by: window).map { start in
            samples[start..<min(start + window, samples.count)].reduce(0) { $0 + $1 * $1 }
        }
        guard let loudest = levels.max(), let voice = levels.firstIndex(where: { $0 >= loudest * quiet * quiet }) else { return 0 }
        return max(0, voice * window - 8_000)
    }

    static func read(_ samples: [Float], after opening: [Float], by hear: ParakeetHearing) async throws -> ParakeetReading {
        let before = beforeTheVoice(in: samples)
        var reading = try await readAll(Array(samples[before...]), after: opening, by: hear)
        reading.wordMarks = reading.wordMarks.map { $0 + before }
        return reading
    }

    private static func readAll(_ samples: [Float], after opening: [Float], by hear: ParakeetHearing) async throws -> ParakeetReading {
        guard !opening.isEmpty, !samples.isEmpty, samples.count < longest else { return try await hear(samples) }
        let start = opening.count + silence
        let whole = try await hear(opening + [Float](repeating: 0, count: silence) + samples)
        let words = whole.text.split(whereSeparator: \.isWhitespace)
        // It does not say when each was said: they cannot be told apart.
        guard words.isEmpty || whole.wordMarks.count == words.count + 1 else { return try await hear(samples) }
        let first = zip(words, whole.wordMarks).prefix { $0.1 < start - silence / 2 }.count
        guard first < words.count else { return ParakeetReading(text: "") }
        return ParakeetReading(text: words[first...].joined(separator: " "), wordMarks: whole.wordMarks[first...].map { max(0, $0 - start) })
    }
}

extension ParakeetSpeechSession {
    /// The microphones of these systems open at 16 kHz.
    static func convert(_ chunk: AudioChunk) throws -> [Float] {
        guard chunk.format.encoding == .pcmInt16, chunk.format.channelCount > 0, chunk.format.sampleRate == 16_000 else {
            throw VersaillesError.invalidInput("Parakeet cannot read this audio format")
        }
        return WindowsParakeet.mono([chunk], channels: chunk.format.channelCount)
    }
}

/// Parakeet for a microphone that may be open for minutes, while a request runs or a question waits: each sentence ends by
/// itself, and what came before it is gone. Never the other recognizer: this sound stays here.
struct ParakeetSentences: OnDeviceSpeechRecognizing {
    let id = ProviderID(rawValue: "windows-parakeet-sentences")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]
    let hear: ParakeetHearing

    func supportedLocales() async -> [String] { WindowsParakeetProvider.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let provider = WindowsParakeetProvider(hear: hear, reserve: nil)
        return ParakeetSentencesSession(try await provider.makeSession(locale: locale, format: format)) {
            try await provider.makeSession(locale: locale, format: format)
        }
    }
}

actor ParakeetSentencesSession: SpeechToTextSession {
    /// After the pause was read, which takes 200 ms of silence: as long as what ends a request.
    static let silence = samples(0.5)
    /// Talk or music with no pause: the reader stops publishing at 30 s.
    static let longest = samples(20)
    /// With no words, all but the last second of this is forgotten without being read again.
    static let wordless = samples(10)
    private static func samples(_ seconds: Double) -> Int { Int(seconds * 16_000) }

    private let open: @Sendable () async throws -> any SpeechToTextSession
    private var sentence: any SpeechToTextSession
    private var reading: Task<Void, Never>?
    private var number = 0
    /// Samples since this sentence began, and since a pause was read in it.
    private var heard = 0, sincePause: Int?
    private var hasWords = false, cancelled = false
    private var lastSecond: [AudioChunk] = []
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
    nonisolated let marksPauses = true

    init(_ first: any SpeechToTextSession, next: @escaping @Sendable () async throws -> any SpeechToTextSession) {
        (sentence, open) = (first, next)
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        if reading == nil { follow() }
        try await sentence.append(chunk)
        let samples = chunk.data.count / 2 / max(1, chunk.format.channelCount)
        heard += samples
        if let since = sincePause { sincePause = since + samples }
        lastSecond.append(chunk)
        var kept = lastSecond.reduce(0) { $0 + $1.data.count / 2 / max(1, $1.format.channelCount) }
        while let first = lastSecond.first, kept - first.data.count / 2 >= Self.samples(1) { kept -= first.data.count / 2; lastSecond.removeFirst() }
        if sincePause ?? 0 >= Self.silence || hasWords && heard >= Self.longest {
            try await finishInput()
        } else if !hasWords, heard >= Self.wordless {
            let quiet = lastSecond, ended = (sentence, reading)
            try await begin()
            await ended.0.cancel()
            await ended.1?.value
            for chunk in quiet { try await sentence.append(chunk); heard += chunk.data.count / 2 }
        }
    }

    func finishInput() async throws {
        guard !cancelled, heard > 0 else { return }
        let ended = (sentence, reading)
        try await begin()
        try await ended.0.finishInput()
        await ended.0.cancel()
        // Whoever asked finds the final already out.
        await ended.1?.value
    }

    private func begin() async throws {
        sentence = try await open()
        (heard, sincePause, hasWords, lastSecond) = (0, nil, false, [])
        number += 1
        follow()
    }

    private func follow() {
        let number = number, transcripts = sentence.transcripts
        reading = Task {
            do {
                for try await transcript in transcripts { self.publish(transcript, of: number) }
            } catch {
                self.pair.continuation.finish(throwing: error)
            }
        }
    }

    private func publish(_ transcript: Transcript, of sentence: Int) {
        if sentence == number, !transcript.isFinal {
            hasWords = true
            sincePause = transcript.endsSegment ? sincePause ?? 0 : nil
        }
        pair.continuation.yield(transcript)
    }

    func cancel() async {
        guard !cancelled else { return }
        cancelled = true
        await sentence.cancel()
        reading?.cancel()
        pair.continuation.finish()
    }
}
