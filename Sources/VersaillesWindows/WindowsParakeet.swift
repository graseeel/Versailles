import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// A Parakeet model on this computer (`WindowsVoiceModel`): what is said never leaves it. It takes 800 MB to 1.2 GB of
/// memory and 1–3 s to load, so one engine serves every session.
final class WindowsParakeet: @unchecked Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "versailles.parakeet", qos: .userInitiated)
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?
    private var failedToLoad = false

    private final class LoadGate: @unchecked Sendable {
        private let lock = NSLock()
        private var activeLoads: [String: Int] = [:]
        private var removalBlocks: [String: Int] = [:]
        private var removalWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

        func enterLoad(key: String) -> Bool {
            lock.withLock {
                guard removalBlocks[key, default: 0] == 0 else { return false }
                activeLoads[key, default: 0] += 1
                return true
            }
        }

        func isRemovalBlocked(key: String) -> Bool {
            lock.withLock { removalBlocks[key, default: 0] > 0 }
        }

        func leaveLoad(key: String) {
            let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                let remaining = activeLoads[key, default: 0] - 1
                if remaining > 0 {
                    activeLoads[key] = remaining
                    return []
                }
                activeLoads.removeValue(forKey: key)
                return removalWaiters.removeValue(forKey: key) ?? []
            }
            for waiter in waiters { waiter.resume() }
        }

        func beginRemoval(key: String) async {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    removalBlocks[key, default: 0] += 1
                    guard activeLoads[key, default: 0] > 0 else { return true }
                    removalWaiters[key, default: []].append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }

        func endRemoval(key: String) {
            lock.withLock {
                let remaining = removalBlocks[key, default: 0] - 1
                if remaining > 0 { removalBlocks[key] = remaining } else { removalBlocks.removeValue(forKey: key) }
            }
        }
    }

    private static let loadGate = LoadGate()

    static func folderKey(_ folder: URL) -> String {
        folder.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\").lowercased()
    }

    static func enterLoad(key: String) -> Bool { loadGate.enterLoad(key: key) }

    private static func isRemovalBlocked(key: String) -> Bool { loadGate.isRemovalBlocked(key: key) }

    static func leaveLoad(key: String) { loadGate.leaveLoad(key: key) }

    /// Blocks new loads of `folder` and waits for any load already running to finish, so removal never races it.
    static func beginRemoval(of folder: URL) async {
        await loadGate.beginRemoval(key: folderKey(folder))
    }

    /// Allows future loads of `folder` again after removal or replacement finishes.
    static func endRemoval(of folder: URL) {
        loadGate.endRemoval(key: folderKey(folder))
    }

    var didFailToLoad: Bool { lock.withLock { failedToLoad } }

    /// Starts loading at once, out of the way.
    init(folder: URL, threads: Int32 = 4, verify: (@Sendable () -> Bool)? = nil, onLoadFailed: (@Sendable () -> Void)? = nil) {
        self.folder = folder
        let key = Self.folderKey(folder)
        queue.async { [weak self] in
            guard Self.enterLoad(key: key) else { return }
            defer { Self.leaveLoad(key: key) }
            let started = Date()
            if let verify, !verify() {
                let notify = self.map { instance in
                    instance.lock.withLock { instance.failedToLoad = true }
                    return !Self.isRemovalBlocked(key: key)
                } ?? false
                WindowsTrace.log("parakeet: model files failed verification")
                if notify { onLoadFailed?() }
                return
            }
            let path = folder.path.replacingOccurrences(of: "/", with: "\\")
            // Half of an eight-core machine: with more, short sentences took no less time.
            guard let loaded = versailles_win_parakeet_load(path, threads) else {
                let notify = self.map { instance in
                    instance.lock.withLock { instance.failedToLoad = true }
                    return !Self.isRemovalBlocked(key: key)
                } ?? false
                WindowsTrace.log("parakeet: could not load the model")
                if notify { onLoadFailed?() }
                return
            }
            guard let self, !Self.isRemovalBlocked(key: key) else { return versailles_win_parakeet_unload(loaded) }
            lock.withLock { self.handle = loaded }
            WindowsTrace.log("parakeet: ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    deinit { versailles_win_parakeet_unload(handle) }

    /// Waits for the initial load attempt to finish.
    func waitUntilLoaded() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: lock.withLock { handle != nil })
            }
        }
    }

    /// The words in `chunks`; empty when there are none. While the model loads, it waits: the queue is the same.
    func words(in chunks: [AudioChunk]) async throws -> String {
        guard let format = chunks.first?.format else { return "" }
        guard chunks.allSatisfy({ $0.format == format }), format.encoding == .pcmInt16, format.channelCount > 0 else {
            throw VersaillesError.invalidInput("Parakeet cannot read this audio format")
        }
        let samples = Self.mono(chunks, channels: format.channelCount)
        guard !samples.isEmpty else { return "" }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let current = lock.withLock({ handle }) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("Não deu para carregar esta voz. Abra Configurações › Voz e clique em Baixar de novo.",
                                "Could not load this voice. Open Settings › Voice and click Download again.")
                    ))
                }
                guard let text = versailles_win_parakeet_transcribe(current, samples, Int32(samples.count), Int32(format.sampleRate)) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable(
                        appText("A voz não conseguiu ler o áudio. Tente baixar de novo em Configurações › Voz.",
                                "The voice could not read the audio. Try downloading it again in Settings › Voice.")
                    ))
                }
                defer { versailles_win_free(text) }
                continuation.resume(returning: String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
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

    let hear: @Sendable ([AudioChunk]) async throws -> String
    let reserve: (any SpeechToTextProvider)?

    func supportedLocales() async -> [String] { await reserve?.supportedLocales() ?? Self.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.languages.contains(String(locale.prefix(2)).lowercased()) else {
            guard let reserve else { throw VersaillesError.unsupported(localizedText("Este modelo de voz não conhece o idioma \(locale)", "This voice model does not know the language \(locale)")) }
            return try await reserve.makeSession(locale: locale, format: format)
        }
        return WindowsParakeetSession(locale: locale, format: format, providerID: id.rawValue, hear: hear, reserve: reserve)
    }
}

actor WindowsParakeetSession: SpeechToTextSession {
    private let locale: String
    private let format: AudioFormat
    private let providerID: String
    private let hear: @Sendable ([AudioChunk]) async throws -> String
    private let reserve: (any SpeechToTextProvider)?
    private var chunks: [AudioChunk] = []
    private var startedAt = Date()
    private var cancelled = false
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(locale: String, format: AudioFormat, providerID: String,
         hear: @escaping @Sendable ([AudioChunk]) async throws -> String, reserve: (any SpeechToTextProvider)?) {
        (self.locale, self.format, self.providerID, self.hear, self.reserve) = (locale, format, providerID, hear, reserve)
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        guard chunk.format == format else { throw VersaillesError.invalidInput("Audio chunk format changed") }
        chunks.append(chunk)
    }

    func finishInput() async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        let (audio, started) = (OpenAISpeechToTextSession.withoutLeadingSilence(chunks), startedAt)
        (chunks, startedAt) = ([], Date())
        guard !audio.isEmpty else { return }
        let began = Date()
        do {
            let text = try await hear(audio)
            WindowsTrace.log("parakeet: read in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
            guard !cancelled, !text.isEmpty else { return }
            pair.continuation.yield(Transcript(
                id: UUID(), text: text, isFinal: true, locale: locale, confidence: nil,
                startedAt: started, updatedAt: Date(), providerID: providerID
            ))
        } catch {
            WindowsTrace.log("parakeet: \(error); other recognizer: \(reserve != nil)")
            guard !cancelled else { return }
            guard let reserve else { throw error }
            let session = try await reserve.makeSession(locale: locale, format: format)
            for chunk in audio { try await session.append(chunk) }
            try await session.finishInput()
            await session.cancel()
            for try await transcript in session.transcripts where !cancelled { pair.continuation.yield(transcript) }
        }
    }

    func cancel() async {
        (cancelled, chunks) = (true, [])
        pair.continuation.finish()
    }
}
