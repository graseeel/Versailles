@preconcurrency import CoreML
import Foundation

/// What the joint network said at one frame after one text: the 64 likeliest pieces with their log-probabilities.
struct JointStep {
    let token: Int
    let durationBin: Int
    let probability: Float
    let ids: [Int32]
    let logits: [Float]

    /// Log-probability of a piece. The graph gives raw scores of 64 and the probability of the best one, enough for
    /// the others; what is not among the 64 counts as the last of them.
    func log(of id: Int) -> Float {
        let base = Foundation.log(max(probability, 1e-9)) - (logits.max() ?? 0)
        if let at = ids.firstIndex(of: Int32(id)) { return logits[at] + base }
        return (logits.min() ?? 0) + base
    }
}

/// The text side of the network after some pieces.
final class Predictor {
    let projection: [Float]
    let hidden: [Float]
    let cell: [Float]
    init(projection: [Float], hidden: [Float], cell: [Float]) {
        self.projection = projection
        self.hidden = hidden
        self.cell = cell
    }
}

struct Encoded {
    let frames: [Float]
    var count: Int { frames.count / 1024 }
}

/// A greedy reading and everything needed to go back into it.
struct Trace {
    var tokens: [ParakeetTimedToken] = []
    /// The text side before each piece, and after the last.
    var before: [Predictor] = []
    /// Every step taken: frame, how many pieces were written before it, and its log-probability.
    var steps: [(frame: Int, written: Int, log: Float)] = []
}

/// The four graphs opened by hand, so the bench can ask what the app's code does not.
@MainActor final class Lab {
    let tokenizer: ParakeetTokenizer
    private let models: [MLModel]
    private(set) var predictorCalls = 0
    private(set) var jointCalls = 0
    private let encoderStep = try! MLMultiArray(shape: [1, 1024, 1], dataType: .float32)
    private let decoderStep = try! MLMultiArray(shape: [1, 640, 1], dataType: .float32)

    init(model: URL) async throws {
        var models: [MLModel] = []
        for name in ["Preprocessor", "Encoder", "Decoder", "JointDecisionv3"] {
            let configuration = MLModelConfiguration()
            configuration.computeUnits = name == "Preprocessor" ? .cpuOnly : .cpuAndNeuralEngine
            models.append(try await MLModel.load(contentsOf: model.appendingPathComponent("\(name).mlmodelc"), configuration: configuration))
        }
        self.models = models
        tokenizer = try ParakeetTokenizer(url: model.appendingPathComponent("parakeet_vocab.json"))
    }

    /// `cache`: where the encoder's output is kept, so a second run skips the slow part.
    func encode(_ samples: [Float], cache: URL?) async throws -> Encoded {
        if let cache, let data = try? Data(contentsOf: cache) {
            return Encoded(frames: data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        }
        let audio = try MLMultiArray(shape: [1, 240_000], dataType: .float32)
        let pointer = audio.dataPointer.assumingMemoryBound(to: Float.self)
        pointer.initialize(repeating: 0, count: 240_000)
        let used = Array(samples.prefix(ParakeetWindowing.windowSamples))
        for (index, sample) in used.enumerated() { pointer[index] = sample }
        let length = try MLMultiArray(shape: [1], dataType: .int32)
        let aligned = min(240_000, (max(used.count, 16_000) + 1279) / 1280 * 1280)
        length[0] = NSNumber(value: aligned)
        let mel = try await models[0].prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "audio_signal": MLFeatureValue(multiArray: audio), "audio_length": MLFeatureValue(multiArray: length)]))
        let output = try await models[1].prediction(from: mel)
        guard let array = output.featureValue(for: "encoder")?.multiArrayValue,
              let valid = output.featureValue(for: "encoder_length")?.multiArrayValue?[0].intValue else { throw CocoaError(.featureUnsupported) }
        let count = min(valid, aligned / 1280)
        let hiddenAxis = array.shape[1].intValue == 1024 ? 1 : 2
        let hidden = array.strides[hiddenAxis].intValue, time = array.strides[3 - hiddenAxis].intValue
        let source = array.dataPointer.assumingMemoryBound(to: Float.self)
        var frames = [Float](repeating: 0, count: count * 1024)
        for t in 0..<count { for h in 0..<1024 { frames[t * 1024 + h] = source[t * time + h * hidden] } }
        if let cache { try frames.withUnsafeBytes { Data($0) }.write(to: cache, options: .atomic) }
        return Encoded(frames: frames)
    }

    // Each call leaves buffers of the Neural Engine to be freed, and thousands in a row run out of them.
    func predictor(after previous: Predictor?, _ token: Int) throws -> Predictor { try autoreleasepool { try predict(previous, token) } }
    func joint(_ encoded: Encoded, _ frame: Int, _ predictor: Predictor) throws -> JointStep { try autoreleasepool { try decide(encoded, frame, predictor) } }

    private func predict(_ previous: Predictor?, _ token: Int) throws -> Predictor {
        predictorCalls += 1
        func state(_ values: [Float]?) throws -> MLMultiArray {
            let array = try MLMultiArray(shape: [2, 1, 640], dataType: .float32)
            let pointer = array.dataPointer.assumingMemoryBound(to: Float.self)
            for index in 0..<1280 { pointer[index] = values?[index] ?? 0 }
            return array
        }
        let target = try MLMultiArray(shape: [1, 1], dataType: .int32), length = try MLMultiArray(shape: [1], dataType: .int32)
        target[0] = NSNumber(value: token)
        length[0] = 1
        let output = try models[2].prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "targets": MLFeatureValue(multiArray: target), "target_length": MLFeatureValue(multiArray: length),
            "h_in": MLFeatureValue(multiArray: state(previous?.hidden)), "c_in": MLFeatureValue(multiArray: state(previous?.cell))]))
        func values(_ name: String) throws -> [Float] {
            guard let array = output.featureValue(for: name)?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
            return MLShapedArray<Float>(array).scalars
        }
        return try Predictor(projection: values("decoder"), hidden: values("h_out"), cell: values("c_out"))
    }

    private func decide(_ encoded: Encoded, _ frame: Int, _ predictor: Predictor) throws -> JointStep {
        jointCalls += 1
        let e = encoderStep.dataPointer.assumingMemoryBound(to: Float.self), d = decoderStep.dataPointer.assumingMemoryBound(to: Float.self)
        for index in 0..<1024 { e[index] = encoded.frames[frame * 1024 + index] }
        for index in 0..<640 { d[index] = predictor.projection[index] }
        let output = try models[3].prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "encoder_step": MLFeatureValue(multiArray: encoderStep), "decoder_step": MLFeatureValue(multiArray: decoderStep)]))
        func array(_ name: String) throws -> MLMultiArray {
            guard let array = output.featureValue(for: name)?.multiArrayValue else { throw CocoaError(.featureUnsupported) }
            return array
        }
        return try JointStep(
            token: array("token_id")[0].intValue, durationBin: array("duration")[0].intValue, probability: array("token_prob")[0].floatValue,
            ids: MLShapedArray<Int32>(array("top_k_ids")).scalars, logits: MLShapedArray<Float>(array("top_k_logits")).scalars)
    }

    /// The app's own greedy walk. `choose` may pick another piece than the likeliest, given the pieces so far.
    func read(_ encoded: Encoded, choose: (JointStep, [Int]) -> Int = { step, _ in step.token }) throws -> Trace {
        var trace = Trace(), written: [Int] = []
        var current = try predictor(after: nil, 8192)
        trace.before = [current]
        let result = try ParakeetTDTDecoder().decodeWindow(
            frameCount: encoded.count, startFrame: 0, isLast: true, previousToken: nil,
            decide: { frame, _ in
                let step = try joint(encoded, frame, current)
                let token = choose(step, written)
                trace.steps.append((frame, written.count, step.log(of: token)))
                return ParakeetJointDecision(token: token, probability: step.probability, durationBin: step.durationBin)
            },
            emitted: { token in
                written.append(token)
                current = try predictor(after: current, token)
                trace.before.append(current)
            })
        trace.tokens = result.tokens
        return trace
    }

    /// The best log-probability of writing exactly `ids` between two frames, starting from `start`, walking the
    /// frames the way the network itself would (its own durations): at each step it writes the next piece or waits.
    /// Walks that fall below `floor` are dropped; -infinity when none is left.
    func score(_ ids: [Int], from start: Predictor, in encoded: Encoded, frames: Range<Int>, floor: Float = -.infinity) throws -> Float {
        var predictors = [start]
        // best[frame][pieces written]; a walk may pass the end by a few frames.
        var best = Array(repeating: Array(repeating: -Float.infinity, count: ids.count + 1), count: frames.count + 5)
        best[0][0] = 0
        for t in 0..<frames.count {
            for k in 0...ids.count where best[t][k] > floor {
                if k == predictors.count { predictors.append(try predictor(after: predictors[k - 1], ids[k - 1])) }
                let step = try joint(encoded, frames.lowerBound + t, predictors[k])
                let duration = min(step.durationBin, 4)
                let wait = t + max(1, duration)
                best[wait][k] = max(best[wait][k], best[t][k] + step.log(of: 8192))
                if k < ids.count { best[t + duration][k + 1] = max(best[t + duration][k + 1], best[t][k] + step.log(of: ids[k])) }
            }
        }
        let last = best[frames.count...].map { $0[ids.count] }.max() ?? -.infinity
        return last > floor ? last : -.infinity
    }
}
