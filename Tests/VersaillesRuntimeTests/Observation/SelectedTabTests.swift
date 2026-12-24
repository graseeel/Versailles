import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// One short question to the tab that was in front, in place of another reading of the screen.
@Suite("The tab and the window that were in front", .timeLimit(.minutes(5)))
struct SelectedTabTests {
    private let time = SteppedObservationClock(), reader: StagedReader, observer: ScreenObserver

    init() {
        reader = StagedReader(.init(front: AppRef(bundleID: "com.example.app", name: "App", pid: 7), title: "Principal", identity: 9,
                                    window: Rect(x: 0, y: 0, width: 400, height: 600)), clock: time)
        observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: .init(ownProcessID: -1), observationClock: time)
    }

    @Test("it says so itself, whatever it is called by now", arguments: [
        (ElementSigns(isSelected: true, name: 2), true), (.init(state: 1, name: 2), true), (.init(isSelected: false, name: 1), false),
        (.init(state: 0), false), (.init(isGone: true), false), (.init(name: 1), nil),
    ] as [(ElementSigns, Bool?)])
    func theTab(_ signs: ElementSigns, isSelected: Bool?) async throws {
        let read = try await time.run { try await observer.currentObservation() }
        let tab = try #require(read.snapshot.elements.last)
        reader.change { $0.page = signs }
        let answer = await time.run { await observer.isStillSelected(tab) }
        #expect(answer == isSelected)
    }

    /// The same identifier names something else in another reading.
    @Test func anElementOfAnotherReadingSaysNothing() async throws {
        let read = try await time.run { try await observer.currentObservation() }
        var renamed = try #require(read.snapshot.elements.last)
        renamed.title = "Outro"
        let other = renamed
        reader.change { $0.page = ElementSigns(isSelected: true) }
        let answer = await time.run { await observer.isStillSelected(other) }
        #expect(answer == nil)
    }

    @Test func theGlanceKnowsTheWindowAsTheWholeReadingDoes() async throws {
        let read = try await time.run { try await observer.currentObservation() }
        #expect(read.snapshot.windowIdentity == 9)
        let glance = await time.run { await observer.glance() }
        #expect(glance?.snapshot.windowIdentity == 9)
    }
}
