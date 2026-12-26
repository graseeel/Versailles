import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "Desliga o computador" on Windows, from the plan to what would be pressed. The controls are made up and nothing reaches a real one.
@Suite("Ending the session of Windows, in the loop", .timeLimit(.minutes(5)))
struct EndingWindowsLoopTests {
    private static let start = AppRef(
        bundleID: #"c:\windows\systemapps\microsoft.windows.startmenuexperiencehost_cw5n1h2txyewy\startmenuexperiencehost.exe"#,
        name: "StartMenuExperienceHost", pid: 50)
    private static let explorer = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 51)

    private static func screen(_ app: AppRef, _ title: String, _ controls: [(String, ElementRole)]) -> ObservationUpdate {
        let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 600, height: 700), app: app)
        let elements = controls.enumerated().map { place, control in
            ScreenElement(id: ElementID(rawValue: control.0), role: control.1, rawRole: control.1 == .textField ? "AXTextField" : "AXButton", title: control.0,
                          frame: Rect(x: 20, y: Double(20 + place * 40), width: 200, height: 32), isFocused: control.1 == .textField, actions: ["AXPress"],
                          parent: window.id, app: app)
        }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: app, windowTitle: title, elements: [window] + elements, capturedAt: Date(timeIntervalSince1970: 0),
                                            focusedElement: elements.first { $0.isFocused }?.id),
            generation: 1, metadata: ObservationMetadata(focusedApp: app))
    }

    /// What was done, and what was asked, when the plan is `actions` and every question gets the same answer.
    private static func run(_ said: String, _ actions: [Action], on screen: ObservationUpdate, approves: Bool) async -> (done: [Action], asked: [String]) {
        let observer = FakeObserver(), executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: approves ? .approve() : .deny())
        await observer.setObservation(screen)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter(
                    routeHandler: { _, _ in .planner(stream: makePlannedStream(actions.map { .action(LoopTestFixtures.step($0)) } + [.control(.done)])) },
                    continueHandler: { _, _ in makePlannedStream([.control(.done)]) }),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: .windows),
                executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                recentRequest: RecentRequest()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)))
        await coordinator.runTurn(transcript: LoopTestFixtures.asked(said))
        let outcome = (await executor.executedSteps.map(\.action), await overlay.confirmationRequests.map(\.onScreen))
        await coordinator.stop()
        return outcome
    }

    private static func press(_ name: String) -> Action { .performElementAction(ElementID(rawValue: name), name: "AXPress") }

    @Test("the menu opens, and the last step waits for a yes", arguments: [
        ("desliga o computador", "Energia", "Desligar"), ("reinicia o computador", "Energia", "Reiniciar"), ("hiberna o computador", "Energia", "Hibernar"),
        ("sai da minha conta do Windows", "Conta", "Sair"), ("shut down the computer", "Power", "Shut down"), ("restart the computer", "Power", "Restart"),
        ("sign out of Windows", "Account", "Sign out"),
    ])
    func theLastStepWaits(said: String, menu: String, item: String) async {
        let screen = Self.screen(Self.start, "Iniciar", [(menu, .button), (item, .menuItem)]), steps = [Self.press(menu), Self.press(item)]
        let refused = await Self.run(said, steps, on: screen, approves: false)
        #expect(refused.done == [Self.press(menu)])
        #expect(refused.asked.count == 1 && ["computador?", "computer?", "Windows?"].contains { refused.asked[0].contains($0) }, "\(refused.asked)")
        let approved = await Self.run(said, steps, on: screen, approves: true)
        #expect(approved.done == steps && approved.asked.count == 1)
    }

    @Test("the window that Alt+F4 opens on the desktop", arguments: [("Desligar o Windows", "Cancelar"), ("Shut Down Windows", "Cancel")])
    func theWindowOfAltF4(title: String, cancel: String) async {
        let screen = Self.screen(Self.explorer, title, [("OK", .button), (cancel, .button)])
        let refused = await Self.run("desliga o computador", [Self.press("OK")], on: screen, approves: false)
        #expect(refused.done.isEmpty && refused.asked.count == 1, "\(refused.asked)")
        let left = await Self.run("clica em \(cancel)", [Self.press(cancel)], on: screen, approves: false)
        #expect(left.done == [Self.press(cancel)] && left.asked.isEmpty)
    }

    @Test("a command written in the window that runs them", arguments: [("Executar", "Abrir:"), ("Run", "Open:")])
    func theWindowThatRuns(title: String, field: String) async {
        let screen = Self.screen(Self.explorer, title, [(field, .textField), ("OK", .button)])
        for command in ["shutdown /s /t 0", "shutdown /r", "shutdown /h", "logoff"] {
            let written = await Self.run("desliga o computador", [.typeText(text: command, into: .element(ElementID(rawValue: field)))], on: screen, approves: false)
            #expect(written.done.isEmpty, "\(command)")
        }
        for action in [Self.press("OK"), .press(KeyCombo(.return))] {
            let run = await Self.run("desliga o computador", [action], on: screen, approves: false)
            #expect(run.done.isEmpty, "\(action)")
        }
    }
}
