import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

// A6: the macOS reader answers `frontmostApplication() == nil` both when nothing is known
// and when Versailles itself is in front. The observer reads `frontmostResolution()` instead, so "own
// process" never degrades into "unknown" and the gate keeps recognizing its own UI.

private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 4_242)
private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 77)

/// A reader whose snapshot is of Mail while it reports a fixed frontmost resolution, which is the race
/// of A6: the snapshot resolved Mail, then the person activated Versailles.
private struct RacingFrontmostReader: AccessibilityReader {
    let resolution: FrontmostResolution

    func frontmostApplication() async throws -> AppRef? {
        if case let .external(app) = resolution { return app }
        return nil
    }

    func frontmostResolution() async throws -> FrontmostResolution { resolution }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: mail, elements: [], capturedAt: Date())
    }

    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { $0.finish() }
    }
}

/// A reader that implements only the original protocol surface.
private struct LegacyReader: AccessibilityReader {
    let frontmost: AppRef?
    let hit: ScreenElement?

    func frontmostApplication() async throws -> AppRef? { frontmost }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: mail, elements: [], capturedAt: Date())
    }
    func element(at point: Point) async throws -> ScreenElement? { hit }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { $0.finish() }
    }
}

private func observedMetadata(_ resolution: FrontmostResolution) async throws -> ObservationMetadata {
    let observer = ScreenObserver(
        accessibilityReader: RacingFrontmostReader(resolution: resolution),
        screenSource: FakeScreenSource(),
        configuration: ScreenObserverConfiguration(
            ownProcessID: versailles.pid,
            includeImageInUpdates: false,
            frontmostLookupTimeout: .seconds(5)
        )
    )
    let observation = try await observer.currentDetailedObservation()
    await observer.stop()
    return observation.metadata
}

private func observedFocusedApp(_ resolution: FrontmostResolution) async throws -> AppRef? {
    try await observedMetadata(resolution).focusedApp
}

/// Answers each frontmost lookup from a script, then repeats the last answer.
private final class ScriptedFrontmostReader: AccessibilityReader, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [FrontmostResolution]

    init(_ answers: [FrontmostResolution]) { self.answers = answers }

    func frontmostApplication() async throws -> AppRef? { nil }
    func frontmostResolution() async throws -> FrontmostResolution {
        lock.withLock { answers.count > 1 ? answers.removeFirst() : answers[0] }
    }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: mail, elements: [], capturedAt: Date())
    }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { $0.finish() }
    }
}

private func focusedApp(answers: [FrontmostResolution]) async throws -> AppRef? {
    let observer = ScreenObserver(
        accessibilityReader: ScriptedFrontmostReader(answers),
        screenSource: FakeScreenSource(),
        configuration: ScreenObserverConfiguration(
            ownProcessID: versailles.pid, includeImageInUpdates: false, frontmostLookupTimeout: .seconds(5))
    )
    let observation = try await observer.currentDetailedObservation()
    await observer.stop()
    return observation.metadata.focusedApp
}

@Suite("Frontmost resolution keeps Versailles apart from unknown")
struct FrontmostResolutionTests {
    @Test func versaillesInFrontIsTheFocusedAppEvenWhenTheSnapshotIsExternal() async throws {
        #expect(try await observedFocusedApp(.ownProcess(versailles)) == versailles)
        #expect(try await observedFocusedApp(.external(mail)) == mail)
        #expect(try await observedFocusedApp(.unknown) == mail)
    }

    /// Code review: an own-process answer that predates an external snapshot is rechecked after it.
    /// A newer external answer wins; an unknown recheck keeps the safe own-process answer.
    @Test func staleOwnProcessAnswerIsRecheckedAfterAnExternalSnapshot() async throws {
        #expect(try await focusedApp(answers: [.ownProcess(versailles), .external(mail)]) == mail)
        #expect(try await focusedApp(answers: [.ownProcess(versailles), .unknown]) == versailles)
        #expect(try await focusedApp(answers: [.ownProcess(versailles)]) == versailles)
    }

    @Test func metadataFallsBackToTheSnapshotOnlyWhenUnknown() {
        let snapshot = AccessibilitySnapshot(app: mail, elements: [], capturedAt: Date())
        func focused(_ resolution: FrontmostResolution) -> AppRef? {
            ObservationMetadataExtractor.make(
                snapshot: snapshot, frontmost: resolution, image: nil,
                ownProcessID: versailles.pid, ownBundleIdentifiers: []
            ).focusedApp
        }
        #expect(focused(.ownProcess(versailles)) == versailles)
        #expect(focused(.unknown) == mail)
        #expect(ObservationMetadataExtractor.make(
            snapshot: snapshot, focusedApp: nil, image: nil, ownProcessID: nil, ownBundleIdentifiers: []
        ).focusedApp == mail)
    }

    /// The gate still blocks a material action while Versailles holds the focus, through the focused
    /// app the observer now reports, although the snapshot is of Mail.
    @Test func ownProcessResolutionKeepsTheSelfApprovalBlock() async throws {
        let metadata = try await observedMetadata(.ownProcess(versailles))
        let snapshot = AccessibilitySnapshot(app: mail, elements: [], capturedAt: Date())
        let gate = SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(pids: [versailles.pid]), preferencesStore: InMemoryConfirmationPreferencesStore())
        let decision = await gate.evaluate(
            step: ActionStep(id: UUID(), action: .typeText(text: "ok", into: .focused), origin: .planner),
            input: SafetyStepGateInput(snapshot: snapshot, observationMetadata: metadata, now: Date())
        )
        guard case .block = decision else {
            Issue.record("typing while Versailles holds the focus must block, got \(decision)")
            return
        }
    }

    @Test func defaultsKeepReadersWithoutTheNewMethodsWorking() async throws {
        #expect(try await LegacyReader(frontmost: nil, hit: nil).frontmostResolution() == .unknown)
        #expect(try await LegacyReader(frontmost: mail, hit: nil).frontmostResolution() == .external(mail))

        let mailHit = ScreenElement(id: ElementID(rawValue: "h1"), role: .button, rawRole: "AXButton", app: mail)
        let reader = LegacyReader(frontmost: nil, hit: mailHit)
        #expect(try await reader.element(at: Point(x: 1, y: 1), in: mail) == mailHit)
        #expect(try await reader.element(at: Point(x: 1, y: 1), in: versailles) == nil)
    }
}
