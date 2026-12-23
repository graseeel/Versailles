import CoreGraphics
import Foundation
import os
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform

/// A press is held ~28 ms before its release, the clicks of a double click are ~80 ms
/// apart, and a move with the button held goes out as a drag event. Nothing reaches the system: the events
/// are collected, and the waits recorded instead of spent.
@Suite("Click pacing and drag events")
struct ClickPacingAndDragEventTests {
    /// What the driver did, in order: an event posted, or a wait.
    private enum Step: Equatable, CustomStringConvertible {
        case event(CGEventType.RawValue, clickState: Int64)
        case pause(Duration)

        var description: String {
            switch self {
            case let .event(type, state): "event(\(type), click \(state))"
            case let .pause(duration): "pause(\(duration))"
            }
        }
    }

    private final class Recorder: Sendable {
        private let steps = OSAllocatedUnfairLock(initialState: [Step]())
        func post(_ event: CGEvent) {
            let state = event.getIntegerValueField(.mouseEventClickState)
            let type = event.type.rawValue
            steps.withLock { $0.append(.event(type, clickState: state)) }
        }
        func pause(_ duration: Duration) { steps.withLock { $0.append(.pause(duration)) } }
        var recorded: [Step] { steps.withLock { $0 } }
        var eventTypes: [CGEventType.RawValue] {
            recorded.compactMap { if case let .event(type, _) = $0 { type } else { nil } }
        }
    }

    private func driver(_ recorder: Recorder) -> CGEventInputDriver {
        CGEventInputDriver(canPost: { true }, modifierState: { [] }, sink: { recorder.post($0) },
                           pause: { recorder.pause($0) })
    }

    private static let moved = CGEventType.mouseMoved.rawValue
    private static let leftDown = CGEventType.leftMouseDown.rawValue
    private static let leftUp = CGEventType.leftMouseUp.rawValue
    private static let leftDragged = CGEventType.leftMouseDragged.rawValue
    private static let rightDragged = CGEventType.rightMouseDragged.rawValue
    private let point = Point(x: 40, y: 50)

    @Test func aClickHoldsThePressFor28Milliseconds() async throws {
        let recorder = Recorder()
        try await driver(recorder).execute(.click(button: .left, at: point, count: 1))

        #expect(recorder.recorded == [
            .event(Self.moved, clickState: 0),
            .event(Self.leftDown, clickState: 1),
            .pause(.milliseconds(28)),
            .event(Self.leftUp, clickState: 1),
        ])
    }

    @Test func aDoubleClickLeaves80MillisecondsBetweenItsClicks() async throws {
        let recorder = Recorder()
        try await driver(recorder).execute(.click(button: .left, at: point, count: 2))

        #expect(recorder.recorded == [
            .event(Self.moved, clickState: 0),
            .event(Self.leftDown, clickState: 1),
            .pause(.milliseconds(28)),
            .event(Self.leftUp, clickState: 1),
            .pause(.milliseconds(80)),
            .event(Self.leftDown, clickState: 2),
            .pause(.milliseconds(28)),
            .event(Self.leftUp, clickState: 2),
        ])
    }

    /// Not a perceptible delay: 28 ms for a click, 136 ms for a double click, both far below the system's
    /// double-click interval (500 ms by default) and the ~100 ms at which a wait starts to be felt for a click.
    @Test func theWaitsStayBelowWhatAPersonFeels() {
        #expect(ClickPacing.total(count: 1) == .milliseconds(28))
        #expect(ClickPacing.total(count: 2) == .milliseconds(136))
        #expect(ClickPacing.total(count: 1) < .milliseconds(50))
        #expect(ClickPacing.total(count: 2) < .milliseconds(500))
    }

    /// The real wait, measured with the system clock, so a regression to a long sleep shows. Its events are
    /// built by a real `CGEventSource`: on the CI runner that alone took over 7 s, so the measure only means
    /// something on a real desktop.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly), .timeLimit(.minutes(2)))
    func aRealClickTakesAboutTheHoldTime() async throws {
        let clock = ContinuousClock()
        /// What this machine takes now for the same click without the driver's wait: its events, and a 28 ms sleep.
        func yardstick() async throws -> Duration {
            let start = clock.now
            try await driver(Recorder()).execute(.click(button: .left, at: point, count: 1))
            try await clock.sleep(for: ClickPacing.pressHold, tolerance: ClickPacing.tolerance)
            return start.duration(to: clock.now)
        }
        let before = try await yardstick()
        let sink = Recorder()
        let real = CGEventInputDriver(canPost: { true }, modifierState: { [] }, sink: { sink.post($0) })
        let start = clock.now
        try await real.execute(.click(button: .left, at: point, count: 1))
        let elapsed = start.duration(to: clock.now)
        let after = try await yardstick()
        #expect(elapsed >= .milliseconds(28))
        // A regression to a long sleep shows: half a second past the same work measured here and now.
        let now = max(before, after)
        try expectWithin(elapsed, now + .milliseconds(500), machineWasLate: now - ClickPacing.pressHold,
                         lateLimit: .milliseconds(100), "a real click")
    }

    @Test func otherPrimitivesDoNotWait() async throws {
        let recorder = Recorder()
        let driver = driver(recorder)
        try await driver.execute(.moveMouse(to: point))
        try await driver.execute(.scroll(at: point, dx: 0, dy: 10))
        try await driver.execute(.typeText("ok"))
        #expect(!recorder.recorded.contains { if case .pause = $0 { true } else { false } })
    }

    @Test func movesWithTheButtonHeldAreDragEventsAndPlainMovesAfterTheRelease() async throws {
        let recorder = Recorder()
        let driver = driver(recorder)
        try await driver.execute(.moveMouse(to: point))
        try await driver.execute(.mouseDown(button: .left, at: point))
        try await driver.execute(.moveMouse(to: Point(x: 60, y: 70)))
        try await driver.execute(.moveMouse(to: Point(x: 80, y: 90)))
        try await driver.execute(.mouseUp(button: .left, at: Point(x: 80, y: 90)))
        try await driver.execute(.moveMouse(to: point))

        #expect(recorder.eventTypes == [
            Self.moved, Self.leftDown, Self.leftDragged, Self.leftDragged, Self.leftUp, Self.moved,
        ])
    }

    @Test func theRightButtonDragsWithItsOwnEvent() async throws {
        let recorder = Recorder()
        let driver = driver(recorder)
        try await driver.execute(.mouseDown(button: .right, at: point))
        try await driver.execute(.moveMouse(to: Point(x: 60, y: 70)))
        try await driver.execute(.mouseUp(button: .right, at: Point(x: 60, y: 70)))
        #expect(recorder.eventTypes[1] == Self.rightDragged)
    }

    /// A drag cancelled with Esc goes back to the origin with the button still held: those moves are drag
    /// events too, and the release ends it.
    @Test func theWayBackOfACancelledDragIsStillADrag() async throws {
        let recorder = Recorder()
        let driver = driver(recorder)
        try await driver.execute(.mouseDown(button: .left, at: point))
        try await driver.execute(.moveMouse(to: Point(x: 60, y: 70)))
        try await driver.execute(.press(KeyCombo(key: "escape")))
        try await driver.execute(.moveMouse(to: point))
        try await driver.execute(.mouseUp(button: .left, at: point))
        let mouseTypes = recorder.eventTypes.filter { [Self.moved, Self.leftDragged, Self.leftUp].contains($0) }
        #expect(mouseTypes == [Self.leftDragged, Self.leftDragged, Self.leftUp])
    }

    @Test func thePrimaryButtonWinsWhenSeveralAreHeld() {
        #expect(CGEventInputDriver.dragButton(holding: [.right, .left]) == .left)
        #expect(CGEventInputDriver.dragButton(holding: [.middle]) == .middle)
        #expect(CGEventInputDriver.dragButton(holding: []) == nil)
    }
}
