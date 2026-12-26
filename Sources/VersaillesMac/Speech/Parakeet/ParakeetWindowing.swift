import Foundation

/// A token placed on the global (whole-utterance) encoder frame axis.
struct ParakeetGlobalToken: Equatable, Sendable {
    let id: Int
    let frame: Int
    let probability: Float
}

/// Who read a window: this load of the model, with these words of the person.
struct ParakeetWindowReader: Equatable, Sendable {
    let load: UUID
    let words: PersonalWords
}

/// What `ParakeetProgress` keeps for this model.
///
/// A window with audio after it has a fixed range and is not the last one: its pieces, where the next one starts and what
/// the decoder carries to it are the same whatever is said next. It comes in once it was read to its end, never before.
struct ParakeetReadWindows: Sendable {
    var reader: ParakeetWindowReader?
    var pieces: [[ParakeetGlobalToken]] = []
    /// The fingerprint of the audio each window was read from.
    var audio: [Int?] = []
    var timeJump: Int?
    /// What the runtime's decoder carries to the next window, as a value: a reading writes over its own arrays.
    var decoder: (any Sendable)?
}

extension ParakeetProgress {
    var windows: ParakeetReadWindows {
        get { kept as? ParakeetReadWindows ?? ParakeetReadWindows() }
        set { kept = newValue }
    }

    var count: Int { windows.pieces.count }

    /// The state to go on with in the first window not read yet, which `rebuild` makes from what the decoder carried there;
    /// nil to start from the first one. What was kept is only used when it is what `reader` would find again at the start
    /// of `samples`. On any doubt it is let go and everything is read, as if nothing had been: the worst is the time it
    /// takes, never another word.
    func resume<Carried: Sendable, State>(
        by reader: ParakeetWindowReader, over samples: [Float], _ rebuild: (Carried) throws -> State
    ) -> State? {
        let read = windows
        if read.wasRead(from: samples), let state = read.state(for: reader, rebuild) { return state }
        windows = ParakeetReadWindows(reader: reader)
        return nil
    }

    /// The state to read the next window with, `first` when it is the first one; nil when it is not to be read now. What
    /// another load read is let go, and whoever listens starts over. What this one read and cannot go on from stays, and
    /// the final reads all of it: let go here, it would be read again and again.
    func resumeAhead<Carried: Sendable, State>(
        by reader: ParakeetWindowReader, from first: State, _ rebuild: (Carried) throws -> State
    ) -> State? {
        let read = windows
        if !read.pieces.isEmpty, read.reader == reader { return read.state(for: reader, rebuild) }
        windows = ParakeetReadWindows(reader: reader)
        return read.pieces.isEmpty ? first : nil
    }
}

private extension ParakeetReadWindows {
    func state<Carried: Sendable, State>(for reader: ParakeetWindowReader, _ rebuild: (Carried) throws -> State) -> State? {
        guard !pieces.isEmpty, self.reader == reader, let carried = decoder as? Carried else { return nil }
        return try? rebuild(carried)
    }

    func wasRead(from samples: [Float]) -> Bool {
        audio.count == pieces.count && audio.indices.allSatisfy { index in
            let range = ParakeetWindowing.window(index)
            return range.upperBound < samples.count && audio[index] == ParakeetWindowing.fingerprint(samples[range])
        }
    }
}

/// Window geometry and overlap merge for utterances longer than one model input.
///
/// Geometry and merge strategy are adapted from FluidAudio's `ChunkProcessor` and `TdtDecoderV3`
/// (Apache-2.0, revision `80b553cb`, see NOTICE): frame-aligned windows with a 2 s (25 frame)
/// overlap, contiguous-run matching with a longest-common-subsequence fallback, and a midpoint
/// cut when the overlap cannot be matched. Unlike the reference's stateless chunks, the decoder
/// state is carried from one window to the next.
enum ParakeetWindowing {
    static let sampleRate = 16_000
    static let samplesPerFrame = 1_280
    static let frameSeconds = Double(samplesPerFrame) / Double(sampleRate)
    /// Fixed model input length (15 s).
    static let modelSamples = 240_000
    static let overlapFrames = 25
    /// Audio per window: model input minus one mel hop of headroom, frame-aligned (186 frames).
    static let windowSamples = ((modelSamples - samplesPerFrame - 160) / samplesPerFrame) * samplesPerFrame
    static let overlapSamples = overlapFrames * samplesPerFrame
    static let strideSamples = windowSamples - overlapSamples

    /// Sample ranges of every window; the last one ends at `totalSamples`.
    static func windows(totalSamples: Int) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        while start < totalSamples {
            let end = min(start + windowSamples, totalSamples)
            result.append(start..<end)
            if end == totalSamples { break }
            start += strideSamples
        }
        return result
    }

    /// Encoder frames covering `sampleCount` samples.
    static func frameCount(samples sampleCount: Int) -> Int {
        (sampleCount + samplesPerFrame - 1) / samplesPerFrame
    }

    /// The range of a window that has audio after it.
    static func window(_ index: Int) -> Range<Int> {
        index * strideSamples..<index * strideSamples + windowSamples
    }

    /// The same for the same sound, and only while the app runs.
    static func fingerprint(_ samples: ArraySlice<Float>) -> Int {
        var hasher = Hasher()
        samples.withUnsafeBytes { hasher.combine(bytes: $0) }
        return hasher.finalize()
    }

    /// Runs the windows `progress` does not have through `runWindow(range, isLast, startFrame)`, keeps there the ones that
    /// can no longer change, and merges the overlap of all of them.
    /// The window decoder carries its own state, and `decoder` gives it as a value; this function owns only the
    /// resume/merge policy. Without a `fingerprint` of the audio of a window, nobody goes on from what is kept.
    static func decodeUtterance(
        totalSamples: Int,
        progress: ParakeetProgress = ParakeetProgress(),
        fingerprint: (Range<Int>) -> Int? = { _ in nil },
        decoder: () throws -> (any Sendable)? = { nil },
        runWindow: (_ range: Range<Int>, _ isLast: Bool, _ startFrame: Int) async throws -> ParakeetWindowDecoding
    ) async throws -> [ParakeetGlobalToken] {
        guard let last = windows(totalSamples: totalSamples).last else { return [] }
        var read = progress.windows
        while window(read.pieces.count).upperBound < totalSamples {
            read = try await decodeNextWindow(after: read, of: progress, fingerprint: fingerprint, decoder: decoder) {
                try await runWindow($0, false, $1)
            }
        }
        try Task.checkCancellation()
        let output = try await runWindow(last, true, startFrame(previousTimeJump: read.timeJump))
        return mergeAll(read.pieces + [placed(output.tokens, in: last)])
    }

    /// Reads the window after the ones in `read`, which has audio after it, and keeps it in `progress` if anyone else can
    /// go on from there.
    @discardableResult static func decodeNextWindow(
        after read: ParakeetReadWindows,
        of progress: ParakeetProgress,
        fingerprint: (Range<Int>) -> Int?,
        decoder: () throws -> (any Sendable)?,
        runWindow: (_ range: Range<Int>, _ startFrame: Int) async throws -> ParakeetWindowDecoding
    ) async throws -> ParakeetReadWindows {
        try Task.checkCancellation()
        var read = read
        let range = window(read.pieces.count)
        let output = try await runWindow(range, startFrame(previousTimeJump: read.timeJump))
        read.pieces.append(placed(output.tokens, in: range))
        read.audio.append(fingerprint(range))
        read.timeJump = output.timeJump
        // A state that cannot be kept is no reason to fail: this reading still has its own.
        read.decoder = try? decoder()
        if read.decoder != nil { progress.windows = read }
        return read
    }

    private static func placed(_ tokens: [ParakeetTimedToken], in window: Range<Int>) -> [ParakeetGlobalToken] {
        let offset = window.lowerBound / samplesPerFrame
        return tokens.map { .init(id: $0.id, frame: $0.frame + offset, probability: $0.probability) }
    }

    /// First frame to decode in a window, from the previous window's `timeJump` (nil for the first).
    /// Mirrors `TdtDecoderV3` (FluidAudio 80b553cb): the previous window decoded up to its last
    /// frame plus `timeJump` (the overshoot of its final step, negative after an early exit), and
    /// the next window starts `overlapFrames` earlier on the same global axis, so the first frame
    /// not decoded yet is `overlapFrames + timeJump` in local terms. The result is continuous in
    /// `timeJump`: no frame the previous window already decoded is fed to the predictor again.
    static func startFrame(previousTimeJump: Int?) -> Int {
        guard let previousTimeJump else { return 0 }
        return max(0, overlapFrames + previousTimeJump)
    }

    /// Merges the tokens of two consecutive windows, both on the global frame axis.
    static func merge(_ left: [ParakeetGlobalToken], _ right: [ParakeetGlobalToken]) -> [ParakeetGlobalToken] {
        guard let leftLast = left.last else { return right }
        guard let rightFirst = right.first else { return left }
        let leftEnd = time(leftLast) + frameSeconds
        let rightStart = time(rightFirst)
        if leftEnd <= rightStart { return left + right }
        let overlap = Double(overlapFrames) * frameSeconds
        let tolerance = overlap / 2

        let overlapLeft = left.indices.filter { time(left[$0]) + frameSeconds > rightStart - overlap }
        let overlapRight = right.indices.filter { time(right[$0]) < leftEnd + overlap }
        guard overlapLeft.count >= 2, overlapRight.count >= 2 else {
            return midpointMerge(left, right, leftEnd: leftEnd, rightStart: rightStart)
        }
        func matches(_ i: Int, _ j: Int) -> Bool {
            left[overlapLeft[i]].id == right[overlapRight[j]].id
                && abs(time(left[overlapLeft[i]]) - time(right[overlapRight[j]])) < tolerance
        }

        var pairs = bestContiguousPairs(left: overlapLeft.count, right: overlapRight.count, matches: matches)
        if pairs.count < max(overlapLeft.count / 2, 1) {
            pairs = commonSubsequencePairs(left: overlapLeft.count, right: overlapRight.count, matches: matches)
        }
        guard !pairs.isEmpty else { return midpointMerge(left, right, leftEnd: leftEnd, rightStart: rightStart) }

        let leftIndices = pairs.map { overlapLeft[$0.0] }
        let rightIndices = pairs.map { overlapRight[$0.1] }
        var result = Array(left[..<leftIndices[0]])
        for k in pairs.indices {
            result.append(left[leftIndices[k]])
            guard k + 1 < pairs.count else { continue }
            let gapLeft = leftIndices[k + 1] > leftIndices[k] + 1 ? Array(left[(leftIndices[k] + 1)..<leftIndices[k + 1]]) : []
            let gapRight = rightIndices[k + 1] > rightIndices[k] + 1 ? Array(right[(rightIndices[k] + 1)..<rightIndices[k + 1]]) : []
            result.append(contentsOf: gapRight.count > gapLeft.count ? gapRight : gapLeft)
        }
        if let lastRight = rightIndices.last, lastRight + 1 < right.count {
            result.append(contentsOf: right[(lastRight + 1)...])
        }
        return result
    }

    /// Folds every window into one token sequence ordered by frame (stable for equal frames).
    static func mergeAll(_ windows: [[ParakeetGlobalToken]]) -> [ParakeetGlobalToken] {
        guard var merged = windows.first else { return [] }
        for window in windows.dropFirst() { merged = merge(merged, window) }
        return merged.enumerated()
            .sorted { ($0.element.frame, $0.offset) < ($1.element.frame, $1.offset) }
            .map(\.element)
    }

    private static func time(_ token: ParakeetGlobalToken) -> Double { Double(token.frame) * frameSeconds }

    private static func midpointMerge(
        _ left: [ParakeetGlobalToken], _ right: [ParakeetGlobalToken], leftEnd: Double, rightStart: Double
    ) -> [ParakeetGlobalToken] {
        let cutoff = (leftEnd + rightStart) / 2
        return left.filter { time($0) <= cutoff } + right.filter { time($0) >= cutoff }
    }

    private static func bestContiguousPairs(left: Int, right: Int, matches: (Int, Int) -> Bool) -> [(Int, Int)] {
        var best: [(Int, Int)] = []
        for i in 0..<left {
            for j in 0..<right where matches(i, j) {
                var run: [(Int, Int)] = []
                var k = i
                var l = j
                while k < left, l < right, matches(k, l) {
                    run.append((k, l))
                    k += 1
                    l += 1
                }
                if run.count > best.count { best = run }
            }
        }
        return best
    }

    private static func commonSubsequencePairs(left: Int, right: Int, matches: (Int, Int) -> Bool) -> [(Int, Int)] {
        var table = Array(repeating: Array(repeating: 0, count: right + 1), count: left + 1)
        for i in 1...left {
            for j in 1...right {
                table[i][j] = matches(i - 1, j - 1) ? table[i - 1][j - 1] + 1 : max(table[i - 1][j], table[i][j - 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = left
        var j = right
        while i > 0, j > 0 {
            if matches(i - 1, j - 1) {
                pairs.append((i - 1, j - 1))
                i -= 1
                j -= 1
            } else if table[i - 1][j] > table[i][j - 1] { i -= 1 } else { j -= 1 }
        }
        return pairs.reversed()
    }
}
