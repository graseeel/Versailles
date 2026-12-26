import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

@Suite @MainActor
struct DobraConfirmationTests {
    /// `expiresAt` runs on the real clock, and a stalled machine can take longer than a few seconds to present.
    private static let neverDuringATest: Double = 86_400

    private func request(after seconds: Double = 10) -> ConfirmationRequest {
        ConfirmationRequest(id: UUID(), summary: "Simular envio?", risk: .medium,
                            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .user),
                            expiresAt: Date().addingTimeInterval(seconds))
    }

    @Test func acceptsOnlyOnce() async {
        let gate = ConfirmationGate()
        let approved = await gate.ask(request(after: Self.neverDuringATest)) { token in
            gate.answer(true, token: token)
            gate.answer(false, token: token)
        }
        #expect(approved)
        #expect(gate.token == nil)
    }

    @Test func rejectsExpiredEmptyAndBlockedRequestsWithoutPresenting() async {
        let gate = ConfirmationGate()
        var blocked = request()
        blocked.risk = .blocked
        var empty = request()
        empty.summary = "  "
        for invalid in [request(after: -1), blocked, empty] {
            let accepted = await gate.ask(invalid) { _ in Issue.record("Unexpected presentation") }
            #expect(!accepted)
        }
    }

    @Test func expiresWithoutAnAnswer() async {
        let gate = ConfirmationGate()
        let accepted = await gate.ask(request(after: 0.05)) { _ in }
        #expect(!accepted)
        #expect(gate.token == nil)
    }

    @Test func cancellationAndDismissalBothDeny() async {
        for cancelTask in [true, false] {
            let gate = ConfirmationGate()
            let (ready, signal) = AsyncStream<Void>.makeStream()
            let prompt = request(after: Self.neverDuringATest)
            let task = Task {
                let approved = await gate.ask(prompt) { _ in signal.yield(()) }
                signal.finish()  // a request that was never presented fails the test instead of hanging it
                return approved
            }
            for await _ in ready { break }
            if cancelTask { task.cancel() } else { gate.cancel() }
            #expect(await task.value == false)
            #expect(gate.token == nil)
        }
    }

    @Test func staleAnswerDoesNotApproveAReusedRequest() async throws {
        let gate = ConfirmationGate()
        let prompt = request(after: Self.neverDuringATest)
        let (ready, signal) = AsyncStream<UUID>.makeStream()
        let first = Task {
            let approved = await gate.ask(prompt) { signal.yield($0) }
            signal.finish()  // a request that was never presented fails the test instead of hanging it
            return approved
        }
        var tokens = ready.makeAsyncIterator()
        let stale = try #require(await tokens.next())
        let second = await gate.ask(prompt) { token in
            gate.answer(true, token: stale)
            gate.answer(false, token: token)
        }
        #expect(await first.value == false)
        #expect(!second)
    }
}
