import Foundation
#if os(Windows)
// Restricted imports: importing all of WinSDK would shadow Foundation.UUID.
import struct WinSDK.FILETIME
import func WinSDK.GetCurrentThread
import func WinSDK.GetThreadTimes
#endif
import Testing
@testable import VersaillesCore

/// Loads the corpus fixture the same way `FastPathCorpusTests` does.
private struct PerfCase: Decodable {
    var text: String
    var locale: String
    var context: Context?
    struct Context: Decodable {
        var sessionOpen: Bool?
        var lastAction: String?
    }
}

private func loadPerformanceCorpus() throws -> [PerfCase] {
    let here = URL(fileURLWithPath: #filePath)
    var dir = here.deletingLastPathComponent()
    for _ in 0..<8 {
        let candidate = dir.appendingPathComponent("docs/arquitetura/fastpath-corpus.jsonl")
        if FileManager.default.fileExists(atPath: candidate.path) {
            let data = try Data(contentsOf: candidate)
            let lines = data.split(separator: 10, omittingEmptySubsequences: true)
            return try lines.map { try JSONDecoder().decode(PerfCase.self, from: Data($0)) }
        }
        dir = dir.deletingLastPathComponent()
    }
    Issue.record("corpus fastpath-corpus.jsonl não encontrado a partir de \(#filePath)")
    return []
}

/// FastPath latency guard: the full 262-case corpus must evaluate in a few
/// milliseconds per utterance (fastpath.md §2/§5: local, no network).
/// The recorded budget is deliberately loose for CI noise; the measured
/// value is printed into the test log for the Phase 1b notes.
@Test func fastPathEvaluatesCorpusWithinMillisecondBudget() throws {
    let cases = try loadPerformanceCorpus()
    #expect(cases.count == 262)

    let engine = FastPathEngine(config: .default)
    let transcripts = cases.map { c in
        Transcript(
            id: UUID(),
            text: c.text,
            isFinal: true,
            locale: c.locale,
            startedAt: Date(),
            updatedAt: Date(),
            providerID: "bench"
        )
    }
    let sessions = cases.map { $0.context?.sessionOpen ?? false }
    let lastActions = cases.map { $0.context?.lastAction }

    // Warm-up pass (first-call caches).
    for (i, transcript) in transcripts.enumerated() {
        _ = engine.evaluate(
            transcript: transcript,
            sessionOpen: sessions[i],
            snapshot: nil,
            lastActionLine: lastActions[i]
        )
    }

    // CPU time of this thread, not the wall clock: a loaded runner that preempts the test adds wall time but no
    // CPU time, so the 5 ms bound below keeps its meaning without the flake.
    let start = threadCPUTime()
    var checksum = 0
    for (i, transcript) in transcripts.enumerated() {
        let decision = engine.evaluate(
            transcript: transcript,
            sessionOpen: sessions[i],
            snapshot: nil,
            lastActionLine: lastActions[i]
        )
        checksum &+= decision.route.rawValue.count
    }
    let elapsed = threadCPUTime() - start
    let totalMs = Double(elapsed.components.seconds) * 1000
        + Double(elapsed.components.attoseconds) / 1e15
    let perUtteranceMs = totalMs / Double(transcripts.count)
    print("FastPath bench: \(transcripts.count) utterances in \(totalMs) ms (\(perUtteranceMs) ms/utterance, checksum \(checksum))")

    // Local, deterministic, no I/O: even on a loaded CI machine this stays
    // far below the "~110 ms end-to-end local budget" of fastpath.md.
    #expect(perUtteranceMs < 5.0)
}

/// CPU time used so far by the calling thread.
private func threadCPUTime() -> Duration {
#if os(Windows)
    var creation = FILETIME()
    var exitTime = FILETIME()
    var kernel = FILETIME()
    var user = FILETIME()
    guard GetThreadTimes(GetCurrentThread(), &creation, &exitTime, &kernel, &user) else { return .zero }
    func ticks(_ fileTime: FILETIME) -> UInt64 {
        UInt64(fileTime.dwLowDateTime) | (UInt64(fileTime.dwHighDateTime) << 32)
    }

    // FILETIME ticks are 100 ns intervals.
    return .nanoseconds(Int64((ticks(kernel) + ticks(user)) * 100))
#else
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return .seconds(Int64(time.tv_sec)) + .nanoseconds(Int64(time.tv_nsec))
#endif
}
