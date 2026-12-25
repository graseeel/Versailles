import Testing
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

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
        let assembly = WindowsSessionAssembly(secrets: InMemorySecretStore())
        assembly.applyWakeNow(WakeSettings(isEnabled: false))
        let controller = try #require(assembly.wakeOnMainForTest.controller)
        controller.callHeard("abra a calculadora")
        await assembly.interrupt()
        #expect(!controller.open(call))
        await assembly.stop()
    }
}
