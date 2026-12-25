import Foundation
import VersaillesCore

/// Shared configuration for the OpenAI-compatible cloud speech providers.
public struct OpenAISpeechConfiguration: Sendable {
    /// API root, e.g. `https://api.openai.com` (no trailing `/v1` needed).
    public var baseURL: URL
    /// Bearer credential, if the endpoint requires one.
    public var apiKey: Secret?
    /// Speech-to-text model name (multipart `model` field).
    public var sttModel: String
    /// Text-to-speech model name (JSON `model` field).
    public var ttsModel: String
    /// Voice used when the caller does not pick one (`voice` field).
    public var defaultVoice: String
    /// TTS `response_format`; `pcm` keeps chunks as raw PCM16 for `AudioOutput`.
    public var ttsResponseFormat: String
    /// Sample rate of raw PCM TTS responses (OpenAI `pcm` is 24 kHz mono).
    public var ttsSampleRate: Int
    /// Locales advertised by STT sessions created from this configuration.
    public var sttLocales: [String]
    /// Optional recognition hint (`prompt` field) passed to OpenAI-compatible transcriptions.
    public var sttPrompt: String?

    public init(
        baseURL: URL = URL(string: "https://api.openai.com") ?? URL(fileURLWithPath: "/"),
        apiKey: Secret? = nil,
        sttModel: String = "whisper-1",
        ttsModel: String = "tts-1",
        defaultVoice: String = "alloy",
        ttsResponseFormat: String = "pcm",
        ttsSampleRate: Int = 24_000,
        sttLocales: [String] = ["pt-BR", "en-US"],
        sttPrompt: String? = nil
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.sttModel = sttModel
        self.ttsModel = ttsModel
        self.defaultVoice = defaultVoice
        self.ttsResponseFormat = ttsResponseFormat
        self.ttsSampleRate = ttsSampleRate
        self.sttLocales = sttLocales
        self.sttPrompt = sttPrompt
    }

    /// Builds a configuration from a frozen ``ProviderConfig`` plus its secret.
    public init(config: ProviderConfig, apiKey: Secret? = nil) {
        #if os(Windows)
        let prompt = config.options["prompt"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        let prompt: String? = nil
        #endif
        self.init(
            baseURL: config.baseURL ?? URL(string: "https://api.openai.com") ?? URL(fileURLWithPath: "/"),
            apiKey: apiKey,
            sttModel: config.kind == .speechToText ? config.model : "whisper-1",
            ttsModel: config.kind == .textToSpeech ? config.model : "tts-1",
            defaultVoice: config.options["voice"] ?? "alloy",
            ttsResponseFormat: config.options["responseFormat"] ?? "pcm",
            ttsSampleRate: Int(config.options["sampleRate"] ?? "") ?? 24_000,
            sttLocales: config.options["locales"].map { $0.split(separator: ",").map(String.init) } ?? ["pt-BR", "en-US"],
            sttPrompt: (prompt?.isEmpty == false) ? prompt : nil
        )
    }

    func appendingPath(_ path: String) -> URL {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let clean = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return URL(string: base + "/" + clean) ?? baseURL
    }

    /// Opper transcribes at its own address and takes JSON; its OpenAI-compatible base has no audio route.
    var opperTranscriptionURL: URL? {
        #if os(Windows)
        guard let host = baseURL.host?.lowercased(), host == "opper.ai" || host.hasSuffix(".opper.ai") else { return nil }
        return URL(string: "https://\(host)/v3/audio/transcriptions")
        #else
        return nil
        #endif
    }

    func authorizationHeader() -> [String: String] {
        guard let apiKey else { return [:] }
        return ["Authorization": "Bearer \(apiKey.reveal())"]
    }
}

/// Maps an HTTP response onto the frozen error contract without leaking bodies.
enum SpeechHTTPError {
    static func check(_ response: HTTPResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            let preview = String(data: response.body, encoding: .utf8) ?? ""
            throw VersaillesError.http(status: response.statusCode, bodyPreview: Redactor.httpBodyPreview(preview))
        }
    }
}

/// File-upload speech-to-text over an OpenAI-compatible `/v1/audio/transcriptions` endpoint.
///
/// Audio is buffered per utterance and sent as one WAV multipart upload on
/// `finishInput()`, emitting a single final transcript. The endpoint has no
/// streaming mode in this contract, so the provider does not advertise
/// `streamingSpeechToText`.
public final class OpenAISpeechToTextProvider: SpeechToTextProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.speechToText
    public let displayName: String
    public let capabilities: Set<Capability> = [.speechToText, .audioInput]

    private let configuration: OpenAISpeechConfiguration
    private let transport: any HTTPTransport

    public init(
        id: ProviderID = ProviderID(rawValue: "openai-stt"),
        displayName: String = "OpenAI-compatible Speech-to-Text (BYOK)",
        configuration: OpenAISpeechConfiguration,
        transport: any HTTPTransport
    ) {
        self.id = id
        self.displayName = displayName
        self.configuration = configuration
        self.transport = transport
    }

    /// Convenience initializer driven by a ``ProviderConfig``.
    public convenience init(config: ProviderConfig, apiKey: Secret?, transport: any HTTPTransport) {
        self.init(
            id: config.id,
            displayName: "OpenAI-compatible Speech-to-Text (BYOK)",
            configuration: OpenAISpeechConfiguration(config: config, apiKey: apiKey),
            transport: transport
        )
    }

    public func supportedLocales() async -> [String] {
        configuration.sttLocales
    }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        OpenAISpeechToTextSession(
            providerID: id.rawValue,
            locale: Self.languageCode(for: locale),
            displayLocale: locale,
            expectedFormat: format,
            configuration: configuration,
            transport: transport
        )
    }

    /// OpenAI expects an ISO-639-1 language (`pt`), not a BCP-47 tag (`pt-BR`).
    /// Accepts `_` separators too (`pt_BR` → `pt`).
    static func languageCode(for locale: String) -> String {
        let normalized = locale.replacingOccurrences(of: "_", with: "-")
        let primary = normalized.split(separator: "-").first.map(String.init) ?? normalized
        return primary.lowercased()
    }
}

/// One buffering STT session for the file-upload endpoint.
public final class OpenAISpeechToTextSession: SpeechToTextSession, @unchecked Sendable {
    private struct State {
        var chunks: [AudioChunk] = []
        var cancelled = false
        var utteranceID = UUID()
        var startedAt = Date()
    }

    private let lock = NSLock()
    private var state = State()

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }
    private let providerID: String
    private let locale: String
    private let displayLocale: String
    private let expectedFormat: AudioFormat
    private let configuration: OpenAISpeechConfiguration
    private let transport: any HTTPTransport
    private let (stream, continuation) = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))

    /// Transcript updates for this session (single session-owned stream).
    public var transcripts: AsyncThrowingStream<Transcript, Error> { stream }

    init(
        providerID: String,
        locale: String,
        displayLocale: String,
        expectedFormat: AudioFormat,
        configuration: OpenAISpeechConfiguration,
        transport: any HTTPTransport
    ) {
        self.providerID = providerID
        self.locale = locale
        self.displayLocale = displayLocale
        self.expectedFormat = expectedFormat
        self.configuration = configuration
        self.transport = transport
    }

    public func append(_ chunk: AudioChunk) async throws {
        // Validate against the session's expected format (achado 7): a
        // mismatched chunk would otherwise be silently dropped by the WAV
        // encoder, corrupting the utterance without any signal.
        guard chunk.format == expectedFormat else {
            throw VersaillesError.invalidInput(
                "Audio chunk format \(chunk.format) does not match session format \(expectedFormat)"
            )
        }
        try withState { state in
            guard !state.cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
            state.chunks.append(chunk)
        }
    }

    /// A microphone left open may wait a minute for the sentence. That wait is not sent: only the second before the
    /// first sound that is anything next to the loudest one.
    public static func withoutLeadingSilence(_ chunks: [AudioChunk]) -> [AudioChunk] {
        guard chunks.allSatisfy({ $0.format.encoding == .pcmInt16 }) else { return chunks }
        let peaks = chunks.map { chunk in
            chunk.data.withUnsafeBytes { bytes in bytes.bindMemory(to: Int16.self).reduce(0) { max($0, abs(Int($1))) } }
        }
        let floor = (peaks.max() ?? 0) / 10
        guard let first = peaks.firstIndex(where: { $0 > floor }) else { return chunks }
        var (start, before) = (first, 0.0)
        while start > 0, before < 1 {
            start -= 1
            let format = chunks[start].format
            before += Double(chunks[start].data.count / (2 * max(1, format.channelCount))) / format.sampleRate
        }
        return Array(chunks[start...])
    }

    /// Uploads the buffered utterance and only returns after yielding the
    /// final transcript to `transcripts` (or returning cleanly with no final
    /// when no audio was buffered or the server returned empty text) —
    /// contract #2 guarantee.
    public func finishInput() async throws {
        let snapshot: (chunks: [AudioChunk], utteranceID: UUID, startedAt: Date) = try withState { state in
            guard !state.cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
            let snapshot = (chunks: state.chunks, utteranceID: state.utteranceID, startedAt: state.startedAt)
            state.chunks = []
            state.utteranceID = UUID()
            state.startedAt = Date()
            return snapshot
        }
        let chunks = snapshot.chunks
        let utteranceID = snapshot.utteranceID
        let startedAt = snapshot.startedAt
        guard !chunks.isEmpty else { return }

        #if os(Windows)
        let heard = Self.withoutLeadingSilence(chunks)
        #else
        let heard = chunks
        #endif
        guard let wav = WAVEncoder.wav(from: heard) else {
            throw VersaillesError.invalidInput("No audio to transcribe")
        }
        let request = try configuration.opperTranscriptionURL.map { try opperRequest(url: $0, wav: wav) } ?? uploadRequest(wav: wav)

        let response: HTTPResponse
        do {
            response = try await transport.send(request)
        } catch let error as VersaillesError {
            throw error
        } catch {
            throw VersaillesError.network(String(describing: error))
        }
        try SpeechHTTPError.check(response)

        let text = try Self.parseText(from: response.body)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        continuation.yield(Transcript(
            id: utteranceID,
            text: trimmed,
            isFinal: true,
            locale: Self.bcp47Locale(displayLocale),
            confidence: nil,
            startedAt: startedAt,
            updatedAt: Date(),
            providerID: providerID
        ))
    }

    private func opperRequest(url: URL, wav: Data) throws -> HTTPRequest {
        var payload = [
            "model": configuration.sttModel,
            "audio": "data:audio/wav;base64," + wav.base64EncodedString(),
            "language": locale,
        ]
        if let prompt = configuration.sttPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            payload["prompt"] = prompt
        }
        var headers = configuration.authorizationHeader()
        headers["Content-Type"] = "application/json"
        return HTTPRequest(url: url, method: "POST", headers: headers, body: try JSONSerialization.data(withJSONObject: payload))
    }

    private func uploadRequest(wav: Data) -> HTTPRequest {
        let boundary = MultipartFormData.makeBoundary()
        var parts: [MultipartFormData.Part] = [
            MultipartFormData.Part(name: "file", value: wav, filename: "audio.wav", contentType: "audio/wav"),
            MultipartFormData.Part(name: "model", value: Data(configuration.sttModel.utf8)),
            MultipartFormData.Part(name: "language", value: Data(locale.utf8)),
            MultipartFormData.Part(name: "response_format", value: Data("json".utf8)),
        ]
        if let prompt = configuration.sttPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            parts.append(MultipartFormData.Part(name: "prompt", value: Data(prompt.utf8)))
        }
        var headers = configuration.authorizationHeader()
        headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
        return HTTPRequest(
            url: configuration.appendingPath("v1/audio/transcriptions"),
            method: "POST",
            headers: headers,
            body: MultipartFormData.body(parts: parts, boundary: boundary)
        )
    }

    public func cancel() async {
        withState { state in
            state.cancelled = true
            state.chunks = []
        }
        continuation.finish()
    }

    static func parseText(from body: Data) throws -> String {
        guard let object = try? JSONSerialization.jsonObject(with: body),
              let dict = object as? [String: Any],
              let text = dict["text"] as? String
        else {
            throw VersaillesError.decoding("Transcription response has no text field")
        }
        return text
    }

    static func bcp47Locale(_ displayLocale: String) -> String {
        let parts = displayLocale.split(separator: "-")
        guard parts.count == 2 else { return displayLocale }
        return "\(parts[0].lowercased())-\(parts[1].uppercased())"
    }
}

/// Streaming text-to-speech over an OpenAI-compatible `/v1/audio/speech` endpoint.
///
/// Requests raw `pcm` when configured so streamed bytes map directly onto
/// contract ``AudioChunk`` values (mono PCM16); cancelling consumption ends
/// the transport stream.
public final class OpenAISpeechTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.textToSpeech
    public let displayName: String
    public let capabilities: Set<Capability> = [.textToSpeech, .streamingOutput]

    private let configuration: OpenAISpeechConfiguration
    private let transport: any HTTPTransport

    public init(
        id: ProviderID = ProviderID(rawValue: "openai-tts"),
        displayName: String = "OpenAI-compatible Text-to-Speech (BYOK)",
        configuration: OpenAISpeechConfiguration,
        transport: any HTTPTransport
    ) {
        self.id = id
        self.displayName = displayName
        self.configuration = configuration
        self.transport = transport
    }

    /// Convenience initializer driven by a ``ProviderConfig``.
    public convenience init(config: ProviderConfig, apiKey: Secret?, transport: any HTTPTransport) {
        self.init(
            id: config.id,
            displayName: "OpenAI-compatible Text-to-Speech (BYOK)",
            configuration: OpenAISpeechConfiguration(config: config, apiKey: apiKey),
            transport: transport
        )
    }

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuration = self.configuration
        let transport = self.transport
        return AsyncThrowingStream<AudioChunk, Error> { continuation in
            guard !trimmed.isEmpty else {
                continuation.finish()
                return
            }
            var payload: [String: Any] = [
                "model": configuration.ttsModel,
                "input": trimmed,
                "voice": voice ?? configuration.defaultVoice,
                "response_format": configuration.ttsResponseFormat,
            ]
            if configuration.ttsResponseFormat == "pcm" {
                payload["speed"] = 1.0
            }
            guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
                continuation.finish(throwing: VersaillesError.invalidInput("Could not encode speech request"))
                return
            }
            var headers = configuration.authorizationHeader()
            headers["Content-Type"] = "application/json"
            headers["Accept"] = "audio/*"
            let request = HTTPRequest(
                url: configuration.appendingPath("v1/audio/speech"),
                method: "POST",
                headers: headers,
                body: body
            )
            let task = Task {
                do {
                    let sampleRate = Double(configuration.ttsSampleRate)
                    let chunkFormat = AudioFormat(sampleRate: sampleRate, channelCount: 1, encoding: .pcmInt16)
                    // PCM16 splits on odd byte counts would corrupt every
                    // downstream sample (achado 6 / Q1): hold the leftover
                    // byte and prepend it to the next network chunk, so
                    // every emitted chunk has an even byte count and the
                    // concatenation stays byte-exact.
                    var leftover: UInt8?
                    var samplesEmitted: UInt64 = 0
                    func emit(_ data: Data) {
                        guard !data.isEmpty else { return }
                        // Host time derived from accumulated audio duration
                        // (monotonic by construction), never from byte counts.
                        let hostTime = UInt64((Double(samplesEmitted) / sampleRate) * 1_000_000_000)
                        samplesEmitted += UInt64(data.count / 2)
                        continuation.yield(AudioChunk(format: chunkFormat, data: data, hostTimeNanos: hostTime))
                    }
                    for try await data in transport.stream(request) {
                        if Task.isCancelled { break }
                        guard !data.isEmpty else { continue }
                        var merged = Data()
                        if let pending = leftover { merged.append(pending) }
                        merged.append(data)
                        if merged.count % 2 == 1 {
                            leftover = merged.last
                            merged = merged.dropLast()
                        } else {
                            leftover = nil
                        }
                        emit(merged)
                    }
                    // A trailing odd byte cannot form a sample; drop it
                    // rather than emitting a corrupt half-sample (only
                    // possible with a malformed stream).
                    continuation.finish()
                } catch let error as VersaillesError {
                    continuation.finish(throwing: error)
                } catch {
                    if Task.isCancelled {
                        continuation.finish(throwing: VersaillesError.cancelled)
                    } else {
                        continuation.finish(throwing: VersaillesError.network(String(describing: error)))
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
