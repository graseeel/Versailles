import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore

/// A clock the test moves by hand: `sleep` returns only when the test has advanced past the deadline.
private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var offset: Duration = .zero
    private var waiters: [(deadline: ContinuousClock.Instant, continuation: CheckedContinuation<Void, Error>)] = []

    var now: ContinuousClock.Instant { lock.withLock { origin.advanced(by: offset) } }
    var sleeping: Int { lock.withLock { waiters.count } }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if origin.advanced(by: offset) >= deadline {
                    lock.unlock()
                    continuation.resume()
                } else {
                    waiters.append((deadline, continuation))
                    lock.unlock()
                }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
                let all = waiters.map(\.continuation)
                waiters.removeAll()
                return all
            }
            for continuation in cancelled { continuation.resume(throwing: CancellationError()) }
        }
    }

    func advance(by duration: Duration) {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            offset += duration
            let current = origin.advanced(by: offset)
            let ready = waiters.filter { $0.deadline <= current }.map(\.continuation)
            waiters.removeAll { $0.deadline <= current }
            return ready
        }
        for continuation in due { continuation.resume() }
    }
}

private final class PingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(host: String, at: Duration)] = []
    func add(_ host: String, _ at: Duration) { lock.withLock { items.append((host, at)) } }
    var hosts: [String] { lock.withLock { items.map(\.host) } }
    var times: [Duration] { lock.withLock { items.map(\.at) } }
}

@Suite("Connection keep-alive", .timeLimit(.minutes(5)))
struct ConnectionKeepAliveTests {
    private func make(_ clock: VirtualClock, _ log: PingLog, policy: KeepAlivePolicy = .standard) -> ConnectionKeepAlive {
        let start = clock.now
        return ConnectionKeepAlive(policy: policy, now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                                   ping: { endpoint in log.add(endpoint.host, start.duration(to: clock.now)) })
    }

    /// Lets the loop run until it sleeps again (or ends). The real time is only a ceiling: a count of yields ran out on a
    /// busy machine before the loop had its turn.
    private func settle(_ keepAlive: ConnectionKeepAlive, _ clock: VirtualClock) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while ContinuousClock.now < deadline {
            if clock.sleeping > 0 { return }
            let running = await keepAlive.isRunning
            if !running { return }
            await Task.yield()
        }
    }

    @Test func nothingRunsBeforeAnyUse() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        #expect(await keepAlive.isRunning == false)
        clock.advance(by: .seconds(600))
        #expect(log.hosts.isEmpty)
    }

    @Test func oneUseRenewsOnceThenEverythingStops() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        await keepAlive.noteUse(host: "api.typesafe.ai", port: 443)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(89))
        await settle(keepAlive, clock)
        #expect(log.hosts.isEmpty)
        clock.advance(by: .seconds(1))
        await settle(keepAlive, clock)
        #expect(log.hosts == ["api.typesafe.ai"])
        #expect(log.times == [.seconds(90)])
        // The next one would come at 180 s, past the 120 s linger: the loop ends, idle means no task at all.
        #expect(await keepAlive.isRunning == false)
        clock.advance(by: .seconds(3_600))
        #expect(log.hosts.count == 1)
        #expect(await keepAlive.pings == 1)
    }

    @Test func useDuringTheLingerPushesItForward() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        await keepAlive.noteUse(host: "api.quebragalho.dev", port: 443)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(60))
        await keepAlive.noteUse(host: "api.quebragalho.dev", port: 443)   // a planner round
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(60))                                  // t=120: 60 s quiet, nothing due
        await settle(keepAlive, clock)
        #expect(log.hosts.isEmpty)
        clock.advance(by: .seconds(30))                                  // t=150: 90 s after the last use
        await settle(keepAlive, clock)
        #expect(log.times == [.seconds(150)])
        #expect(await keepAlive.isRunning == false)
    }

    @Test func eachHostIsKeptOnItsOwnSchedule() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        await keepAlive.noteUse(host: "api.typesafe.ai", port: 443)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(30))
        await keepAlive.noteUse(host: "api.quebragalho.dev", port: 443)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(60))   // t=90
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(30))   // t=120
        await settle(keepAlive, clock)
        #expect(log.hosts == ["api.typesafe.ai", "api.quebragalho.dev"])
        #expect(log.times == [.seconds(90), .seconds(120)])
        #expect(await keepAlive.isRunning == false)
    }

    @Test func aUseAfterItStoppedStartsAgain() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        await keepAlive.noteUse(host: "api.typesafe.ai", port: 443)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(90))
        await settle(keepAlive, clock)
        #expect(await keepAlive.isRunning == false)
        clock.advance(by: .seconds(600))
        await keepAlive.noteUse(host: "api.typesafe.ai", port: 443)
        #expect(await keepAlive.isRunning == true)
        await settle(keepAlive, clock)
        clock.advance(by: .seconds(90))
        await settle(keepAlive, clock)
        #expect(log.hosts.count == 2)
    }

    @Test func stopCancelsAtOnce() async {
        let clock = VirtualClock()
        let log = PingLog()
        let keepAlive = make(clock, log)
        await keepAlive.noteUse(host: "api.typesafe.ai", port: 443)
        await settle(keepAlive, clock)
        await keepAlive.stop()
        clock.advance(by: .seconds(600))
        #expect(log.hosts.isEmpty)
        #expect(await keepAlive.isRunning == false)
    }

    @Test func theStandardPolicyRenewsBeforeTheMeasuredIdleClose() {
        // Measured 20/12/2026: reused after 115 s idle, closed by 120 s, on all four hosts.
        #expect(KeepAlivePolicy.standard.interval < .seconds(115))
        #expect(KeepAlivePolicy.standard.linger == .seconds(120))
    }

    @Test func theTransportCanRunWithoutKeepAlive() {
        #expect(URLSessionTransport(keepAlive: nil).keepAlive == nil)
        #expect(URLSessionTransport().keepAlive?.policy == .standard)
    }
}

/// The decision providers' warm-up only opens the connection; it never asks a (paid) question.
@Suite("Decision warm-up without a call", .timeLimit(.minutes(2)))
struct DecisionWarmUpTests {
    private final class Recorder: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private(set) var warmed: [String] = []
        private(set) var sent = 0
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            lock.withLock { sent += 1 }
            throw VersaillesError.network("not expected")
        }
        func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
            lock.withLock { sent += 1 }
            return AsyncThrowingStream { $0.finish() }
        }
        func warmUp(host: String, port: Int) async { lock.withLock { warmed.append("\(host):\(port)") } }
    }

    @Test func jevWarmUpIsAKeylessConnectionOnly() async {
        let transport = Recorder()
        let jev = JevDecisionProvider(configuration: .init(apiKey: Secret("ts-testkey-123456789")), transport: transport)
        await jev.warmUp()
        #expect(transport.warmed == ["api.typesafe.ai:443"])
        #expect(transport.sent == 0)
    }

    @Test func geminiDecisionWarmUpIsAKeylessConnectionOnly() async {
        let transport = Recorder()
        let gemini = GeminiDecisionProvider(transport: transport)
        await gemini.warmUp()
        #expect(transport.warmed.count == 1)
        #expect(transport.sent == 0)
    }

    @Test func theSameDecisionRequestIsTheSameBytes() throws {
        let questions: [String: DecisionQuestion] = [
            "target": DecisionQuestion(instructions: "Which element?", kind: .choice(options: [
                ChoiceOption(key: "e1", label: "Voltar"), ChoiceOption(key: "e2", label: "Avançar"),
                ChoiceOption(key: "e3", label: "Nova aba"),
            ], allowNone: true)),
            "addressed": DecisionQuestion(instructions: "Is it for the agent?", kind: .noul),
        ]
        let request = DecisionRequest(evidence: [NamedEvidence(key: "state", value: .text("pedido"))], questions: questions)
        let configuration = JevDecisionProvider.Configuration(apiKey: Secret("ts-testkey-123456789"))
        let first = try JevDecisionProvider.makeHTTPRequest(for: request, model: "jev-1.16.0", configuration: configuration)
        for _ in 0..<5 {
            let again = try JevDecisionProvider.makeHTTPRequest(for: request, model: "jev-1.16.0", configuration: configuration)
            #expect(again.body == first.body)
        }
        // The fixed questions come before the request-dependent state in the body.
        let firstBody = try #require(first.body)
        let text = String(decoding: firstBody, as: UTF8.self)
        let questionsAt = try #require(text.range(of: "\"questions\""))
        let stateAt = try #require(text.range(of: "\"state\""))
        #expect(questionsAt.lowerBound < stateAt.lowerBound)
    }
}
