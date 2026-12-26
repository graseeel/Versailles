import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// A model that never answers: the request goes on thinking until it is stopped.
private struct SilentModel: HTTPTransport {
    func send(_: HTTPRequest) async throws -> HTTPResponse {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
    func stream(_: HTTPRequest) -> AsyncThrowingStream<Data, Error> { AsyncThrowingStream { _ in } }
}

/// Not async: it keeps the thread it is called on, the screen's.
private func waits(_ semaphore: DispatchSemaphore) -> Bool { semaphore.wait(timeout: .now() + 3) == .success }

@Suite("the pill shown as soon as the name is heard")
struct WindowsEarlyCallTests {
    private let call = WakeActivation(source: .wakePhrase, phrase: "versailles", request: "abra a calculadora")

    @Test func aCallThePersonClosedOpensNothing() {
        var early = WindowsEarlyCall()
        let first = early.shows()
        early.closed()
        let again = early.shows()
        let refused = early.refuses(call)
        #expect(first && !again, "the words still being said do not bring it back")
        #expect(refused)
        let next = early.shows(), nextRefused = early.refuses(call)
        #expect(next && !nextRefused, "the no was for that call only")
    }

    @Test func whatIsLeftOfAClosedCallIsRefusedToo() {
        var early = WindowsEarlyCall()
        _ = early.shows()
        early.closed()
        early.ended()
        var takenBack = call
        takenBack.wasTakenBack = true
        let refused = early.refuses(takenBack)
        #expect(refused)
    }

    @Test func aStopForSomethingElseRefusesNoCall() {
        var early = WindowsEarlyCall()
        // Nothing shown, and a pill something else opened over.
        early.closed()
        _ = early.shows()
        early.taken()
        early.closed()
        let refused = early.refuses(call)
        #expect(!refused)
    }

    /// The stop of that pill, through the app: the call that comes to open is turned down.
    @Test(.timeLimit(.minutes(1))) @MainActor func stoppingItTurnsDownTheCall() async throws {
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore(), voicesFolder: folderWithNoVoices())
        assembly.applyWakeNow(WakeSettings(isEnabled: false))
        let controller = try #require(assembly.wakeOnMainForTest.controller)
        controller.callHeard("abra a calculadora")
        await assembly.interrupt()
        #expect(!controller.open(call))
        await assembly.stop()
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func theStopReachesTheRequestWithoutWaitingForTheScreen() async throws {
        let bench = try await SessionBench([.jev(), .anthropic()], over: SilentModel(),
                                           presence: { SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }) })
        let assembly = bench.assembly
        let request = Task.detached { await assembly.submitText("resuma o que está na tela") }
        var seen: [AgentState] = []
        for _ in 0..<1000 where seen.last != .thinking {
            if let state = await assembly.currentSession()?.state, seen.last != state { seen.append(state) }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(seen.last == .thinking, "\(seen)")
        let busy = try #require(assembly.currentSession())
        let stopped = DispatchSemaphore(value: 0)
        let stop = Task.detached { await assembly.interrupt() }
        Task.detached {
            while await busy.state == .thinking { try? await Task.sleep(for: .milliseconds(5)) }
            stopped.signal()
        }
        #expect(waits(stopped))
        await stop.value
        await request.value
        await assembly.stop()
    }
}
