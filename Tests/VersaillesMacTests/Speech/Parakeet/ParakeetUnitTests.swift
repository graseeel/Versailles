import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore

@Suite("Parakeet tokenizer and TDT")
struct ParakeetUnitTests {
    @Test func tokenizerDecodesSentencePieceAndUnicode() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("{\"0\":\"\\u2581abre\",\"1\":\"\\u2581o\",\"2\":\"\\u2581Safari\",\"3\":\"\\u2581a\\u00e7\\u00e3o\",\"4\":\"s\",\"5\":\" as\"}".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try ParakeetTokenizer(url: url).decode([0, 1, 2]) == "abre o Safari")
        #expect(try ParakeetTokenizer(url: url).decode([3]) == "ação")
        #expect(try ParakeetTokenizer(url: url).decode([999]) == "")
        #expect(try [0, 3, 5, 4, 999].map(ParakeetTokenizer(url: url).startsWord) == [true, true, true, false, false])
    }

    @Test func blanksReuseContextAndZeroDurationAdvances() throws {
        let decoder = ParakeetTDTDecoder()
        let decisions = [
            ParakeetJointDecision(token: 8192, probability: 1, durationBin: 0),
            .init(token: 10, probability: 0.9, durationBin: 0),
            .init(token: 11, probability: 0.8, durationBin: 1),
            .init(token: 8192, probability: 1, durationBin: 1),
        ]
        var contexts: [Int?] = []
        var calls = 0
        let tokens = try decoder.decode(frameCount: 3) { _, previous in
            contexts.append(previous)
            defer { calls += 1 }
            guard decisions.indices.contains(calls) else {
                Issue.record("TDT requested more decisions than the fixture provides")
                return ParakeetJointDecision(token: 8192, probability: 1, durationBin: 1)
            }
            return decisions[calls]
        }
        #expect(tokens == [10, 11])
        #expect(contexts == [nil, nil, 10, 11])
    }

    @Test func lastFramePositiveDurationIsEmitted() throws {
        let decoder = ParakeetTDTDecoder()
        let tokens = try decoder.decode(frameCount: 2) { frame, _ in
            frame == 0
                ? ParakeetJointDecision(token: 8192, probability: 1, durationBin: 1)
                : ParakeetJointDecision(token: 42, probability: 1, durationBin: 4)
        }
        #expect(tokens == [42])
    }

    /// FluidAudio `TdtDecoderV3`: a non-blank with duration zero on the frame of the previous
    /// emission gets duration 1 already on the second emission.
    @Test func secondZeroDurationEmissionAtSameFrameAdvancesOneFrame() throws {
        let decoder = ParakeetTDTDecoder()
        var frames: [Int] = []
        let decisions = [
            ParakeetJointDecision(token: 10, probability: 1, durationBin: 0),
            .init(token: 11, probability: 1, durationBin: 0),
            .init(token: 8192, probability: 1, durationBin: 1),
            .init(token: 8192, probability: 1, durationBin: 1),
        ]
        var calls = 0
        let result = try decoder.decodeWindow(frameCount: 4, startFrame: 0, isLast: false, previousToken: nil) { frame, _ in
            frames.append(frame)
            defer { calls += 1 }
            return decisions.indices.contains(calls) ? decisions[calls] : .init(token: 8192, probability: 1, durationBin: 1)
        }
        #expect(result.tokens.map(\.id) == [10, 11])
        #expect(result.tokens.map(\.frame) == [0, 0])
        // Third decision is already on frame 1: the second emission advanced.
        #expect(frames.prefix(3) == [0, 0, 1])
    }

    @Test func threeZeroDurationEmissionsSpreadOverTwoFrames() throws {
        let decoder = ParakeetTDTDecoder()
        var frames: [Int] = []
        let result = try decoder.decodeWindow(frameCount: 6, startFrame: 0, isLast: false, previousToken: nil) { frame, _ in
            frames.append(frame)
            return frames.count <= 3
                ? ParakeetJointDecision(token: 20 + frames.count, probability: 1, durationBin: 0)
                : .init(token: 8192, probability: 1, durationBin: 4)
        }
        #expect(result.tokens.map(\.id) == [21, 22, 23])
        // 1st at frame 0 (stays), 2nd at frame 0 (forced to advance), 3rd at frame 1: never three on one frame.
        #expect(result.tokens.map(\.frame) == [0, 0, 1])
    }

    @Test func overshootingDurationIsReportedAsTimeJump() throws {
        let decoder = ParakeetTDTDecoder()
        let result = try decoder.decodeWindow(frameCount: 5, startFrame: 3, isLast: false, previousToken: nil) { _, _ in
            .init(token: 7, probability: 1, durationBin: 4)
        }
        #expect(result.tokens.map(\.frame) == [3])
        #expect(result.timeJump == 2)
    }

    @Test func resumeFrameFollowsReference() {
        #expect(ParakeetWindowing.startFrame(previousTimeJump: nil) == 0)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: 0) == 25)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: 1) == 26)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: 2) == 27)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: 3) == 28)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: -4) == 21)
        #expect(ParakeetWindowing.startFrame(previousTimeJump: -40) == 0)
    }

    /// Window 1 ends with an overshoot (blank of duration 4 at local 184 -> 188, `timeJump` 2), so
    /// window 2 must resume on the first frame not decoded yet (global 188) and never feed the
    /// predictor a token of the overlap twice.
    @Test func resumeAfterOvershootDoesNotRedecodeOverlap() async throws {
        let decoder = ParakeetTDTDecoder()
        var decided: [[Int]] = []
        var emittedFrames: [Int] = []
        let tokenFrames: Set<Int> = [168, 176]  // two real tokens inside the overlap (global 161...185)
        _ = try await ParakeetWindowing.decodeUtterance(totalSamples: 20 * 16_000) { range, isLast, startFrame in
            let offset = range.lowerBound / ParakeetWindowing.samplesPerFrame
            decided.append([])
            var previous: Int?
            return try decoder.decodeWindow(
                frameCount: ParakeetWindowing.frameCount(samples: range.count), startFrame: startFrame,
                isLast: isLast, previousToken: previous,
                decide: { frame, prev in
                    let global = frame + offset
                    decided[decided.count - 1].append(global)
                    if tokenFrames.contains(global), prev != 500 + global {
                        return .init(token: 500 + global, probability: 1, durationBin: 4)
                    }
                    return .init(token: 8192, probability: 1, durationBin: 4)
                },
                emitted: { token in previous = token; emittedFrames.append(token - 500) })
        }
        #expect(decided.count == 2)
        let firstOfSecond = decided[1].first ?? -1
        #expect(firstOfSecond >= 186, "window 2 starts at global frame \(firstOfSecond)")
        #expect(emittedFrames == [168, 176], "tokens fed to the predictor: \(emittedFrames)")
    }

    @Test func windowGeometryIsFrameAlignedWithTwoSecondsOverlap() {
        #expect(ParakeetWindowing.windowSamples == 238_080)
        #expect(ParakeetWindowing.strideSamples == 206_080)
        #expect(ParakeetWindowing.windowSamples % 1280 == 0 && ParakeetWindowing.strideSamples % 1280 == 0)
        #expect(ParakeetWindowing.windows(totalSamples: 100) == [0..<100])
        #expect(ParakeetWindowing.windows(totalSamples: 238_080) == [0..<238_080])
        let windows = ParakeetWindowing.windows(totalSamples: 640_000)
        #expect(windows == [0..<238_080, 206_080..<444_160, 412_160..<640_000])
    }

    /// Several windows through the production resume/merge flow, against a synthetic oracle that
    /// "knows" the true tokens on the global frame axis. Boundaries and text must be exact.
    @Test(arguments: [3, 4, 7]) func multiWindowDecodingKeepsBoundariesAndText(gap: Int) async throws {
        let totalSamples = 40 * 16_000
        let truth = Array(stride(from: 2, to: ParakeetWindowing.frameCount(samples: totalSamples), by: gap))
        let ids = Dictionary(uniqueKeysWithValues: truth.enumerated().map { ($0.element, 100 + $0.offset) })
        let decoder = ParakeetTDTDecoder()
        var windowsSeen: [(start: Int, isLast: Bool, startFrame: Int)] = []
        let tokens = try await ParakeetWindowing.decodeUtterance(totalSamples: totalSamples) { range, isLast, startFrame in
            windowsSeen.append((range.lowerBound, isLast, startFrame))
            let offset = range.lowerBound / ParakeetWindowing.samplesPerFrame
            return try decoder.decodeWindow(
                frameCount: ParakeetWindowing.frameCount(samples: range.count), startFrame: startFrame, isLast: isLast, previousToken: nil
            ) { frame, previous in
                let global = frame + offset
                let next = truth.first { $0 > global }.map { $0 - global } ?? 4
                let duration = min(4, next)
                if let id = ids[global], id != previous { return .init(token: id, probability: 1, durationBin: duration) }
                return .init(token: 8192, probability: 1, durationBin: duration)
            }
        }
        #expect(windowsSeen.count == 3)
        #expect(windowsSeen.last?.isLast == true)
        let missing = Set(truth).subtracting(tokens.map(\.frame)).sorted()
        let extra = Set(tokens.map(\.frame)).subtracting(truth).sorted()
        #expect(missing.isEmpty && extra.isEmpty, "missing \(missing) extra \(extra) jumps \(windowsSeen.map(\.startFrame))")
        #expect(tokens.map(\.frame) == truth, "got \(tokens.map(\.frame)) truth \(truth)")
        #expect(tokens.map(\.id) == truth.indices.map { 100 + $0 })
    }

    @Test func mergeDeduplicatesOverlapAndFallsBackToMidpoint() {
        func token(_ id: Int, _ frame: Int) -> ParakeetGlobalToken { .init(id: id, frame: frame, probability: 1) }
        let left = (0..<10).map { token($0, 150 + $0 * 4) }          // frames 150...186
        let right = (5..<15).map { token($0, 150 + $0 * 4) }         // repeats 5...9, adds 10...14
        #expect(ParakeetWindowing.merge(left, right).map(\.id) == Array(0..<15))
        // Disjoint ids in the overlap: nothing matches, cut at the midpoint, frames stay ordered.
        let unmatched = ParakeetWindowing.merge(left, (0..<4).map { token(900 + $0, 170 + $0 * 4) })
        #expect(unmatched.map(\.frame) == unmatched.map(\.frame).sorted())
        #expect(ParakeetWindowing.merge(left, []) == left)
        #expect(ParakeetWindowing.merge([], right) == right)
        // Touching windows concatenate.
        let after = [token(50, 200), token(51, 204)]
        #expect(ParakeetWindowing.merge(left, after) == left + after)
    }

    @Test func mergeAllIsStableForEqualFrames() {
        let a = ParakeetGlobalToken(id: 1, frame: 5, probability: 1)
        let b = ParakeetGlobalToken(id: 2, frame: 5, probability: 1)
        let c = ParakeetGlobalToken(id: 3, frame: 5, probability: 1)
        #expect(ParakeetWindowing.mergeAll([[a, b, c]]).map(\.id) == [1, 2, 3])
    }

    @Test func invalidDurationCannotTrapOrLoop() throws {
        let decoder = ParakeetTDTDecoder()
        let tokens = try decoder.decode(frameCount: 2) { _, _ in
            .init(token: 8192, probability: 1, durationBin: -100)
        }
        #expect(tokens.isEmpty)
    }

    @Test func tokenLimitStopsRunawayZeroDurationEmissions() throws {
        let decoder = ParakeetTDTDecoder(maxSymbolsPerStep: 10, maxTokensPerWindow: 3)
        let tokens = try decoder.decode(frameCount: 100) { _, _ in
            .init(token: 1, probability: 1, durationBin: 0)
        }
        #expect(tokens == [1, 1, 1])
    }
}
