import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let calculator = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 10_000)

private let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow",
                                   frame: Rect(x: 0, y: 0, width: 230, height: 400), app: calculator)
private let display = ScreenElement(id: ElementID(rawValue: "d"), role: .scrollArea, rawRole: "AXScrollArea",
                                    frame: Rect(x: 0, y: 0, width: 230, height: 80), isFocused: true, app: calculator)

private func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
    var snapshot = AccessibilitySnapshot(app: calculator, elements: elements, capturedAt: Date())
    snapshot.focusedElement = elements.first(where: \.isFocused)?.id
    return snapshot
}

/// A clock that waits for nothing and tells the test how many waits have passed.
private final class CountingClock: Clock, @unchecked Sendable {
    typealias Instant = RecordingClock.Instant
    private let base = RecordingClock()
    private let onSleep: @Sendable (Int) -> Void

    init(_ onSleep: @escaping @Sendable (Int) -> Void = { _ in }) { self.onSleep = onSleep }

    var now: Instant { base.now }
    var minimumResolution: Duration { base.minimumResolution }
    var waits: Int { base.sleeps.count }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try await base.sleep(until: deadline, tolerance: tolerance)
        onSleep(base.sleeps.count)
    }
}

@Suite("Opening an app waits for the window of one just launched", .timeLimit(.minutes(1)))
struct LaunchedWindowTests {
    private func open(running: [AppRef], reader: FakeAccessibilityReader, clock: CountingClock) async -> ActionOutcome {
        let executor = ActionExecutor(
            input: FakeInputDriver(), applications: FakeApplicationController(runningApplications: running),
            accessibility: reader, clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) })
        return await executor.execute(ActionStep(id: UUID(), action: .openApplication(name: "Calculadora"),
                                                 origin: .fastPath))
    }

    @Test func theWindowAndItsFocusAreWaitedFor() async {
        let reader = FakeAccessibilityReader(snapshots: [screen([])], frontmost: calculator)
        let clock = CountingClock { waits in
            if waits == 4 { reader.setSnapshots([screen([window])], frontmost: calculator) }
            if waits == 6 { reader.setSnapshots([screen([window, display])], frontmost: calculator) }
        }
        #expect(await open(running: [], reader: reader, clock: clock) == .success)
        #expect(clock.waits == 6)
    }

    @Test func anAppAlreadyRunningIsNotWaitedFor() async {
        let clock = CountingClock()
        let reader = FakeAccessibilityReader(snapshots: [screen([])], frontmost: calculator)
        #expect(await open(running: [calculator], reader: reader, clock: clock) == .success)
        #expect(clock.waits == 0)
    }

    @Test func theWaitEndsWithNoWindow() async {
        let clock = CountingClock()
        let reader = FakeAccessibilityReader(snapshots: [screen([])], frontmost: calculator)
        #expect(await open(running: [], reader: reader, clock: clock) == .success)
        #expect(clock.waits == ActionExecutor.windowChecks)
    }

    @Test func aWindowAloneIsNotEnoughUntilTheLimit() async {
        let clock = CountingClock()
        let reader = FakeAccessibilityReader(snapshots: [screen([window])], frontmost: calculator)
        #expect(await open(running: [], reader: reader, clock: clock) == .success)
        #expect(clock.waits == ActionExecutor.windowChecks)
    }
}
