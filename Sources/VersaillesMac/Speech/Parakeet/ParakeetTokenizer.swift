import Foundation
import VersaillesCore

/// SentencePiece vocabulary shipped beside the CoreML models.
public struct ParakeetTokenizer: Sendable {
    private let pieces: [Int: String]
    public init(url: URL) throws {
        let data = try Data(contentsOf: url)
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: String] else {
            throw VersaillesError.decoding("Invalid Parakeet vocabulary")
        }
        var result: [Int: String] = [:]
        for (key, value) in dictionary {
            guard let id = Int(key) else { throw VersaillesError.decoding("Invalid Parakeet token identifier") }
            result[id] = value
        }
        pieces = result
    }

    func piece(for id: Int) -> String? { pieces[id] }

    func startsWord(_ id: Int) -> Bool { pieces[id].map { $0.hasPrefix(" ") || $0.hasPrefix("\u{2581}") } ?? false }

    public func decode(_ ids: [Int]) -> String {
        ids.compactMap { pieces[$0] }.joined()
            .replacingOccurrences(of: "\u{2581}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every piece of text, with a plain space, and its identifier. The marks ("<unk>", "<|pt|>") are not text.
    func idsByPiece() -> [String: Int] {
        var ids: [String: Int] = [:]
        for (id, piece) in pieces where !(piece.hasPrefix("<") && piece.hasSuffix(">")) {
            let text = piece.replacingOccurrences(of: "\u{2581}", with: " ")
            ids[text] = min(id, ids[text] ?? id)
        }
        return ids
    }

    /// The pieces that write `word` with the space before it, joined the way the vocabulary was made: byte-pair merges,
    /// the oldest first, and the older a piece the lower its identifier. Nil when a letter is not in the vocabulary.
    static func spell(_ word: String, ids: [String: Int]) -> [Int]? {
        var parts = (" " + word).map(String.init)
        // The space alone may not be a piece.
        if parts.count > 1, ids[" "] == nil {
            parts[1] = " " + parts[1]
            parts.removeFirst()
        }
        while true {
            var oldest: (at: Int, id: Int)?
            for at in parts.indices.dropLast() {
                if let id = ids[parts[at] + parts[at + 1]], id < oldest?.id ?? .max { oldest = (at, id) }
            }
            guard let oldest else { break }
            parts[oldest.at] += parts.remove(at: oldest.at + 1)
        }
        let spelled = parts.compactMap { ids[$0] }
        return spelled.count == parts.count ? spelled : nil
    }
}

struct ParakeetJointDecision: Equatable, Sendable {
    let token: Int
    let probability: Float
    let durationBin: Int
}

/// One emitted token with the encoder frame (window-relative) where it was emitted.
struct ParakeetTimedToken: Equatable, Sendable {
    let id: Int
    let frame: Int
    let probability: Float
}

/// Result of decoding one encoder window.
struct ParakeetWindowDecoding: Equatable, Sendable {
    var tokens: [ParakeetTimedToken]
    /// How far past the end of this window the decoder ended (`frame - frameCount`).
    /// Mirrors `TdtDecoderV3`'s `timeJump`; zero for the last window.
    var timeJump: Int
}

/// Pure TDT state machine; the CoreML adapter supplies one greedy decision per step.
///
/// Rules follow FluidAudio's `TdtDecoderV3` (Apache-2.0, revision `80b553cb`, see NOTICE):
/// blank with duration zero advances one frame; a non-blank with duration zero that lands on the
/// frame of the previous emission advances one frame, so at most two zero-duration emissions share
/// a frame; `maxSymbolsPerStep` forces a one-frame advance as a backstop.
public struct ParakeetTDTDecoder: Sendable {
    public let blankID: Int
    public let durationBins: [Int]
    public let maxSymbolsPerStep: Int
    public let maxTokensPerWindow: Int
    public let consecutiveBlankLimit: Int

    public init(
        blankID: Int = 8192, durationBins: [Int] = [0, 1, 2, 3, 4], maxSymbolsPerStep: Int = 10,
        maxTokensPerWindow: Int = 150, consecutiveBlankLimit: Int = 5
    ) {
        self.blankID = blankID
        self.durationBins = durationBins
        self.maxSymbolsPerStep = maxSymbolsPerStep
        self.maxTokensPerWindow = maxTokensPerWindow
        self.consecutiveBlankLimit = consecutiveBlankLimit
    }

    /// Single-window convenience used by unit tests.
    func decode(frameCount: Int, step: (Int, Int?) throws -> ParakeetJointDecision) throws -> [Int] {
        try decodeWindow(frameCount: frameCount, startFrame: 0, isLast: false, previousToken: nil, decide: step).tokens.map(\.id)
    }

    /// Decodes one window.
    /// - Parameters:
    ///   - startFrame: first frame to decode (see ``ParakeetWindowing/startFrame(previousTimeJump:)``).
    ///   - previousToken: last emitted token carried over from the previous window.
    ///   - decide: joint decision at a frame, given the last emitted token.
    ///   - emitted: called after each emission so the adapter can advance the predictor.
    func decodeWindow(
        frameCount: Int,
        startFrame: Int,
        isLast: Bool,
        previousToken: Int?,
        decide: (_ frame: Int, _ previousToken: Int?) throws -> ParakeetJointDecision,
        emitted: (Int) throws -> Void = { _ in }
    ) throws -> ParakeetWindowDecoding {
        guard frameCount > 1 else { return .init(tokens: [], timeJump: 0) }
        guard startFrame < frameCount else { return .init(tokens: [], timeJump: isLast ? 0 : startFrame - frameCount) }
        let lastFrame = frameCount - 1
        var frame = startFrame
        var previous = previousToken
        var tokens: [ParakeetTimedToken] = []
        var lastEmissionFrame = -1
        var emissionsAtFrame = 0
        var totalSteps = 0
        while frame < frameCount {
            try Task.checkCancellation()
            totalSteps += 1
            if totalSteps > frameCount * maxSymbolsPerStep + maxTokensPerWindow { break }
            let decision = try decide(frame, previous)
            var duration = durationBins[safe: decision.durationBin] ?? 1
            let isBlank = decision.token == blankID
            if isBlank && duration == 0 { duration = 1 }
            if !isBlank && duration == 0 && frame == lastEmissionFrame && emissionsAtFrame >= 1 { duration = 1 }
            let emissionFrame = frame
            frame += max(0, duration)
            guard !isBlank else { continue }
            tokens.append(.init(id: decision.token, frame: emissionFrame, probability: min(1, max(0, decision.probability))))
            previous = decision.token
            try emitted(decision.token)
            if emissionFrame == lastEmissionFrame { emissionsAtFrame += 1 } else {
                lastEmissionFrame = emissionFrame
                emissionsAtFrame = 1
            }
            if emissionsAtFrame >= maxSymbolsPerStep {
                frame = min(frame + 1, lastFrame)
                emissionsAtFrame = 0
                lastEmissionFrame = -1
            }
            if tokens.count >= maxTokensPerWindow { break }
        }
        if isLast {
            var blanks = 0
            var steps = 0
            while blanks < consecutiveBlankLimit && steps < maxSymbolsPerStep && tokens.count < maxTokensPerWindow {
                try Task.checkCancellation()
                let decision = try decide(min(frame, lastFrame), previous)
                if decision.token == blankID { blanks += 1 } else {
                    blanks = 0
                    tokens.append(.init(id: decision.token, frame: min(frame, lastFrame), probability: min(1, max(0, decision.probability))))
                    previous = decision.token
                    try emitted(decision.token)
                }
                frame = min(frameCount, frame + max(1, durationBins[safe: decision.durationBin] ?? 1))
                steps += 1
            }
        }
        return .init(tokens: tokens, timeJump: isLast ? 0 : frame - frameCount)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
