import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A new tab, or closing the one in front, in a browser: decided by the words and by the application in front.
@Suite("Browser keys before reading the screen", .timeLimit(.minutes(1)))
struct BrowserKeysBeforeReadingTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 50)

    private static func glance(_ app: AppRef = browser, focus: Bool = true) -> ObservationUpdate {
        var elements = [ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", app: app)]
        if focus {
            elements.append(ScreenElement(id: ElementID(rawValue: "ready-focus"), role: .other, rawRole: "AXWebArea",
                                          isFocused: true, app: app))
        }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: app, windowTitle: "Tudo", elements: elements, capturedAt: Date()),
            metadata: ObservationMetadata(focusedApp: app))
    }

    /// The whole screen: the same application, with everything only the tree tells.
    private static func whole(_ app: AppRef) -> ObservationUpdate {
        var seen = glance(app)
        seen.snapshot.elements += [
            ScreenElement(id: ElementID(rawValue: "s"), role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField", app: app),
            ScreenElement(id: ElementID(rawValue: "d"), role: .window, rawRole: "AXSheet", subrole: "AXDialog", label: "Alterações não salvas", app: app),
            ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Permitir", app: app),
        ]
        seen.metadata?.containsScreenReadText = true
        return seen
    }

    private static func harness(_ observer: FakeObserver) -> LoopTestHarness {
        let engine = TurnRouterEngine()
        let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) },
                                   need: { engine.screenNeed($0, context: $1) }),
            gate: FakeStepGate { await gate.evaluate(step: $0, context: $1) }, executor: FakeStepExecutor())
    }

    @Test(arguments: [("abre uma nova aba", "t"), ("nova aba", "t"), ("fecha essa aba", "w"), ("fecha a aba", "w"), ("close this tab", "w")])
    func theKeyGoesOutWithNoReading(text: String, key: String) async throws {
        let observer = FakeObserver()
        await observer.setObservation(Self.whole(Self.browser))
        await observer.answerGlance(Self.glance())
        let harness = Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
        #expect(await harness.executor.executedSteps.map(\.action) == [.press(try KeyCombo(key: key, modifiers: [.command]))])
        #expect(await observer.currentCount == 0)
        #expect(await SignalWait.poll { await observer.reobserveActions.count == 1 }, "one reading, behind the step")
        await harness.coordinator.stop()
    }

    /// Another application (a document may be open), Apple's own (a permission sheet shows only in the tree), a password
    /// manager, a focus that did not answer, and no glance at all (a password field or a system dialog).
    @Test(arguments: ["test.editor", "com.apple.Safari", "com.apple.Terminal", "com.apple.installer", "com.1password.1password",
                      "no bundle", "no focus", "no glance"])
    func anyDoubtReadsTheScreenFirst(front: String) async {
        for text in ["abre uma nova aba", "fecha essa aba"] {
            let app = front.hasPrefix("no ") ? AppRef(bundleID: front == "no bundle" ? nil : Self.browser.bundleID, name: "Front", pid: 50)
                : AppRef(bundleID: front, name: "Front", pid: 50)
            let observer = FakeObserver()
            await observer.setObservation(Self.whole(app))
            if front != "no glance" { await observer.answerGlance(Self.glance(app, focus: front != "no focus")) }
            let harness = Self.harness(observer)
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text))
            #expect(await observer.currentCount >= 1, "\(text)")
            await harness.coordinator.stop()
        }
    }

    /// What these answer with is in the tree, or the gate judges them by it.
    @Test(arguments: ["fecha a janela", "fecha a aba do exemplo", "abre 3 abas", "penúltima aba", "aba 12", "aba do exemplo",
                      "aperta control tab", "aperta end", "clica em Enviar", "vai pro fim da página e clica em Enviar",
                      "abre uma nova aba e pesquisa gatos", "aperta command t", "aperta command w",
                      "aperta command t na aba"])
    func whatDependsOnTheTreeStillReadsIt(_ text: String) async {
        let need = TurnRouterEngine().screenNeed(LoopTestFixtures.transcript(text), context: RoutingContext(sessionOpen: true))
        #expect(need == .wholeScreen || need == .tree)
    }

    /// The real gate says the same of these two keys on the glance and on any screen of a browser.
    @Test func theTreeChangesNoVerdict() async throws {
        let flows: [SensitiveFlow] = [
            .checkout, .banking, .messaging, .deletion, .installation, .sharing, .upload, .browserPermission, .accountAccess,
            .authentication, .sensitiveForm, .securitySettings, .dataLoss, .documentEditing, .notice, .plainReturn,
        ]
        for bundle in ["com.example.browser", "com.google.Chrome", "org.mozilla.firefox"] {
            let app = AppRef(bundleID: bundle, name: "Navegador", pid: 50)
            for (key, text) in [("t", "abre uma nova aba"), ("w", "fecha essa aba")] {
                let action = Action.press(try KeyCombo(key: key, modifiers: [.command]))
                #expect(!SuspiciousPagePolicy.actsOnPage(action))
                func verdict(_ seen: ObservationUpdate, _ flows: Set<SensitiveFlow>, web: Bool) async -> StepGateDecision {
                    var context = StepGateContext(snapshot: seen.snapshot, focusedApp: app)
                    context.resolvedElement = seen.snapshot.elements.first(where: \.isFocused)
                    context.containsScreenReadText = seen.metadata?.containsScreenReadText ?? false
                    context.sensitiveFlows = flows
                    context.isWebPage = web
                    context.userRequestText = text
                    return await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
                        .evaluate(step: LoopTestFixtures.step(action, origin: .fastPath), context: context)
                }
                #expect(await verdict(Self.glance(app), [], web: true) == .allow)
                for flow in flows.map({ Set([$0]) }) + [[], Set(flows)] {
                    for web in [true, false] {
                        #expect(await verdict(Self.whole(app), flow, web: web) == .allow, "\(bundle) \(key) \(flow.map(\.rawValue)) web=\(web)")
                    }
                }
            }
        }
    }

    /// Said out loud: the reading made while the person spoke is still going when the key goes out.
    @Test func aShortRequestDoesNotWaitForTheReadingOfTheSpeech() async throws {
        let observer = FakeObserver()
        await observer.answerGlance(Self.glance())
        let reading = LoopLatch()
        await observer.holdSpeechReading(on: reading)
        let harness = Self.harness(observer)
        await harness.coordinator.beginPanelSpeech(handsOverPartials: true)
        #expect(await SignalWait.poll { await observer.currentCount == 1 }, "the reading of the opening")
        var partial = LoopTestFixtures.transcript("abre uma nova aba")
        partial.isFinal = false
        partial.endsSegment = true
        await harness.coordinator.speculate(partial: partial)
        #expect(await SignalWait.poll { await observer.speechReadings == 1 })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre uma nova aba"))
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(await observer.speechReadingsDone == 0, "still reading")
        #expect(await observer.currentCount == 1, "no other reading before the key")
        await reading.open()
        await harness.coordinator.stop()
    }
}
