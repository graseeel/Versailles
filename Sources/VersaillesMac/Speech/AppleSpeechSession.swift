import AVFoundation
import Foundation
import Speech
import VersaillesCore
import VersaillesProviders

/// One live `SpeechAnalyzer` + `SpeechTranscriber` session (macOS 26+).
///
/// Audio chunks are decoded and forwarded as `AnalyzerInput`; results are
/// published as contract ``Transcript`` updates (volatile partials and finals).
///
/// `finishInput()` ends the current utterance: the input stream is finished
/// FIRST (misordering this deadlocks — `finalizeAndFinishThroughEndOfInput`
/// only returns after end-of-input), the analyzer is finalized under a
/// configurable timeout so a stuck finalize surfaces as an error instead of
/// hanging the pipeline, and a fresh analysis is started for the next
/// utterance. `cancel()` finishes the stream and releases the analyzer.
@available(macOS 26, *)
public final class AppleSpeechSession: SpeechToTextSession, @unchecked Sendable {
    private struct State {
        var cancelled = false
        var failed = false
        var failureError: VersaillesError?
        var utteranceID = UUID()
        var startedAt = Date()
        var analysisTask: Task<Void, any Error>?
        var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
        var resultsTask: Task<Void, Never>?
        /// True between the end of utterance N being emitted and the first
        /// `append` of utterance N+1, so a late final result of utterance N
        /// is never stamped with N+1's ID.
        var awaitingNextUtterance = false
        /// Monotonic generation for the active `startAnalysis()` pair so an
        /// abandoned `resultsTask`/`analysisTask` can never emit transcripts
        /// or rotate the identity of a subsequent utterance.
        var analysisEpoch: UInt64 = 0
        /// Current utterance's analyzer/transcriber. A `SpeechAnalyzer`
        /// cannot be restarted after `finalizeAndFinishThroughEndOfInput()`
        /// (the restart hangs), so each utterance after the first creates
        /// fresh instances — released when replaced.
        var analyzer: SpeechAnalyzer?
        var transcriber: SpeechTranscriber?
        /// The utterance's text so far: finalized ranges plus the current volatile one.
        var accumulator = AppleTranscriptAccumulator()
        /// The last partial published, so a range finalized with the words it already had is not repeated.
        var lastPublished = ""
        /// When the audio of the current utterance was heard: its analysis counts from zero.
        var heardAt: UtteranceClock

        /// Of the words so far (`Transcript.wordTimes`).
        var wordTimes: [UInt64]? {
            heardAt.times(ofSamples: accumulator.wordMarks.map { Int($0 * heardAt.rate) })
        }
    }

    /// Words as they come, each with its time in the audio.
    static var preset: SpeechTranscriber.Preset {
        var preset = SpeechTranscriber.Preset.progressiveTranscription
        preset.attributeOptions.insert(.audioTimeRange)
        return preset
    }

    private let speechLocale: Locale
    private let format: AudioFormat
    private let localeBCP47: String
    private let providerRawID: String
    private let targetFormat: AVAudioFormat
    /// Upper bound for one utterance's finalize; exceeding it throws
    /// `VersaillesError.providerUnavailable` instead of hanging forever.
    private let finalizeTimeout: Duration
    private let contextualStrings: [String]

    private let lock = NSLock()
    private var state: State

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    private let (stream, continuation) = AsyncThrowingStream<Transcript, Error>.makeStream(
        bufferingPolicy: .bufferingOldest(128)
    )

    /// Transcript updates for this session (single session-owned stream).
    public var transcripts: AsyncThrowingStream<Transcript, Error> { stream }

    /// Creates the session and prepares the analyzer (kept "hot" per the spike).
    /// `contextualStrings`: words to lean toward in every utterance (the wake phrases, the person's own words).
    public init(locale: String, format: AudioFormat, providerRawID: String = "apple-speech", finalizeTimeout: Duration = .seconds(10),
                contextualStrings: [String] = []) async throws {
        self.format = format
        self.localeBCP47 = AppleSpeechLocales.normalized(locale)
        self.providerRawID = providerRawID
        self.finalizeTimeout = finalizeTimeout
        let speechLocale = Locale(identifier: AppleSpeechLocales.speechIdentifier(forBCP47: locale))
        self.speechLocale = speechLocale
        let transcriber = SpeechTranscriber(locale: speechLocale, preset: Self.preset)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier == speechLocale.identifier }) else {
            throw VersaillesError.unsupported("Locale \(locale) is not supported by SpeechTranscriber")
        }

        let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        guard let resolved = bestFormat ?? PCMDataEncoder.avFormat(for: format) else {
            throw VersaillesError.invalidInput("Unsupported audio format for SpeechAnalyzer")
        }
        // AnalyzerInput traps on float32 buffers; keep the prepared format
        // in the safe interleaved Int16 shape the analyzer recommends.
        let target = PCMBufferDecoder.safeAnalyzerFormat(for: resolved)
        self.targetFormat = target
        state = State(heardAt: UtteranceClock(rate: target.sampleRate))

        do {
            try await analyzer.prepareToAnalyze(in: target)
        } catch {
            throw VersaillesError.providerUnavailable("SpeechAnalyzer prepare failed: \(error.localizedDescription)")
        }
        self.contextualStrings = contextualStrings
        await Self.lean(analyzer, toward: contextualStrings)

        withState { state in
            state.analyzer = analyzer
            state.transcriber = transcriber
        }
        startAnalysis()
    }

    public func another() async throws -> (any SpeechToTextSession)? {
        try await AppleSpeechSession(locale: localeBCP47, format: format, providerRawID: providerRawID,
                                     finalizeTimeout: finalizeTimeout, contextualStrings: contextualStrings)
    }

    /// Only a hint: a recognizer that refuses it still works.
    static func lean(_ analyzer: SpeechAnalyzer, toward words: [String]) async {
        guard !words.isEmpty else { return }
        let context = AnalysisContext()
        context.contextualStrings[.general] = words
        try? await analyzer.setContext(context)
    }

    private func startAnalysis() {
        let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(256))
        let snapshot: (analyzer: SpeechAnalyzer?, transcriber: SpeechTranscriber?, epoch: UInt64) = withState { state in
            state.inputContinuation = inputContinuation
            state.analysisEpoch &+= 1
            return (analyzer: state.analyzer, transcriber: state.transcriber, epoch: state.analysisEpoch)
        }
        guard let analyzer = snapshot.analyzer, let transcriber = snapshot.transcriber else {
            inputContinuation.finish()
            return
        }
        let epoch = snapshot.epoch

        let analysisTask = Task { [weak self] () throws -> Void in
            do {
                try await analyzer.start(inputSequence: inputStream)
            } catch {
                guard let self, self.withState({ $0.analysisEpoch == epoch && !$0.cancelled && !$0.failed }) else {
                    throw error
                }
                // Analysis died: close the session terminally and surface the
                // error on the transcript stream (achado 12 / R3b).
                let wrapped = (error as? VersaillesError)
                    ?? VersaillesError.providerUnavailable("SpeechAnalyzer analysis failed: \(error.localizedDescription)")
                self.failSession(wrapped)
                throw error
            }
        }
        withState { $0.analysisTask = analysisTask }

        let resultsTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in transcriber.results {
                    // A finalized range is not the end of the utterance (the transcriber closes one over a
                    // pause): every result is a partial of the whole utterance. `finishInput()` emits the final.
                    guard let transcript = self.makePartial(from: result, epoch: epoch) else { continue }
                    guard self.withState({ $0.analysisEpoch == epoch && !$0.cancelled && !$0.failed }) else { break }
                    self.continuation.yield(transcript)
                }
            } catch {
                guard self.withState({ $0.analysisEpoch == epoch && !$0.cancelled && !$0.failed }) else { return }
                let wrapped = (error as? VersaillesError)
                    ?? VersaillesError.providerUnavailable("SpeechAnalyzer results failed: \(error.localizedDescription)")
                self.failSession(wrapped)
            }
        }
        withState { $0.resultsTask = resultsTask }
    }

    /// When each word of a result was said, in seconds from the start of the audio.
    static func words(of result: SpeechTranscriber.Result) -> [Range<Double>] {
        result.text.runs.compactMap { run in
            run.audioTimeRange.flatMap {
                AppleTranscriptAccumulator.word(String(result.text[run.range].characters), from: $0.start.seconds, to: $0.end.seconds)
            }
        }
    }

    private func makePartial(from result: SpeechTranscriber.Result, epoch: UInt64) -> Transcript? {
        let range = String(result.text.characters)
        let words = Self.words(of: result)
        guard let (id, started, text, wordTimes) = withState({ state -> (UUID, Date, String, [UInt64]?)? in
            guard state.analysisEpoch == epoch, !state.cancelled, !state.failed else { return nil }
            let text = state.accumulator.ingest(range, isFinal: result.isFinal, words: words)
            guard !text.isEmpty, text != state.lastPublished else { return nil }
            state.lastPublished = text
            return (state.utteranceID, state.startedAt, text, state.wordTimes)
        }) else {
            return nil
        }
        return makeTranscript(id: id, started: started, text: text, isFinal: false, wordTimes: wordTimes)
    }

    /// Emits the utterance's final (its whole text) and rotates the identity for the next one: NOW, when
    /// the final is emitted, not lazily on the next append, where a late final would be born with the next ID.
    private func publishFinal() {
        guard let (id, started, text, wordTimes) = withState({ state -> (UUID, Date, String, [UInt64]?)? in
            guard !state.cancelled, !state.failed else { return nil }
            let text = state.accumulator.current
            let snapshot = (state.utteranceID, state.startedAt, text, state.wordTimes)
            state.heardAt.removeAll()
            state.accumulator.reset()
            state.lastPublished = ""
            state.utteranceID = UUID()
            state.startedAt = Date()
            state.awaitingNextUtterance = true
            return snapshot
        }) else {
            return
        }
        guard !text.isEmpty else { return }
        continuation.yield(makeTranscript(id: id, started: started, text: text, isFinal: true, wordTimes: wordTimes))
    }

    private func makeTranscript(id: UUID, started: Date, text: String, isFinal: Bool, wordTimes: [UInt64]? = nil) -> Transcript {
        Transcript(
            id: id,
            text: text,
            isFinal: isFinal,
            locale: localeBCP47,
            confidence: nil,
            startedAt: started,
            updatedAt: Date(),
            providerID: providerRawID,
            wordTimes: wordTimes
        )
    }

    /// Appends one audio chunk to the analyzer input.
    public func append(_ chunk: AudioChunk) async throws {
        let snapshot: (cancelled: Bool, failed: Bool, failureError: VersaillesError?, input: AsyncStream<AnalyzerInput>.Continuation?) = withState { state in
            let wasAwaiting = state.awaitingNextUtterance
            if wasAwaiting {
                // First chunk of a new utterance: the identity was already
                // rotated when the previous final was emitted.
                state.awaitingNextUtterance = false
            }
            return (cancelled: state.cancelled, failed: state.failed, failureError: state.failureError, input: state.inputContinuation)
        }

        guard !snapshot.cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        if snapshot.failed {
            throw snapshot.failureError ?? VersaillesError.providerUnavailable("Speech session is closed")
        }
        guard let inputContinuation = snapshot.input else { throw VersaillesError.providerUnavailable("SpeechAnalyzer input is closed") }
        guard let input = AnalyzerInputBuilder.input(from: chunk, format: targetFormat) else {
            throw VersaillesError.invalidInput("Could not decode audio chunk for SpeechAnalyzer")
        }
        withState { $0.heardAt.append(Int(input.buffer.frameLength), endingAt: chunk.hostTimeNanos) }
        inputContinuation.yield(input)
    }

    /// Terminally closes the session with `error`: advances `analysisEpoch`,
    /// cancels in-flight tasks, releases analyzer/transcriber, and finishes the
    /// transcript stream throwing `error` so consumers never see a zombie
    /// session.
    private func failSession(
        _ error: VersaillesError,
        analysis: Task<Void, any Error>? = nil,
        results: Task<Void, Never>? = nil
    ) {
        let snapshot: (
            input: AsyncStream<AnalyzerInput>.Continuation?,
            analysis: Task<Void, any Error>?,
            results: Task<Void, Never>?,
            shouldFinish: Bool
        ) = withState { state in
            let alreadyClosed = state.cancelled || state.failed
            state.failed = true
            if state.failureError == nil {
                state.failureError = error
            }
            state.analysisEpoch &+= 1
            let input = state.inputContinuation
            let oldAnalysis = state.analysisTask
            let oldResults = state.resultsTask
            state.inputContinuation = nil
            state.analysisTask = nil
            state.resultsTask = nil
            state.analyzer = nil
            state.transcriber = nil
            return (input: input, analysis: oldAnalysis, results: oldResults, shouldFinish: !alreadyClosed)
        }
        snapshot.input?.finish()
        snapshot.analysis?.cancel()
        snapshot.results?.cancel()
        analysis?.cancel()
        results?.cancel()
        if snapshot.shouldFinish {
            continuation.finish(throwing: error)
        }
    }

    /// Finalizes the current utterance; the transcript stream stays open.
    ///
    /// Contract #2 guarantee: `finishInput()` only returns after
    /// the utterance's final transcript has been yielded to `transcripts`
    /// (or the utterance closes without a final).
    ///
    /// Order matters: the input stream is finished
    /// BEFORE `finalizeAndFinishThroughEndOfInput()`, which only returns
    /// after end-of-input. A fresh analysis is started for the next
    /// utterance, and the whole finalize runs under `finalizeTimeout`.
    public func finishInput() async throws {
        let snapshot: (
            cancelled: Bool,
            failed: Bool,
            failureError: VersaillesError?,
            input: AsyncStream<AnalyzerInput>.Continuation?,
            analysis: Task<Void, any Error>?,
            results: Task<Void, Never>?
        ) = withState { state in
            let snapshot = (
                cancelled: state.cancelled,
                failed: state.failed,
                failureError: state.failureError,
                input: state.inputContinuation,
                analysis: state.analysisTask,
                results: state.resultsTask
            )
            state.inputContinuation = nil
            state.analysisTask = nil
            state.resultsTask = nil
            return snapshot
        }
        guard !snapshot.cancelled else { return }
        if snapshot.failed {
            throw snapshot.failureError ?? VersaillesError.providerUnavailable("Speech session is closed")
        }

        // 1. Close the input FIRST — finalize waits for end-of-input.
        snapshot.input?.finish()

        // 2. Finalize under a timeout so a stuck analyzer errors out
        //    instead of hanging the turn forever.
        guard let analyzer = withState({ $0.analyzer }) else {
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer is not running")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        }
        let timeout = finalizeTimeout
        do {
            try await withTimeout(timeout) {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            }
        } catch is FinalizeTimeout {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer finalize timed out after \(timeout)")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        } catch {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer finalize failed: \(error.localizedDescription)")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        }

        // 3. Drain the finished analysis and results tasks BEFORE returning
        //    (contract #2 / B3): guarantees any final transcript from
        //    this utterance has been yielded to `continuation` before
        //    `finishInput()` returns. Timeouts/errors close the session
        //    terminally (R3b) and fence stale tasks via `analysisEpoch` (R3).
        do {
            try await withTimeout(.seconds(2)) { try await snapshot.analysis?.value }
        } catch is FinalizeTimeout {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer analysis drain timed out after 2s")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        } catch {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer analysis failed: \(error.localizedDescription)")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        }

        do {
            try await withTimeout(timeout) { await snapshot.results?.value }
        } catch is FinalizeTimeout {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer results drain timed out after \(timeout)")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        } catch {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer results drain failed: \(error.localizedDescription)")
            failSession(err, analysis: snapshot.analysis, results: snapshot.results)
            throw err
        }

        // 3b. Every range is in: the utterance's whole text is its final (contract #2: yielded before return).
        publishFinal()

        // 4. Restart analysis for the next utterance on a new input stream.
        //    A finalized SpeechAnalyzer cannot be restarted (the restart
        //    hangs), so build fresh instances and prepare them first.
        let activeNow = withState { !$0.cancelled && !$0.failed }
        guard activeNow else { return }
        let newTranscriber = SpeechTranscriber(locale: speechLocale, preset: Self.preset)
        let newAnalyzer = SpeechAnalyzer(modules: [newTranscriber])
        do {
            try await newAnalyzer.prepareToAnalyze(in: targetFormat)
        } catch {
            guard !withState({ $0.cancelled }) else { return }
            let err = VersaillesError.providerUnavailable("SpeechAnalyzer prepare failed for next utterance: \(error.localizedDescription)")
            failSession(err)
            throw err
        }
        await Self.lean(newAnalyzer, toward: contextualStrings)
        let stillActive = withState { state -> Bool in
            guard !state.cancelled, !state.failed else { return false }
            state.analyzer = newAnalyzer
            state.transcriber = newTranscriber
            return true
        }
        guard stillActive else { return }
        startAnalysis()
    }

    /// Cancels recognition, finishes the stream and releases the analyzer.
    public func cancel() async {
        let snapshot: (
            alreadyClosed: Bool,
            analyzer: SpeechAnalyzer?,
            input: AsyncStream<AnalyzerInput>.Continuation?,
            analysis: Task<Void, any Error>?,
            results: Task<Void, Never>?
        ) = withState { state in
            let alreadyClosed = state.cancelled || state.failed
            state.cancelled = true
            state.analysisEpoch &+= 1
            let snapshot = (
                alreadyClosed: alreadyClosed,
                analyzer: state.analyzer,
                input: state.inputContinuation,
                analysis: state.analysisTask,
                results: state.resultsTask
            )
            state.inputContinuation = nil
            state.analysisTask = nil
            state.resultsTask = nil
            state.analyzer = nil
            state.transcriber = nil
            return snapshot
        }

        snapshot.input?.finish()
        _ = try? await withTimeout(.seconds(5)) {
            try await snapshot.analyzer?.finalizeAndFinishThroughEndOfInput()
        }
        snapshot.analysis?.cancel()
        snapshot.results?.cancel()
        // Await the tasks under a hard timeout so cancel() returns promptly
        // even if a task ignores cancellation (achado 12 / residual A2).
        _ = try? await withTimeout(.seconds(2)) { try await snapshot.analysis?.value }
        _ = try? await withTimeout(.seconds(2)) { await snapshot.results?.value }
        if !snapshot.alreadyClosed {
            continuation.finish()
        }
    }
}

/// Thrown by `withTimeout` when the operation exceeds its budget.
struct FinalizeTimeout: Error, Sendable {}

/// Resume-once synchronization box backing `withTimeout`.
private final class TimeoutResumeOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    private var continuation: CheckedContinuation<Value, any Error>?
    private var pending: Result<Value, any Error>?
    private var workTask: Task<Void, Never>?
    private var timerTask: Task<Void, Never>?

    func attach(
        continuation: CheckedContinuation<Value, any Error>,
        workTask: Task<Void, Never>,
        timerTask: Task<Void, Never>
    ) {
        let immediate: Result<Value, any Error>?
        lock.lock()
        if let pending {
            self.pending = nil
            resumed = true
            immediate = pending
        } else {
            self.continuation = continuation
            self.workTask = workTask
            self.timerTask = timerTask
            immediate = nil
        }
        lock.unlock()
        if let immediate {
            continuation.resume(with: immediate)
        }
    }

    func finish(_ result: Result<Value, any Error>) -> Bool {
        let target: CheckedContinuation<Value, any Error>?
        let otherWork: Task<Void, Never>?
        let otherTimer: Task<Void, Never>?
        lock.lock()
        guard !resumed else {
            lock.unlock()
            return false
        }
        if let continuation {
            resumed = true
            target = continuation
            self.continuation = nil
            otherWork = workTask
            otherTimer = timerTask
            workTask = nil
            timerTask = nil
        } else {
            pending = result
            target = nil
            otherWork = nil
            otherTimer = nil
        }
        lock.unlock()
        otherWork?.cancel()
        otherTimer?.cancel()
        if let target {
            target.resume(with: result)
        }
        return true
    }

    func cancelAll() {
        let (w, t) = lockAndTakeTasks()
        w?.cancel()
        t?.cancel()
        _ = finish(.failure(CancellationError()))
    }

    private func lockAndTakeTasks() -> (Task<Void, Never>?, Task<Void, Never>?) {
        lock.lock()
        defer { lock.unlock() }
        let pair = (workTask, timerTask)
        workTask = nil
        timerTask = nil
        return pair
    }
}

/// Runs `operation` in an unstructured race against `duration`, throwing
/// `FinalizeTimeout` promptly when the budget expires even if `operation`
/// does not cooperate with cancellation.
func withTimeout<T: Sendable>(_ duration: Duration, operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let gate = TimeoutResumeOnce<T>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            let workTask = Task {
                do {
                    let value = try await operation()
                    _ = gate.finish(.success(value))
                } catch {
                    _ = gate.finish(.failure(error))
                }
            }
            let timerTask = Task {
                do {
                    try await Task.sleep(for: duration)
                    _ = gate.finish(.failure(FinalizeTimeout()))
                } catch {
                    // Timer cancelled because workTask finished first.
                }
            }
            gate.attach(continuation: continuation, workTask: workTask, timerTask: timerTask)
        }
    } onCancel: {
        gate.cancelAll()
    }
}
