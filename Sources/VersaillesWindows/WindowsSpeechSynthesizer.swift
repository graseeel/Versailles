import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders

/// Splits reply text into natural sentences for incremental speech synthesis.
public enum WindowsSpeechText {
    private static let abbreviations: Set<String> = [
        "sr", "sra", "srta", "dr", "dra", "prof", "profa", "eng", "obs", "fig", "tel", "pág", "pag", "ex", "etc",
        "mr", "mrs", "ms", "st", "ave", "vs", "approx", "no", "vol", "inc", "ltd",
    ]

    public static func splitSentences(_ text: String) -> [String] {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var sentences: [String] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            sentences.append(contentsOf: splitLine(line))
        }
        return sentences
    }

    private static func splitLine(_ line: String) -> [String] {
        let chars = Array(line)
        var result: [String] = []
        var start = 0
        var index = 0

        while index < chars.count {
            let ch = chars[index]
            let isTerminator = ch == "." || ch == "!" || ch == "?" || ch == "…"
            guard isTerminator else {
                index += 1
                continue
            }

            // Group consecutive terminators (e.g. "...", "?!").
            var end = index + 1
            while end < chars.count, chars[end] == "." || chars[end] == "!" || chars[end] == "?" || chars[end] == "…" {
                end += 1
            }

            // Include trailing closing quotes/brackets that belong to the sentence.
            var afterPunct = end
            while afterPunct < chars.count, "\"'”’)]".contains(chars[afterPunct]) {
                afterPunct += 1
            }

            let isAtEnd = afterPunct == chars.count
            let followedByWhitespace = !isAtEnd && chars[afterPunct].isWhitespace
            if !isAtEnd && !followedByWhitespace {
                index = end
                continue
            }

            if ch == ".", end - index == 1, !isAtEnd, shouldKeepPeriod(in: chars, periodIndex: index) {
                index = end
                continue
            }

            let sentence = String(chars[start..<afterPunct]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sentence.isEmpty { result.append(sentence) }

            var next = afterPunct
            while next < chars.count, chars[next].isWhitespace { next += 1 }
            start = next
            index = next
        }

        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { result.append(tail) }
        }
        return result
    }

    private static func shouldKeepPeriod(in chars: [Character], periodIndex: Int) -> Bool {
        // Walk back to find the token right before the period.
        var tokenStart = periodIndex
        while tokenStart > 0, !chars[tokenStart - 1].isWhitespace {
            tokenStart -= 1
        }
        let token = String(chars[tokenStart..<periodIndex]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'“‘(["))
        guard !token.isEmpty else { return false }

        // Abbreviations with dots inside (e.g. "p.ex", "a.m", "U.S").
        if token.contains(".") {
            let pieces = token.split(separator: ".")
            if pieces.allSatisfy({ $0.count <= 2 }) { return true }
        }
        // Single initial like "J." or "A."
        if token.count == 1, token.first?.isLetter == true, token.first?.isUppercase == true {
            return true
        }
        return abbreviations.contains(token.lowercased())
    }
}

/// Metadata for an installed Windows speech synthesis voice.
public struct WindowsSpeechVoice: Equatable, Sendable {
    public let language: String
    public let displayName: String
    public let id: String

    public init(language: String, displayName: String, id: String) {
        self.language = language
        self.displayName = displayName
        self.id = id
    }

    public static func normalizeLocale(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
    }

    /// Selects a voice by exact name/id, exact locale, or same primary language.
    /// Returns `nil` when no voice matches, so the app never speaks another language.
    public static func select(from voices: [WindowsSpeechVoice], named voice: String?, locale: String) -> WindowsSpeechVoice? {
        let wantedVoice = voice?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if !wantedVoice.isEmpty,
           let match = voices.first(where: {
               $0.displayName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wantedVoice
                   || $0.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wantedVoice
           }) {
            return match
        }
        let wantedLocale = normalizeLocale(locale)
        guard !wantedLocale.isEmpty else { return nil }
        if let exact = voices.first(where: { normalizeLocale($0.language) == wantedLocale }) {
            return exact
        }
        let primary = wantedLocale.split(separator: "-").first.map(String.init) ?? wantedLocale
        guard !primary.isEmpty else { return nil }
        return voices.first { voiceInfo in
            let normalized = normalizeLocale(voiceInfo.language)
            let voicePrimary = normalized.split(separator: "-").first.map(String.init) ?? normalized
            return voicePrimary == primary
        }
    }

    /// Installed `Windows.Media.SpeechSynthesis` voices on this computer.
    public static func installedVoices() -> [WindowsSpeechVoice] {
        guard let pointer = versailles_win_tts_list_voices() else { return [] }
        defer { versailles_win_free(pointer) }
        let raw = String(cString: pointer)
        return raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { return nil }
            return WindowsSpeechVoice(language: String(fields[0]), displayName: String(fields[1]), id: String(fields[2]))
        }
    }
}

/// Mono PCM16 audio produced for one synthesized sentence.
public struct SynthesizedSpeechAudio: Sendable {
    public let samples: [Int16]
    public let sampleRate: Int32
    public let channels: Int32

    public init(samples: [Int16], sampleRate: Int32, channels: Int32 = 1) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

/// Outcome of synthesizing a single sentence.
public enum WindowsSpeechSynthesisResult: Sendable {
    case audio(SynthesizedSpeechAudio)
    case noVoice
    case cancelled
    case failed(Int32)
}

/// Safe lifetime wrapper around the native WinRT synthesis cancellation handle.
public final class WindowsSpeechCancelHandle: @unchecked Sendable {
    private let lock = NSLock()
    private let pointer: UnsafeMutableRawPointer?
    private var signalled = false

    public init() {
        pointer = versailles_win_tts_cancel_create()
    }

    deinit {
        if let pointer { versailles_win_tts_cancel_destroy(pointer) }
    }

    var rawPointer: UnsafeMutableRawPointer? { pointer }

    public var isCancelled: Bool {
        lock.withLock { signalled }
    }

    public func cancel() {
        let toSignal: UnsafeMutableRawPointer? = lock.withLock {
            guard !signalled else { return nil }
            signalled = true
            return pointer
        }
        if let toSignal { versailles_win_tts_cancel_signal(toSignal) }
    }
}

/// Natural Windows speech synthesis (`Windows.Media.SpeechSynthesis`), synthesized
/// sentence by sentence so playback starts quickly and stops immediately.
public final class WindowsTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public typealias SentenceSynthesizer = @Sendable (
        _ sentence: String,
        _ voice: String?,
        _ locale: String,
        _ cancel: WindowsSpeechCancelHandle
    ) -> WindowsSpeechSynthesisResult

    public let id = ProviderID(rawValue: "windows-speech-tts")
    public let kind: ProviderKind = .textToSpeech
    public let displayName = "Windows Speech"
    public let capabilities: Set<Capability> = [.textToSpeech, .streamingOutput]

    private let synthesizeSentence: SentenceSynthesizer
    private let lock = NSLock()
    private var activeSyntheses: [ObjectIdentifier: ActiveSynthesis] = [:]

    private final class ActiveSynthesis: @unchecked Sendable {
        let sentences: [String]
        let voice: String?
        let locale: String
        let synthesizer: SentenceSynthesizer
        let cancelHandle = WindowsSpeechCancelHandle()
        private let lock = NSLock()
        private var finished = false
        private var sentenceIndex = 0
        private var pendingSamples: [Int16] = []
        private var pendingSampleRate: Double = 0
        private var pendingChannels: Int = 1
        private var pendingOffset = 0
        private var pendingChunkSamples = 0

        init(sentences: [String], voice: String?, locale: String, synthesizer: @escaping SentenceSynthesizer) {
            self.sentences = sentences
            self.voice = voice
            self.locale = locale
            self.synthesizer = synthesizer
        }

        var isCancelled: Bool {
            cancelHandle.isCancelled || lock.withLock { finished }
        }

        func cancel() {
            cancelHandle.cancel()
            lock.withLock { finished = true }
        }

        func nextChunk() async throws -> AudioChunk? {
            while true {
                if isCancelled { return nil }
                if let chunk = nextPendingChunk() { return chunk }

                let nextSentence: String? = lock.withLock {
                    guard !finished, sentenceIndex < sentences.count else { return nil }
                    defer { sentenceIndex += 1 }
                    return sentences[sentenceIndex]
                }
                guard let nextSentence else { return nil }

                let outcome: WindowsSpeechSynthesisResult = await withCheckedContinuation { continuation in
                    let synthesizer = self.synthesizer
                    let voice = self.voice
                    let locale = self.locale
                    let cancelHandle = self.cancelHandle
                    DispatchQueue.global(qos: .userInitiated).async {
                        continuation.resume(returning: synthesizer(nextSentence, voice, locale, cancelHandle))
                    }
                }

                if isCancelled { return nil }
                switch outcome {
                case .cancelled:
                    cancel()
                    return nil
                case .noVoice:
                    WindowsTrace.log("tts: no voice for locale=\(locale)")
                    cancel()
                    return nil
                case let .failed(code):
                    cancel()
                    throw VersaillesError.system(operation: "tts.synthesize", code: code)
                case let .audio(audio):
                    guard !audio.samples.isEmpty, audio.sampleRate > 0 else { continue }
                    let channels = max(1, Int(audio.channels))
                    lock.withLock {
                        pendingSamples = audio.samples
                        pendingSampleRate = Double(audio.sampleRate)
                        pendingChannels = channels
                        pendingOffset = 0
                        pendingChunkSamples = max(channels, (Int(audio.sampleRate) / 10) * channels) // ~100 ms per chunk
                    }
                }
            }
        }

        private func nextPendingChunk() -> AudioChunk? {
            lock.withLock {
                guard !finished, pendingOffset < pendingSamples.count else { return nil }
                let end = min(pendingSamples.count, pendingOffset + pendingChunkSamples)
                let data = pendingSamples[pendingOffset..<end].withUnsafeBytes { Data($0) }
                let format = AudioFormat(sampleRate: pendingSampleRate, channelCount: pendingChannels, encoding: .pcmInt16)
                pendingOffset = end
                return AudioChunk(format: format, data: data, hostTimeNanos: WindowsAudioInput.hostTimeNanos())
            }
        }
    }

    public init(synthesizeSentence: SentenceSynthesizer? = nil) {
        self.synthesizeSentence = synthesizeSentence ?? Self.nativeSynthesize
    }

    /// Cancels every active synthesis, interrupting any in-flight native call and halting further sentences.
    public func stopAll() {
        let syntheses = lock.withLock { Array(activeSyntheses.values) }
        for synthesis in syntheses { synthesis.cancel() }
    }

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        let sentences = WindowsSpeechText.splitSentences(text)
        guard !sentences.isEmpty else {
            return AsyncThrowingStream { $0.finish() }
        }
        let synthesis = ActiveSynthesis(sentences: sentences, voice: voice, locale: locale, synthesizer: synthesizeSentence)
        register(synthesis)
        return AsyncThrowingStream(unfolding: { [weak self, synthesis] in
            do {
                let chunk = try await synthesis.nextChunk()
                if chunk == nil {
                    self?.unregister(synthesis)
                }
                return chunk
            } catch {
                self?.unregister(synthesis)
                throw error
            }
        }, onCancel: { [weak self, synthesis] in
            synthesis.cancel()
            self?.unregister(synthesis)
        })
    }

    private func register(_ synthesis: ActiveSynthesis) {
        lock.withLock { activeSyntheses[ObjectIdentifier(synthesis)] = synthesis }
    }

    private func unregister(_ synthesis: ActiveSynthesis) {
        lock.withLock { _ = activeSyntheses.removeValue(forKey: ObjectIdentifier(synthesis)) }
    }

    static func nativeSynthesize(
        sentence: String,
        voice: String?,
        locale: String,
        cancel: WindowsSpeechCancelHandle
    ) -> WindowsSpeechSynthesisResult {
        var samplesPtr: UnsafeMutablePointer<Int16>?
        var sampleCount = 0
        var sampleRate: Int32 = 0
        var channels: Int32 = 0

        let status = sentence.withCString { textPtr in
            locale.withCString { localePtr in
                let callWithVoice: (UnsafePointer<CChar>?) -> Int32 = { voicePtr in
                    versailles_win_tts_synthesize(
                        textPtr,
                        voicePtr,
                        locale.isEmpty ? nil : localePtr,
                        cancel.rawPointer,
                        &samplesPtr,
                        &sampleCount,
                        &sampleRate,
                        &channels
                    )
                }
                if let voice, !voice.isEmpty {
                    return voice.withCString(callWithVoice)
                }
                return callWithVoice(nil)
            }
        }

        switch Int(status) {
        case VERSAILLES_WIN_TTS_OK:
            guard let samplesPtr, sampleCount > 0, sampleRate > 0 else { return .failed(Int32(VERSAILLES_WIN_TTS_ERROR)) }
            defer { versailles_win_free(samplesPtr) }
            let samples = Array(UnsafeBufferPointer(start: samplesPtr, count: sampleCount))
            return .audio(SynthesizedSpeechAudio(samples: samples, sampleRate: sampleRate, channels: max(1, channels)))
        case VERSAILLES_WIN_TTS_NO_VOICE:
            return .noVoice
        case VERSAILLES_WIN_TTS_CANCELLED:
            return .cancelled
        default:
            return .failed(status)
        }
    }
}
