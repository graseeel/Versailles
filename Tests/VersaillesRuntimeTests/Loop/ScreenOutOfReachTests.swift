import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let editor = AppRef(bundleID: "com.example.editor", name: "Exemplo", pid: 7)

/// A screen that something of the system may cover at any moment.
private final class CoveredScreen: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var reason: ScreenOutOfReach?
    init(_ reason: ScreenOutOfReach? = nil) { self.reason = reason }

    func cover(_ reason: ScreenOutOfReach) { lock.withLock { self.reason = reason } }
    var outOfReach: ScreenOutOfReach? { lock.withLock { reason } }

    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { throw VersaillesError.unsupported("no picture") }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { $0.finish() } }
    func setActivity(_ level: CaptureActivity) async {}
}

@Suite("A screen that nobody can see", .timeLimit(.minutes(5)))
struct ScreenOutOfReachTests {
    private struct Bench {
        let screen: CoveredScreen
        let router: FakeTurnRouter
        let executor: FakeStepExecutor
        let voice = FakeVoiceIO()
        let overlay = LoopFakeOverlay()
        let coordinator: SessionCoordinator

        /// `steps` are what the request does. The last of them, once done, covers the screen with `then`.
        init(_ screen: CoveredScreen, steps: Int = 1, then: ScreenOutOfReach? = nil) throws {
            self.screen = screen
            let keys = try (0..<steps).map { LoopTestFixtures.step(.press(try KeyCombo(key: "\($0)")), origin: .fastPath) }
            router = FakeTurnRouter { _, _ in .local(steps: keys, spokenReply: nil) }
            executor = FakeStepExecutor { step in
                if let then { screen.cover(then) }
                return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }
            let field = ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXTextField", title: "Assunto",
                frame: Rect(origin: Point(x: 100, y: 120), size: Size(width: 240, height: 28)),
                isEnabled: true, isFocused: true, isSelected: false, actions: ["AXConfirm"], depth: 1, app: editor)
            let page = AccessibilitySnapshot(app: editor, windowTitle: "Contrato", elements: [field], capturedAt: Date(),
                                             focusedElement: field.id)
            var configuration = ScreenObserverConfiguration(settleTimeout: .milliseconds(1), ownProcessID: -1)
            configuration.pageScanQuery = nil
            let observer = ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [page], frontmost: editor),
                                          screenSource: screen, configuration: configuration)
            coordinator = SessionCoordinator(dependencies: .init(
                router: router, gate: FakeStepGate { _, _ in .allow }, executor: executor, observer: observer, voice: voice,
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
        }

        func shown() async -> [String] { await overlay.states.compactMap(\.1) }
    }

    /// Reading on would give the model the windows behind the lock, and a picture of nothing.
    @Test(arguments: ScreenOutOfReach.allCases)
    func theRequestEndsWithTheReason(_ reason: ScreenOutOfReach) async throws {
        let bench = try Bench(CoveredScreen(reason))
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await bench.router.routedContexts.isEmpty)
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.shown().contains(reason.message()))
        #expect(await bench.voice.spokenTexts == [reason.message()])
        await bench.coordinator.stop()
    }

    /// The installer was opened, and Windows asks whether it may change the computer: the next step would go nowhere.
    @Test func aPermissionWindowInTheMiddleEndsTheRequest() async throws {
        let bench = try Bench(CoveredScreen(), steps: 2, then: .systemWindow)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta as duas teclas"))
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await bench.shown().last == ScreenOutOfReach.systemWindow.message())
        #expect(await bench.voice.spokenTexts == [ScreenOutOfReach.systemWindow.message()])
        await bench.coordinator.stop()
    }

    /// Whoever locked the screen knows it: nothing is said to an empty room, neither in the middle nor at the end.
    @Test(arguments: [1, 2])
    func lockingTheScreenEndsTheRequestInSilence(steps: Int) async throws {
        let bench = try Bench(CoveredScreen(), steps: steps, then: .locked)
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("bloqueia a tela"))
        // The reading behind the last step is over when the next request gets its own.
        await bench.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aperta a tecla"))
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await bench.voice.spokenTexts == [ScreenOutOfReach.locked.message()], "only the request made with it locked")
        await bench.coordinator.stop()
    }

    @Test func theWordsAreInTheLanguageOfThePerson() {
        for reason in ScreenOutOfReach.allCases {
            let (portuguese, english) = (reason.message(preferredLanguages: ["pt-BR"]), reason.message(preferredLanguages: ["en-US"]))
            #expect(portuguese.contains("peça de novo") && english.contains("ask again"))
        }
    }
}
