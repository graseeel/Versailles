import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "OK" does what its dialog asks, and the question says what that is. Another dialog in the same place has an "OK" with the same name,
/// size and position: the yes was not for that one. The real gate and coordinator, over an invented screen.
@Suite("A yes to a dialog is for that dialog", .timeLimit(.minutes(1)))
struct DialogChangedUnderTheQuestionTests {
    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment { StepGateContextEnrichment() }
    }

    private static func dialog(_ words: String, button: String = "OK") -> StepScreen {
        StepScreen(app: StepScreen.other, title: "Mural", nodes: [
            StepScreen.group("sheet", "AXSheet", frame: Rect(x: 100, y: 100, width: 500, height: 240), [
                StepScreen.text("words", words, at: 130, 140), StepScreen.button("ok", button, at: 480, 290).with { $0.isFocused = true },
            ]),
        ])
    }

    private static func reading(of screen: StepScreen) -> ObservationUpdate {
        let snapshot = screen.snapshot
        return ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
            focusedApp: screen.app, elementOwners: Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.id, screen.app) }),
            containsScreenReadText: true))
    }

    /// Each question is answered yes with the next of `screens` in front, `wait` after it was asked. What was asked, how many steps were done and
    /// what the person was told.
    private func answering(_ action: Action, on screens: [StepScreen], wait: Duration = .zero) async -> (questions: [String], steps: Int, notices: [String]) {
        let first = screens[0]
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), voice = FakeVoiceIO(), time = ManualTimeSource()
        let front = PortableLock(initialState: Self.reading(of: first)), hasEnded = PortableLock(initialState: false)
        let observer = FakeObserver(snapshot: first.snapshot, reobserveHandler: { _, _ in front.withLock { $0 } })
        await observer.setObservation(Self.reading(of: first))
        await observer.answerFields()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(action)), .control(.done)])) },
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
                voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Enrichment(),
                mediaPlayback: SilentMac()),
            configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        var said = LoopTestFixtures.transcript("resolve isso para mim")
        said.origin = .wakePhrase
        said.soundWhileSaid = false
        let request = said
        let turn = Task {
            await coordinator.runTurn(transcript: request)
            hasEnded.withLock { $0 = true }
        }
        for (asked, now) in screens.dropFirst().enumerated() {
            #expect(await waitUntil {
                if await overlay.confirmationRequests.count > asked { return true }
                return hasEnded.withLock { $0 }
            })
            let questions = await overlay.confirmationRequests
            guard questions.count > asked else { break }
            front.withLock { $0 = Self.reading(of: now) }
            await observer.setObservation(Self.reading(of: now))
            time.advance(by: wait)
            await coordinator.resolveConfirmation(id: questions[asked].id, approved: true)
            // It does the step, asks about what is there now, or gives up.
            #expect(await waitUntil {
                if await !executor.executedSteps.isEmpty { return true }
                if await overlay.confirmationRequests.count > asked + 1 { return true }
                return hasEnded.withLock { $0 }
            })
        }
        let done = await executor.executedSteps.count, questions = await overlay.confirmationRequests.map(\.onScreen)
        await coordinator.stop()
        await turn.value
        return (questions, done, await voice.spokenTexts)
    }

    private static let agreeing = [Action.on("ok"), .pressing("return")]

    @Test("another dialog under the same button is not what the yes was for", arguments: [
        ("A renovação custa R$ 9,90. Pagar agora?", "A renovação custa R$ 990,00. Pagar agora?"),
        ("A renovação custa R$ 9,90. Pagar agora?", "Excluir a conta para sempre? Isto não pode ser desfeito."),
        ("Excluir 1 item para sempre?", "Excluir 214 itens para sempre?"),
    ])
    func anotherDialog(asked: String, now: String) async {
        for action in Self.agreeing {
            let first = await answering(action, on: [asked, now].map { Self.dialog($0) })
            #expect(first.steps == 0 && first.questions.count == 2, "\(action): \(first)")
            // The second question is about what is there now, and its yes is for that.
            #expect(first.questions.last?.contains(String(now.prefix(12))) == true && first.questions.first != first.questions.last)
            let both = await answering(action, on: [asked, now, now].map { Self.dialog($0) })
            #expect(both.steps == 1 && both.questions.count == 2, "\(action): \(both)")
        }
    }

    @Test("it asks once more, and then stops and says so")
    func changesAgain() async {
        let prices = ["R$ 9,90", "R$ 990,00", "R$ 1.990,00"].map { Self.dialog("A renovação custa \($0). Pagar agora?") }
        for action in Self.agreeing {
            let told = await answering(action, on: prices)
            #expect(told.steps == 0 && told.questions.count == 2 && told.notices.contains(SpokenMessages.targetChanged()), "\(action): \(told)")
        }
    }

    @Test("a countdown and a clock in the dialog go on while the person answers", arguments: [
        ("A oferta acaba em 30 segundos. Pagar agora?", "A oferta acaba em 16 segundos. Pagar agora?"),
        ("Restam 0:19 para pagar. Pagar agora?", "Restam 0:06 para pagar. Pagar agora?"), ("São 14:32. Pagar agora?", "São 14:33. Pagar agora?"),
        ("Pagar agora? (19s)", "Pagar agora? (6s)"),
    ])
    func aClockIsNoOtherQuestion(asked: String, now: String) async {
        for action in Self.agreeing {
            let told = await answering(action, on: [asked, now].map { Self.dialog($0) }, wait: .seconds(12))
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
        }
    }

    @Test("what the words of two readings may differ by")
    func asksTheSame() {
        func same(_ one: String, _ other: String, after seconds: Int = 10) -> Bool { DialogText.asksTheSame(one, other, after: .seconds(seconds)) }
        #expect(same("Expira em 2 segundos.", "Expira em 1 segundo.") && same("Expira em 2 minutos", "Expira em 1 minuto", after: 60) && same("14h32", "14h33"))
        for (one, other) in [
            ("Cancelar a consulta das 14:00?", "Cancelar a consulta das 16:00?"), ("Reservar por 30 minutos?", "Reservar por 60 minutos?"),
            ("Excluir 1 item?", "Excluir 2 itens?"), ("Pagar R$ 12?", "Pagar R$ 13?"), ("Enviar para Ana?", "Enviar para Bia?"), ("Acaba em 5 segundos.", "Acaba em 50 segundos."),
            ("Pagar 12 agora?", "Pagar 13 agora?"),
        ] { #expect(!same(one, other), "\(other)") }
    }

    @Test("the dialog the question was about goes with one yes")
    func theSameDialog() async {
        let asked = Self.dialog("A renovação custa R$ 9,90. Pagar agora?")
        for action in Self.agreeing {
            let told = await answering(action, on: [asked, asked])
            #expect(told.steps == 1 && told.questions.count == 1, "\(action): \(told)")
        }
    }
}
