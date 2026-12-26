@preconcurrency import CoreML
import Foundation
import os
import VersaillesCore

/// A loaded recognizer; the production one wraps the four CoreML graphs.
protocol ParakeetRuntime: AnyObject, Sendable {
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?)
    /// The same, with when each piece of the words started.
    func read(_ samples: [Float]) async throws -> ParakeetReading
    /// The same, with the person's words where they were said (`ParakeetWordFixer`).
    func read(_ samples: [Float], words: PersonalWords) async throws -> ParakeetReading
    /// The same, without reading again the windows `progress` has.
    func read(_ samples: [Float], words: PersonalWords, progress: ParakeetProgress) async throws -> ParakeetReading
    /// Reads one more window for `progress`. `window`: its audio, all of it, of an utterance that goes on after it.
    func readAhead(_ window: [Float], words: PersonalWords, progress: ParakeetProgress) async throws
}

extension ParakeetRuntime {
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        let (text, confidence) = try await transcribe(samples)
        return ParakeetReading(text: text, confidence: confidence)
    }

    func read(_ samples: [Float], words _: PersonalWords) async throws -> ParakeetReading { try await read(samples) }

    func read(_ samples: [Float], words: PersonalWords, progress _: ParakeetProgress) async throws -> ParakeetReading {
        try await read(samples, words: words)
    }

    func readAhead(_: [Float], words _: PersonalWords, progress _: ParakeetProgress) async throws {}
}

/// Model loading policy: cancellation between loads, release on cancel, compute-unit fallback.
enum ParakeetModelLoading {
    /// Loads `names` in order, checking cancellation before and after every load. Models already
    /// loaded are released (they are local to this call) when a later step is cancelled or fails.
    ///
    /// A `MLModel.load` that is already running cannot be interrupted, so cancellation takes effect
    /// when the load in progress finishes; the cold limit is therefore one model load (the 595 MB
    /// encoder dominates).
    static func loadAll<Model>(
        _ names: [String], load: (String) async throws -> Model
    ) async throws -> [Model] {
        var loaded: [Model] = []
        for name in names {
            try Task.checkCancellation()
            loaded.append(try await load(name))
        }
        try Task.checkCancellation()
        return loaded
    }

    /// Tries `preferred`; when the system rejects it, retries once with `fallback`.
    /// Cancellation is never retried.
    static func load<Model>(
        preferred: MLComputeUnits, fallback: MLComputeUnits = .all,
        using load: (MLComputeUnits) async throws -> Model
    ) async throws -> Model {
        do { return try await load(preferred) } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            guard preferred != fallback else { throw error }
            return try await load(fallback)
        }
    }
}

/// Owns the large CoreML graphs and releases them after an idle period.
actor ParakeetCoreMLInference {
    /// Silence before the ~1.3 GB of Core ML graphs are released (keep in sync with ParakeetSpeechProvider).
    static let defaultIdleTimeout: Duration = .seconds(60)

    private let idleTimeout: Duration
    /// Injectable so tests drive the idle timer with a virtual clock instead of real sleeps.
    private let sleep: @Sendable (Duration) async throws -> Void
    private let loader: @Sendable () async throws -> any ParakeetRuntime
    /// Read at every re-arm: true keeps the models loaded with no idle timer (`VoiceModelResidency`).
    private let keepLoaded: @Sendable () -> Bool
    private var runtime: (any ParakeetRuntime)?
    private var loading: Task<any ParakeetRuntime, Error>?
    private var idleTask: Task<Void, Never>?
    /// The last `prepareForListening` found the models unloaded (or still loading): that press is what loads them.
    private var preparedFromCold = false
    /// The warm-up of the last press, owned here so that giving the press up (`listeningAbandoned`) stops it: a
    /// warm-up still waiting would start the load again.
    private var preparation: Task<Void, Error>?
    /// The window being read while the person speaks, owned here for the same reason.
    private var readingAhead: Task<Void, Error>?
    /// A load given up while it ran (`listeningAbandoned`): it cannot be stopped mid-model, and what it produces
    /// is not kept.
    private var droppedLoad: Task<any ParakeetRuntime, Error>?

    init(directory: URL, idleTimeout: Duration = ParakeetCoreMLInference.defaultIdleTimeout,
         keepLoaded: @escaping @Sendable () -> Bool = { false }) {
        self.idleTimeout = idleTimeout
        sleep = { try await Task.sleep(for: $0) }
        loader = { try await ParakeetTDTRuntime(directory: directory) }
        self.keepLoaded = keepLoaded
    }

    init(
        idleTimeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        keepLoaded: @escaping @Sendable () -> Bool = { false },
        loader: @escaping @Sendable () async throws -> any ParakeetRuntime
    ) {
        self.idleTimeout = idleTimeout
        self.sleep = sleep
        self.keepLoaded = keepLoaded
        self.loader = loader
    }

    /// Whether an idle timer is armed (tests).
    var unloadScheduled: Bool { idleTask != nil }

    /// The residency preference changed: on, the pending unload is dropped; off, a loaded and idle model gets
    /// the normal idle timer again (so turning it off frees the memory after `idleTimeout`, not at the next use).
    func residencyChanged() {
        guard runtime != nil, loading == nil else { return }
        scheduleUnload()
    }

    var isLoaded: Bool { runtime != nil }

    /// Loads the models (if needed) and runs one second of silence so the first real utterance is
    /// fast. Cancellable; see ``ParakeetModelLoading/loadAll(_:load:)`` for the cold-load limit.
    func warmUp() async throws {
        _ = try await transcribe(Array(repeating: 0, count: ParakeetWindowing.sampleRate))
    }

    /// Called when the shortcut is pressed, in parallel with the person speaking. Loaded: only
    /// re-arms the idle timer (the hot path costs nothing). Not loaded: loads and primes, so the
    /// reload is already done by the time the utterance ends.
    func prepareForListening() async throws {
        // A press already given up (a tap that came first) starts nothing.
        try Task.checkCancellation()
        if runtime != nil, loading == nil {
            preparedFromCold = false
            scheduleUnload()
            return
        }
        preparedFromCold = true
        let warming = Task { try await self.warmUp() }
        preparation = warming
        defer { if preparation == warming { preparation = nil } }
        try await withTaskCancellationHandler {
            try await warming.value
        } onCancel: {
            warming.cancel()
        }
    }

    /// The press that started a cold load did not become speech (a tap that types, or no microphone): what it loaded
    /// for nothing goes back now, not after `idleTimeout` (field test, 21/12/2026: ~600 MB of the Neural Engine and
    /// ~120 MB left after use). The press's own warm-up stops here as well: still waiting, it would start the load
    /// again. Models that were loaded before the press stay, with their idle timer, and so does everything when
    /// the person chose to keep the voice model loaded. Returns what happened to the model: `.kept` only when one is
    /// loaded (or loading) and stays, `.nothing` when there was nothing to give back (round 7c).
    @discardableResult
    func listeningAbandoned() -> ParakeetListeningRelease {
        guard preparedFromCold, !keepLoaded() else { return heldModel }
        preparedFromCold = false
        preparation?.cancel()
        preparation = nil
        readingAhead?.cancel()
        readingAhead = nil
        guard runtime != nil || loading != nil else { return .nothing }
        // A `MLModel.load` already running cannot be stopped: if the load still ends well, `finishLoading` drops it.
        droppedLoad = loading
        unload()
        return .released
    }

    /// What a press that is given back leaves in place: a model loaded or loading stays, or there is none.
    private var heldModel: ParakeetListeningRelease {
        runtime != nil || loading != nil ? .kept : .nothing
    }

    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let reading = try await read(samples)
        return (reading.text, reading.confidence)
    }

    func read(_ samples: [Float]) async throws -> ParakeetReading { try await read(samples, words: PersonalWords()) }

    func read(_ samples: [Float], words: PersonalWords) async throws -> ParakeetReading {
        try await read(samples, words: words, progress: ParakeetProgress())
    }

    func read(_ samples: [Float], words: PersonalWords, progress: ParakeetProgress) async throws -> ParakeetReading {
        try await withRuntime { try await $0.read(samples, words: words, progress: progress) }
    }

    nonisolated func nextWindow(after progress: ParakeetProgress) -> Range<Int> { ParakeetWindowing.window(progress.count) }

    func readAhead(_ window: [Float], words: PersonalWords, progress: ParakeetProgress) async throws {
        try Task.checkCancellation()
        // The model left during a long silence, and it is this listening that loads it now: given up, it goes back.
        if runtime == nil, loading == nil { preparedFromCold = true }
        let reading = Task {
            try await self.withRuntime { try await $0.readAhead(window, words: words, progress: progress) }
        }
        readingAhead = reading
        defer { if readingAhead == reading { readingAhead = nil } }
        try await withTaskCancellationHandler {
            try await reading.value
        } onCancel: {
            reading.cancel()
        }
    }

    private func withRuntime<Result: Sendable>(
        _ body: @Sendable (any ParakeetRuntime) async throws -> Result
    ) async throws -> Result {
        idleTask?.cancel()
        // Every exit with a loaded runtime re-arms the idle unload, including a cancelled caller
        // that never reaches the inference: otherwise the cancel above would leave no timer.
        defer { if runtime != nil { scheduleUnload() } }
        let ready = try await loadedRuntime()
        try Task.checkCancellation()
        do {
            return try await body(ready)
        } catch {
            // Another load may already be in the place of the one that failed.
            if !(error is CancellationError), runtime === ready { runtime = nil }
            throw error
        }
    }

    func unload() {
        idleTask?.cancel()
        idleTask = nil
        loading?.cancel()
        let hadRuntime = runtime != nil
        // Dropping the last reference deinitializes the four MLModels (and their Core ML
        // sessions); only then can the allocator hand the freed pages back to the system.
        runtime = nil
        if hadRuntime { Self.returnMemoryToSystem() }
    }

    /// Core ML frees its buffers into malloc zones that keep them resident until pressure;
    /// ask every zone to give back what is free. Runs off the actor, after the release above.
    private static func returnMemoryToSystem(after delay: Duration = .zero) {
        Task.detached(priority: .utility) {
            if delay > .zero { try? await Task.sleep(for: delay) }
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    /// Returns the loaded runtime, starting (or joining) the one shared load.
    ///
    /// A caller that is cancelled stops waiting **immediately**: the load task is cancelled and
    /// stops before its next model load, but a `MLModel.load` already running cannot be
    /// interrupted, so it runs to its end in the background and the models it produced are then
    /// released. The shared `loading` task stays registered until that unwind finishes, so a later
    /// caller waits for it instead of starting a second concurrent load (no double peak memory).
    private func loadedRuntime() async throws -> any ParakeetRuntime {
        while true {
            if let runtime { return runtime }
            let task: Task<any ParakeetRuntime, Error>
            if let loading { task = loading } else {
                task = Task { [loader] in try await loader() }
                loading = task
                Task { [weak self] in
                    let result = await task.result
                    await self?.finishLoading(task, result)
                }
            }
            // Whoever waited keeps the result before going on: the watcher task above may run later, and the reading
            // would return with no model kept and no idle timer, or a retry would join the load that just failed.
            do {
                let loaded = try await ParakeetWait.load(task)
                finishLoading(task, .success(loaded))
                return loaded
            } catch {
                // A cancelled caller leaves the load to unwind by itself.
                guard !Task.isCancelled else { throw error }
                finishLoading(task, .failure(error))
                // Cancelled by another caller: this one is still wanted, so start over.
                guard error is CancellationError else { throw error }
            }
        }
    }

    private func finishLoading(_ task: Task<any ParakeetRuntime, Error>, _ result: Result<any ParakeetRuntime, Error>) {
        // The waiter and the watcher report the same load; only the first one counts.
        guard task == loading || task == droppedLoad else { return }
        if loading == task { loading = nil }
        if task == droppedLoad {
            // The listening it was for was given up. What the load made (all four models, or those loaded before
            // it stopped) deinitializes once the load task is let go, just after this returns.
            droppedLoad = nil
            Self.returnMemoryToSystem(after: .milliseconds(200))
            return
        }
        if case .success(let loaded) = result, runtime == nil {
            runtime = loaded
            // Nobody may be waiting any more (all callers cancelled): keep the idle policy anyway.
            scheduleUnload()
        }
    }

    private func scheduleUnload() {
        idleTask?.cancel()
        idleTask = nil
        // Kept in memory by choice: no timer at all, so an idle app runs nothing for it.
        guard !keepLoaded() else { return }
        let task = Task { [weak self, idleTimeout, sleep] in
            do { try await sleep(idleTimeout) } catch { return }
            await self?.unload()
        }
        idleTask = task
    }
}

/// CoreML implementation of Parakeet v3-family greedy TDT decoding.
/// Adapted from FluidAudio's Apache-2.0 ASR pipeline (see NOTICE).
///
/// `@unchecked Sendable` justification: `MLModel` is not annotated `Sendable`, but the four models
/// are `let`s that are never mutated after `init`, and Core ML documents `prediction` as safe to
/// call concurrently. All per-utterance state (decoder LSTM, `MLMultiArray` scratch buffers,
/// prediction options) is created inside `read`, from the numbers in its `ParakeetProgress`, and never stored on `self`, so
/// concurrent calls (possible through actor reentrancy in `ParakeetCoreMLInference`) share nothing mutable but
/// `prepared`, which has its lock.
private final class ParakeetTDTRuntime: ParakeetRuntime, @unchecked Sendable {
    private let preprocessor: MLModel
    private let encoder: MLModel
    private let decoder: MLModel
    private let joint: MLModel
    private let tokenizer: ParakeetTokenizer
    private let pureDecoder = ParakeetTDTDecoder()
    /// A load may land on other units, which may hear a doubtful sound otherwise: one reading never mixes two.
    private let loadID = UUID()
    /// Samples given to the last word, whose end the model does not say.
    private static let lastWord = 7_200
    /// The last list read, ready for use: it only changes when the person edits it.
    private let prepared = OSAllocatedUnfairLock<(words: PersonalWords, list: ParakeetWordList)?>(initialState: nil)

    init(directory: URL) async throws {
        let names = ["Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"]
        let models = try await ParakeetModelLoading.loadAll(names) { name in
            let url = directory.appendingPathComponent(name)
            func load(_ units: MLComputeUnits) async throws -> MLModel {
                let configuration = MLModelConfiguration()
                configuration.computeUnits = units
                return try await MLModel.load(contentsOf: url, configuration: configuration)
            }
            // The preprocessor is CPU-only by design; the others prefer the Neural Engine and fall
            // back to every unit when the system rejects that configuration.
            if name == names[0] { return try await load(.cpuOnly) }
            return try await ParakeetModelLoading.load(preferred: .cpuAndNeuralEngine, using: load)
        }
        preprocessor = models[0]
        encoder = models[1]
        decoder = models[2]
        joint = models[3]
        tokenizer = try ParakeetTokenizer(url: directory.appendingPathComponent("parakeet_vocab.json"))
    }

    func transcribe(_ input: [Float]) async throws -> (text: String, confidence: Double?) {
        let reading = try await read(input)
        return (reading.text, reading.confidence)
    }

    func read(_ input: [Float]) async throws -> ParakeetReading { try await read(input, words: PersonalWords()) }

    private func list(_ words: PersonalWords) -> ParakeetWordList? {
        guard !words.isEmpty else { return nil }
        if let ready = prepared.withLock({ $0 }), ready.words == words { return ready.list }
        let list = ParakeetWordList(words, tokenizer: tokenizer)
        prepared.withLock { $0 = (words, list) }
        return list
    }

    func read(_ input: [Float], words: PersonalWords) async throws -> ParakeetReading {
        try await read(input, words: words, progress: ParakeetProgress())
    }

    func readAhead(_ window: [Float], words: PersonalWords, progress: ParakeetProgress) async throws {
        let list = list(words), reader = ParakeetWindowReader(load: loadID, words: words)
        guard let first = try progress.resumeAhead(by: reader, from: DecoderState(), DecoderState.init(_:)) else { return }
        let state = ReadingState(first)
        try await ParakeetWindowing.decodeNextWindow(
            after: progress.windows, of: progress,
            fingerprint: { _ in ParakeetWindowing.fingerprint(window[...]) }, decoder: { try state.decoder.carried() }
        ) { _, startFrame in
            try await ParakeetWait.window {
                try await self.runWindow(window[...], isLast: false, startFrame: startFrame, list: list, state: &state.decoder)
            }
        }
    }

    func read(_ input: [Float], words: PersonalWords, progress: ParakeetProgress) async throws -> ParakeetReading {
        guard !input.isEmpty else { return ParakeetReading(text: "") }
        let samples = ParakeetReading.filledToOneSecond(input)
        let list = list(words)
        let reader = ParakeetWindowReader(load: loadID, words: words)
        let state = ReadingState(try progress.resume(by: reader, over: samples, DecoderState.init(_:)) ?? DecoderState())
        let merged = try await ParakeetWindowing.decodeUtterance(
            totalSamples: samples.count, progress: progress,
            fingerprint: { ParakeetWindowing.fingerprint(samples[$0]) }, decoder: { try state.decoder.carried() }
        ) { range, isLast, startFrame in
            try await ParakeetWait.window {
                try await self.runWindow(samples[range], isLast: isLast, startFrame: startFrame, list: list, state: &state.decoder)
            }
        }
        let confidence = merged.isEmpty ? nil : Double(merged.reduce(0) { $0 + $1.probability } / Float(merged.count))
        // Words only: the pieces inside them say nothing new, and a full stop is placed in the silence after them. A
        // piece is placed about a frame before its sound (measured: 75 ms after a pause).
        let starts = merged.filter { tokenizer.startsWord($0.id) }.map { ($0.frame + 1) * ParakeetWindowing.samplesPerFrame }
        let marks = starts.last.map { starts + [$0 + Self.lastWord] } ?? []
        return ParakeetReading(text: tokenizer.decode(merged.map(\.id)), confidence: confidence,
                               wordMarks: marks.map { min($0, input.count) })
    }

    private func runWindow(
        _ samples: ArraySlice<Float>,
        isLast: Bool,
        startFrame: Int,
        list: ParakeetWordList?,
        state: inout DecoderState
    ) async throws -> ParakeetWindowDecoding {
        let actualLength = min(ParakeetWindowing.modelSamples, ((samples.count + 1279) / 1280) * 1280)
        var audio = Array(samples)
        audio.append(contentsOf: repeatElement(0, count: ParakeetWindowing.modelSamples - audio.count))
        let audioArray = try MLMultiArray(shape: [1, 240_000], dataType: .float32)
        audio.withUnsafeBufferPointer { source in
            audioArray.dataPointer.bindMemory(to: Float.self, capacity: audio.count)
                .update(from: source.baseAddress!, count: audio.count)
        }
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        length[0] = NSNumber(value: actualLength)
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "audio_signal": MLFeatureValue(multiArray: audioArray),
            "audio_length": MLFeatureValue(multiArray: length),
        ])
        let mel = try await preprocessor.prediction(from: input)
        try Task.checkCancellation()
        let encoded = try await encoder.prediction(from: mel)
        try Task.checkCancellation()
        guard let frames = encoded.featureValue(for: "encoder")?.multiArrayValue,
            let count = encoded.featureValue(for: "encoder_length")?.multiArrayValue?[0].intValue
        else { throw VersaillesError.providerUnavailable("Parakeet encoder returned an invalid output") }
        let actualFrames = Int(ceil(Double(actualLength) / 1280.0))
        return try decode(frames: frames, frameCount: min(count, actualFrames), isLast: isLast, startFrame: startFrame, list: list, state: &state)
    }

    private func decode(
        frames: MLMultiArray,
        frameCount: Int,
        isLast: Bool,
        startFrame: Int,
        list: ParakeetWordList?,
        state: inout DecoderState
    ) throws -> ParakeetWindowDecoding {
        guard frameCount > 1 else { return .init(tokens: [], timeJump: 0) }
        let view = try EncoderFrames(frames)
        let options = MLPredictionOptions()
        let hidden = try MLMultiArray(shape: [1, 640, 1], dataType: .float32)
        let encoderStep = try MLMultiArray(shape: [1, 1024, 1], dataType: .float32)
        let target = try MLMultiArray(shape: [1, 1], dataType: .int32)
        let targetLength = try MLMultiArray(shape: [1], dataType: .int32)
        targetLength[0] = 1
        let tokenBacking = try MLMultiArray(shape: [1, 1, 1], dataType: .int32)
        let probabilityBacking = try MLMultiArray(shape: [1, 1, 1], dataType: .float32)
        let durationBacking = try MLMultiArray(shape: [1, 1, 1], dataType: .int32)
        let topIDs = try MLMultiArray(shape: [1, 1, 1, 64], dataType: .int32)
        let topLogits = try MLMultiArray(shape: [1, 1, 1, 64], dataType: .float32)

        func predict(_ token: Int) throws -> MLFeatureProvider {
            target[0] = NSNumber(value: token)
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "targets": MLFeatureValue(multiArray: target),
                "target_length": MLFeatureValue(multiArray: targetLength),
                "h_in": MLFeatureValue(multiArray: state.hidden),
                "c_in": MLFeatureValue(multiArray: state.cell),
            ])
            options.outputBackings = ["h_out": state.hidden, "c_out": state.cell]
            let output = try decoder.prediction(from: input, options: options)
            guard let h = output.featureValue(for: "h_out")?.multiArrayValue,
                let c = output.featureValue(for: "c_out")?.multiArrayValue
            else { throw VersaillesError.providerUnavailable("Parakeet decoder returned no LSTM state") }
            state.hidden = h
            state.cell = c
            return output
        }

        func jointDecision(at index: Int, predictor: MLFeatureProvider) throws -> ParakeetJointDecision {
            guard let projection = predictor.featureValue(for: "decoder")?.multiArrayValue else {
                throw VersaillesError.providerUnavailable("Parakeet decoder returned no projection")
            }
            try copy(projection, to: hidden, hiddenSize: 640)
            try view.copyFrame(index, to: encoderStep)
            let input = try MLDictionaryFeatureProvider(dictionary: [
                "encoder_step": MLFeatureValue(multiArray: encoderStep),
                "decoder_step": MLFeatureValue(multiArray: hidden),
            ])
            options.outputBackings = [
                "token_id": tokenBacking, "token_prob": probabilityBacking, "duration": durationBacking,
                "top_k_ids": topIDs, "top_k_logits": topLogits,
            ]
            _ = try joint.prediction(from: input, options: options)
            return ParakeetJointDecision(
                token: tokenBacking.dataPointer.assumingMemoryBound(to: Int32.self).pointee.int,
                probability: probabilityBacking.dataPointer.assumingMemoryBound(to: Float.self).pointee,
                durationBin: durationBacking.dataPointer.assumingMemoryBound(to: Int32.self).pointee.int
            )
        }

        if state.cachedPrediction == nil {
            state.cachedPrediction = try predict(state.lastToken ?? pureDecoder.blankID)
        }
        // Only with a list: what it takes to go back to any point of the reading.
        var steps: [ParakeetWordFixer.Step] = []
        var points: [ParakeetBranch<TextState>] = []
        func remember() throws {
            guard list != nil, let prediction = state.cachedPrediction else { return }
            points.append(ParakeetBranch(TextState(hidden: try state.hidden.copied(), cell: try state.cell.copied(), prediction: prediction)))
        }
        try remember()
        var result = try pureDecoder.decodeWindow(
            frameCount: frameCount, startFrame: startFrame, isLast: isLast, previousToken: state.lastToken,
            decide: { frame, previous in
                let prediction = try state.cachedPrediction ?? predict(previous ?? pureDecoder.blankID)
                let decision = try jointDecision(at: frame, predictor: prediction)
                if list != nil { steps.append(.init(frame: frame, written: points.count - 1, log: log(max(decision.probability, 1e-9)))) }
                return decision
            },
            emitted: { token in
                state.cachedPrediction = try predict(token)
                try remember()
            }
        )
        if let last = result.tokens.last { state.lastToken = last.id }
        if isLast { state.cachedPrediction = nil }
        if let list {
            var calls = 0
            result.tokens = try ParakeetWordFixer.fix(
                result.tokens, steps: steps, frameCount: frameCount, endsHere: isLast, list: list, piece: tokenizer.piece,
                score: { ids, written, range, floor in
                    try points[written].score(
                        ids, frames: range, floor: floor, durations: pureDecoder.durationBins,
                        ask: { frame, text in
                            calls += 1
                            let decision = try jointDecision(at: frame, predictor: text.prediction)
                            return Self.answer(decision, ids: topIDs, logits: topLogits, blankID: pureDecoder.blankID)
                        },
                        extend: { text, id in
                            calls += 1
                            return try self.write(id, after: text)
                        })
                },
                calls: { calls })
        }
        return result
    }
}

/// The text side of the model after some pieces, kept apart from the reading that goes on.
private struct TextState {
    let hidden: MLMultiArray
    let cell: MLMultiArray
    let prediction: MLFeatureProvider
}

private extension ParakeetTDTRuntime {
    func write(_ id: Int, after text: TextState) throws -> TextState {
        let target = try MLMultiArray(shape: [1, 1], dataType: .int32)
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        target[0] = NSNumber(value: id)
        length[0] = 1
        let output = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "targets": MLFeatureValue(multiArray: target), "target_length": MLFeatureValue(multiArray: length),
            "h_in": MLFeatureValue(multiArray: text.hidden), "c_in": MLFeatureValue(multiArray: text.cell),
        ]))
        guard let hidden = output.featureValue(for: "h_out")?.multiArrayValue, let cell = output.featureValue(for: "c_out")?.multiArrayValue
        else { throw VersaillesError.providerUnavailable("Parakeet decoder returned no LSTM state") }
        return TextState(hidden: hidden, cell: cell, prediction: output)
    }

    /// The graph gives the raw scores of its 64 likeliest pieces and the probability of the first, which is enough to
    /// tell the probability of the others. A piece that is not among them counts as the last one.
    static func answer(_ decision: ParakeetJointDecision, ids: MLMultiArray, logits: MLMultiArray, blankID: Int) -> ParakeetBranch<TextState>.Answer {
        let names = Array(UnsafeBufferPointer(start: ids.dataPointer.assumingMemoryBound(to: Int32.self), count: ids.count))
        let scores = Array(UnsafeBufferPointer(start: logits.dataPointer.assumingMemoryBound(to: Float.self), count: logits.count))
        let base = log(max(decision.probability, 1e-9)) - (scores.max() ?? 0), least = scores.min() ?? 0
        let find: (Int) -> Float = { id in (names.firstIndex(of: Int32(id)).map { scores[$0] } ?? least) + base }
        return .init(durationBin: decision.durationBin, blank: find(blankID), log: find)
    }
}

private extension MLMultiArray {
    func copied() throws -> MLMultiArray {
        let copy = try MLMultiArray(shape: shape, dataType: .float32)
        copy.dataPointer.assumingMemoryBound(to: Float.self).update(from: dataPointer.assumingMemoryBound(to: Float.self), count: count)
        return copy
    }
}

extension MLMultiArray {
    /// Its numbers in order. The model may give an array with gaps between the rows.
    func numbers() throws -> [Float] {
        guard dataType == .float32 else { throw VersaillesError.providerUnavailable("Invalid Parakeet decoder tensor") }
        let first = dataPointer.assumingMemoryBound(to: Float.self)
        var places = [0]
        for (length, step) in zip(shape, strides) {
            places = places.flatMap { place in (0..<length.intValue).map { place + $0 * step.intValue } }
        }
        return places.map { first[$0] }
    }

    /// A new array with these numbers.
    static func holding(_ numbers: [Float], shape: [NSNumber]) throws -> MLMultiArray {
        let array = try MLMultiArray(shape: shape, dataType: .float32)
        guard array.count == numbers.count else { throw VersaillesError.providerUnavailable("Invalid Parakeet decoder tensor") }
        array.dataPointer.assumingMemoryBound(to: Float.self).update(from: numbers, count: numbers.count)
        return array
    }
}

/// What a `DecoderState` holds between two windows, as plain numbers: the model writes over its arrays in place, and may
/// be unloaded before anyone goes on from here.
struct ParakeetCarriedState: Equatable, Sendable {
    var hidden: [Float]
    var cell: [Float]
    var lastToken: Int?
    /// The part of the last prediction that the next step reads.
    var projection: [Float]?
}

struct DecoderState {
    var hidden: MLMultiArray
    var cell: MLMultiArray
    var lastToken: Int?
    var cachedPrediction: MLFeatureProvider?
    init() throws {
        hidden = try MLMultiArray(shape: [2, 1, 640], dataType: .float32)
        cell = try MLMultiArray(shape: [2, 1, 640], dataType: .float32)
        hidden.dataPointer.assumingMemoryBound(to: Float.self).initialize(repeating: 0, count: hidden.count)
        cell.dataPointer.assumingMemoryBound(to: Float.self).initialize(repeating: 0, count: cell.count)
    }

    init(_ carried: ParakeetCarriedState) throws {
        hidden = try .holding(carried.hidden, shape: [2, 1, 640])
        cell = try .holding(carried.cell, shape: [2, 1, 640])
        lastToken = carried.lastToken
        if let projection = carried.projection {
            let array = try MLMultiArray.holding(projection, shape: [1, 640, 1])
            cachedPrediction = try MLDictionaryFeatureProvider(dictionary: ["decoder": MLFeatureValue(multiArray: array)])
        }
    }

    func carried() throws -> ParakeetCarriedState {
        var carried = ParakeetCarriedState(hidden: try hidden.numbers(), cell: try cell.numbers(), lastToken: lastToken)
        if let cachedPrediction {
            guard let given = cachedPrediction.featureValue(for: "decoder")?.multiArrayValue else {
                throw VersaillesError.providerUnavailable("Parakeet decoder returned no projection")
            }
            let projection = try MLMultiArray(shape: [1, 640, 1], dataType: .float32)
            try copy(given, to: projection, hiddenSize: 640)
            carried.projection = try projection.numbers()
        }
        return carried
    }
}

/// The decoder of one reading. A window that was given up may still write here: its reading is over, and nobody looks.
///
/// `@unchecked Sendable` justification: one window at a time touches it, and the next one begins after it ended.
private final class ReadingState: @unchecked Sendable {
    var decoder: DecoderState
    init(_ decoder: DecoderState) { self.decoder = decoder }
}

private struct EncoderFrames {
    let array: MLMultiArray
    let timeAxis: Int
    let hiddenAxis: Int
    init(_ array: MLMultiArray) throws {
        let shape = array.shape.map(\.intValue)
        guard array.dataType == .float32, shape.count == 3, shape[0] == 1 else {
            throw VersaillesError.providerUnavailable("Invalid Parakeet encoder tensor")
        }
        if shape[1] == 1024 { hiddenAxis = 1; timeAxis = 2 } else if shape[2] == 1024 { hiddenAxis = 2; timeAxis = 1 } else {
            throw VersaillesError.providerUnavailable("Unexpected Parakeet encoder hidden size")
        }
        self.array = array
    }

    func copyFrame(_ frame: Int, to destination: MLMultiArray) throws {
        let shape = array.shape.map(\.intValue)
        guard frame >= 0, frame < shape[timeAxis] else { throw VersaillesError.providerUnavailable("Parakeet frame index out of bounds") }
        let source = array.dataPointer.assumingMemoryBound(to: Float.self)
        let target = destination.dataPointer.assumingMemoryBound(to: Float.self)
        let sourceStrides = array.strides.map(\.intValue)
        let targetStride = destination.strides[1].intValue
        for index in 0..<1024 {
            target[index * targetStride] = source[frame * sourceStrides[timeAxis] + index * sourceStrides[hiddenAxis]]
        }
    }
}

private func copy(_ source: MLMultiArray, to destination: MLMultiArray, hiddenSize: Int) throws {
    let shape = source.shape.map(\.intValue)
    guard source.dataType == .float32, shape.count == 3 else { throw VersaillesError.providerUnavailable("Invalid Parakeet decoder tensor") }
    let axis = shape[1] == hiddenSize ? 1 : shape[2] == hiddenSize ? 2 : -1
    guard axis >= 0 else { throw VersaillesError.providerUnavailable("Unexpected Parakeet decoder hidden size") }
    let sourcePointer = source.dataPointer.assumingMemoryBound(to: Float.self)
    let targetPointer = destination.dataPointer.assumingMemoryBound(to: Float.self)
    let stride = source.strides[axis].intValue
    for index in 0..<hiddenSize { targetPointer[index] = sourcePointer[index * stride] }
}

private extension Int32 { var int: Int { Int(self) } }
private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Waits that end even when what they wait for does not.
enum ParakeetWait {
    private final class Gate<Value: Sendable>: @unchecked Sendable {
        // Justification: all state is guarded by `lock`; the continuation is resumed exactly once.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Error>?
        private var pending: Result<Value, Error>?
        private var done = false

        func install(_ continuation: CheckedContinuation<Value, Error>) {
            lock.lock()
            if let pending { done = true; lock.unlock(); continuation.resume(with: pending) } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func finish(_ result: Result<Value, Error>) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            if let continuation {
                done = true
                self.continuation = nil
                lock.unlock()
                continuation.resume(with: result)
            } else {
                pending = result
                lock.unlock()
            }
        }
    }

    /// Far past any window: 0.3 s on the slow cores of an M1. Three of them still fit in the 45 s that the pill gives the
    /// words to come (`InvocationConfiguration.speechLimit`).
    static let windowLimit: Duration = .seconds(10)

    /// One window. A call of the model may never answer (seen once, 26/12/2026), and cancelling it does not bring it back:
    /// past the limit it is left behind, and what it still gives goes nowhere. A cancellation before that waits for it all
    /// the same, so that no other window runs beside it. The clock stops while the Mac sleeps.
    static func window<Value: Sendable>(
        by clock: any Clock<Duration> = SuspendingClock(), _ read: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let task = Task { try await read() }, gate = Gate<Value>()
        let timer = Task {
            try await clock.sleep(for: windowLimit)
            // First the answer: cancelled first, it could pass for a window that was only cancelled.
            gate.finish(.failure(VersaillesError.timeout))
            task.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                Task { gate.finish(await task.result) }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// A load, which can be abandoned: cancelling the waiter cancels the task and resumes the waiter at once with
    /// `CancellationError`, without waiting for a non-interruptible load.
    static func load<Value: Sendable>(_ task: Task<Value, Error>) async throws -> Value {
        let gate = Gate<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                Task { gate.finish(await task.result) }
            }
        } onCancel: {
            task.cancel()
            gate.finish(.failure(CancellationError()))
        }
    }
}
