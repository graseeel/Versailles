import Foundation
import os
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesMac

/// Waits until `came`, with one more try before each look, and ends the test if it never comes. Turns are counted, not time:
/// what is waited for runs in the same pool as this, so a loaded machine slows both. Without the count, something that is
/// not coming would hold the whole run until the time limit.
func waitUntil(
    _ what: Comment, isolation: isolated (any Actor)? = #isolation, sourceLocation: SourceLocation = #_sourceLocation,
    _ came: () -> Bool, trying: () async throws -> Void = {}
) async throws {
    var turns = 20_000
    while !came(), turns > 0 {
        turns -= 1
        try await trying()
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(came(), what, sourceLocation: sourceLocation)
}

/// Reads as the model does: window by window, through `ParakeetWindowing`, with a decoder that is written in place. Each
/// piece depends on every sample before it, on the person's words and on whether the audio goes on, so a window left out,
/// read out of turn or gone on from the wrong place changes the text. Counts the windows it reads.
///
/// The window number `n` it reads (from 0) waits for `release(n)` when it is in `held`, and throws when it is in `failing`,
/// after which the model is another load of it, as in the app.
final class WindowedReader: ParakeetWindowReading, ParakeetRuntime {
    private struct Log {
        var started: [Range<Int>] = []
        var ended = 0
        var running = 0
        var mostAtOnce = 0
        var gates: [Int: CheckedContinuation<Void, Never>] = [:]
        var released: Set<Int> = []
        weak var progress: ParakeetProgress?
        var load = UUID()
        var rebuilds = true
    }

    private final class Decoder: @unchecked Sendable {
        var value: UInt32
        init(_ value: UInt32) { self.value = value }
    }

    private let log = OSAllocatedUnfairLock(initialState: Log())
    private let held: Set<Int>
    private let failing: Set<Int>
    private let keepsState: Bool
    private let cost: Duration
    private let clock: RecordingClock

    init(held: Set<Int> = [], failing: Set<Int> = [], keepsState: Bool = true,
         cost: Duration = .zero, clock: RecordingClock = RecordingClock()) {
        self.keepsState = keepsState
        self.held = held
        self.failing = failing
        self.cost = cost
        self.clock = clock
    }

    var started: [Range<Int>] { log.withLock { $0.started } }
    var ended: Int { log.withLock { $0.ended } }
    var mostAtOnce: Int { log.withLock { $0.mostAtOnce } }
    /// Whether anybody still has what the windows read ahead left.
    var isKept: Bool { log.withLock { $0.progress != nil } }
    func isHeld(_ index: Int) -> Bool { log.withLock { $0.gates[index] != nil } }
    /// As when the model leaves the memory and comes back.
    func loadAgain() { log.withLock { $0.load = UUID() } }
    /// From here on, nothing can be made from what the decoder carried.
    func stopRebuilding() { log.withLock { $0.rebuilds = false } }
    private func rebuild(_ value: UInt32) throws -> Decoder {
        guard log.withLock({ $0.rebuilds }) else { throw VersaillesError.providerUnavailable("test") }
        return Decoder(value)
    }
    /// Before the window begins too: it will not wait.
    func release(_ index: Int) {
        log.withLock {
            $0.released.insert(index)
            return $0.gates.removeValue(forKey: index)
        }?.resume()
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
        let reader = ParakeetWindowReader(load: log.withLock { $0.load }, words: words)
        let decoder = progress.resume(by: reader, over: samples, rebuild) ?? Decoder(1)
        let pieces = try await ParakeetWindowing.decodeUtterance(
            totalSamples: samples.count, progress: progress,
            fingerprint: { ParakeetWindowing.fingerprint(samples[$0]) }, decoder: { self.keepsState ? decoder.value : nil }
        ) { range, isLast, startFrame in
            try await self.decode(samples[range], at: range, isLast: isLast, startFrame: startFrame, words: words, decoder: decoder)
        }
        return ParakeetReading(
            text: pieces.map { String($0.id) }.joined(separator: " "),
            confidence: pieces.isEmpty ? nil : Double(pieces.reduce(0) { $0 + $1.probability } / Float(pieces.count)),
            wordMarks: pieces.map { $0.frame * ParakeetWindowing.samplesPerFrame })
    }

    func nextWindow(after progress: ParakeetProgress) -> Range<Int> { ParakeetWindowing.window(progress.count) }

    func readAhead(_ window: [Float], words: PersonalWords, progress: ParakeetProgress) async throws {
        log.withLock { $0.progress = progress }
        let reader = ParakeetWindowReader(load: log.withLock { $0.load }, words: words)
        guard let decoder = progress.resumeAhead(by: reader, from: Decoder(1), rebuild) else { return }
        try await ParakeetWindowing.decodeNextWindow(
            after: progress.windows, of: progress,
            fingerprint: { _ in ParakeetWindowing.fingerprint(window[...]) }, decoder: { self.keepsState ? decoder.value : nil }
        ) { range, startFrame in
            #expect(window.count == range.count)
            return try await self.decode(window[...], at: range, isLast: false, startFrame: startFrame, words: words, decoder: decoder)
        }
    }

    private func decode(
        _ audio: ArraySlice<Float>, at range: Range<Int>, isLast: Bool, startFrame: Int, words: PersonalWords, decoder: Decoder
    ) async throws -> ParakeetWindowDecoding {
        let index = log.withLock {
            $0.started.append(range)
            $0.running += 1
            $0.mostAtOnce = max($0.mostAtOnce, $0.running)
            return $0.started.count - 1
        }
        defer { log.withLock { $0.running -= 1 } }
        if cost > .zero { try await clock.sleep(for: cost) }
        if held.contains(index) {
            await withCheckedContinuation { gate in
                let isReleased = log.withLock {
                    if !$0.released.contains(index) { $0.gates[index] = gate }
                    return $0.released.contains(index)
                }
                if isReleased { gate.resume() }
            }
        }
        let frameCount = ParakeetWindowing.frameCount(samples: audio.count)
        var tokens: [ParakeetTimedToken] = [], frame = startFrame
        audio.withUnsafeBufferPointer { samples in
            while frame < frameCount {
                let duration = 1 + Int(decoder.value % 4), first = frame * ParakeetWindowing.samplesPerFrame
                for sample in samples[first..<min(first + duration * ParakeetWindowing.samplesPerFrame, samples.count)] {
                    decoder.value = decoder.value &* 31 &+ sample.bitPattern
                }
                decoder.value ^= decoder.value >> 15
                if decoder.value % 3 > 0 {
                    tokens.append(.init(id: Int(decoder.value % 1_000), frame: frame, probability: Float(decoder.value % 97) / 97))
                }
                frame += duration
            }
        }
        // The list changes any word but one the audio may go on with, and never what the decoder carries.
        if !words.isEmpty {
            for at in tokens.indices.dropLast(isLast ? 0 : 1) {
                tokens[at] = .init(id: tokens[at].id + 1_000, frame: tokens[at].frame, probability: tokens[at].probability)
            }
        }
        // The end of the window is where a cancellation or a failure hurts most: all of it was already decoded.
        try Task.checkCancellation()
        if failing.contains(index) {
            loadAgain()
            throw VersaillesError.providerUnavailable("test")
        }
        log.withLock { $0.ended += 1 }
        return .init(tokens: tokens, timeJump: isLast ? 0 : frame - frameCount)
    }

    /// The same sound for the same `seed`, as loud as a voice.
    static func voice(_ count: Int, seed: UInt64 = 1) -> [Float] {
        var state = 88_172_645_463_325_252 &+ seed
        return (0..<count).map { _ in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return (Float(state % 2_001) / 1_000 - 1) * 0.2
        }
    }
}
