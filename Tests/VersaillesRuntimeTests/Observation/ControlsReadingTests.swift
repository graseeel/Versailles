import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The light readings and the picture, as the observer makes them.
@Suite("Controls reading and the picture beside the tree", .timeLimit(.minutes(1)))
struct ControlsReadingTests {
    private static let app = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 10)
    private static let other = AppRef(bundleID: "com.example.mail", name: "Mail", pid: 11)

    private static func page() -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Aula", elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 800, height: 600), app: app),
            ScreenElement(id: ElementID(rawValue: "e2"), role: .button, rawRole: "AXButton", label: "Tocar", frame: Rect(x: 0, y: 0, width: 80, height: 30),
                          depth: 1, app: app),
        ], capturedAt: Date())
    }

    private final class Screen: ScreenSource, @unchecked Sendable {
        let captures = PortableLock(initialState: 0)
        let prepared = PortableLock(initialState: 0)
        func prepareCapture(_ config: CaptureConfiguration) async { prepared.withLock { $0 += 1 } }
        let onCapture: @Sendable () async -> Void
        let isCaptureAllowed: Bool
        init(allowed: Bool = true, onCapture: @escaping @Sendable () async -> Void = {}) {
            isCaptureAllowed = allowed
            self.onCapture = onCapture
        }
        func displays() async throws -> [DisplayInfo] { [] }
        func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
            captures.withLock { $0 += 1 }
            await onCapture()
            return ScreenFrame(id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(),
                               frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10), scale: 1,
                               image: ImagePayload(data: Data("picture".utf8), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10))
        }
        func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { $0.finish() } }
        func setActivity(_ level: CaptureActivity) async {}
    }

    private static func observer(
        _ reader: any AccessibilityReader, _ screen: Screen, clock: SteppedObservationClock = SteppedObservationClock()
    ) -> ScreenObserver {
        // Time stands still: what was just read is recent, however slow the machine.
        ScreenObserver(accessibilityReader: reader, screenSource: screen,
                       configuration: .init(ownProcessID: 1, pageScanQuery: nil), observationClock: clock)
    }

    @Test func theControlsAreReadWithoutAPictureAndAreNobodyElsesScreen() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)
        let screen = Screen()
        let observer = Self.observer(reader, screen)
        let controls = try #require(await observer.controls())
        #expect(controls.image == nil && controls.generation == 1)
        #expect(screen.captures.withLock { $0 } == 0)
        #expect(reader.recordedQueries().map(\.controlsOnly) == [true])
        // A step may point at them…
        try await observer.validateElementReferences(in: .performElementAction(ElementID(rawValue: "e2"), name: "AXPress"), generation: 1)
        // …and the screen asked for next is read, not taken from them.
        let whole = try await observer.currentObservation()
        #expect(whole.image != nil)
        #expect(reader.recordedQueries().map(\.controlsOnly) == [true, false])
        // With the whole screen at hand there is nothing to gain.
        #expect(await observer.controls() == nil)
    }

    @Test func theTreeWithoutAPictureIsNotTheScreenAModelSees() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)
        let screen = Screen()
        let observer = Self.observer(reader, screen)
        let tree = try #require(await observer.tree())
        #expect(tree.image == nil && tree.snapshot.elements.count == 2)
        #expect(screen.captures.withLock { $0 } == 0)
        #expect(try await observer.currentObservation().image != nil)
        #expect(await observer.tree() == nil)
    }

    @Test func afterAStepOfALocalRequestThePictureWaitsForAModel() async throws {
        let screen = Screen()
        let clock = SteppedObservationClock()
        let observer = Self.observer(FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app), screen, clock: clock)
        let after = try await clock.run { try await observer.reobserveDetailed(after: .wait(milliseconds: 0), picture: false) }
        #expect(after.update.image == nil && after.update.snapshot.elements.count == 2)
        #expect(screen.captures.withLock { $0 } == 0)
        #expect(try await observer.currentObservation().image != nil)
        #expect(try await clock.run { try await observer.reobserveDetailed(after: .wait(milliseconds: 0)) }.update.image != nil)
    }

    @Test func whereNoPictureIsAllowedNoneIsTriedNorMissed() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)
        let screen = Screen(allowed: false)
        let clock = SteppedObservationClock()
        let observer = Self.observer(reader, screen, clock: clock)
        #expect(try await observer.currentObservation().image == nil)
        let after = try await clock.run { try await observer.reobserveDetailed(after: .wait(milliseconds: 0), picture: false) }
        #expect(after.update.snapshot.elements.count == 2)
        let read = reader.recordedQueries().count
        // A model is about to be asked: with no picture to wait for, the screen just read is the one it gets.
        let whole = try await observer.currentDetailedObservation()
        #expect(whole.generation == after.generation && whole.update.image == nil && whole.measurement.reusedSnapshot)
        #expect(reader.recordedQueries().count == read)
        #expect(screen.captures.withLock { $0 } == 0)
    }

    @Test func theControlsAreReadAgainWhateverIsAtHand() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)
        let observer = Self.observer(reader, Screen())
        _ = try await observer.currentObservation()
        #expect(await observer.controls() == nil)
        #expect(await observer.controlsNow() != nil)
        #expect(reader.recordedQueries().last?.controlsOnly == true)
    }

    @Test func thePictureIsPreparedWhenThePersonOpensThePanelAndWhileTheySpeak() async throws {
        let screen = Screen()
        let observer = Self.observer(FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app), screen)
        await observer.beginActiveObservation(readingAhead: false)
        #expect(await SignalWait.poll { screen.prepared.withLock { $0 } == 1 })
        _ = await observer.readWhileSpeaking()
        #expect(await SignalWait.poll { screen.prepared.withLock { $0 } == 2 })
        await observer.stop()
    }

    @Test func aRequestSettledByItsWordsDoesNotStartTheWholeReading() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)
        let observer = Self.observer(reader, Screen())
        await observer.beginActiveObservation(readingAhead: false)
        _ = await observer.glance()
        #expect(reader.recordedQueries().map(\.record) == [.beside])
        await observer.beginActiveObservation(readingAhead: true)
        #expect(await SignalWait.poll { reader.recordedQueries().contains { $0.record == .steps } })
        await observer.stop()
    }

    /// The picture used to start once the tree was done.
    @Test func thePictureIsTakenWhileTheTreeIsRead() async throws {
        let taken = LoopLatch()
        let reader = WaitingReader(base: FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.app)) { await taken.enterAndWait() }
        let screen = Screen { await taken.open() }
        let update = try await Self.observer(reader, screen).currentObservation()
        #expect(update.image != nil)
        #expect(screen.captures.withLock { $0 } == 1)
    }

    /// Another application was in front when it was taken, though not by the end.
    @Test func aPictureOfAnotherApplicationIsNotUsed() async throws {
        let base = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.other)
        let taken = LoopLatch()
        let reader = WaitingReader(base: base) {
            await taken.enterAndWait()
            try? await Task.sleep(for: .milliseconds(20))
            base.setSnapshots([Self.page()], frontmost: Self.app)
        }
        let update = try await Self.observer(reader, Screen { await taken.open() }).currentObservation()
        #expect(update.snapshot.app == Self.app)
        #expect(update.image == nil)
    }
}

/// Holds the whole reading until `before` returns.
private struct WaitingReader: AccessibilityReader {
    let base: FakeAccessibilityReader
    let before: @Sendable () async -> Void

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        await before()
        return try await base.snapshot(query)
    }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}
