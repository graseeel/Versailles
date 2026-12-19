import ApplicationServices
import CoreGraphics
import Foundation
import Testing
@testable import VersaillesMac
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport


@Test func accessibilityTimeBudgetCapsNextCallByRemainingTime() throws {
    let start: UInt64 = 1_000_000_000
    let budget = AccessibilityTimeBudget(limitNanoseconds: 150_000_000, startedNanoseconds: start)

    #expect(budget.remainingNanoseconds(at: start) == 150_000_000)
    let earlyTimeout = try #require(budget.timeoutSeconds(defaultTimeout: 0.08, at: start + 10_000_000))
    #expect(abs(earlyTimeout - 0.08) < 0.0001)
    let cappedTimeout = try #require(budget.timeoutSeconds(defaultTimeout: 0.08, at: start + 100_000_000))
    #expect(abs(cappedTimeout - 0.05) < 0.0001)
    #expect(budget.timeoutSeconds(defaultTimeout: 0.08, at: start + 149_500_000) == nil)
    #expect(budget.timeoutSeconds(defaultTimeout: 0.08, at: start + 150_000_000) == nil)
    #expect(budget.remainingNanoseconds(at: start + 151_000_000) == 0)
}

@Test func accessibilityReaderClampsDiagnosticLimitsToPhaseCeilings() {
    let high = AXAccessibilityReader(snapshotTimeBudgetMilliseconds: 60_000, maximumScanNodes: 1_000_000)
    #expect(high.testingSnapshotTimeBudgetMilliseconds == AccessibilitySnapshotLimits.maximumTimeBudgetMilliseconds)
    #expect(high.testingMaximumScanNodes == AccessibilitySnapshotLimits.maximumScanNodes)

    let low = AXAccessibilityReader(snapshotTimeBudgetMilliseconds: 1, maximumScanNodes: 1)
    #expect(low.testingSnapshotTimeBudgetMilliseconds == AccessibilitySnapshotLimits.minimumTimeBudgetMilliseconds)
    #expect(low.testingMaximumScanNodes == AccessibilitySnapshotLimits.minimumScanNodes)

    let nonFinite = AXAccessibilityReader(snapshotTimeBudgetMilliseconds: .nan)
    #expect(nonFinite.testingSnapshotTimeBudgetMilliseconds == AccessibilitySnapshotLimits.defaultTimeBudgetMilliseconds)
}

@Test func synchronousCriticalSectionDoesNotOverlapConcurrentWork() async {
    let section = SynchronousCriticalSection()
    let probe = CriticalSectionConcurrencyProbe()

    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<8 {
            group.addTask {
                for _ in 0..<20 {
                    section.withLock {
                        probe.enter()
                        Thread.sleep(forTimeInterval: 0.0002)
                        probe.exit()
                    }
                }
            }
        }
    }

    #expect(probe.maximumActive == 1)
}

@Test func snapshotBudgetBornBeforeResolveAndLockWaitIsChargedEndToEnd() async {
    let reader = AXAccessibilityReader(snapshotTimeBudgetMilliseconds: 150)
    let section = SynchronousCriticalSection()
    let holderEntered = MacLockedState(false)
    let secondRemaining = MacLockedState<UInt64?>(nil)

    let holder = Task {
        section.withLock {
            holderEntered.withValue { $0 = true }
            Thread.sleep(forTimeInterval: 0.08)
        }
    }
    for _ in 0..<200 where !holderEntered.read({ $0 }) {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(holderEntered.read { $0 })

    // The second snapshot follows snapshot()'s ordering: budget born first, then the lock wait
    // (and, in the reader, application resolution before the lock) is charged against it.
    let secondStarted = DispatchTime.now().uptimeNanoseconds
    let secondBudget = reader.makeSnapshotBudget(startedNanoseconds: secondStarted)
    let second = Task {
        section.withLock {
            secondRemaining.withValue { $0 = secondBudget.remainingNanoseconds() }
        }
    }
    await second.value
    await holder.value

    let remaining = secondRemaining.read { $0 } ?? UInt64.max
    // 150 ms budget minus 5 ms reserve minus ~80 ms lock wait: roughly 65 ms left, never a fresh 145 ms.
    #expect(remaining < 100_000_000)
    #expect(remaining > 20_000_000)
}

@Test func accessibilityReaderDefaultsToANonNilStderrLogSink() {
    #expect(AXAccessibilityReader().testingUsesDefaultStderrLogSink)
    #expect(!AXAccessibilityReader(logSink: FakeLogSink()).testingUsesDefaultStderrLogSink)
}

@Test func accessibilityObserverRunLoopStopsAfterStopRequest() {
    let runLoop = AccessibilityObserverRunLoop()
    runLoop.stop()
    #expect(runLoop.waitForStop(timeout: .now() + .seconds(2)))
}

@Test func accessibilityChangeCenterStopFinishesOpenStreams() async {
    let center = AccessibilityChangeCenter()
    var iterator = center.makeStream(for: nil).makeAsyncIterator()

    center.stop()
    let first = await iterator.next()

    #expect(first == nil)
}

@Test func changesWithoutAccessibilityPermissionLogsAndFinishesImmediately() async {
    guard !AXIsProcessTrusted() else { return }
    let sink = FakeLogSink()
    let reader = AXAccessibilityReader(logSink: sink)

    var iterator = reader.changes(for: nil).makeAsyncIterator()
    let first = await iterator.next()

    #expect(first == nil)
    #expect(sink.records().contains { record in
        record.level == .warning &&
        record.category == "Accessibility" &&
        record.message.contains("permission")
    })
}

private final class CriticalSectionConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount = 0
    private var observedMaximum = 0

    var maximumActive: Int {
        lock.lock()
        defer { lock.unlock() }
        return observedMaximum
    }

    func enter() {
        lock.lock()
        activeCount += 1
        observedMaximum = max(observedMaximum, activeCount)
        lock.unlock()
    }

    func exit() {
        lock.lock()
        activeCount -= 1
        lock.unlock()
    }
}

@Test func accessibilityRoleMapperNormalizesKnownRolesAndPreservesUnknownsAsOther() {
    #expect(AccessibilityRoleMapper.role(rawRole: "AXButton") == .button)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXTextArea") == .textArea)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXOutline") == .list)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXTable") == .list)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXPopUpButton") == .popUpButton)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXIncrementor") == .slider)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXUnknownCustomRole") == .other)
    #expect(AccessibilityRoleMapper.role(rawRole: nil) == .other)
}

@Test func accessibilityGeometryConvertsOnlyFinitePositiveRects() {
    #expect(AccessibilityGeometry.point(from: CGPoint(x: -10.5, y: 20.25)) == Point(x: -10.5, y: 20.25))
    #expect(AccessibilityGeometry.size(from: CGSize(width: 10, height: 20)) == Size(width: 10, height: 20))
    #expect(AccessibilityGeometry.rect(
        position: CGPoint(x: 5, y: 6),
        size: CGSize(width: 10, height: 20)
    ) == Rect(x: 5, y: 6, width: 10, height: 20))
    #expect(AccessibilityGeometry.rect(
        position: CGPoint(x: CGFloat.nan, y: 6),
        size: CGSize(width: 10, height: 20)
    ) == nil)
    #expect(AccessibilityGeometry.rect(
        position: CGPoint(x: 5, y: 6),
        size: CGSize(width: 0, height: 20)
    ) == nil)
}

@Test func prunerAcceptsMailFixtureAndPreservesReferentialIntegrity() throws {
    let fixture = try loadMailSnapshot()
    let app = fixture.app
    let result = AccessibilityTreePruner.prune(
        drafts: drafts(from: fixture),
        query: AccessibilityQuery(
            maxElements: 100,
            maxDepth: 10,
            interactiveOnly: false,
            includeOffscreen: true
        ),
        app: app
    )

    #expect(result.elements.count == 45)
    #expect(!result.truncated)
    #expect(result.focusedElement == ElementID(rawValue: "e11"))
    #expect(result.elements.allSatisfy { $0.app == app })
    let ids = Set(result.elements.map(\.id))
    #expect(result.elements.allSatisfy { element in
        element.parent == nil || ids.contains(element.parent ?? element.id)
    })
}

@Test func prunerFiltersRolesInteractivityDepthAndElementCount() throws {
    let fixture = try loadMailSnapshot()
    let result = AccessibilityTreePruner.prune(
        drafts: drafts(from: fixture),
        query: AccessibilityQuery(
            maxElements: 7,
            maxDepth: 10,
            interactiveOnly: true,
            includeOffscreen: true,
            roles: [.button, .textField]
        ),
        app: fixture.app
    )

    #expect(result.elements.count == 7)
    #expect(result.truncated)
    #expect(result.elements.allSatisfy { $0.role == .button || $0.role == .textField })
    #expect(result.elements.allSatisfy { element in
        AccessibilityRoleMapper.isInteractive(rawRole: element.rawRole, actions: element.actions)
    })
    let ids = Set(result.elements.map(\.id))
    #expect(result.elements.allSatisfy { element in
        element.parent == nil || ids.contains(element.parent ?? element.id)
    })

    let shallow = AccessibilityTreePruner.prune(
        drafts: drafts(from: fixture),
        query: AccessibilityQuery(
            maxElements: 100,
            maxDepth: 1,
            interactiveOnly: false,
            includeOffscreen: true
        ),
        app: fixture.app
    )
    #expect(shallow.elements.allSatisfy { $0.depth <= 1 })
}

@Test func prunerDropsMissingFramesWhenOffscreenIsExcludedAndCapsElements() {
    let app = AppRef(bundleID: "test.app", name: "Test", pid: 99)
    let visibleWindow = draft(
        "e1",
        depth: 0,
        rawRole: "AXWindow",
        frame: Rect(x: 0, y: 0, width: 100, height: 100)
    )
    let offscreenGroup = draft(
        "e2",
        parent: "e1",
        depth: 1,
        rawRole: "AXGroup",
        frame: nil
    )
    let visibleButton = draft(
        "e3",
        parent: "e2",
        depth: 2,
        rawRole: "AXButton",
        frame: Rect(x: 1, y: 1, width: 20, height: 20),
        actions: ["AXPress"]
    )
    let zeroSized = draft(
        "e4",
        parent: "e1",
        depth: 1,
        rawRole: "AXStaticText",
        frame: Rect(x: 0, y: 0, width: 0, height: 10)
    )

    let result = AccessibilityTreePruner.prune(
        drafts: [visibleWindow, offscreenGroup, visibleButton, zeroSized],
        query: AccessibilityQuery(
            maxElements: 1,
            maxDepth: 5,
            interactiveOnly: false,
            includeOffscreen: false
        ),
        app: app
    )

    #expect(result.elements.count == 1)
    #expect(result.elements.first?.id == ElementID(rawValue: "e1"))
    #expect(result.truncated)

    let unfiltered = AccessibilityTreePruner.prune(
        drafts: [visibleWindow, offscreenGroup, visibleButton, zeroSized],
        query: AccessibilityQuery(
            maxElements: 10,
            maxDepth: 5,
            interactiveOnly: false,
            includeOffscreen: true
        ),
        app: app
    )
    #expect(unfiltered.elements.count == 4)
    let unfilteredButton = unfiltered.elements.first { $0.id == ElementID(rawValue: "e3") }
    #expect(unfilteredButton?.parent == ElementID(rawValue: "e2"))

    let interactiveOnly = AccessibilityTreePruner.prune(
        drafts: [visibleWindow, offscreenGroup, visibleButton, zeroSized],
        query: AccessibilityQuery(
            maxElements: 10,
            maxDepth: 5,
            interactiveOnly: true,
            includeOffscreen: true
        ),
        app: app
    )
    #expect(interactiveOnly.elements.count == 1)
    #expect(interactiveOnly.elements.first?.id == ElementID(rawValue: "e3"))
    #expect(interactiveOnly.elements.first?.parent == nil)
}

private func drafts(from snapshot: AccessibilitySnapshot) -> [AccessibilityDraftElement] {
    snapshot.elements.map { element in
        AccessibilityDraftElement(
            id: element.id,
            parent: element.parent,
            depth: element.depth,
            rawRole: element.rawRole,
            subrole: element.subrole,
            title: element.title,
            label: element.label,
            value: element.value,
            placeholder: element.placeholder,
            help: element.help,
            frame: element.frame,
            isEnabled: element.isEnabled,
            isFocused: element.isFocused,
            isSelected: element.isSelected,
            actions: element.actions
        )
    }
}

private func draft(
    _ id: String,
    parent: String? = nil,
    depth: Int,
    rawRole: String,
    frame: Rect?,
    actions: [String] = []
) -> AccessibilityDraftElement {
    AccessibilityDraftElement(
        id: ElementID(rawValue: id),
        parent: parent.map(ElementID.init(rawValue:)),
        depth: depth,
        rawRole: rawRole,
        frame: frame,
        actions: actions
    )
}

private func loadMailSnapshot() throws -> AccessibilitySnapshot {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(
        AccessibilitySnapshot.self,
        from: Data(contentsOf: fixtureURL("ax-mail.json"))
    )
}

private func fixtureURL(_ name: String) -> URL {
    var url = URL(fileURLWithPath: String(describing: #filePath))
    while url.lastPathComponent != "Tests" && url.pathComponents.count > 1 {
        url.deleteLastPathComponent()
    }
    return url.appendingPathComponent("Fixtures").appendingPathComponent(name)
}
