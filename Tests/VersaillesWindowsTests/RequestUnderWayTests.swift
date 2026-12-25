import Foundation
import Testing
import VersaillesCore
import VersaillesTestSupport
@testable import VersaillesWindows

@Suite("Where a request starts and ends, for who waits for the next one", .timeLimit(.minutes(1)))
struct RequestUnderWayTests {
    /// What the listening for the name is told, and the session as the test wants it.
    private final class Bench: Sendable {
        let told = Locked<[String]>([])
        let state = Locked(AgentState.idle)
        let isConversing = Locked(false)
        func request(reading: Duration = .seconds(600)) -> RequestUnderWay {
            RequestUnderWay(.init(started: { [told] opens in told.update { $0.append(opens ? "spoken" : "typed") } },
                                  ended: { [told] goesOn, stopped in told.update { $0.append(!goesOn ? "over" : stopped ? "goes on, stopped" : "goes on") } },
                                  isConversing: { [isConversing] in isConversing.value }, isAtRest: { [state] in state.value == .idle }),
                            reading: reading)
        }
        func passes(_ states: AgentState..., to request: RequestUnderWay) async {
            for state in states {
                self.state.value = state
                await request.handle(.stateChanged(state))
            }
        }
        func ends() async throws { while told.value.count < 2 { try await Task.sleep(for: .milliseconds(1)) } }
    }

    private let bench = Bench()

    @Test func aRequestEndsWithTheSessionAtRest() async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, .acting, to: request)
        #expect(bench.told.value == ["spoken"], "the other microphone stays closed until the end")
        await bench.passes(.idle, to: request)
        try await bench.ends()
        #expect(bench.told.value == ["spoken", "goes on"])
        #expect(await !request.isRunning)
    }

    @Test("a tap, or a microphone nobody spoke to, ends too, and nothing goes on")
    func nothingSaid() async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .idle, to: request)
        try await bench.ends()
        #expect(bench.told.value == ["spoken", "over"])
    }

    @Test("a question nobody answered in the microphone that opened for it is not followed by another one")
    func unanswered() async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, .listening, .idle, to: request)
        try await bench.ends()
        #expect(bench.told.value == ["spoken", "over"])
    }

    @Test("a request the person stopped says so, with nothing to read before it", arguments: [InterruptSource.voice, .escapeKey, .shortcut, .ui])
    func stopped(by source: InterruptSource) async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: false)
        await bench.passes(.thinking, to: request)
        await request.handle(.interrupted(source))
        await bench.passes(.interrupted, .idle, to: request)
        try await bench.ends()
        #expect(bench.told.value == ["typed", "goes on, stopped"])
    }

    @Test("with the person gone from the computer, or out of a conversation they ended, nothing goes on", arguments: [true, false])
    func leftBehind(isConversation: Bool) async throws {
        let request = bench.request(reading: .zero)
        bench.isConversing.value = isConversation
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, to: request)
        bench.isConversing.value = false
        await bench.passes(.acting, to: request)
        await request.handle(.interrupted(isConversation ? .escapeKey : .safety))
        await bench.passes(.interrupted, .idle, to: request)
        try await bench.ends()
        #expect(bench.told.value == ["spoken", "over"])
    }

    @Test("what the session did nothing about ends when it comes back, and one it still runs does not", arguments: [true, false])
    func cameBack(nothingDone: Bool) async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: false)
        if !nothingDone { bench.state.value = .thinking }
        await request.cameBack(goesOn: true)
        if nothingDone { try await bench.ends() }
        #expect(await request.isRunning == !nothingDone)
        #expect(bench.told.value == (nothingDone ? ["typed", "goes on"] : ["typed"]))
    }

    @Test("asked for while another one runs, it ends with that one")
    func overAnother() async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: false)
        await bench.passes(.thinking, to: request)
        await request.begins(opensMicrophone: true)
        await request.cameBack(goesOn: false)
        #expect(await request.isRunning)
        await bench.passes(.idle, to: request)
        while bench.told.value.count < 3 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(bench.told.value == ["typed", "spoken", "goes on"])
    }

    @Test("an error stays to be read, and a new request comes before the end of the last one")
    func theNextOneComesFirst() async throws {
        let request = bench.request()
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, .error, .idle, to: request)
        #expect(await request.isRunning, "not over it")
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, .idle, to: request)
        while bench.told.value.count < 3 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(bench.told.value == ["spoken", "spoken", "goes on"])
    }

    @Test("a conversation asked for by hand is one request until it closes")
    func conversation() async throws {
        let request = bench.request()
        bench.isConversing.value = true
        await request.begins(opensMicrophone: true)
        await bench.passes(.listening, .thinking, .idle, .listening, .thinking, .idle, to: request)
        #expect(await request.isRunning)
        bench.isConversing.value = false
        await request.conversationEnded()
        try await bench.ends()
        #expect(bench.told.value == ["spoken", "over"])
    }

    @Test("what starts without saying so closes the other microphone too, and late news of what is over does not")
    func startedByItself() async throws {
        let request = bench.request()
        await request.handle(.stateChanged(.thinking))
        #expect(bench.told.value.isEmpty, "the session is at rest already")
        await bench.passes(.thinking, to: request)
        #expect(bench.told.value == ["typed"])
        await request.leave()
        #expect(bench.told.value == ["typed", "over"])
    }
}
