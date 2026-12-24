import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The choice in Ajustes and the address of a link, from the words to the gate, with the real gate and the real loop.
@Suite("Posting by voice, from the words to the click", .timeLimit(.minutes(1)))
struct WithoutTheShortcutTurnTests {
    private struct Silent: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Page: StepGateContextEnrichmentProvider {
        let address: String?
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            var facts = StepGateContextEnrichment(url: URL(string: "https://site.example/home"), isWebPage: true)
            facts.linkAddress = address.flatMap(URL.init(string:))
            return facts
        }
    }

    /// Whether the last of `said` clicked on "Postar" with no question. Before it, the model asks what is missing.
    private func clicks(_ said: [Transcript], asks: Bool, role: ElementRole = .button, address: String? = nil) async -> Bool {
        let control = ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: role == .link ? "AXLink" : "AXButton", label: "Postar",
                                    frame: Rect(x: 10, y: 10, width: 90, height: 30), actions: ["AXPress"], app: LoopTestFixtures.buttonE1.app)
        return await runs(said, [.click(target: .element(control.id), button: .left, count: 1)], on: control, asks: asks, address: address)
    }

    /// Whether the key that deletes was pressed with no question, in the text the person is in. The model clicks there first: the
    /// key only goes to what the request has already touched (`DeletingKeyGuard`).
    private func deletes(_ said: Transcript) async throws -> Bool {
        let field = ScreenElement(id: ElementID(rawValue: "e1"), role: .textArea, rawRole: "AXTextArea", label: "Texto do post", value: "bom dia ❤️",
                                  frame: Rect(x: 10, y: 10, width: 400, height: 60), isFocused: true, app: LoopTestFixtures.buttonE1.app)
        let here = Action.click(target: .element(field.id), button: .left, count: 1)
        return await runs([said], [here, .press(try KeyCombo(key: "delete"))], on: field, asks: true, address: nil)
    }

    private func runs(_ said: [Transcript], _ actions: [Action], on element: ScreenElement, asks: Bool, address: String?) async -> Bool {
        let screen = LoopTestFixtures.snapshot(elements: [element], focused: element.isFocused ? element.id : nil)
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let steps = actions.map { PlannedStep.action(LoopTestFixtures.step($0, origin: .planner)) }
        let questions = said.count - 1
        let router = FakeTurnRouter(
            routeHandler: { transcript, _ in
                .planner(stream: makePlannedStream(transcript.text == said[questions].text ? steps + [.control(.done)] : [.control(.ask("Onde?"))]))
            }, continueHandler: { _, _ in makePlannedStream(steps + [.control(.done)]) })
        // As in a real session: what the model answers was made with the text of the screen in it.
        let observer = FakeObserver(snapshot: screen)
        await observer.setObservation(ObservationUpdate(snapshot: screen, generation: 1, metadata: ObservationMetadata(containsScreenReadText: true)))
        let store = InMemoryConfirmationPreferencesStore(ConfirmationPreferences(asksBefore: ConfirmationPreferences.default.asksBefore, asksWithoutShortcut: asks))
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: SafetyStepGate(preferencesStore: store), executor: executor,
            observer: observer, voice: FakeVoiceIO(), overlay: overlay,
            journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Page(address: address), mediaPlayback: Silent()),
            configuration: SessionCoordinatorConfiguration(reopenListeningOnAsk: false))
        for words in said.dropLast() { await coordinator.runTurn(transcript: words) }
        let turn = Task { await coordinator.runTurn(transcript: said[questions]) }
        #expect(await waitUntil {
            let ran = await executor.executedSteps.count == actions.count
            let asked = await !overlay.confirmationRequests.isEmpty
            return ran || asked
        })
        let ran = await executor.executedSteps.count == actions.count
        await coordinator.stop()
        await turn.value
        return ran
    }

    private func said(_ text: String, _ origin: RequestOrigin, sound: Bool? = false, measured: MeasuredVoice? = nil) -> Transcript {
        var words = LoopTestFixtures.transcript(text)
        (words.origin, words.soundWhileSaid, words.measured, words.isJudgedRequest) = (origin, sound, measured, true)
        return words
    }

    @Test(arguments: [
        (RequestOrigin.openMicrophone, false as Bool?, nil as MeasuredVoice?, true), (.openMicrophone, true, .room, true), (.wakePhrase, false, nil, true),
        (.wakePhrase, true, .room, true), (.openMicrophone, nil, nil, false), (.openMicrophone, true, nil, false), (.openMicrophone, true, .partly, false),
        (.wakePhrase, true, nil, false),
    ])
    func postingWithTheQuestionOff(origin: RequestOrigin, sound: Bool?, measured: MeasuredVoice?, posts: Bool) async {
        #expect(await clicks([said("Clique em postar.", origin, sound: sound, measured: measured)], asks: false) == posts)
        #expect(await !clicks([said("Clique em postar.", origin, sound: sound, measured: measured)], asks: true), "on, it asks as before")
    }

    @Test("one voice asks and another answers: the less trusted of them counts")
    func twoVoices() async {
        let answer = "clica em postar"
        #expect(await clicks([said("posta o texto", .openMicrophone), said(answer, .shortcut)], asks: false))
        #expect(await !clicks([said("posta o texto", .openMicrophone), said(answer, .shortcut)], asks: true))
        #expect(await !clicks([said("posta o texto", .openMicrophone, sound: true), said(answer, .shortcut)], asks: false))
        #expect(await !clicks([said("posta o texto", .openMicrophone, sound: nil), said(answer, .shortcut)], asks: false))
        #expect(await !clicks([said("posta o texto", .shortcut), said(answer, .openMicrophone, sound: true)], asks: false))
    }

    @Test("taking a heart out of the text being written asks nothing, when somebody near asked for it")
    func editing() async throws {
        for origin in [RequestOrigin.shortcut, .openMicrophone, .wakePhrase] { #expect(try await deletes(said("Apague o coração.", origin)), "\(origin)") }
        #expect(try await deletes(said("Apague o coração.", .openMicrophone, sound: true, measured: .room)))
        #expect(try await !deletes(said("Apague o coração.", .openMicrophone, sound: true)))
        #expect(try await !deletes(said("Apague o coração.", .openMicrophone, sound: nil)))
        #expect(try await !deletes(said("Leia o meu texto.", .openMicrophone)), "nobody asked to delete")
    }

    @Test("a link that goes to the page where one writes asks nothing; a button does")
    func theLink() async {
        let words = [said("Clique em postar.", .openMicrophone)]
        #expect(await clicks(words, asks: true, role: .link, address: "https://site.example/compose"))
        #expect(await !clicks(words, asks: true, role: .link, address: "https://site.example/home#"))
        #expect(await !clicks(words, asks: true, role: .link, address: nil))
        #expect(await !clicks(words, asks: true, role: .button, address: "https://site.example/compose"))
    }
}
