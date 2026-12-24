import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Which one: …?" was asked, and another page is in front when the answer comes.
@Suite("An answer said with the name, on another page", .timeLimit(.minutes(1)))
struct NamedAnswerOnAnotherPageTests {
    /// Without the name, the open microphone takes these words for a talk. With it, somebody called and is waiting.
    @Test("it is a request like any other, however it was heard", arguments: [
        (RequestOrigin.wakePhrase, "o do Caio", 1), (.openMicrophone, "Versailles, o do Caio", 1), (.openMicrophone, "o do Caio", 0),
    ])
    func withTheNameSomebodyAnswers(_ origin: RequestOrigin, _ said: String, _ routed: Int) async throws {
        var screen = PostScreens.feed()
        let request = try #require(ItemRequest.read("Dá RT nesse post"))
        guard case let .several(items) = ItemButtonFinder(screen).find(request) else {
            Issue.record("nothing was asked")
            return
        }
        let question = try #require(ItemQuestion(request, said: "Dá RT nesse post", by: .person, items: items, on: screen))
        screen.windowTitle = "Mensagens"
        #expect(!question.isAbout(screen))
        let recent = RecentRequest(), time = ManualTimeSource()
        recent.ask(question, at: time.source.now())
        let harness = LoopTestHarness(
            time: time, observer: FakeObserver(snapshot: screen),
            router: FakeTurnRouter(routeHandler: { _, _ in .planner(stream: makePlannedStream([.control(.done)])) }), recentRequest: recent)
        var transcript = LoopTestFixtures.transcript(said)
        transcript.origin = origin
        if origin == .openMicrophone { transcript.conversation = .silence }
        await harness.coordinator.runTurn(transcript: transcript)
        #expect(await harness.router.routedTranscripts.count == routed)
    }
}
