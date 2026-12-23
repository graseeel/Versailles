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
    let app = AppRef(bundleID: "test.app", name: "Test", pid: 42)

    // 150 ms budget minus 5 ms post-processing reserve = 145 ms usable budget.
    // Case 1: 20 ms resolve + 60 ms lock wait = 65 ms remaining.
    // Case 2: 0 ms resolve + 60 ms lock wait = 85 ms remaining (lock wait alone is charged).
    // Case 3: 0 ms resolve + 145 ms lock wait = exhausted (0 ns remaining, nil timeout).
    let cases: [(resolveNanos: UInt64, lockWaitNanos: UInt64, expectedRemaining: UInt64, expectedExhausted: Bool)] = [
        (20_000_000, 60_000_000, 65_000_000, false),
        (0, 60_000_000, 85_000_000, false),
        (0, 145_000_000, 0, true),
    ]

    for testCase in cases {
        let start: UInt64 = 1_000_000_000
        let clock = ManualNanosecondClock(initialNanoseconds: start)
        let reader = AXAccessibilityReader(
            snapshotTimeBudgetMilliseconds: 150,
            nowNanoseconds: { clock.now }
        )

        let holderEntered = AsyncLatch()
        let holderDone = AsyncLatch()
        let resolveFinished = DispatchSemaphore(value: 0)

        // Hold the real snapshot lock on a dedicated OS thread so NSLock affinity is preserved.
        // The task below blocks a Swift pool thread on this lock, so the holder lets go on its own:
        // releasing it from the test would need a second pool thread, which may not exist.
        let holder = Thread {
            reader.testingWithSnapshotLock {
                holderEntered.open()
                // snapshotStartedNanos is captured and resolve() has charged its virtual time;
                // charge the lock wait while the lock is still held.
                resolveFinished.wait()
                clock.advance(by: testCase.lockWaitNanos)
            }
            holderDone.open()
        }
        holder.start()
        await holderEntered.wait()

        let observed = Task { () -> (started: UInt64, remaining: UInt64, exhausted: Bool, timeout: Float?) in
            await reader.withSnapshotBudget(resolve: {
                clock.advance(by: testCase.resolveNanos)
                resolveFinished.signal()
                return app
            }) { _, budget, snapshotStartedNanos in
                (
                    started: snapshotStartedNanos,
                    remaining: budget.remainingNanoseconds(),
                    exhausted: budget.isExhausted(),
                    timeout: budget.timeoutSeconds(defaultTimeout: 0.08)
                )
            }
        }

        let result = await observed.value
        await holderDone.wait()

        #expect(result.started == start)
        #expect(result.remaining == testCase.expectedRemaining)
        #expect(result.exhausted == testCase.expectedExhausted)
        if testCase.expectedExhausted {
            #expect(result.timeout == nil)
        } else {
            #expect(result.timeout != nil)
        }
    }
}

private final class ManualNanosecondClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UInt64

    init(initialNanoseconds: UInt64) {
        self.current = initialNanoseconds
    }

    var now: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by nanoseconds: UInt64) {
        lock.lock()
        current += nanoseconds
        lock.unlock()
    }
}

private final class AsyncLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume()
        }
    }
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
    #expect(shallow.elements.allSatisfy { $0.depth <= 1 || $0.id == shallow.focusedElement })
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

/// Keys need an approved focused element, so no filter or limit may hide it.
@Test(arguments: [
    AccessibilityQuery(maxElements: 2, maxDepth: 5, interactiveOnly: false, includeOffscreen: true),
    AccessibilityQuery(maxElements: 9, maxDepth: 5, interactiveOnly: false, includeOffscreen: false),
    AccessibilityQuery(maxElements: 9, maxDepth: 5, interactiveOnly: true, includeOffscreen: true),
    AccessibilityQuery(maxElements: 9, maxDepth: 1, interactiveOnly: false, includeOffscreen: true),
    AccessibilityQuery(maxElements: 9, maxDepth: 5, interactiveOnly: false, includeOffscreen: true, roles: [.button]),
])
func prunerAlwaysKeepsTheFocusedElement(_ query: AccessibilityQuery) {
    let frame = Rect(x: 0, y: 0, width: 10, height: 10)
    var all = (1...4).map {
        AccessibilityDraftElement(
            id: ElementID(rawValue: "e\($0)"), parent: nil, depth: 1, rawRole: "AXButton", frame: frame
        )
    }
    all.append(AccessibilityDraftElement(
        id: ElementID(rawValue: "e5"), parent: ElementID(rawValue: "e4"), depth: 3, rawRole: "AXStaticText",
        isFocused: true
    ))

    let result = AccessibilityTreePruner.prune(drafts: all, query: query, app: AppRef(bundleID: nil, name: "App", pid: 1))

    #expect(result.focusedElement == ElementID(rawValue: "e5"))
    #expect(result.elements.last?.id == ElementID(rawValue: "e5"))
    // It only takes another element's place when there is no room left.
    #expect(result.elements.count == min(5, query.maxElements))
}

/// A container can say it is focused too; the application's own answer wins, even for an element that does
/// not say so itself.
@Test func prunerPrefersTheFocusNamedByTheApplication() {
    let all = ["e1", "e2"].map {
        AccessibilityDraftElement(
            id: ElementID(rawValue: $0), parent: nil, depth: 0, rawRole: "AXGroup", isFocused: $0 == "e1"
        )
    }

    let result = AccessibilityTreePruner.prune(
        drafts: all,
        query: AccessibilityQuery(maxElements: 9, maxDepth: 5, interactiveOnly: false, includeOffscreen: true),
        app: AppRef(bundleID: nil, name: "App", pid: 1),
        focusedID: ElementID(rawValue: "e2")
    )

    #expect(result.focusedElement == ElementID(rawValue: "e2"))
    #expect(result.elements.last?.isFocused == true)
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

// R4: once AXPerformAction was sent, only "action unsupported" proves the app refused.

@Test func performAnswerAfterSendingOnlyCountsUnsupportedAsARefusal() {
    let element = ElementID(rawValue: "ax-pin-1")
    func answer(_ error: AXError) -> any Error {
        AccessibilityActionAnswer.error(after: error, action: "AXPress", element: element)
    }

    #expect(answer(.actionUnsupported) as? VersaillesError == .unsupported("AX perform action AXPress is unsupported"))
    #expect(answer(.cannotComplete) as? VersaillesError == .timeout)
    #expect(answer(.apiDisabled) as? VersaillesError == .permissionDenied(.accessibility))
    for error in [AXError.invalidUIElement, .failure, .illegalArgument, .notImplemented, .attributeUnsupported] {
        #expect(
            answer(error) as? AccessibilityActionError == .unconfirmed(element, action: "AXPress"),
            "AXError \(error.rawValue)"
        )
    }
}

/// 20/12/2026: a timeout is never repeated, so actions wait longer than reads.
@Test func actionsWaitLongerForTheAppThanReads() {
    let reader = AXAccessibilityReader(logSink: FakeLogSink())
    #expect(abs(reader.testingMessagingTimeout - 0.08) < 0.0001)
    #expect(abs(reader.testingActionMessagingTimeout - 0.4) < 0.0001)
}

// C: "cannot complete" before the action was sent is a plain failure; after it, it may
// have worked. Only the question before the action can tell the two apart.

@Test func cannotCompleteBeforeTheActionIsSentIsNotSentNotATimeout() {
    let element = ElementID(rawValue: "ax-pin-1")
    #expect(
        AccessibilityActionAnswer.notSent(after: .cannotComplete, action: "AXPress", element: element)
            == .notSent(element, action: "AXPress")
    )
    // Every other error before the action keeps its usual reading.
    for error in [AXError.invalidUIElement, .actionUnsupported, .apiDisabled, .failure, .illegalArgument] {
        #expect(AccessibilityActionAnswer.notSent(after: error, action: "AXPress", element: element) == nil)
    }
    // After the action was sent, the doubt is real and stays on the safe side.
    #expect(
        AccessibilityActionAnswer.error(after: .cannotComplete, action: "AXPress", element: element)
            as? VersaillesError == .timeout
    )
}

// N7: the focused element is compared with the approved one before text goes in.

private func approvedField(frame: Rect = Rect(x: 100, y: 220, width: 120, height: 24), title: String = "Assunto") -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: "e3"),
        role: .textField,
        rawRole: "AXTextField",
        title: title,
        frame: frame,
        app: AppRef(bundleID: "test.app", name: "Test", pid: 42)
    )
}

@Test func theFocusedElementThatIsTheApprovedOneMatches() {
    var live = approvedField()
    live.id = ElementID(rawValue: "other-id")
    live.value = "texto que já estava lá"
    live.isFocused = true
    #expect(AXTextInsertionPolicy.focusMismatch(approved: approvedField(), live: live, livePID: 42) == nil)
}

@Test func aDifferentFocusedElementIsNotTheApprovedOne() {
    #expect(AXTextInsertionPolicy.focusMismatch(
        approved: approvedField(), live: approvedField(title: "Senha"), livePID: 42
    ) == "title")
    #expect(AXTextInsertionPolicy.focusMismatch(
        approved: approvedField(),
        live: approvedField(frame: Rect(x: 100, y: 500, width: 120, height: 24)),
        livePID: 42
    ) == "position")
    // Same look, another process.
    #expect(AXTextInsertionPolicy.focusMismatch(approved: approvedField(), live: approvedField(), livePID: 43) == "application")
}

@Test func anApprovedFieldWithoutAnApplicationNeverMatches() {
    var field = approvedField()
    field.app = nil
    #expect(AXTextInsertionPolicy.focusMismatch(approved: field, live: field, livePID: 42) == "application")
}

/// Browsers and file windows give a tab as a radio button of the tab subrole: it is a tab, not an option to pick.
@Test func aRadioButtonOfTheTabSubroleIsATab() {
    #expect(AccessibilityRoleMapper.role(rawRole: "AXRadioButton", subrole: "AXTabButton") == .tab)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXRadioButton", subrole: nil) == .radio)
    #expect(AccessibilityRoleMapper.role(rawRole: "AXRadioButton") == .radio)
}

/// A page big enough to spend the whole reading budget on its tree still comes back with the window's name.
@Test func aTreeThatSpendsTheBudgetLeavesTheWindowItsName() {
    let clock = ManualNanosecondClock(initialNanoseconds: 1_000)
    let budget = AccessibilityTimeBudget(limitNanoseconds: 100_000_000, nowNanoseconds: { clock.now })
    let read = AXAccessibilityReader.nameThenTree(
        budget: budget,
        name: { budget.isExhausted() ? nil : "Results - Site" },
        tree: { clock.advance(by: 200_000_000) })
    #expect(read.named.title == "Results - Site")
    #expect(!read.named.cut)
    #expect(budget.isExhausted())
}
