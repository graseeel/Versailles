import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// Time that only the test moves. Who waits is woken when theirs comes.
final class SteppedInvocationTime: InvocationClock, @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    private var waiting: [Foundation.UUID: (until: ContinuousClock.Instant, wake: CheckedContinuation<Void, any Error>)] = [:]

    var now: ContinuousClock.Instant { lock.withLock { time } }

    func sleep(_ duration: Duration) async throws {
        let id = Foundation.UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                lock.withLock { waiting[id] = (time + duration, wake) }
                if Task.isCancelled { cancel(id) }
            }
        } onCancel: { cancel(id) }
    }

    private func cancel(_ id: Foundation.UUID) { lock.withLock { waiting.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError()) }

    /// Somebody waits for exactly this long from now, and nobody for anything else.
    func isWaited(for duration: Duration) async {
        while !lock.withLock({ waiting.count == 1 && waiting.values.first?.until == time + duration }), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func pass(_ duration: Duration) {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            time += duration
            let ready = waiting.filter { $0.value.until <= time }
            for id in ready.keys { waiting[id] = nil }
            return ready.values.map(\.wake)
        }
        for wake in ready { wake.resume() }
    }
}

@Suite("A bar nobody uses closes by itself", .timeLimit(.minutes(1))) struct UnusedInvocationTests {
    private struct Bench {
        let time = SteppedInvocationTime(), unused: UnusedInvocation
        private let closings: AsyncStream<Void>

        init() {
            let (closings, close) = AsyncStream<Void>.makeStream()
            self.closings = closings
            unused = UnusedInvocation(clock: time, sleep: { [time] in try await time.sleep($0) }) { close.yield() }
        }

        /// It waits for this long, and then closes.
        func closes(after duration: Duration) async {
            await time.isWaited(for: duration)
            time.pass(duration)
            await isClosed()
        }

        func isClosed() async {
            for await _ in closings { break }
            #expect(unused.left == nil, "nothing is counted any more")
        }
    }

    private static func said(_ text: String) -> VoiceEvent {
        .transcript(Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: Date(), updatedAt: Date(), providerID: "teste"))
    }

    @Test func aMicrophoneNobodyTalksToClosesInTenSeconds() async {
        let bench = Bench()
        #expect(bench.unused.left == nil, "with nothing open nothing is counted")
        bench.unused.listens(held: false)
        await bench.closes(after: .seconds(10))
    }

    @Test func anEmptyFieldWaitsTwoMinutesForWhoeverIsAtIt() async {
        let bench = Bench()
        bench.unused.field(.blank)
        bench.unused.types()
        await bench.time.isWaited(for: .seconds(120))
        // The keyboard goes to another window: 10 s from then on.
        bench.time.pass(.seconds(50))
        bench.unused.field(.left)
        await bench.closes(after: .seconds(10))
    }

    @Test func whatIsWrittenNeverCloses() async {
        let bench = Bench()
        bench.unused.field(.blank)
        bench.unused.types()
        bench.unused.field(.written)
        #expect(bench.unused.left == nil)
        bench.time.pass(.seconds(3600))
        #expect(bench.unused.left == nil)
        // Erased, the time starts again.
        bench.unused.field(.blank)
        await bench.closes(after: .seconds(120))
    }

    @Test func whoeverSpeaksIsNotCutAndANoiseGivesNoMoreTime() async {
        let bench = Bench()
        bench.unused.listens(held: false)
        bench.time.pass(.seconds(4))
        bench.unused.hears(.userSpeechStarted)
        #expect(bench.unused.left == nil, "somebody speaks")
        bench.unused.hears(.endpointReached)
        // It was no word: the time goes on from where it was.
        await bench.closes(after: .seconds(6))
    }

    @Test func aRequestIsNobodysToClose() async {
        let bench = Bench()
        bench.unused.listens(held: false)
        bench.unused.hears(.userSpeechStarted)
        bench.unused.hears(Self.said("que horas são"))
        bench.unused.hears(.endpointReached)
        #expect(bench.unused.left == nil)
        bench.unused.ends()
        #expect(bench.unused.left == nil)
    }

    @Test func theShortcutHeldWaitsForTheReleaseAndNoLonger() async {
        let bench = Bench()
        bench.unused.listens(held: true)
        #expect(bench.unused.left == nil, "held for as long as the person wants")
        // It came up with nothing said.
        bench.unused.hears(.endpointReached)
        await bench.isClosed()
    }
}
