import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The cheap check made between two steps of a local plan: the application in front with a window and, to type, a
/// text field that is not a password under the focus.
@Suite("Next step readiness")
struct ReadinessTests {
    private static let notes = AppRef(bundleID: "test.notes", name: "Notes", pid: 41)
    private static let window = ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow")

    private static func field(_ rawRole: String, role: ElementRole, subrole: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "focused"), role: role, rawRole: rawRole, subrole: subrole,
                      value: "secret", app: notes)
    }

    private static func readiness(
        front: AppRef = notes, elements: [ScreenElement] = [window], focus: ScreenElement? = nil, typing: Bool
    ) async -> StepReadiness? {
        var configuration = ScreenObserverConfiguration()
        configuration.settleTimeout = .milliseconds(60)
        let reader = ReadinessReader(front: front, elements: elements, focus: focus)
        // The two looks that must agree fit the limit by its own time, not by the machine's.
        let time = SteppedObservationClock()
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: NoScreen(), configuration: configuration, observationClock: time)
        let answer = await time.run { await observer.readiness(of: notes, forTyping: typing) }
        await observer.stop()
        return answer
    }

    private static func glance(front: AppRef = notes, elements: [ScreenElement] = [window], focus: ScreenElement? = nil) async -> ObservationUpdate? {
        let observer = ScreenObserver(
            accessibilityReader: ReadinessReader(front: front, elements: elements, focus: focus), screenSource: NoScreen(),
            configuration: ScreenObserverConfiguration())
        let answer = await observer.glance()
        await observer.stop()
        return answer
    }

    @Test func theGlanceSaysWhoIsInFrontAndGivesUpWhereADecisionMayHangOnMore() async throws {
        let seen = try #require(await Self.glance())
        #expect(seen.metadata?.focusedApp == Self.notes)
        #expect(seen.generation == nil, "no element reference may point at it")
        let vault = AppRef(bundleID: "test.vault", name: "Vault", pid: 77)
        #expect(await Self.glance(front: vault)?.metadata?.focusedApp == vault, "the gate still sees a password manager")
        #expect(await Self.glance(focus: Self.field("AXTextField", role: .textField, subrole: "AXSecureTextField")) == nil)
        #expect(await Self.glance(elements: []) == nil, "no window")
        var dialog = Self.window
        dialog.subrole = "AXSystemDialog"
        #expect(await Self.glance(elements: [dialog]) == nil)
    }

    /// Watching a page arrive: each call reads the tree again, however recent the last reading, and may be acted on.
    @Test func readingNowNeverHandsOutTheLastOne() async throws {
        let observer = ScreenObserver(
            accessibilityReader: ReadinessReader(front: Self.notes, elements: [Self.window], focus: nil),
            screenSource: NoScreen(), configuration: ScreenObserverConfiguration())
        let first = try await observer.readNow()
        let second = try await observer.readNow()
        let firstGeneration = try #require(first.generation)
        #expect(try #require(second.generation) > firstGeneration)
        try await observer.validateElementReferences(
            in: .performElementAction(Self.window.id, name: "AXPress"), generation: try #require(second.generation))
        await observer.stop()
    }

    private func isReady(_ readiness: StepReadiness?) -> Bool {
        if case .ready = readiness { true } else { false }
    }

    /// The reading behind an ended request runs while the observation is being turned off.
    @Test(arguments: [true, false])
    func theScreenIsStillReadAsTheObservationGoesOff(offFirst: Bool) async throws {
        var configuration = ScreenObserverConfiguration()
        configuration.settleTimeout = .milliseconds(60)
        let reader = ReadinessReader(front: Self.notes, elements: [Self.window], focus: nil)
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: NoScreen(), configuration: configuration)
        await observer.beginActiveObservation()
        _ = try await observer.currentObservation()
        let key = Action.press(try KeyCombo(key: "n", modifiers: [.command]))
        if offFirst { await observer.endActiveObservation() }
        async let read = observer.reobserve(after: key)
        if !offFirst {
            try await Task.sleep(for: .milliseconds(10))
            await observer.endActiveObservation()
        }
        #expect(try await read.snapshot.app == Self.notes)
        await observer.stop()
    }

    @Test func readyWithTheApplicationAndItsWindowInFront() async throws {
        let answer = await Self.readiness(typing: false)
        guard case let .ready(update) = answer else {
            Issue.record("not ready")
            return
        }
        #expect(update.snapshot.app == Self.notes)
        #expect(update.metadata?.focusedApp == Self.notes)
    }

    @Test func notReadyWithAnotherApplicationInFrontOrNoWindow() async {
        let other = AppRef(bundleID: "test.other", name: "Other", pid: 42)
        #expect(!isReady(await Self.readiness(front: other, typing: false)))
        #expect(!isReady(await Self.readiness(elements: [], typing: false)))
    }

    @Test func typingNeedsATextFieldAndNeverAPassword() async {
        #expect(!isReady(await Self.readiness(typing: true)))
        let text = Self.field("AXTextArea", role: .textArea)
        #expect(isReady(await Self.readiness(focus: text, typing: true)))
        let password = Self.field("AXTextField", role: .textField, subrole: "AXSecureTextField")
        #expect(!isReady(await Self.readiness(focus: password, typing: true)))
        #expect(!isReady(await Self.readiness(focus: password, typing: false)))
    }

    @Test func noValueOfTheFocusedFieldGoesAlong() async {
        let text = Self.field("AXTextField", role: .textField)
        guard case let .ready(update) = await Self.readiness(focus: text, typing: true) else {
            Issue.record("not ready")
            return
        }
        #expect(update.snapshot.elements.allSatisfy { $0.value == nil })
    }
}

private struct ReadinessReader: AccessibilityReader {
    let front: AppRef
    let elements: [ScreenElement]
    let focus: ScreenElement?

    func frontmostApplication() async throws -> AppRef? { front }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        // As the real reader: the focused element comes too, and takes the last place when the limit is reached.
        var read = Array(elements.prefix(query.maxElements))
        if let focus {
            if read.count >= query.maxElements { read = Array(read.prefix(max(0, query.maxElements - 1))) }
            read.append(focus)
        }
        return AccessibilitySnapshot(app: front, windowTitle: "Window", elements: read, capturedAt: Date())
    }
    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? { focus }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { AsyncStream { $0.finish() } }
}

private struct NoScreen: ScreenSource {
    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        throw VersaillesError.unsupported("no screen")
    }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func setActivity(_ level: CaptureActivity) async {}
}
