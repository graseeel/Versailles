import Foundation
import Testing
@testable import VersaillesMac

/// What the application holds while the model tells whom some words are for.
@Suite("The place of the words in doubt", .timeLimit(.minutes(5))) @MainActor
struct WordsInDoubtTests {
    @MainActor private final class Bench {
        var now = ContinuousClock.now
        /// What happened, in order.
        var log: [String] = []
        private(set) lazy var words = WordsInDoubt(gate: InvocationGate(now: { [unowned self] in now }), ended: { [unowned self] in log.append("ended") })

        func judge(_ ticket: WordsInDoubt.Ticket, _ name: String, stopping: @escaping () async -> Void = {}) -> Bool {
            words.judge(ticket, taken: { self.log.append("\(name) taken") }, stop: {
                await stopping()
                self.log.append("\(name) stopped")
            })
        }
    }

    private let bench = Bench()

    @Test("one at a time, and the next once they are over")
    func oneAtATime() async throws {
        let words = bench.words, first = try #require(words.begin())
        #expect(words.areJudged && words.begin() == nil)
        #expect(bench.judge(first, "first"))
        words.end(first)
        #expect(!words.areJudged)
        await words.gone()
        #expect(bench.log == ["ended", "first stopped"])
        // Its panel closes after that, and says so again.
        words.end(first)
        let second = try #require(words.begin())
        words.end(first)
        #expect(words.areJudged)
        words.end(second)
        await words.gone()
        #expect(bench.log == ["ended", "first stopped", "ended"])
    }

    @Test("left while the session is being made, that session ends and asks nobody")
    func leftBeforeTheModel() async throws {
        let ticket = try #require(bench.words.begin())
        bench.words.leave()
        #expect(!bench.judge(ticket, "first"))
        await bench.words.gone()
        #expect(bench.log == ["ended", "first stopped"])
        #expect(await !bench.words.take(ticket, ifNobodyCalls: { true }))
    }

    @Test("taken, they are nobody's to leave")
    func taken() async throws {
        let ticket = try #require(bench.words.begin())
        #expect(bench.judge(ticket, "first"))
        #expect(await bench.words.take(ticket, ifNobodyCalls: { true }))
        #expect(!bench.words.areJudged)
        bench.words.leave()
        bench.words.end(ticket)
        await bench.words.gone()
        #expect(bench.log == ["first taken"])
        #expect(await !bench.words.take(ticket, ifNobodyCalls: { true }), "once")
    }

    @Test("whoever calls at that moment goes first", arguments: [true, false])
    func atTheLastMoment(_ opens: Bool) async throws {
        let words = bench.words, ticket = try #require(words.begin())
        #expect(bench.judge(ticket, "first"))
        #expect(await !words.take(ticket, ifNobodyCalls: {
            // The call opened while this was being told, or is still being said.
            if opens { words.leave() }
            return opens
        }))
        if !opens { words.end(ticket) }
        await words.gone()
        #expect(bench.log == ["ended", "first stopped"])
    }

    @Test("left at that moment, the ones that came in their place are not taken for them")
    func othersInTheirPlace() async throws {
        let words = bench.words, first = try #require(words.begin())
        #expect(bench.judge(first, "first"))
        let taken = await words.take(first, ifNobodyCalls: {
            words.leave()
            if let second = words.begin() { _ = bench.judge(second, "second") }
            return true
        })
        #expect(!taken && words.areJudged)
        await words.gone()
        #expect(bench.log == ["ended", "first stopped"])
    }

    @Test("a model that never answers leaves the place to others after a while")
    func neverStuck() async throws {
        let words = bench.words, first = try #require(words.begin())
        #expect(bench.judge(first, "first"))
        bench.now += .seconds(10)
        #expect(!words.areJudged)
        #expect(await !words.take(first, ifNobodyCalls: { true }), "that late, nobody expects anything to come of them")
        let second = try #require(words.begin())
        #expect(bench.judge(second, "second"))
        #expect(await !words.take(first, ifNobodyCalls: { true }))
        #expect(await words.take(second, ifNobodyCalls: { true }))
        await words.gone()
        #expect(Set(bench.log) == ["first stopped", "second taken"])
    }

    /// Both would look at the same screen, and the end of one would be the end of the other's look.
    @Test("whoever opens waits until nothing of them runs")
    func nothingOfThemRuns() async throws {
        let words = bench.words, first = try #require(words.begin())
        let (ending, end) = AsyncStream<Void>.makeStream()
        #expect(bench.judge(first, "first", stopping: { for await _ in ending { return } }))
        words.leave()
        let opening = Task {
            await words.gone()
            bench.log.append("opens")
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(bench.log == ["ended"])
        end.yield()
        await opening.value
        #expect(bench.log == ["ended", "first stopped", "opens"])
    }
}
