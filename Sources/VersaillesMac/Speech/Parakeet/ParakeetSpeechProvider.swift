#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import VersaillesCore
import VersaillesProviders

/// What was read in an utterance. `wordMarks`: the samples where each word starts and then where the last one ends, or
/// none when nobody says.
struct ParakeetReading: Sendable {
    var text: String
    var confidence: Double?
    var wordMarks: [Int] = []

    /// A shorter sound goes in with silence after it: alone, a quiet half second comes back as "Yeah.".
    static func filledToOneSecond(_ samples: [Float], sampleRate: Int = 16_000) -> [Float] {
        samples + Array(repeating: 0, count: max(0, sampleRate - samples.count))
    }
}

/// What a press that did not become speech left of the voice model (logged as `voice model not needed … action=`).
public enum ParakeetListeningRelease: String, Sendable {
    /// The press loaded the model (or was loading it), and it went back at once.
    case released
    /// A model loaded before the press, or kept loaded by choice, stays with its idle timer.
    case kept
    /// No model was loaded or loading: nothing to give back (the log said "kept" here before round 7c).
    case nothing
}

#if canImport(CoreML)

/// Offline Parakeet Ultra speech recognition through direct CoreML inference.
///
/// The model has no streaming mode. While someone speaks, the session re-transcribes the audio gathered so far
/// about once a second (only when there is new speech, one at a time) and publishes it as a partial, so the
/// live-speech path can act before the release. When the person pauses it does so at once, and that partial says so
/// (`Transcript.endsSegment`). With music behind the voice no silence is heard, and the pause is where the words stop
/// changing. The final is one transcription of the whole utterance. Neither it nor a partial reads again a window that
/// ended before (`ParakeetProgress`): the text is the same, and a long utterance costs at the release what a short one does.
/// Measured 20/12/2026 on an M5 (warm model): 50–80 ms per partial for 1–7 s of audio, 0.34 s of CPU for the
/// seven partials of a 7 s request, no measurable memory growth.
public final class ParakeetSpeechToTextProvider: SpeechToTextProvider, SpeechPrewarming {
    public let id = ProviderID(rawValue: "parakeet-local")
    public let kind = ProviderKind.speechToText
    public let displayName = "Parakeet Ultra (local)"
    public let capabilities: Set<Capability> = [.speechToText, .audioInput]
    public var rawID: String { id.rawValue }
    private let modelManager: ParakeetModelManager
    private let inference: ParakeetCoreMLInference
    private let partials: ParakeetPartialPolicy?
    private let personalWords: @Sendable () -> PersonalWords

    /// `livePartials`: publish re-transcribed partials while the person speaks (see the type's note).
    /// `keepLoaded`: read at every use; true keeps the model in memory (see `VoiceModelResidency`, off by default).
    /// `personalWords`: read when each listening starts.
    public init(modelManager: ParakeetModelManager = ParakeetModelManager(), idleTimeout: Duration = .seconds(60),
                livePartials: Bool = true,
                keepLoaded: @escaping @Sendable () -> Bool = { VoiceModelResidency.keepVoiceModelLoaded() },
                personalWords: @escaping @Sendable () -> PersonalWords = { .load() }) {
        self.personalWords = personalWords
        self.modelManager = modelManager
        inference = ParakeetCoreMLInference(directory: modelManager.modelDirectory, idleTimeout: idleTimeout,
                                            keepLoaded: keepLoaded)
        partials = livePartials ? .standard : nil
    }

    /// The languages the model was trained on; it tells them apart by itself.
    static let locales = ["pt-BR", "en-US", "de-DE", "fr-FR", "es-ES", "it-IT", "ru-RU", "uk-UA", "hr-HR", "sl-SI", "lv-LV", "lt-LT", "et-EE", "fi-FI", "sv-SE", "da-DK", "nl-NL", "pl-PL", "cs-CZ", "sk-SK", "hu-HU", "ro-RO", "bg-BG", "el-GR", "mt-MT"]

    public func supportedLocales() async -> [String] { Self.locales }

    /// Loads the models and runs one second of silence so the first utterance is fast.
    ///
    /// Cancellable, and a cancelled caller returns **immediately**: the shared load task is
    /// cancelled and stops before its next model load. A `MLModel.load` already in flight cannot be
    /// interrupted, so it finishes in the background (cold, at most the encoder load, ~18 s on an
    /// M1 with an empty CoreML cache; <1 s once the system cache is warm) and the models it
    /// produced are then released; a later call waits for that unwind instead of loading twice.
    /// The adopted peak footprint during a cold preparation is about 1.3 GB (conservative ceiling;
    /// ~670 MB resident once loaded). Requires a `.ready` model; no network.
    public func warmUp() async throws {
        guard await modelManager.state == .ready else {
            throw VersaillesError.providerUnavailable("Download Parakeet Ultra explicitly before using it")
        }
        try await inference.warmUp()
    }

    /// Call after `keepVoiceModelLoaded` changes: applies it to a model that is loaded now.
    public func voiceResidencyChanged() async {
        await inference.residencyChanged()
    }

    public func prepareForListening(locale _: String) async {
        guard await modelManager.state == .ready else { return }
        try? await inference.prepareForListening()
    }

    /// The press that prepared listening did not become speech (a tap that types, or no microphone): gives back
    /// what that press loaded, at once, and stops its preparation. Returns what happened to the model.
    public func listeningNotNeeded() async -> ParakeetListeningRelease {
        await inference.listeningAbandoned()
    }

    /// Reads 16 kHz audio only if the model is in memory: nil if it is not, or on a failure.
    func readNow(_ samples: [Float]) async -> PlayedSpeech.Reading? {
        guard await inference.isLoaded, let reading = try? await inference.read(samples) else { return nil }
        return .init(text: reading.text, times: reading.wordMarks.map { Double($0) / 16_000 })
    }

    /// Reads a whole sentence, in one format, with the person's words. Waits for the model if it is not in memory.
    func read(_ sound: [AudioChunk]) async -> SecondReader.Reading? {
        guard let first = sound.first else { return nil }
        let whole = AudioChunk(format: first.format, data: sound.reduce(into: Data()) { $0.append($1.data) }, hostTimeNanos: first.hostTimeNanos)
        guard let samples = try? ParakeetSpeechSession.convert(whole), !samples.isEmpty else { return nil }
        guard let reading = try? await inference.read(samples, words: personalWords()) else { return nil }
        var heardAt = UtteranceClock(rate: 16_000), bytes = 0
        for chunk in sound {
            let before = samples.count * bytes / whole.data.count
            bytes += chunk.data.count
            heardAt.append(samples.count * bytes / whole.data.count - before, endingAt: chunk.hostTimeNanos)
        }
        return .init(text: reading.text, wordTimes: heardAt.times(ofSamples: reading.wordMarks))
    }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard await modelManager.state == .ready else {
            throw VersaillesError.providerUnavailable("Download Parakeet Ultra explicitly before using it")
        }
        let supported = await supportedLocales()
        guard supported.contains(locale) || supported.contains(where: { $0.prefix(2) == locale.prefix(2) }) else {
            throw VersaillesError.unsupported("Locale \(locale) is not supported by Parakeet Ultra")
        }
        return ParakeetSpeechSession(locale: locale, format: format, providerID: rawID, inference: inference,
                                     partials: partials, words: personalWords())
    }
}
#endif

/// When the session re-transcribes the audio so far to publish a partial.
struct ParakeetPartialPolicy: Sendable {
    /// New audio needed before the next partial.
    var interval: Duration = .seconds(1)
    /// This much silence after new speech is a pause: the partial comes then, without waiting for `interval`.
    var pause: Duration = .milliseconds(200)
    /// Where music hides the silences, the words are what stops: the audio is read this often while they change, and
    /// `standingInterval` after they came out the same.
    var changingInterval: Duration = .milliseconds(500)
    var standingInterval: Duration = .milliseconds(250)
    /// The same words for this long are a pause, when they can be a whole sentence.
    var standingPause: Duration = .milliseconds(500)
    /// And when they visibly go on ("manda um e-mail para").
    var standingPauseMidSentence: Duration = .milliseconds(1_500)
    /// RMS level that counts as speech while the recording does not tell voice from background
    /// (`ParakeetSpeechLevels`): silence never costs a transcription.
    var speechLevel: Float = 0.02
    /// Past this much audio, no more partials (each would cost more than it gives); the final still comes, and each
    /// window that ends is read for it meanwhile.
    var maximumAudio: Duration = .seconds(30)
    /// Past this much, what is left waits for the final again: a microphone forgotten open beside a television would keep
    /// the model reading, and in memory, for as long as it stayed so.
    var maximumAhead: Duration = .seconds(600)
    /// A partial that took `t` delays the next one by at least `t × loadFactor`: a slow Mac spends at most about
    /// a third of the time on partials.
    var loadFactor: Double = 3

    static let standard = ParakeetPartialPolicy()

    static func samples(_ duration: Duration) -> Int {
        Int(Double(duration.components.seconds) * 16_000 + Double(duration.components.attoseconds) * 16_000 / 1e18)
    }
}

/// What a reader keeps of an utterance that may still be going on, so that it need not read all of it again. Only the
/// reader knows what is in it. One per utterance, whose audio only grows and which is always read with the same words of
/// the person.
///
/// `@unchecked Sendable` justification: `stored` is only touched inside `lock`.
final class ParakeetProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any Sendable)?

    var kept: (any Sendable)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A reader that takes the audio in windows and never reads again one with audio after it. One that keeps nothing is only
/// a `ParakeetTranscribing`: it is given the whole audio each time, and nothing ahead of the final.
protocol ParakeetWindowReading: ParakeetTranscribing {
    /// Reads only the windows `progress` does not have.
    func read(_ samples: [Float], words: PersonalWords, progress: ParakeetProgress) async throws -> ParakeetReading
    /// The samples of the first window `progress` does not have.
    func nextWindow(after progress: ParakeetProgress) -> Range<Int>
    /// Reads that window, for `progress` alone. `window`: its audio, all of it, of an utterance that goes on after it.
    func readAhead(_ window: [Float], words: PersonalWords, progress: ParakeetProgress) async throws
}
#if canImport(CoreML)
extension ParakeetCoreMLInference: ParakeetWindowReading {}
#endif

protocol ParakeetTranscribing: Sendable {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?)
    /// The same, with when each piece of the words started.
    func read(_ samples: [Float]) async throws -> ParakeetReading
    /// The same, with the person's words where they were said.
    func read(_ samples: [Float], words: PersonalWords) async throws -> ParakeetReading
}
extension ParakeetTranscribing {
    func read(_ samples: [Float], words _: PersonalWords) async throws -> ParakeetReading { try await read(samples) }

    func read(_ samples: [Float]) async throws -> ParakeetReading {
        let (text, confidence) = try await transcribe(samples)
        return ParakeetReading(text: text, confidence: confidence)
    }
}
#if canImport(CoreML)
extension ParakeetCoreMLInference: ParakeetTranscribing {}
#endif

actor ParakeetSpeechSession: SpeechToTextSession {
    private let locale: String
    private let format: AudioFormat
    private let providerID: String
    private let inference: any ParakeetTranscribing
    /// The same reader, when it keeps the windows it read.
    private let windowed: (any ParakeetWindowReading)?
    private let words: PersonalWords
    private var samples: [Float] = []
    private var cancelled = false
    private var finalizing = false
    private var transcriptionTask: Task<ParakeetReading, Error>?
    /// When the samples of this utterance were heard.
    private var heardAt = UtteranceClock(rate: 16_000)
    private var utteranceID = UUID()
    private var startedAt = Date()
    private let partials: ParakeetPartialPolicy?
    /// Measures how long a partial took, which stretches the interval to the next one. Real time in the app; a test
    /// passes a clock its fake transcriber advances, so the outcome never depends on how loaded the machine is.
    private let clock: any Clock<Duration>
    private var partialTask: Task<Void, Never>?
    /// What was read of this utterance for good, which no other reading repeats.
    private var progress = ParakeetProgress()
    /// A window being read while the person speaks, past `maximumAudio`.
    private var aheadTask: Task<Void, Never>?
    /// How much audio there has to be before the next one is looked at.
    private var samplesBeforeNextAhead = 0
    /// How many of them failed in this utterance.
    private var aheadMisses = 0
    /// Samples already covered by the last partial (or found silent).
    private var samplesAtLastPartial = 0
    private var partialIntervalSamples = 16_000
    /// New audio the last partial's cost asks for before the next one, a pause included (`loadFactor`).
    private var loadSamples = 0
    private var lastPartialText = ""
    private var levels: ParakeetSpeechLevels
    /// Samples covered by the last partial started at a pause.
    private var samplesAtLastPause = 0
    /// The partial running now was started at a pause.
    private var transcribingPause = false
    /// The confidence of the last partial published, for when its words go out again.
    private var lastPartialConfidence: Double?
    /// The last partial published said the person paused, and nothing since said they went on.
    private var pauseIsPublished = false
    /// The words of the last partial, and how much audio had been read when they first came out like that.
    private var standingWords: [String] = []
    private var standingSince = 0
    /// Sound came back after a pause and no new word with it yet: it may be a beat of the music, not the person.
    private var soundCameBack = false
    /// The pause published was found in the words, with no silence heard: only new words end it.
    private var pauseIsInTheWords = false
    nonisolated var marksPauses: Bool { partials != nil }
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(locale: String, format: AudioFormat, providerID: String, inference: any ParakeetTranscribing,
         partials: ParakeetPartialPolicy? = nil, words: PersonalWords = PersonalWords(), clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        self.locale = locale
        self.format = format
        self.providerID = providerID
        self.inference = inference
        windowed = inference as? any ParakeetWindowReading
        self.words = words
        self.partials = partials
        levels = ParakeetSpeechLevels(fixedLevel: (partials ?? .standard).speechLevel)
        if let partials { partialIntervalSamples = ParakeetPartialPolicy.samples(partials.interval) }
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled, !finalizing else { throw VersaillesError.invalidInput("Parakeet session is not accepting audio") }
        guard chunk.format.sampleRate == format.sampleRate,
            chunk.format.channelCount == format.channelCount,
            chunk.format.encoding == format.encoding
        else { throw VersaillesError.invalidInput("Parakeet audio chunks must have a consistent format") }
        let converted = try Self.convert(chunk)
        samples.append(contentsOf: converted)
        heardAt.append(converted.count, endingAt: chunk.hostTimeNanos)
        guard partials != nil else { return }
        levels.append(converted)
        publishResumedSpeech()
        startPartialIfDue()
        readAheadIfDue()
    }

    /// Past `maximumAudio` nothing more is published, but the final needs each window that ends, whatever is said next:
    /// read now, it is not waited for at the release. One at a time, and never beside a partial.
    private func readAheadIfDue() {
        guard let windowed, let partials, partialTask == nil, aheadTask == nil, aheadMisses < 2,
              samples.count > ParakeetPartialPolicy.samples(partials.maximumAudio),
              samples.count <= ParakeetPartialPolicy.samples(partials.maximumAhead),
              samples.count >= samplesBeforeNextAhead, samples.count - samplesAtLastPartial >= loadSamples else { return }
        let range = windowed.nextWindow(after: progress)
        guard samples.count > range.upperBound else { return }
        // Silence waits for a voice after it. Until then this may be a microphone left open, and reading it would hold the
        // model in memory for words that are not coming; if the end comes first, the final reads it, as it always did.
        guard levels.hasSpeech(after: range.lowerBound, threshold: levels.threshold) else {
            samplesBeforeNextAhead = samples.count + ParakeetPartialPolicy.samples(partials.interval)
            return
        }
        let start = samples.count, window = Array(samples[range]), progress = progress
        aheadTask = Task { [clock, words] in
            // One that fails is read by the final, which says so if it fails too.
            let took = await clock.measure { try? await windowed.readAhead(window, words: words, progress: progress) }
            self.aheadTask = nil
            guard windowed.nextWindow(after: progress) != range else {
                // Tried once more, after as long as a window lasts; then all that is missing is left to the final. Another
                // load of the model, which starts over from the first window, is not a failure.
                self.aheadMisses += 1
                self.samplesBeforeNextAhead = start + range.count
                return
            }
            // A slow Mac rests between two, as between partials.
            self.samplesBeforeNextAhead = start + Int(Double(ParakeetPartialPolicy.samples(took)) * partials.loadFactor)
        }
    }

    /// Partials and the final with the same words, or what was acted on early would not be what was asked.
    private nonisolated func read(_ samples: [Float], progress: ParakeetProgress) async throws -> ParakeetReading {
        if let windowed { return try await windowed.read(samples, words: words, progress: progress) }
        return words.isEmpty ? try await inference.read(samples) : try await inference.read(samples, words: words)
    }

    /// Re-transcribes the utterance so far when the person paused after new speech, or when enough new speech arrived.
    /// Never while a partial is running: a pause that comes meanwhile is read when it ends.
    private func startPartialIfDue() {
        guard let partials, partialTask == nil, !finalizing, !cancelled,
              samples.count <= ParakeetPartialPolicy.samples(partials.maximumAudio) else { return }
        let fresh = samples.count - samplesAtLastPartial
        guard fresh >= loadSamples else { return }
        let threshold = levels.threshold
        let watching = isWatchingTheWords
        let pauses = levels.isSilent(last: ParakeetPartialPolicy.samples(partials.pause), threshold: threshold)
            && levels.hasSpeech(after: samplesAtLastPause, threshold: threshold)
        if !pauses, watching {
            let changed = samplesAtLastPartial == standingSince
            guard fresh >= ParakeetPartialPolicy.samples(changed ? partials.changingInterval : partials.standingInterval) else { return }
        } else if !pauses {
            guard fresh >= partialIntervalSamples else { return }
            // Silence or noise only: nothing new to read, nothing spent.
            guard levels.hasSpeech(after: samplesAtLastPartial, threshold: threshold) else {
                samplesAtLastPartial = samples.count
                return
            }
            // The voice just stopped: in a moment this is a pause, read once, or the person goes on.
            guard !levels.isSilent(last: ParakeetSpeechLevels.windowSamples, threshold: threshold) else { return }
        }
        samplesAtLastPartial = samples.count
        transcribingPause = pauses
        if pauses { samplesAtLastPause = samples.count }
        let snapshot = samples
        let id = utteranceID
        partialTask = Task { [clock, progress] in
            var result: (text: String, confidence: Double?)?
            let took = await clock.measure {
                result = (try? await self.read(snapshot, progress: progress)).map { ($0.text, $0.confidence) }
            }
            self.partialFinished(result, id: id, took: took)
        }
    }

    /// Words came and the levels cannot tell when they stopped. Ends once the words stood still for the longest pause:
    /// music alone is not read over and over.
    private var isWatchingTheWords: Bool {
        guard let partials, !standingWords.isEmpty else { return false }
        // After a pause it is most often the person: their words come first, and a beat has none.
        let isBeat = soundCameBack && samples.count - standingSince >= ParakeetPartialPolicy.samples(partials.standingPause)
        guard isBeat || !levels.tellVoiceFromBackground else { return false }
        return samplesAtLastPartial - standingSince < ParakeetPartialPolicy.samples(partials.standingPauseMidSentence)
    }

    /// Notes what was read in the first `read` samples. True when the same words stood still long enough to be a pause.
    private func wordsStandStill(_ text: String, read: Int) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard words == standingWords else {
            standingWords = words
            standingSince = read
            soundCameBack = false
            return false
        }
        guard let partials, !words.isEmpty, !pauseIsPublished,
              soundCameBack || !levels.tellVoiceFromBackground else { return false }
        let still = read - standingSince
        return still >= ParakeetPartialPolicy.samples(partials.standingPauseMidSentence)
            || still >= ParakeetPartialPolicy.samples(partials.standingPause) && SpokenSentence.isComplete(text)
    }

    private func partialFinished(_ result: (text: String, confidence: Double?)?, id: UUID, took: Duration) {
        partialTask = nil
        let atPause = transcribingPause
        transcribingPause = false
        if let partials {
            let base = ParakeetPartialPolicy.samples(partials.interval)
            loadSamples = Int(Double(ParakeetPartialPolicy.samples(took)) * partials.loadFactor)
            partialIntervalSamples = max(base, loadSamples)
        }
        guard !cancelled, id == utteranceID else { return }
        // A partial that finished after the final was asked for is stale: never publish it.
        guard !finalizing else { return }
        if let result {
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Speech that came back while the pause was being read: the words stand, the pause does not.
            let silent = atPause && !levels.hasSpeech(after: samplesAtLastPause, threshold: levels.threshold)
            let still = wordsStandStill(text, read: samplesAtLastPartial)
            // The same words, written with another comma, do not undo a pause found in them.
            let sameWords = pauseIsPublished && pauseIsInTheWords && standingSince < samplesAtLastPartial
            let ends = silent || still
            if !text.isEmpty, ends || (text != lastPartialText && !sameWords) {
                lastPartialText = text
                pauseIsInTheWords = still || !silent
                publishPartial(text, confidence: result.confidence, endsSegment: ends)
            }
        }
        startPartialIfDue()
    }

    /// The person talks again after a pause: the same words go out once more without the mark, so whoever waits for
    /// the pause to last ("rola para baixo… até o fim") stops waiting before the new words are read.
    private func publishResumedSpeech() {
        guard pauseIsPublished, !pauseIsInTheWords, !lastPartialText.isEmpty,
              levels.hasSpeech(after: samplesAtLastPause, threshold: levels.threshold) else { return }
        // From the first time only: beats that keep coming back with no word are one long pause.
        if !soundCameBack { standingSince = samples.count }
        soundCameBack = true
        publishPartial(lastPartialText, confidence: lastPartialConfidence, endsSegment: false)
    }

    private func publishPartial(_ text: String, confidence: Double?, endsSegment: Bool) {
        pauseIsPublished = endsSegment
        lastPartialConfidence = confidence
        pair.continuation.yield(Transcript(
            id: utteranceID, text: text, isFinal: false, locale: locale, confidence: confidence,
            startedAt: startedAt, updatedAt: Date(), providerID: providerID, endsSegment: endsSegment
        ))
    }

    /// Emits the final transcript before returning: always one transcription of the whole utterance. What was read at
    /// the last pause never stands for it, even when only silence seems to follow: a "não" said low passes for silence,
    /// and the request would go on without it (21/12/2026). So every sample is read, silence included; only what
    /// `progress` has, windows read to their end and with audio after them, is not read twice.
    ///
    /// With no buffered audio the utterance closes explicitly **without a final**: the stream stays
    /// open for the next utterance and nothing is emitted (the contract allows an utterance to
    /// close without a final, as Apple's session does), so an empty "final" can never reach the
    /// command pipeline. The utterance identity is not consumed.
    func finishInput() async throws {
        guard !cancelled else { return }
        guard !finalizing else { throw VersaillesError.invalidInput("Parakeet finalization is already running") }
        finalizing = true
        defer { finalizing = false }
        // A partial still running is never published (it sees `finalizing`); wait so the final never races it.
        if let partialTask {
            partialTask.cancel()
            await partialTask.value
        }
        // A window being read ahead is one the final needs: it ends, instead of being read again.
        await aheadTask?.value
        samplesBeforeNextAhead = 0
        aheadMisses = 0
        samplesAtLastPartial = 0
        samplesAtLastPause = 0
        lastPartialText = ""
        pauseIsPublished = false
        pauseIsInTheWords = false
        standingWords = []
        standingSince = 0
        soundCameBack = false
        levels.removeAll()
        guard !samples.isEmpty else { return }
        let current = samples
        samples.removeAll(keepingCapacity: true)
        let heardAt = heardAt
        self.heardAt.removeAll()
        let id = utteranceID
        let started = startedAt
        let progress = progress
        self.progress = ParakeetProgress()
        utteranceID = UUID()
        startedAt = Date()
        let task = Task {
            do { return try await self.read(current, progress: progress) } catch VersaillesError.timeout where self.windowed != nil {
                // A call of the model never answered. That load of it is gone, and what it had read with it: another one
                // reads everything, once.
                try Task.checkCancellation()
                return try await self.read(current, progress: progress)
            }
        }
        transcriptionTask = task
        defer { transcriptionTask = nil }
        do {
            let result = try await task.value
            guard !cancelled else { return }
            pair.continuation.yield(Transcript(
                id: id, text: result.text, isFinal: true, locale: locale,
                confidence: result.confidence, startedAt: started, updatedAt: Date(), providerID: providerID,
                wordTimes: heardAt.times(ofSamples: result.wordMarks)
            ))
        } catch {
            // `cancel()` already closed the stream; finishing a cancelled session is not an error.
            if cancelled { return }
            pair.continuation.finish(throwing: error)
            cancelled = true
            throw error
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        transcriptionTask?.cancel()
        partialTask?.cancel()
        aheadTask?.cancel()
        samples.removeAll()
        progress = ParakeetProgress()
        pair.continuation.finish()
    }

    fileprivate static func convert(_ chunk: AudioChunk) throws -> [Float] {
#if canImport(AVFoundation)
        let sourceFormat: AVAudioCommonFormat = chunk.format.encoding == .pcmInt16 ? .pcmFormatInt16 : .pcmFormatFloat32
        let bytesPerSample = chunk.format.encoding == .pcmInt16 ? 2 : 4
        let frames = chunk.data.count / (bytesPerSample * chunk.format.channelCount)
        guard frames > 0 else { return [] }
        guard let source = AVAudioFormat(commonFormat: sourceFormat, sampleRate: chunk.format.sampleRate, channels: UInt32(chunk.format.channelCount), interleaved: true),
            let sourceBuffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(frames)),
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: target)
        else { throw VersaillesError.invalidInput("Could not create the Parakeet audio converter") }
        sourceBuffer.frameLength = AVAudioFrameCount(frames)
        chunk.data.withUnsafeBytes { bytes in
            if let channel = sourceBuffer.int16ChannelData { channel[0].update(from: bytes.bindMemory(to: Int16.self).baseAddress!, count: frames * chunk.format.channelCount) }
            if let channel = sourceBuffer.floatChannelData { channel[0].update(from: bytes.bindMemory(to: Float.self).baseAddress!, count: frames * chunk.format.channelCount) }
        }
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(ceil(Double(frames) * 16_000 / chunk.format.sampleRate) + 1)) else {
            throw VersaillesError.invalidInput("Could not allocate Parakeet audio conversion")
        }
        var error: NSError?
        let consumed = LockedFlag()
        converter.convert(to: output, error: &error) { _, status in
            guard !consumed.take() else { status.pointee = .noDataNow; return nil }
            status.pointee = .haveData
            return sourceBuffer
        }
        if let error { throw VersaillesError.invalidInput("Parakeet audio conversion failed: \(error.localizedDescription)") }
        guard let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
#else
        let channels = chunk.format.channelCount
        let rate = chunk.format.sampleRate
        guard channels > 0, rate.isFinite, rate >= 1 else {
            throw VersaillesError.invalidInput("Invalid Parakeet audio format")
        }
        let bytesPerSample = chunk.format.encoding == .pcmInt16 ? 2 : 4
        let frames = chunk.data.count / (bytesPerSample * channels)
        guard frames > 0 else { return [] }
        var mono = [Float](repeating: 0, count: frames)
        chunk.data.withUnsafeBytes { raw in
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels {
                    let offset = (frame * channels + channel) * bytesPerSample
                    if chunk.format.encoding == .pcmInt16 {
                        let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                        sum += Float(value) / 32_768
                    } else {
                        sum += Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                    }
                }
                mono[frame] = sum / Float(channels)
            }
        }
        if rate == 16_000 { return mono }
        let ratio = rate / 16_000
        let outputFrames = max(1, Int((Double(frames) / ratio).rounded(.down)))
        var resampled = [Float](repeating: 0, count: outputFrames)
        for index in 0..<outputFrames {
            let position = Double(index) * ratio
            let lower = min(frames - 1, Int(position))
            let upper = min(frames - 1, lower + 1)
            let fraction = Float(position - Double(lower))
            resampled[index] = mono[lower] + (mono[upper] - mono[lower]) * fraction
        }
        return resampled
#endif
    }
}

#if canImport(AVFoundation)
/// `@unchecked Sendable` justification: every access to `consumed` happens inside `lock`, and the
/// class has no other state. It is only handed to the synchronous `AVAudioConverter` callback.
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var consumed = false
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if consumed { return true }
        consumed = true
        return false
    }
}
#endif
