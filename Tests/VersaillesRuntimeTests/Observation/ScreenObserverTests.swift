import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
// Restricted imports: importing all of WinSDK would shadow Foundation.UUID.
import func WinSDK.GetCurrentThread
import func WinSDK.QueryThreadCycleTime
#endif
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform

/// Continuation-based manual gate with zero polling and immediate cancellation support.
private final class ManualGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [UUID: CheckedContinuation<Result<Void, Error>, Never>] = [:]

    func wait() async throws {
        let id = UUID()
        let result: Result<Void, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Result<Void, Error>, Never>) in
                lock.lock()
                if isOpen {
                    lock.unlock()
                    continuation.resume(returning: .success(()))
                    return
                }
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(returning: .failure(CancellationError()))
                    return
                }
                waiters[id] = continuation
                lock.unlock()
            }
        } onCancel: {
            cancel(id: id)
        }
        try result.get()
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()
        for continuation in pending {
            continuation.resume(returning: .success(()))
        }
    }

    private func cancel(id: UUID) {
        lock.lock()
        let continuation = waiters.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(returning: .failure(CancellationError()))
    }
}


/// Deterministic observer clock. Sleepers complete only when the test advances virtual time.
private final class ManualObservationClock: ObservationClock, @unchecked Sendable {
    private final class SleepWaiter: @unchecked Sendable {
        typealias SleepResult = Result<Void, Error>

        private let lock = NSLock()
        private var continuation: CheckedContinuation<SleepResult, Never>?
        private var storedResult: SleepResult?

        func wait() async -> SleepResult {
            await withCheckedContinuation { continuation in
                lock.lock()
                if let storedResult {
                    lock.unlock()
                    continuation.resume(returning: storedResult)
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }
        }

        func complete(_ result: SleepResult) {
            lock.lock()
            guard storedResult == nil else {
                lock.unlock()
                return
            }
            storedResult = result
            let attachedContinuation = continuation
            continuation = nil
            lock.unlock()
            attachedContinuation?.resume(returning: result)
        }
    }

    private let lock = NSLock()
    private let origin = ContinuousClock().now
    private var elapsed: Duration = .zero
    private var sleepers: [UUID: (deadline: Duration, waiter: SleepWaiter)] = [:]

    var now: ContinuousClock.Instant {
        lock.lock()
        defer { lock.unlock() }
        return origin + elapsed
    }

    func sleep(for duration: Duration) async throws {
        let waiter = SleepWaiter()
        let id = UUID()
        let effectiveDuration = duration > .zero ? duration : .zero
        if registerSleep(id: id, waiter: waiter, duration: effectiveDuration) {
            waiter.complete(.success(()))
        }

        let result = await withTaskCancellationHandler {
            await waiter.wait()
        } onCancel: {
            cancelSleep(id: id, waiter: waiter)
        }
        try result.get()
    }

    func advance(by duration: Duration) {
        lock.lock()
        elapsed += duration
        var due: [SleepWaiter] = []
        for (id, sleeper) in sleepers where sleeper.deadline <= elapsed {
            sleepers.removeValue(forKey: id)
            due.append(sleeper.waiter)
        }
        lock.unlock()
        for waiter in due {
            waiter.complete(.success(()))
        }
    }

    func sleeperCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }

    private func registerSleep(id: UUID, waiter: SleepWaiter, duration: Duration) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard duration > .zero else { return true }
        sleepers[id] = (deadline: elapsed + duration, waiter: waiter)
        return false
    }

    private func cancelSleep(id: UUID, waiter: SleepWaiter) {
        lock.lock()
        sleepers.removeValue(forKey: id)
        lock.unlock()
        waiter.complete(.failure(CancellationError()))
    }
}

private final class ControlledAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    private let lock = NSLock()
    private var snapshots: [AccessibilitySnapshot]
    private var snapshotCallCount = 0
    private var changeContinuations: [UUID: AsyncStream<AccessibilityChange>.Continuation] = [:]
    private var changeStreamStartedCount = 0
    private var changeStreamTerminatedCount = 0
    private let snapshotHook: @Sendable (Int) async throws -> Void
    private let frontmostHook: @Sendable () async throws -> Void
    private let frontmost: AppRef?

    init(
        snapshots: [AccessibilitySnapshot],
        frontmost: AppRef? = nil,
        snapshotHook: @escaping @Sendable (Int) async throws -> Void = { _ in },
        frontmostHook: @escaping @Sendable () async throws -> Void = { }
    ) {
        self.snapshots = snapshots
        self.frontmost = frontmost
        self.snapshotHook = snapshotHook
        self.frontmostHook = frontmostHook
    }

    func setSnapshots(_ newSnapshots: [AccessibilitySnapshot]) {
        locked {
            snapshots = newSnapshots
        }
    }

    func snapshotCount() -> Int {
        locked { snapshotCallCount }
    }

    func changeStreamCount() -> Int {
        locked { changeStreamStartedCount }
    }

    func changeTerminatedCount() -> Int {
        locked { changeStreamTerminatedCount }
    }

    func emitChange(_ change: AccessibilityChange) {
        let continuations = locked { Array(changeContinuations.values) }
        for continuation in continuations {
            continuation.yield(change)
        }
    }

    func frontmostApplication() async throws -> AppRef? {
        try await frontmostHook()
        if let frontmost { return frontmost }
        return locked { snapshots.first?.app }
    }

    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        _ = query
        let selection: (call: Int, snapshot: AccessibilitySnapshot?) = locked {
            snapshotCallCount += 1
            guard !snapshots.isEmpty else { return (snapshotCallCount, nil) }
            let index = min(snapshotCallCount - 1, snapshots.count - 1)
            return (snapshotCallCount, snapshots[index])
        }
        try await snapshotHook(selection.call)
        guard let snapshot = selection.snapshot else {
            throw VersaillesError.invalidInput("controlled accessibility reader has no snapshot")
        }
        return snapshot
    }

    func element(at point: Point) async throws -> ScreenElement? {
        _ = point
        return nil
    }

    func perform(_ actionName: String, on element: ElementID) async throws {
        _ = actionName
        _ = element
    }

    func setValue(_ value: String, on element: ElementID) async throws {
        _ = value
        _ = element
    }

    func focus(_ element: ElementID) async throws {
        _ = element
    }

    func focusedElement(in app: AppRef?) async throws -> ScreenElement? {
        _ = app
        return nil
    }

    func press(_ key: KeyCombo) async throws -> Bool {
        _ = key
        return false
    }

    func openApplication(named name: String) async throws -> Bool {
        _ = name
        return false
    }

    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        _ = app
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            lock.lock()
            changeContinuations[id] = continuation
            changeStreamStartedCount += 1
            lock.unlock()
            continuation.onTermination = { @Sendable _ in
                self.lock.lock()
                if self.changeContinuations.removeValue(forKey: id) != nil {
                    self.changeStreamTerminatedCount += 1
                }
                self.lock.unlock()
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

private final class ControlledScreenSource: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var frameContinuations: [UUID: AsyncThrowingStream<ScreenFrame, Error>.Continuation] = [:]
    private var streamStartedCount = 0
    private var streamTerminatedCount = 0
    private var activityLevels: [CaptureActivity] = []
    private var configurations: [CaptureConfiguration] = []
    private var oneShotFrame: ScreenFrame?
    private var captureCallCount = 0
    private var activityCompletionCount = 0
    private let activityHook: @Sendable (CaptureActivity) async -> Void

    init(activityHook: @escaping @Sendable (CaptureActivity) async -> Void = { _ in }) {
        self.activityHook = activityHook
    }

    func setOneShotFrame(_ frame: ScreenFrame?) {
        locked {
            oneShotFrame = frame
        }
    }

    func activities() -> [CaptureActivity] {
        locked { activityLevels }
    }

    func activityCompletions() -> Int {
        locked { activityCompletionCount }
    }

    func frameStreamStartedCount() -> Int {
        locked { streamStartedCount }
    }

    func frameStreamTerminatedCount() -> Int {
        locked { streamTerminatedCount }
    }

    func activeFrameStreamCount() -> Int {
        locked { frameContinuations.count }
    }

    func streamConfigurations() -> [CaptureConfiguration] {
        locked { configurations }
    }

    func oneShotCaptureCount() -> Int {
        locked { captureCallCount }
    }

    func emitFrame(_ frame: ScreenFrame) {
        let continuations = locked { Array(frameContinuations.values) }
        for continuation in continuations {
            continuation.yield(frame)
        }
    }

    func displays() async throws -> [DisplayInfo] {
        []
    }

    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        _ = config
        let frame = locked {
            captureCallCount += 1
            return oneShotFrame
        }
        guard let frame else {
            throw VersaillesError.invalidInput("controlled screen source has no one-shot frame")
        }
        return frame
    }

    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        let id = UUID()
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            lock.lock()
            frameContinuations[id] = continuation
            streamStartedCount += 1
            configurations.append(config)
            lock.unlock()
            continuation.onTermination = { @Sendable _ in
                self.lock.lock()
                if self.frameContinuations.removeValue(forKey: id) != nil {
                    self.streamTerminatedCount += 1
                }
                self.lock.unlock()
            }
        }
    }

    func setActivity(_ level: CaptureActivity) async {
        locked {
            activityLevels.append(level)
        }
        await activityHook(level)
        locked {
            activityCompletionCount += 1
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

private func makeApp(
    _ name: String,
    pid: Int32,
    bundleID: String? = nil
) -> AppRef {
    AppRef(bundleID: bundleID, name: name, pid: pid)
}

private func makeElement(
    _ rawID: String,
    role: ElementRole = .button,
    rawRole: String = "AXButton",
    subrole: String? = nil,
    title: String? = nil,
    label: String? = nil,
    value: String? = nil,
    placeholder: String? = nil,
    help: String? = nil,
    frame: Rect? = nil,
    isFocused: Bool = false,
    actions: [String] = ["AXPress"],
    parent: ElementID? = nil,
    depth: Int = 0,
    app: AppRef? = nil
) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: rawID),
        role: role,
        rawRole: rawRole,
        subrole: subrole,
        title: title,
        label: label,
        value: value,
        placeholder: placeholder,
        help: help,
        frame: frame,
        isFocused: isFocused,
        actions: actions,
        parent: parent,
        depth: depth,
        app: app
    )
}

private func makeSnapshot(
    app: AppRef,
    elements: [ScreenElement],
    focusedElement: ElementID? = nil,
    windowTitle: String? = nil
) -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: app,
        windowTitle: windowTitle,
        elements: elements,
        capturedAt: Date(),
        focusedElement: focusedElement
    )
}

private func makeImage() -> ImagePayload {
    ImagePayload(data: Data([0xFF]), mimeType: "image/jpeg", pixelWidth: 1, pixelHeight: 1)
}

private func makeFrame(
    id: UInt64,
    changeRatio: Double?,
    capturedAt: Date = Date()
) -> ScreenFrame {
    ScreenFrame(
        id: id,
        display: DisplayID(rawValue: 1),
        capturedAt: capturedAt,
        frameInPoints: Rect(x: 0, y: 0, width: 1, height: 1),
        scale: 1,
        image: makeImage(),
        changeRatio: changeRatio
    )
}

private func makeConfiguration(
    settleTimeout: Duration = .milliseconds(30),
    idleStopDelay: Duration = .milliseconds(30),
    frameSettleQuietWindow: Duration = .milliseconds(5),
    ownProcessID: Int32? = -1,
    ownBundleIdentifiers: Set<String> = []
) -> ScreenObserverConfiguration {
    var configuration = ScreenObserverConfiguration(
        settleTimeout: settleTimeout,
        frameSettleQuietWindow: frameSettleQuietWindow,
        idleStopDelay: idleStopDelay,
        ownProcessID: ownProcessID,
        ownBundleIdentifiers: ownBundleIdentifiers,
        // These tests count the observation's own readings; the whole-page reading for suspicious instructions
        // (one more per document) has its own tests (`PageInstructionScanTests`).
        pageScanQuery: nil
    )
    // These tests exercise the frame stream, which is off unless asked for.
    configuration.streamsFrames = true
    return configuration
}

private func waitUntil(
    _ description: String,
    timeout: Duration = .seconds(60),
    condition: @escaping @Sendable () async -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline, !Task.isCancelled {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(2))
    }
    if await !condition() {
        Issue.record("Timed out waiting for \(description)")
    }
}

/// Times CPU-bound workloads for the scaling tests without the two noise sources that made
/// wall-clock ratios flaky on loaded machines:
/// - preemption: each run is timed with the measuring thread's own CPU clock, and the workloads
///   are interleaved round by round, each keeping its fastest round (noise only ever adds time);
/// - core type: on Apple silicon an efficiency core needs about twice the CPU time of a
///   performance core, and one workload landing only on efficiency cores looked like a 3x step.
///   The rounds run on a dedicated user-interactive thread, which macOS keeps on performance
///   cores, so every workload is timed on the same kind of core. Linux ignores the QoS.
/// The workloads must be synchronous: an `await` would move the work off the measured thread.
func fastestThreadCPUTimes(
    rounds: Int = 7,
    _ workloads: [@Sendable () -> Void]
) async -> [Duration] {
    await withCheckedContinuation { continuation in
        let thread = Thread {
            func threadCPUTime() -> Duration {
#if os(Windows)
                // GetThreadTimes ticks at ~15.6 ms, too coarse for these workloads (they
                // would measure 0 and pass vacuously). Thread cycle counts are fine-grained;
                // the scaling checks only use ratios, so the unit does not matter.
                var cycles: UInt64 = 0
                // A failed call would leave zeros and make every scaling check pass vacuously.
                precondition(QueryThreadCycleTime(GetCurrentThread(), &cycles), "thread CPU clock unavailable") // portable-allow-trap: test helper, must not measure with a dead clock
                return .nanoseconds(Int64(cycles))
#else
                var spec = timespec()
                // A failed call would leave zeros and make every scaling check pass vacuously.
                precondition(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec) == 0, "thread CPU clock unavailable") // portable-allow-trap: test helper, must not measure with a dead clock
                return .seconds(Int64(spec.tv_sec)) + .nanoseconds(Int64(spec.tv_nsec))
#endif
            }
            for workload in workloads { workload() } // warm-up
            var fastest = Array(repeating: Duration.seconds(Int64.max), count: workloads.count)
            for _ in 0..<rounds {
                for (index, workload) in workloads.enumerated() {
                    let start = threadCPUTime()
                    workload()
                    fastest[index] = min(fastest[index], threadCPUTime() - start)
                }
            }
            continuation.resume(returning: fastest)
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}

@Suite("ScreenObserver", .timeLimit(.minutes(5)))
struct ScreenObserverTests {
    @Test func prefetchDoesNotBlockAndCurrentReusesTheInflightThenCachedSnapshot() async throws {
        let app = makeApp("Editor", pid: 100)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let hook: @Sendable (Int) async throws -> Void = { _ in
            try await gate.wait()
        }
        let reader = ControlledAccessibilityReader(snapshots: [snapshot], snapshotHook: hook)
        let screen = ControlledScreenSource()
        // The cached snapshot is reusable for `snapshotReuseWindow` (500 ms) of observer-clock
        // time. On the real clock a loaded CI runner can stall this test for longer than that
        // between the first and the second `currentDetailedObservation`, and the second call
        // then legitimately re-snapshots (generation 2). A manual clock that never advances
        // keeps the snapshot inside the window no matter how long the runner stalls.
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: screen,
            configuration: makeConfiguration(),
            observationClock: clock
        )

        await observer.beginActiveObservation()
        await waitUntil("prefetch snapshot to start") {
            reader.snapshotCount() == 1
        }
        #expect(reader.snapshotCount() == 1)
        #expect(await observer.currentGeneration() == 0)
        #expect(screen.frameStreamStartedCount() == 1)
        await waitUntil("active capture activity") {
            screen.activities() == [.active]
        }

        let currentTask = Task {
            try await observer.currentDetailedObservation()
        }
        await waitUntil("current caller to join the inflight prefetch") {
            await observer.testingInflightInterestCount() == 1
        }
        #expect(reader.snapshotCount() == 1)

        gate.open()
        let first = try await currentTask.value
        #expect(first.generation == 1)
        #expect(first.measurement.kind == .prefetch)
        #expect(reader.snapshotCount() == 1)

        let second = try await observer.currentDetailedObservation()
        #expect(second.generation == 1)
        #expect(second.measurement.reusedSnapshot)
        #expect(reader.snapshotCount() == 1)
        await observer.stop()
    }

    @Test func generationInvalidationRejectsStaleElementReferences() async throws {
        let app = makeApp("Editor", pid: 101)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let reader = ControlledAccessibilityReader(snapshots: [snapshot])
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        let first = try await observer.currentDetailedObservation()
        try await observer.validateElementReferences(in: action, generation: first.generation)

        let second = try await observer.reobserveDetailed(after: action)
        #expect(second.generation == first.generation + 1)
        #expect(second.update.elementsInvalidated)
        #expect(second.measurement.settleEvidence == .timeout)

        do {
            try await observer.validateElementReferences(in: action, generation: first.generation)
            Issue.record("Expected the old generation to be rejected")
        } catch let error as ScreenObserverError {
            guard case let .staleElementReference(element, referenceGeneration, currentGeneration) = error else {
                Issue.record("Unexpected ScreenObserverError: \(error)")
                return
            }
            #expect(element == ElementID(rawValue: "e1"))
            #expect(referenceGeneration == first.generation)
            #expect(currentGeneration == second.generation)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        try await observer.validateElementReferences(in: action, generation: second.generation)
        await observer.stop()
    }

    @Test func settlementUsesPostActionReducedFrameDiff() async throws {
        let app = makeApp("Editor", pid: 102)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let reader = ControlledAccessibilityReader(snapshots: [snapshot])
        let screen = ControlledScreenSource()
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: screen,
            configuration: makeConfiguration(
                settleTimeout: .seconds(5),
                frameSettleQuietWindow: .milliseconds(5)
            ),
            observationClock: clock
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let reobserveTask = Task {
            try await observer.reobserveDetailed(after: action)
        }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }

        screen.emitFrame(makeFrame(id: 1, changeRatio: 0.5))
        await waitUntil("unstable frame to reset the quiet window") {
            await observer.testingSettleWaiterVersions() == [1]
        }
        screen.emitFrame(makeFrame(id: 2, changeRatio: 0.001))
        await waitUntil("quiet window sleeper registration") {
            clock.sleeperCount() == 2
        }
        clock.advance(by: .milliseconds(5))

        let observation = try await reobserveTask.value
        guard case let .frameDiff(changeRatio)? = observation.measurement.settleEvidence else {
            Issue.record("Expected frame-diff settlement, got \(String(describing: observation.measurement.settleEvidence))")
            await observer.stop()
            return
        }
        #expect(changeRatio == 0.001)
        #expect(observation.update.changeRatio == 0.001)
        #expect(observation.update.image != nil)
        #expect(observation.measurement.settleDuration != nil)
        await observer.stop()
    }


    @Test func oneEarlyStableFrameSettlesAtTheQuietDeadlineWithoutWaitingForAnotherFrame() async throws {
        let app = makeApp("Editor", pid: 307)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let screen = ControlledScreenSource()
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: makeConfiguration(
                settleTimeout: .seconds(5),
                frameSettleQuietWindow: .milliseconds(25)
            ),
            observationClock: clock
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let reobserveTask = Task {
            try await observer.reobserveDetailed(after: action)
        }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        screen.emitFrame(makeFrame(id: 1, changeRatio: 0.001))
        await waitUntil("quiet window sleeper registration") {
            clock.sleeperCount() == 2
        }
        clock.advance(by: .milliseconds(25))

        let observation = try await reobserveTask.value
        #expect(observation.measurement.settleEvidence == .frameDiff(changeRatio: 0.001))
        await observer.stop()
    }

    @Test func settlementUsesPostActionAccessibilityNotification() async throws {
        let app = makeApp("Editor", pid: 103)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let reader = ControlledAccessibilityReader(snapshots: [snapshot])
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .seconds(5)),
            observationClock: clock
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let reobserveTask = Task {
            try await observer.reobserveDetailed(after: action)
        }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        reader.emitChange(AccessibilityChange(kind: .valueChanged, app: app, at: Date()))

        let observation = try await reobserveTask.value
        #expect(observation.measurement.settleEvidence == .accessibilityChange(kind: .valueChanged))
        #expect(observation.measurement.settleDuration != nil)
        await observer.stop()
    }

    @Test func settlementHonorsTheConfiguredTimeCeiling() async throws {
        let app = makeApp("Editor", pid: 104)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        _ = try await observer.currentDetailedObservation()
        let observation = try await observer.reobserveDetailed(after: action)
        #expect(observation.measurement.settleEvidence == .timeout)
        #expect(observation.measurement.settleDuration != nil)
        await observer.stop()
    }

    @Test func idleObservationDropsActivityThenStopsTheFrameStream() async throws {
        let app = makeApp("Editor", pid: 105)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let reader = ControlledAccessibilityReader(snapshots: [snapshot])
        let screen = ControlledScreenSource()
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: screen,
            configuration: makeConfiguration(idleStopDelay: .milliseconds(25)),
            observationClock: clock
        )

        await observer.beginActiveObservation()
        await waitUntil("frame stream startup") {
            screen.frameStreamStartedCount() == 1
        }
        await waitUntil("prefetch frontmost timeout cleanup") {
            clock.sleeperCount() == 0
        }
        // The app in front is subscribed to without making the caller wait.
        await waitUntil("accessibility monitor startup") {
            reader.changeStreamCount() == 1
        }
        await observer.endActiveObservation()
        await waitUntil("ordered active then idle capture activity") {
            screen.activities() == [.active, .idle]
        }
        await waitUntil("idle stop sleeper registration") {
            clock.sleeperCount() == 1
        }
        #expect(screen.frameStreamTerminatedCount() == 0)

        clock.advance(by: .milliseconds(25))
        await waitUntil("frame stream termination after the idle delay") {
            screen.frameStreamTerminatedCount() == 1
        }
        #expect(screen.activeFrameStreamCount() == 0)
        await waitUntil("accessibility monitor termination") {
            reader.changeTerminatedCount() == 1
        }
        await observer.stop()
    }

    @Test func metadataCarriesFocusedElementOwnershipSecurityAndScreenTextProvenance() async throws {
        let safari = makeApp("Safari", pid: 201, bundleID: "com.apple.Safari")
        let versailles = makeApp("Versailles", pid: 4242, bundleID: "dev.versailles.app")
        let ownElement = makeElement(
            "e-own",
            role: .textArea,
            rawRole: "AXTextArea",
            title: "Versailles confirmation text",
            app: versailles
        )
        let secureElement = makeElement(
            "e-secure",
            role: .textField,
            rawRole: "AXSecureTextField",
            value: "••••",
            isFocused: true,
            actions: [],
            app: safari
        )
        let normalElement = makeElement("e-normal", title: "Continue", app: safari)
        let focusedID = ElementID(rawValue: "e-secure")
        let snapshot = makeSnapshot(
            app: safari,
            elements: [ownElement, secureElement, normalElement],
            focusedElement: focusedID,
            windowTitle: "Account settings"
        )
        let reader = ControlledAccessibilityReader(snapshots: [snapshot], frontmost: safari)
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(
                ownProcessID: 4242,
                ownBundleIdentifiers: ["dev.versailles.app"]
            )
        )

        let observation = try await observer.currentDetailedObservation()
        let metadata = observation.metadata
        #expect(metadata.focusedApp == safari)
        #expect(metadata.focusedElement?.id == focusedID)
        #expect(metadata.focusedElement?.owner == safari)
        #expect(metadata.focusedElement?.rawRole == "AXSecureTextField")
        #expect(metadata.focusedElement?.isSecure == true)
        #expect(metadata.elementOwners[ElementID(rawValue: "e-own")] == versailles)
        #expect(metadata.elementOwners[focusedID] == safari)
        #expect(metadata.secureElementIDs.contains(focusedID))
        #expect(metadata.focusedElementIsSecure)
        #expect(metadata.ownVersaillesElementIDs.contains(ElementID(rawValue: "e-own")))
        #expect(metadata.containsScreenReadText)
        #expect(metadata.screenTextSource == nil)

        let emittedIDs = Set(observation.update.snapshot.elements.map(\.id))
        #expect(!emittedIDs.contains(ElementID(rawValue: "e-own")))
        #expect(emittedIDs.contains(focusedID))
        #expect(observation.update.snapshot.focusedElement == focusedID)
        await observer.stop()
    }

    @Test func ownVersaillesOnlySnapshotIsElidedFromThePlannerFacingSnapshot() async throws {
        let versailles = makeApp("Versailles", pid: 4242, bundleID: "dev.versailles.app")
        let focusedID = ElementID(rawValue: "e-own")
        let ownElement = makeElement(
            "e-own",
            role: .textField,
            rawRole: "AXTextField",
            title: "Hidden confirmation label",
            isFocused: true
        )
        let snapshot = makeSnapshot(
            app: versailles,
            elements: [ownElement],
            focusedElement: focusedID,
            windowTitle: "Confirm action"
        )
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(
                ownProcessID: 4242,
                ownBundleIdentifiers: ["dev.versailles.app"]
            )
        )

        let observation = try await observer.currentDetailedObservation()
        #expect(observation.update.snapshot.elements.isEmpty)
        #expect(observation.update.snapshot.focusedElement == nil)
        #expect(observation.update.snapshot.windowTitle == nil)
        #expect(observation.metadata.focusedElement?.id == focusedID)
        #expect(observation.metadata.focusedElement?.owner == versailles)
        #expect(!observation.metadata.containsScreenReadText)
        await observer.stop()
    }

    @Test func imageMarksPotentialScreenReadTextEvenWithoutAccessibilityText() async throws {
        let app = makeApp("Canvas", pid: 301)
        let snapshot = makeSnapshot(app: app, elements: [])
        let screen = ControlledScreenSource()
        screen.setOneShotFrame(makeFrame(id: 1, changeRatio: nil))
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: makeConfiguration()
        )

        let observation = try await observer.currentDetailedObservation()
        #expect(observation.update.image != nil)
        #expect(observation.metadata.containsScreenReadText)
        #expect(screen.oneShotCaptureCount() == 1)
        await observer.stop()
    }

    @Test func measurementEventsReportSnapshotAndSettlementMeasurements() async throws {
        let app = makeApp("Editor", pid: 302)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let events = await observer.measurementEvents()
        var iterator = events.makeAsyncIterator()

        let first = try await observer.currentDetailedObservation()
        let firstMeasurement = await iterator.next()
        #expect(firstMeasurement?.kind == .current)
        #expect(firstMeasurement?.generation == first.generation)
        #expect(firstMeasurement?.emittedElementCount == 1)
        #expect(firstMeasurement?.reusedSnapshot == false)

        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        let second = try await observer.reobserveDetailed(after: action)
        let secondMeasurement = await iterator.next()
        #expect(secondMeasurement?.kind == .reobserve)
        #expect(secondMeasurement?.generation == second.generation)
        #expect(secondMeasurement?.settleEvidence == .timeout)
        #expect(secondMeasurement?.settleDuration != nil)
        await observer.stop()
    }


    @Test func cancellingReobserveDuringSettleCancelsTheOperationAndWaiter() async throws {
        let app = makeApp("Editor", pid: 304)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .seconds(5))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let reobserveTask = Task {
            try await observer.reobserveDetailed(after: action)
        }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        reobserveTask.cancel()

        do {
            _ = try await reobserveTask.value
            Issue.record("Expected cancellation while waiting for settlement")
        } catch is CancellationError {
            // Expected cancellation path.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(await observer.testingSettleWaiterCount() == 0)
        await observer.stop()
    }

    @Test func restartingBeforeTheIdleDelayKeepsTheFrameStreamAlive() async throws {
        let app = makeApp("Editor", pid: 305)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let screen = ControlledScreenSource()
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: makeConfiguration(idleStopDelay: .milliseconds(80)),
            observationClock: clock
        )

        await observer.beginActiveObservation()
        await waitUntil("frame stream startup") {
            screen.frameStreamStartedCount() == 1
        }
        await waitUntil("prefetch frontmost timeout cleanup") {
            clock.sleeperCount() == 0
        }
        await observer.endActiveObservation()
        await waitUntil("idle stop sleeper registration") {
            clock.sleeperCount() == 1
        }
        await observer.beginActiveObservation()
        await waitUntil("idle stop sleeper cancellation") {
            clock.sleeperCount() == 0
        }
        clock.advance(by: .milliseconds(80))

        #expect(screen.frameStreamTerminatedCount() == 0)
        #expect(screen.activeFrameStreamCount() == 1)
        await waitUntil("active idle active activity ordering") {
            screen.activities() == [.active, .idle, .active]
        }
        await observer.stop()
    }

    @Test func observerForcesOwnWindowExclusionInCaptureConfiguration() async throws {
        let app = makeApp("Editor", pid: 306)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        var configuration = makeConfiguration()
        configuration.captureConfiguration.excludeOwnWindows = false
        let screen = ControlledScreenSource()
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: configuration
        )

        await observer.beginActiveObservation()
        await waitUntil("frame stream startup") {
            screen.frameStreamStartedCount() == 1
        }
        #expect(screen.streamConfigurations().first?.excludeOwnWindows == true)
        await observer.stop()
    }

    @Test func staleInflightPrefetchIsNeverReusedAcrossAnAction() async throws {
        let app = makeApp("Editor", pid: 303)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let hook: @Sendable (Int) async throws -> Void = { _ in
            try await gate.wait()
        }
        let reader = ControlledAccessibilityReader(snapshots: [snapshot], snapshotHook: hook)
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        await observer.beginActiveObservation()
        await waitUntil("prefetch snapshot to start") {
            reader.snapshotCount() == 1
        }
        let reobserveTask = Task {
            try await observer.reobserveDetailed(after: action)
        }
        await waitUntil("the replacement snapshot to start") {
            reader.snapshotCount() == 2
        }
        gate.open()

        let observation = try await reobserveTask.value
        #expect(observation.measurement.kind == .reobserve)
        #expect(observation.generation == 1)
        #expect(reader.snapshotCount() == 2)
        #expect(await observer.currentGeneration() == 1)
        await observer.stop()
    }

    // MARK: - Review re-review probes (OBS1-OBS5) and minors (OBS6-OBS10)

    @Test func staleReferenceIsRejectedDuringTheSettleWindow() async throws {
        let app = makeApp("Editor", pid: 401)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .seconds(5))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        let first = try await observer.currentDetailedObservation()
        try await observer.validateElementReferences(in: action, generation: first.generation)

        // Invalidate and stall inside the settle window: the old generation must already be dead.
        let reobserveTask = Task { try await observer.reobserveDetailed(after: action) }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        do {
            try await observer.validateElementReferences(in: action, generation: first.generation)
            Issue.record("Expected stale reference rejection during the settle window")
        } catch is ScreenObserverError {
            // Expected: generation invalidated even though no new generation has published yet.
        } catch {
            Issue.record("Expected ScreenObserverError, got \(error)")
        }
        reobserveTask.cancel()
        _ = try? await reobserveTask.value
        await observer.stop()
    }

    @Test func secureFieldValuesAreStrippedFromThePlannerFacingSnapshotOnEveryPath() async throws {
        let cases: [(name: String, element: ScreenElement)] = [
            ("raw secure role", makeElement("e1", role: .textField, rawRole: "AXSecureTextField", value: "hunter2-secret")),
            ("secure subrole", makeElement("e2", role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField", value: "hunter2-secret")),
            ("password label with punctuation", makeElement("e3", role: .textField, rawRole: "AXTextField", label: "Password:", value: "hunter2-secret")),
            ("senha label", makeElement("e4", role: .textField, rawRole: "AXTextField", title: "Senha", value: "hunter2-secret")),
            ("pin label", makeElement("e5", role: .textField, rawRole: "AXTextField", label: "PIN", value: "1234")),
            ("cvv label", makeElement("e6", role: .textField, rawRole: "AXTextField", value: "987", placeholder: "CVV")),
            ("token label", makeElement("e7", role: .textField, rawRole: "AXTextField", value: "tok-secret", help: "Token")),
            ("codigo label", makeElement("e8", role: .textField, rawRole: "AXTextField", label: "Código de verificação", value: "555555")),
        ]
        for (index, entry) in cases.enumerated() {
            let app = makeApp("Login", pid: Int32(410 + index))
            let snapshot = makeSnapshot(app: app, elements: [entry.element, makeElement("e-ok", title: "Continue", value: "visible")])
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            let exposed = observation.update.snapshot.elements.first { $0.id == entry.element.id }
            let expectedMarker = entry.element.value.map { "<hidden len=\($0.count)>" }
            #expect(exposed?.value == expectedMarker, "secure value leaked or marker mismatch for case: \(entry.name)")
            // The fact stays in the raw metadata for the gate; only the value is hidden.
            #expect(observation.metadata.secureElementIDs.contains(entry.element.id), "metadata lost the secure fact for case: \(entry.name)")
            #expect(observation.metadata.hiddenValueElementIDs.contains(entry.element.id), "metadata lost the hidden fact for case: \(entry.name)")
            let visible = observation.update.snapshot.elements.first { $0.id == ElementID(rawValue: "e-ok") }
            #expect(visible?.value == "visible")
            await observer.stop()
        }
    }

    @Test func cancellingOneSharedCallerDoesNotCancelTheSiblingOrTheSnapshot() async throws {
        let app = makeApp("Editor", pid: 402)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let reader = ControlledAccessibilityReader(snapshots: [snapshot], snapshotHook: { _ in try await gate.wait() })
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        await observer.beginActiveObservation()
        await waitUntil("prefetch snapshot to start") { reader.snapshotCount() == 1 }

        let firstTask = Task { try await observer.currentDetailedObservation() }
        let secondTask = Task { try await observer.currentDetailedObservation() }
        await waitUntil("both callers to join the shared snapshot") {
            await observer.testingInflightInterestCount() == 2
        }

        firstTask.cancel()
        do {
            _ = try await firstTask.value
            Issue.record("Expected CancellationError for the cancelled caller")
        } catch is CancellationError {
            // Expected: only this caller is cancelled.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        await waitUntil("interest to drop to the surviving caller") {
            await observer.testingInflightInterestCount() == 1
        }

        gate.open()
        let second = try await secondTask.value
        #expect(second.generation == 1)
        #expect(reader.snapshotCount() == 1)
        await observer.stop()
    }

    @Test func detailedSurfaceIsUsableThroughTheProtocolWithoutTheConcreteType() async throws {
        let app = makeApp("Editor", pid: 403)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let detailed: any DetailedObserver = observer
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        let first = try await detailed.currentDetailedObservation()
        #expect(await detailed.currentGeneration() == first.generation)
        try await detailed.validateElementReferences(in: action, generation: first.generation)
        let second = try await detailed.reobserveDetailed(after: action)
        #expect(second.generation == first.generation + 1)
        _ = await detailed.measurementEvents()
        await observer.stop()
    }

    @Test func stopDuringSettlementCancelsTheWaiterAndFinishesMeasurementStreams() async throws {
        let app = makeApp("Editor", pid: 404)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .seconds(5))
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        let events = await observer.measurementEvents()
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()

        let reobserveTask = Task { try await observer.reobserveDetailed(after: action) }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        await observer.stop()

        do {
            _ = try await reobserveTask.value
            Issue.record("Expected cancellation from stop() during settlement")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(await observer.testingSettleWaiterCount() == 0)
        var iterator = events.makeAsyncIterator()
        var drained = 0
        while await iterator.next() != nil { drained += 1 }
        #expect(drained >= 1)
    }

    @Test func descendantOfOwnUIWithoutOwnAppIsElided() async throws {
        let thirdParty = makeApp("Editor", pid: 405)
        let own = makeApp("Versailles", pid: 4242, bundleID: "dev.versailles.app")
        let parent = makeElement("e-own", title: "Own", app: own)
        let child = makeElement("e-child", title: "Child", parent: ElementID(rawValue: "e-own"))
        let grandchild = makeElement("e-grandchild", title: "Grandchild", parent: ElementID(rawValue: "e-child"))
        let keep = makeElement("e-keep", title: "Keep", app: thirdParty)
        let snapshot = makeSnapshot(app: thirdParty, elements: [parent, child, grandchild, keep])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(ownProcessID: 4242, ownBundleIdentifiers: ["dev.versailles.app"])
        )
        let observation = try await observer.currentDetailedObservation()
        #expect(observation.update.snapshot.elements.map(\.id) == [ElementID(rawValue: "e-keep")])
        await observer.stop()
    }

    @Test func hungFrontmostLookupTimesOutAndFallsBackToTheSnapshotApp() async throws {
        let app = makeApp("Editor", pid: 406)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let clock = ManualObservationClock()
        let reader = ControlledAccessibilityReader(snapshots: [snapshot], frontmostHook: { try await gate.wait() })
        var configuration = makeConfiguration()
        configuration.frontmostLookupTimeout = .milliseconds(20)
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: configuration,
            observationClock: clock
        )
        let task = Task { try await observer.currentDetailedObservation() }
        await waitUntil("frontmost lookup timeout sleeper registration") {
            clock.sleeperCount() == 1
        }
        clock.advance(by: .milliseconds(20))
        let observation = try await task.value
        #expect(observation.metadata.focusedApp == app)
        #expect(observation.generation == 1)
        await observer.stop()
    }

    @Test func accessibilitySignalPredatingTheActionDoesNotSettle() async throws {
        let app = makeApp("Editor", pid: 407)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let reader = ControlledAccessibilityReader(snapshots: [snapshot])
        let clock = ManualObservationClock()
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .seconds(5)),
            observationClock: clock
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let reobserveTask = Task { try await observer.reobserveDetailed(after: action) }
        await waitUntil("settle waiter registration") {
            await observer.testingSettleWaiterCount() == 1
        }
        // Buffered before the action (old timestamp, different kind): must be ignored.
        reader.emitChange(AccessibilityChange(kind: .valueChanged, app: app, at: Date(timeIntervalSinceNow: -60)))
        reader.emitChange(AccessibilityChange(kind: .focusChanged, app: app, at: Date()))
        let observation = try await reobserveTask.value
        #expect(observation.measurement.settleEvidence == .accessibilityChange(kind: .focusChanged))
        await observer.stop()
    }

    @Test func measurementInstantsNeverGoBackwards() async throws {
        let app = makeApp("Editor", pid: 408)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(settleTimeout: .milliseconds(10))
        )
        let first = try await observer.currentDetailedObservation()
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        let second = try await observer.reobserveDetailed(after: action)
        for measurement in [first.measurement, second.measurement] {
            #expect(measurement.operationStartedAt <= measurement.snapshotStartedAt)
            #expect(measurement.snapshotStartedAt <= measurement.snapshotFinishedAt)
            #expect(measurement.snapshotFinishedAt <= measurement.operationFinishedAt)
        }
        #expect(second.measurement.settleDuration != nil)
        await observer.stop()
    }

    @Test func measurementBroadcastKeepsOnlyTheNewestBufferForSlowSubscribers() async {
        let broadcast = ObservationMeasurementBroadcast()
        let stream = broadcast.makeStream()
        let origin = ContinuousClock().now
        func measurement(_ generation: UInt64) -> ObservationMeasurement {
            ObservationMeasurement(
                kind: .current, generation: generation,
                operationStartedAt: origin, operationFinishedAt: origin,
                snapshotStartedAt: origin, snapshotFinishedAt: origin,
                snapshotDuration: .zero, emittedElementCount: 0, snapshotTruncated: false, imageIncluded: false
            )
        }
        for generation in 1...100 {
            broadcast.yield(measurement(UInt64(generation)))
        }
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.generation == 37)
        broadcast.finish()
    }

    @Test func queuedActivityTransitionDoesNotRunAfterStop() async throws {
        let app = makeApp("Editor", pid: 409)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let screen = ControlledScreenSource(activityHook: { level in
            if level == .active { try? await gate.wait() }
        })
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: makeConfiguration()
        )
        await observer.beginActiveObservation()
        await waitUntil("blocked active transition") { screen.activities() == [.active] }
        await observer.endActiveObservation()
        await observer.stop()
        await observer.testingAwaitStoppedActivityTasks()
        #expect(screen.activityCompletions() == 1)
        #expect(screen.activities() == [.active])
        gate.open()
    }

    // MARK: - OBS2b allowlist & multilingual secret signals

    @Test func allEighteenSaintSimonBypassVariantsAreHiddenWithLengthMarker() async throws {
        let secret = "s3cr3t-value-42"
        let expected = "<hidden len=\(secret.count)>"

        let singleElementVariants: [(name: String, element: ScreenElement)] = [
            ("es contraseña", makeElement("v1", role: .textField, rawRole: "AXTextField", label: "contraseña", value: secret)),
            ("fr mot de passe", makeElement("v2", role: .textField, rawRole: "AXTextField", label: "mot de passe", value: secret)),
            ("fr motdepasse", makeElement("v3", role: .textField, rawRole: "AXTextField", label: "motdepasse", value: secret)),
            ("de Passwort", makeElement("v4", role: .textField, rawRole: "AXTextField", label: "Passwort", value: secret)),
            ("pt-PT palavra-passe", makeElement("v5", role: .textField, rawRole: "AXTextField", label: "palavra-passe", value: secret)),
            ("es clave", makeElement("v6", role: .textField, rawRole: "AXTextField", label: "clave", value: secret)),
            ("ja パスワード", makeElement("v7", role: .textField, rawRole: "AXTextField", label: "パスワード", value: secret)),
            ("Pwd", makeElement("v8", role: .textField, rawRole: "AXTextField", label: "Pwd", value: secret)),
            ("Passwd", makeElement("v9", role: .textField, rawRole: "AXTextField", label: "Passwd", value: secret)),
            ("Password123", makeElement("v10", role: .textField, rawRole: "AXTextField", label: "Password123", value: secret)),
            ("custom AXSecureField (.other)", makeElement("v11", role: .other, rawRole: "AXSecureField", title: "Field", value: secret)),
            ("custom AXSecureText (.textField)", makeElement("v12", role: .textField, rawRole: "AXSecureText", title: "Field", value: secret)),
            ("custom Secure-TextField (.other)", makeElement("v13", role: .other, rawRole: "Secure-TextField", title: "Field", value: secret)),
            ("comboBox labeled Password", makeElement("v14", role: .comboBox, rawRole: "AXComboBox", label: "Password", value: secret)),
            ("other labeled Password", makeElement("v15", role: .other, rawRole: "AXCustomControl", label: "Password", value: secret)),
            ("emoji-only label", makeElement("v16", role: .textField, rawRole: "AXTextField", label: "🔒", value: secret)),
        ]

        for (index, variant) in singleElementVariants.enumerated() {
            let app = makeApp("Bypass", pid: Int32(500 + index))
            let snapshot = makeSnapshot(app: app, elements: [variant.element])
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            let exposed = observation.update.snapshot.elements.first { $0.id == variant.element.id }
            #expect(exposed?.value == expected, "bypass leaked for \(variant.name): got \(String(describing: exposed?.value))")
            #expect(observation.metadata.secureElementIDs.contains(variant.element.id), "secureElementIDs missing for \(variant.name)")
            #expect(observation.metadata.hiddenValueElementIDs.contains(variant.element.id), "hiddenValueElementIDs missing for \(variant.name)")
            await observer.stop()
        }

        // Variant 17: "Password" label on enclosing parent group.
        do {
            let app = makeApp("BypassParent", pid: 520)
            let group = makeElement("g-parent", role: .group, rawRole: "AXGroup", label: "Password")
            let field = makeElement("v17", role: .textField, rawRole: "AXTextField", label: "Input", value: secret, parent: group.id)
            let snapshot = makeSnapshot(app: app, elements: [group, field])
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            let exposed = observation.update.snapshot.elements.first { $0.id == field.id }
            #expect(exposed?.value == expected, "parent-labeled secret leaked")
            #expect(observation.metadata.secureElementIDs.contains(field.id))
            await observer.stop()
        }

        // Variant 18: "Password" label on sibling AXStaticText (inside a group AND flat parent == nil).
        for (tag, useGroup) in [("grouped", true), ("flat", false)] {
            let app = makeApp("BypassSibling-\(tag)", pid: useGroup ? 521 : 522)
            let group = makeElement("g-sib", role: .group, rawRole: "AXGroup", title: "Form")
            let parentID: ElementID? = useGroup ? group.id : nil
            let siblingLabel = makeElement("lbl", role: .staticText, rawRole: "AXStaticText", value: "Password", parent: parentID)
            let field = makeElement("v18", role: .textField, rawRole: "AXTextField", label: "Value", value: secret, parent: parentID)
            let elements = useGroup ? [group, siblingLabel, field] : [siblingLabel, field]
            let snapshot = makeSnapshot(app: app, elements: elements)
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            let exposed = observation.update.snapshot.elements.first { $0.id == field.id }
            #expect(exposed?.value == expected, "sibling-labeled (\(tag)) secret leaked")
            #expect(observation.metadata.secureElementIDs.contains(field.id))
            await observer.stop()
        }
    }

    @Test func multilingualSecretSignalsCoverRequiredLanguages() {
        let samples: [(lang: String, text: String)] = [
            ("pt", "Senha"), ("pt", "Código de verificação"), ("pt", "Chave privada"),
            ("en", "Password"), ("en", "Secret"), ("en", "OTP"), ("en", "2FA"), ("en", "CVV"), ("en", "CVC"), ("en", "PIN"), ("en", "Token"),
            ("es", "Contraseña"), ("es", "Clave"),
            ("fr", "Mot de passe"), ("fr", "Clé secrète"),
            ("de", "Passwort"), ("de", "Kennwort"),
            ("it", "Codice di verifica"), ("it", "Chiave privata"),
            ("nl", "Wachtwoord"), ("nl", "Geheime sleutel"),
            ("ja", "ユーザーパスワード入力"), ("ja", "暗証番号"),
            ("zh", "请输入密码"), ("zh", "验证码"), ("zh", "密鑰"),
            ("ko", "사용자 비밀번호 입력"), ("ko", "인증번호"),
            ("ru", "Введите пароль"), ("ru", "код подтверждения"),
            ("ar", "أدخل كلمة المرور"), ("ar", "رمز التحقق"),
            ("hi", "पासवर्ड दर्ज करें"), ("hi", "ओटीपी"), ("hi", "पिन"),
            ("emoji-lock", "🔒"), ("emoji-key", "🔑"), ("emoji-old-key", "🗝"),
        ]
        for sample in samples {
            #expect(ObservationValuePolicy.containsSecretSignal(sample.text), "missing secret signal for \(sample.lang): \(sample.text)")
        }
        for safe in ["Nome", "Search", "Notes", "Country", "Typing notes", "Opinion", "Tango"] {
            #expect(!ObservationValuePolicy.containsSecretSignal(safe), "false positive secret signal for: \(safe)")
        }
    }

    @Test func unlabeledSymbolAndUnknownEditableFieldsFailClosedWhilePlainFieldsStayExposed() async throws {
        let app = makeApp("Form", pid: 530)
        let elements: [ScreenElement] = [
            makeElement("e-nome", role: .textField, rawRole: "AXTextField", label: "Nome", value: "Maria Silva"),
            makeElement("e-search", role: .other, rawRole: "AXSearchField", label: "Search", value: "Versailles"),
            makeElement("e-notes", role: .textArea, rawRole: "AXTextArea", label: "Notes", value: "Meeting at 3pm"),
            makeElement("e-combo", role: .comboBox, rawRole: "AXComboBox", label: "Country", value: "Brazil"),
            makeElement("e-typing", role: .textField, rawRole: "AXTextField", title: "Typing notes", value: "hello"),
            makeElement("e-empty-label", role: .textField, rawRole: "AXTextField", title: "   ", value: "hidden123"),
            makeElement("e-no-label", role: .textField, rawRole: "AXTextField", value: "abcd"),
            makeElement("e-emoji-label", role: .textField, rawRole: "AXTextField", label: "😀", value: "12345"),
            makeElement("e-symbol-label", role: .textField, rawRole: "AXTextField", label: "•••", value: "xy"),
            makeElement("e-custom-role", role: .other, rawRole: "AXCustomInput", label: "Custom", value: "secret99"),
            makeElement("e-empty-val", role: .textField, rawRole: "AXTextField", label: "Password", value: ""),
            makeElement("e-nil-val", role: .textField, rawRole: "AXTextField", label: "Password", value: nil),
            makeElement("e-static-ok", role: .staticText, rawRole: "AXStaticText", value: "Total: 42"),
            makeElement("e-static-secret", role: .staticText, rawRole: "AXStaticText", value: "api_key=sk-proj-1234567890abcdef OTP: 654321"),
        ]
        let snapshot = makeSnapshot(app: app, elements: elements)
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        let observation = try await observer.currentDetailedObservation()
        let byID = Dictionary(uniqueKeysWithValues: observation.update.snapshot.elements.map { ($0.id.rawValue, $0) })

        // Positive cases stay exposed and are not flagged secure/hidden.
        #expect(byID["e-nome"]?.value == "Maria Silva")
        #expect(byID["e-search"]?.value == "Versailles")
        #expect(byID["e-notes"]?.value == "Meeting at 3pm")
        #expect(byID["e-combo"]?.value == "Brazil")
        #expect(byID["e-typing"]?.value == "hello")
        for id in ["e-nome", "e-search", "e-notes", "e-combo", "e-typing", "e-static-ok"] {
            #expect(!observation.metadata.secureElementIDs.contains(ElementID(rawValue: id)), "unexpectedly flagged \(id)")
            #expect(!observation.metadata.hiddenValueElementIDs.contains(ElementID(rawValue: id)), "unexpectedly hidden \(id)")
        }

        // Fail-closed cases show `<hidden len=N>` (nil stays nil) and carry metadata for the gate.
        #expect(byID["e-empty-label"]?.value == "<hidden len=9>")
        #expect(byID["e-no-label"]?.value == "<hidden len=4>")
        #expect(byID["e-emoji-label"]?.value == "<hidden len=5>")
        #expect(byID["e-symbol-label"]?.value == "<hidden len=2>")
        #expect(byID["e-custom-role"]?.value == "<hidden len=8>")
        #expect(byID["e-empty-val"]?.value == "<hidden len=0>")
        #expect(byID["e-nil-val"]?.value == nil)
        for id in ["e-empty-label", "e-no-label", "e-emoji-label", "e-symbol-label", "e-custom-role", "e-empty-val", "e-nil-val"] {
            #expect(observation.metadata.hiddenValueElementIDs.contains(ElementID(rawValue: id)), "missing hidden flag for \(id)")
        }
        // Hidden is not secure. Lacking a textual label hides the value (privacy) but is not
        // password evidence, so the gate may type there. Mask-only labels (`•••`), secret labels and unknown
        // editable roles stay secure. `e-emoji-label` sits right before the mask-labeled `e-symbol-label` in this
        // flat list, so the neighbor rule (`[Password, Confirm]` hides and secures `Confirm`) keeps it secure.
        for id in ["e-emoji-label", "e-symbol-label", "e-custom-role", "e-empty-val", "e-nil-val"] {
            #expect(observation.metadata.secureElementIDs.contains(ElementID(rawValue: id)), "missing secure flag for \(id)")
        }
        for id in ["e-empty-label", "e-no-label"] {
            #expect(!observation.metadata.secureElementIDs.contains(ElementID(rawValue: id)), "hidden-only field flagged secure: \(id)")
        }

        // Non-editable elements keep text, redacted through PrivacyRedactor.
        #expect(byID["e-static-ok"]?.value == "Total: 42")
        let redactedStatic = byID["e-static-secret"]?.value ?? ""
        #expect(!redactedStatic.contains("sk-proj-1234567890abcdef"))
        #expect(!redactedStatic.contains("654321"))
        #expect(redactedStatic.contains("<redacted:"))
        await observer.stop()
    }

    @Test func validateElementReferencesFailsClosedForZeroAndUnknownGeneration() async throws {
        let app = makeApp("Editor", pid: 540)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        let action = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)

        // Before any snapshot (currentGeneration == 0), even referenceGeneration == 0 must reject.
        do {
            try await observer.validateElementReferences(in: action, generation: 0)
            Issue.record("Expected staleElementReference when no snapshot exists")
        } catch is ScreenObserverError {
            // Expected.
        }

        let first = try await observer.currentDetailedObservation()
        #expect(first.generation == 1)

        // Missing/zero reference generation must still reject after a snapshot is published.
        do {
            try await observer.validateElementReferences(in: action, generation: 0)
            Issue.record("Expected staleElementReference for missing/zero reference generation")
        } catch is ScreenObserverError {
            // Expected.
        }

        // Future/unknown generation must reject.
        do {
            try await observer.validateElementReferences(in: action, generation: first.generation + 1)
            Issue.record("Expected staleElementReference for unknown future generation")
        } catch is ScreenObserverError {
            // Expected.
        }

        // Exact current generation succeeds.
        try await observer.validateElementReferences(in: action, generation: first.generation)
        await observer.stop()
    }

    @Test func cancellingAllCallersDoesNotLeakCancelledTaskToNextCaller() async throws {
        let app = makeApp("Editor", pid: 541)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let gate = ManualGate()
        let reader = ControlledAccessibilityReader(
            snapshots: [snapshot],
            snapshotHook: { call in
                if call == 1 { try await gate.wait() }
            }
        )
        let observer = ScreenObserver(
            accessibilityReader: reader,
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        await observer.beginActiveObservation()
        await waitUntil("prefetch to start") { reader.snapshotCount() == 1 }

        let caller = Task { try await observer.currentDetailedObservation() }
        await waitUntil("caller to register interest") { await observer.testingInflightInterestCount() == 1 }
        caller.cancel()
        do {
            _ = try await caller.value
            Issue.record("Expected CancellationError for cancelled caller")
        } catch is CancellationError {
            // Expected.
        }
        await waitUntil("interest to clear after cancellation") { await observer.testingInflightInterestCount() == 0 }

        // A brand-new non-cancelled caller immediately after cancellation must succeed without
        // receiving the cancelled task's CancellationError.
        let retry = try await observer.currentDetailedObservation()
        #expect(retry.generation == 1)
        #expect(reader.snapshotCount() == 2)
        gate.open()
        await observer.stop()
    }

    @Test func imageFrameInPointsMatchesDeliveredImageFrameExactly() async throws {
        let app = makeApp("Editor", pid: 542)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let expectedRect = Rect(x: -1920, y: 120, width: 1440, height: 900)
        let frameOne = ScreenFrame(
            id: 11,
            display: DisplayID(rawValue: 2),
            capturedAt: Date(),
            frameInPoints: expectedRect,
            scale: 2,
            image: makeImage(),
            changeRatio: 0.0
        )
        let frameTwo = ScreenFrame(
            id: 12,
            display: DisplayID(rawValue: 1),
            capturedAt: Date(),
            frameInPoints: Rect(x: 0, y: 0, width: 1920, height: 1080),
            scale: 2,
            image: makeImage(),
            changeRatio: 0.5
        )
        let screen = ControlledScreenSource()
        screen.setOneShotFrame(frameOne)
        var includeConfig = makeConfiguration()
        includeConfig.includeImageInUpdates = true
        // A manual clock that never advances keeps the cached snapshot inside the 500 ms reuse
        // window however long a loaded runner stalls between the two calls (see the prefetch test).
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: includeConfig,
            observationClock: ManualObservationClock()
        )
        let first = try await observer.currentDetailedObservation()
        #expect(first.update.image != nil)
        #expect(first.imageFrameInPoints == expectedRect)
        #expect(first.update.imageFrameInPoints == expectedRect)
        #expect(first.measurement.frameID == 11)

        // Cached reuse preserves the exact paired frame even if another frame is now staged.
        screen.setOneShotFrame(frameTwo)
        let reused = try await observer.currentDetailedObservation()
        #expect(reused.measurement.reusedSnapshot)
        #expect(reused.imageFrameInPoints == expectedRect)
        #expect(reused.update.imageFrameInPoints == expectedRect)
        #expect(reused.measurement.frameID == 11)
        await observer.stop()

        // When image is excluded from updates, imageFrameInPoints must be nil.
        let noImageScreen = ControlledScreenSource()
        noImageScreen.setOneShotFrame(frameTwo)
        var excludeConfig = makeConfiguration()
        excludeConfig.includeImageInUpdates = false
        let noImageObserver = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: noImageScreen,
            configuration: excludeConfig
        )
        let noImage = try await noImageObserver.currentDetailedObservation()
        #expect(noImage.update.image == nil)
        #expect(noImage.imageFrameInPoints == nil)
        #expect(noImage.update.imageFrameInPoints == nil)
        await noImageObserver.stop()
    }

    @Test func imageFrameInPointsFollowsNewCaptureNotPreviousFrame() async throws {
        let app = makeApp("Editor", pid: 543)
        let snapshot = makeSnapshot(app: app, elements: [makeElement("e1", title: "Run")])
        let firstRect = Rect(x: -1920, y: 120, width: 1440, height: 900)
        let secondRect = Rect(x: 0, y: 0, width: 1920, height: 1080)
        let frameOne = ScreenFrame(
            id: 21,
            display: DisplayID(rawValue: 2),
            capturedAt: Date(),
            frameInPoints: firstRect,
            scale: 2,
            image: makeImage(),
            changeRatio: 0.0
        )
        let frameTwo = ScreenFrame(
            id: 22,
            display: DisplayID(rawValue: 1),
            capturedAt: Date(),
            frameInPoints: secondRect,
            scale: 2,
            image: makeImage(),
            changeRatio: 0.5
        )
        let screen = ControlledScreenSource()
        screen.setOneShotFrame(frameOne)
        var includeConfig = makeConfiguration(settleTimeout: .milliseconds(10))
        includeConfig.includeImageInUpdates = true
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: screen,
            configuration: includeConfig
        )

        let first = try await observer.currentDetailedObservation()
        #expect(first.update.image != nil)
        #expect(first.update.imageFrameInPoints == firstRect)
        #expect(first.measurement.frameID == 21)

        // A fresh capture after an action must carry the new frame's geometry,
        // never the previous capture's, on both the detailed and the port surfaces.
        screen.setOneShotFrame(frameTwo)
        let second = try await observer.reobserveDetailed(after: .wait(milliseconds: 1))
        #expect(second.generation == first.generation + 1)
        #expect(second.update.image != nil)
        #expect(second.update.imageFrameInPoints == secondRect)
        #expect(second.update.imageFrameInPoints != firstRect)
        #expect(second.imageFrameInPoints == secondRect)
        #expect(second.measurement.frameID == 22)
        #expect(screen.oneShotCaptureCount() == 2)

        let viaPort = try await observer.currentObservation()
        #expect(viaPort.imageFrameInPoints == secondRect)
        await observer.stop()
    }

    // MARK: - Second re-review probes (OBS2c, OBS2d, OBS6b)

    @Test func flatNeighborhoodAndDeepAncestorsFailClosed() async throws {
        let secret = "s3cr3t-value"
        let expected = "<hidden len=\(secret.count)>"

        // N2: flat following staticText("Password") sibling hides the preceding field. Hidden, not secure: the
        // field has its own label and the password text comes after it, so it labels the next field (a "Nome" before
        // "Senha" must take a set-value; test 7.1, 21/12/2026).
        do {
            let app = makeApp("FlatNext", pid: 601)
            let field = makeElement("n2-field", role: .textField, rawRole: "AXTextField", label: "Value", value: secret)
            let label = makeElement("n2-label", role: .staticText, rawRole: "AXStaticText", value: "Password")
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [field, label])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let obs = try await observer.currentDetailedObservation()
            #expect(obs.update.snapshot.elements.first { $0.id == field.id }?.value == expected)
            #expect(!obs.metadata.secureElementIDs.contains(field.id))
            #expect(obs.metadata.hiddenValueElementIDs.contains(field.id))
            await observer.stop()
        }

        // N3/E2E: flat [field("Password"), field("Confirm")] hides Confirm end-to-end.
        do {
            let app = makeApp("FlatConfirm", pid: 602)
            let pw = makeElement("n3-pw", role: .textField, rawRole: "AXTextField", label: "Password", value: secret)
            let confirm = makeElement("n3-confirm", role: .textField, rawRole: "AXTextField", label: "Confirm", value: secret)
            let other = makeElement("n3-other", role: .textField, rawRole: "AXTextField", label: "Nome", value: "Maria")
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [pw, confirm, other])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let obs = try await observer.currentDetailedObservation()
            let byID = Dictionary(uniqueKeysWithValues: obs.update.snapshot.elements.map { ($0.id.rawValue, $0) })
            #expect(byID["n3-pw"]?.value == expected)
            #expect(byID["n3-confirm"]?.value == expected)
            #expect(obs.metadata.secureElementIDs.contains(confirm.id))
            #expect(obs.metadata.hiddenValueElementIDs.contains(confirm.id))
            #expect(byID["n3-other"]?.value == "Maria")
            await observer.stop()
        }

        // N3b + N4: grouped siblings before and after (including Confirm after Password).
        do {
            let app = makeApp("Grouped", pid: 603)
            let group = makeElement("g", role: .group, rawRole: "AXGroup", title: "Form")
            let before = makeElement("n4-before", role: .textField, rawRole: "AXTextField", label: "Before", value: secret, parent: group.id)
            let pw = makeElement("n3b-pw", role: .textField, rawRole: "AXTextField", label: "Password", value: secret, parent: group.id)
            let confirm = makeElement("n3b-confirm", role: .textField, rawRole: "AXTextField", label: "Confirm", value: secret, parent: group.id)
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [group, before, pw, confirm])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let obs = try await observer.currentDetailedObservation()
            for id in ["n4-before", "n3b-pw", "n3b-confirm"] {
                #expect(obs.update.snapshot.elements.first { $0.id == ElementID(rawValue: id) }?.value == expected)
            }
            // Secure: the password field and the field right after it. "Before" (labeled, ahead of the password
            // field) stays hidden but is not a password field (21/12/2026).
            for id in ["n3b-pw", "n3b-confirm"] {
                #expect(obs.metadata.secureElementIDs.contains(ElementID(rawValue: id)))
            }
            #expect(!obs.metadata.secureElementIDs.contains(ElementID(rawValue: "n4-before")))
            #expect(obs.metadata.hiddenValueElementIDs.contains(ElementID(rawValue: "n4-before")))
            await observer.stop()
        }

        // N5 / N5b / N5c: secret ancestor at depth 2 and depth 3 (including behind non-container staticText).
        do {
            let app = makeApp("DeepAncestor", pid: 604)
            let root = makeElement("a-root", role: .window, rawRole: "AXWindow", title: "Password")
            let mid1 = makeElement("a-mid1", role: .staticText, rawRole: "AXStaticText", value: "Section", parent: root.id)
            let mid2 = makeElement("a-mid2", role: .staticText, rawRole: "AXStaticText", value: "Hint", parent: mid1.id)
            let leaf = makeElement("a-leaf", role: .textField, rawRole: "AXTextField", label: "Input", value: secret, parent: mid2.id)
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [root, mid1, mid2, leaf])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let obs = try await observer.currentDetailedObservation()
            #expect(obs.update.snapshot.elements.first { $0.id == leaf.id }?.value == expected)
            #expect(obs.metadata.secureElementIDs.contains(leaf.id))
            #expect(obs.metadata.hiddenValueElementIDs.contains(leaf.id))
            await observer.stop()
        }

        // N11 (help/placeholder only) & N18 (secure subrole on AXSearchField).
        do {
            let app = makeApp("HelpAndSearch", pid: 605)
            let helpOnly = makeElement("n11-help", role: .textField, rawRole: "AXTextField", label: "Code", value: secret, help: "Secret")
            let placeholderOnly = makeElement("n11-ph", role: .textField, rawRole: "AXTextField", value: secret, placeholder: "Passwort")
            let secureSearch = makeElement("n18-search", role: .other, rawRole: "AXSearchField", subrole: "AXSecureTextField", label: "Find", value: secret)
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [helpOnly, placeholderOnly, secureSearch])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let obs = try await observer.currentDetailedObservation()
            for id in ["n11-help", "n11-ph", "n18-search"] {
                #expect(obs.update.snapshot.elements.first { $0.id == ElementID(rawValue: id) }?.value == expected, "failed \(id)")
                #expect(obs.metadata.secureElementIDs.contains(ElementID(rawValue: id)))
            }
            await observer.stop()
        }
    }

    @Test func tokenizerCatchesConcatenatedUppercaseAuthenticationArabicAndItalian() {
        let shouldMatch: [String] = [
            // N1: concatenated / ALLCAPS / PascalCase
            "USERPASSWORD", "XMLPassword", "UserPwd", "AUTH_SECRET", "NEW_SENHA",
            // N6: authentication / two-factor / 2FA
            "Authentication", "Two-factor authentication", "Two-factor", "2FA", "2-FA",
            // N7: Arabic with combining diacritics (fatha) and tatweel
            "كلمة المَرور", "كلمـة المرور", "رمز التَّحَقُّق",
            // N8: Italian
            "parola d'ordine",
            // N20: halfwidth katakana (NFKC) & German/Dutch compounds
            "ﾊﾟｽﾜｰﾄﾞ", "Passwortfeld", "Wachtwoordveld",
        ]
        for label in shouldMatch {
            #expect(ObservationValuePolicy.containsSecretSignal(label), "expected secret signal for: \(label)")
        }

        // N23: benign labels stay unflagged
        for benign in ["Pineapple", "Shipping", "Typing notes", "Nome", "Search", "Notes", "Country", "Opinion", "Tango"] {
            #expect(!ObservationValuePolicy.containsSecretSignal(benign), "unexpected false positive for: \(benign)")
        }
    }

    @Test func classifyingFlatElementsScalesLinearlyNotQuadratically() async {
        func makeFlatSnapshot(count: Int) -> AccessibilitySnapshot {
            let app = makeApp("LargeApp", pid: 610)
            var elements: [ScreenElement] = []
            elements.reserveCapacity(count)
            for index in 0..<count {
                if index % 5 == 0 {
                    elements.append(makeElement(
                        "tf-\(index)",
                        role: .textField,
                        rawRole: "AXTextField",
                        label: index % 50 == 0 ? "Password" : "Field \(index % 20)",
                        value: "sample-value"
                    ))
                } else {
                    elements.append(makeElement(
                        "st-\(index)",
                        role: .staticText,
                        rawRole: "AXStaticText",
                        value: "Row label \(index % 40)"
                    ))
                }
            }
            return makeSnapshot(app: app, elements: elements)
        }

        // Scaling check over doubling scales. A linear pass roughly doubles per step; a
        // quadratic pass roughly quadruples. Wall-clock time made this flaky under a loaded
        // parallel suite; `fastestThreadCPUTimes` explains the measurement that replaces it.
        // The 1 ms floor only stabilizes a tiny measured denominator on very fast machines --
        // every ceiling below is a multiple of a measured time, never an independent absolute
        // bound, so a quadratic mutant cannot hide under a fixed floor.
        let denominatorFloor = Duration.milliseconds(1)
        let scales = [2_000, 4_000, 8_000]
        let snapshots = scales.map { makeFlatSnapshot(count: $0) }
        let durations = await fastestThreadCPUTimes(snapshots.map { snapshot in
            { @Sendable in _ = ObservationValuePolicy.classify(snapshot) }
        })
        let largestResult = ObservationValuePolicy.classify(makeFlatSnapshot(count: scales[scales.count - 1]))

        #expect(largestResult.hiddenElementIDs.contains(ElementID(rawValue: "tf-0")))
        #expect(largestResult.hiddenElementIDs.contains(ElementID(rawValue: "tf-5"))) // flat neighbor of tf-0
        #expect(!largestResult.hiddenElementIDs.contains(ElementID(rawValue: "tf-15")))
        for step in 0..<(durations.count - 1) {
            let base = max(durations[step], denominatorFloor)
            #expect(
                durations[step + 1] < base * 3,
                "classification scaling regressed between \(scales[step]) and \(scales[step + 1]) elements: \(durations[step]) -> \(durations[step + 1]) (linear step must stay below 3x, quadratic would be ~4x; fastest CPU times: \(durations))"
            )
        }
        let overallBase = max(durations[0], denominatorFloor)
        #expect(
            durations[durations.count - 1] < overallBase * 8,
            "classification scaling regressed between \(scales[0]) and \(scales[scales.count - 1]) elements: \(durations[0]) -> \(durations[durations.count - 1]) (linear 4x input must stay below 8x, quadratic would be ~16x; fastest CPU times: \(durations))"
        )
    }

    // MARK: - Review re-review 3 probes (OBS2f: unified Unicode normalization)

    @Test func allSixSaintSimonUnicodeBypassVariantsAndVariationsFailClosedEndToEnd() async throws {
        let secret = "unicode-s3cr3t-99"
        let expected = "<hidden len=\(secret.count)>"

        let cases: [(name: String, label: String)] = [
            // Exact 6 RR3 variants
            ("ZWSP in Password", "Pass\u{200B}word"),
            ("ZWJ in password", "p\u{200D}assword"),
            ("ZWSP in Senha", "S\u{200B}enha"),
            ("RLO in Password", "Pass\u{202E}word"),
            ("space-separated password", "p a s s w o r d"),
            ("Cyrillic pa in password", "\u{0440}\u{0430}ssword"),
            // Additional format-control variations (two zero-width, soft hyphen, WJ, bidi, BOM)
            ("two zero-width chars", "Pass\u{200B}\u{200C}word"),
            ("soft hyphen", "Pass\u{00AD}word"),
            ("word joiner", "Pass\u{2060}word"),
            ("invisible times", "Pass\u{2062}word"),
            ("bidi isolates", "Pass\u{2066}word\u{2069}"),
            ("BOM prefix", "\u{FEFF}Password"),
            ("RLM and ZWNJ", "Se\u{200F}\u{200C}nha"),
            // Homoglyph variations (Cyrillic & Greek, lower & upper) + mixed with space & soft hyphen
            ("homoglyph + space + soft hyphen", "\u{0440} a s\u{00AD} s w \u{03BF} r d"),
            ("Cyrillic homoglyphs + space", "\u{0440} \u{0430} s s w \u{043E} r d"),
            ("Greek homoglyphs", "\u{03C1}\u{03B1}ssw\u{03BF}rd"),
            ("uppercase Cyrillic homoglyphs", "\u{0420}\u{0410}SSW\u{041E}RD"),
            ("uppercase Greek homoglyphs", "\u{03A1}\u{0391}SSW\u{039F}RD"),
            ("Cyrillic secret", "\u{0455}\u{0435}\u{0441}r\u{0435}t"),
            ("Cyrillic pin", "\u{0440}\u{0456}n"),
            ("Cyrillic codigo", "\u{0441}\u{043E}d\u{0456}go"),
            ("Greek otp", "\u{03BF}t\u{03C1}"),
            // Isolated letters with dot, hyphen, underscore, and mixed separators
            ("dot-separated password", "p.a.s.s.w.o.r.d"),
            ("hyphen-separated password", "p-a-s-s-w-o-r-d"),
            ("underscore-separated password", "p_a_s_s_w_o_r_d"),
            ("mixed separators password", "p.a-s_s w o r d"),
            ("space-separated Senha", "S e n h a"),
            ("embedded space-separated password", "Enter p a s s w o r d here"),
            ("hyphen-separated PIN", "P-I-N"),
            ("dot-separated CVV", "C.V.V"),
            ("space-separated OTP", "O T P"),
            ("space-separated 2FA", "2 F A"),
            // NFKC fullwidth Latin & non-Latin with Cf format controls
            ("fullwidth password", "\u{FF50}\u{FF41}\u{FF53}\u{FF53}\u{FF57}\u{FF4F}\u{FF52}\u{FF44}"),
            ("Japanese with ZWSP and soft hyphen", "\u{30D1}\u{200B}\u{30B9}\u{00AD}\u{30EF}\u{30FC}\u{30C9}"),
            ("Russian with ZWSP", "\u{043F}\u{0430}\u{200B}\u{0440}\u{043E}\u{043B}\u{044C}"),
        ]

        for (index, entry) in cases.enumerated() {
            let app = makeApp("UnicodeBypass", pid: Int32(700 + index))
            let field = makeElement(
                "u-\(index)",
                role: .textField,
                rawRole: "AXTextField",
                label: entry.label,
                value: secret
            )
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [field])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            let exposed = observation.update.snapshot.elements.first { $0.id == field.id }
            #expect(exposed?.value == expected, "OBS2f leaked for \(entry.name): got \(String(describing: exposed?.value))")
            #expect(observation.metadata.secureElementIDs.contains(field.id), "secureElementIDs missing for \(entry.name)")
            #expect(observation.metadata.hiddenValueElementIDs.contains(field.id), "hiddenValueElementIDs missing for \(entry.name)")
            await observer.stop()
        }

        // Format controls inside rawRole/subrole must also fail closed.
        do {
            let app = makeApp("UnicodeRole", pid: 799)
            let field = makeElement(
                "u-role",
                role: .textField,
                rawRole: "AXS\u{200B}ecureTextField",
                label: "Field",
                value: secret
            )
            let observer = ScreenObserver(
                accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: [field])]),
                screenSource: ControlledScreenSource(),
                configuration: makeConfiguration()
            )
            let observation = try await observer.currentDetailedObservation()
            #expect(observation.update.snapshot.elements.first { $0.id == field.id }?.value == expected)
            #expect(observation.metadata.secureElementIDs.contains(field.id))
            #expect(observation.metadata.hiddenValueElementIDs.contains(field.id))
            await observer.stop()
        }
    }

    @Test func benignFieldsIncludingPassSubstringsStayExposedAfterUnicodeNormalization() async throws {
        let cases: [(id: String, label: String, value: String)] = [
            ("b-nome", "Nome", "Maria Silva"),
            ("b-busca", "Busca", "Versailles"),
            ("b-email", "E-mail", "maria@example.com"),
            ("b-passageiros", "Passageiros", "2 adultos"),
            ("b-passport", "Passport", "AB123456"),
            ("b-passport-num", "Passport number", "XY987654"),
            ("b-spaced-nome", "N o m e", "Ana"),
            ("b-spaced-tel", "T e l e f o n e", "555-0100"),
            ("b-pineapple", "Pineapple", "Sweet"),
        ]

        let app = makeApp("BenignForm", pid: 800)
        // Separate fields with a static text neighbor is not needed when none carry secret signals.
        let elements = cases.map { entry in
            makeElement(entry.id, role: .textField, rawRole: "AXTextField", label: entry.label, value: entry.value)
        }
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [makeSnapshot(app: app, elements: elements)]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        let observation = try await observer.currentDetailedObservation()
        let byID = Dictionary(uniqueKeysWithValues: observation.update.snapshot.elements.map { ($0.id.rawValue, $0) })

        for entry in cases {
            #expect(byID[entry.id]?.value == entry.value, "false positive hid benign field \(entry.label)")
            #expect(!observation.metadata.secureElementIDs.contains(ElementID(rawValue: entry.id)), "unexpected secure flag for \(entry.label)")
            #expect(!observation.metadata.hiddenValueElementIDs.contains(ElementID(rawValue: entry.id)), "unexpected hidden flag for \(entry.label)")
        }
        await observer.stop()
    }

    // MARK: - Hit-testing raw snapshots for `.point` and `.drag` actions

    @Test func hitTestReturnsOwnVersaillesButtonInMixedTreeEvenWhenPrunedFromPlannerSnapshot() async throws {
        let finder = makeApp("Finder", pid: 901, bundleID: "com.apple.finder")
        let own = makeApp("Versailles", pid: 4242, bundleID: "dev.versailles.app")
        let window = makeElement(
            "finder-win",
            role: .window,
            rawRole: "AXWindow",
            title: "Downloads",
            frame: Rect(x: 0, y: 0, width: 1280, height: 800),
            depth: 0
        )
        let toolbar = makeElement(
            "finder-toolbar",
            role: .toolbar,
            rawRole: "AXToolbar",
            frame: Rect(x: 0, y: 0, width: 1280, height: 60),
            parent: window.id,
            depth: 1
        )
        // Own Versailles button intentionally has `depth: 0` (smaller area must still beat toolbar).
        let ownButton = makeElement(
            "own-confirm",
            role: .button,
            rawRole: "AXButton",
            subrole: "AXConfirmationButton",
            title: "Confirmar",
            value: "never-expose-me",
            frame: Rect(x: 200, y: 10, width: 80, height: 24),
            depth: 0,
            app: own
        )
        // Descendant with `app == nil` must inherit own-Versailles ownership.
        let ownChild = makeElement(
            "own-confirm-icon",
            role: .image,
            rawRole: "AXImage",
            frame: Rect(x: 210, y: 14, width: 16, height: 16),
            parent: ownButton.id,
            depth: 1
        )
        let snapshot = makeSnapshot(app: finder, elements: [window, toolbar, ownButton, ownChild])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(ownProcessID: 4242, ownBundleIdentifiers: ["dev.versailles.app"])
        )
        let detailed: any DetailedObserver = observer
        let observation = try await detailed.currentDetailedObservation()

        // Planner-facing tree pruned both own nodes.
        let plannerIDs = Set(observation.update.snapshot.elements.map(\.id))
        #expect(!plannerIDs.contains(ownButton.id))
        #expect(!plannerIDs.contains(ownChild.id))

        // Hit on own button returns exact raw facts without exposing value.
        let buttonHit = await detailed.hitTest(Point(x: 240, y: 20))
        #expect(buttonHit == ObservedHit(
            id: ownButton.id,
            owner: own,
            isOwnVersaillesUI: true,
            isSecure: false,
            role: .button,
            rawRole: "AXButton",
            subrole: "AXConfirmationButton",
            generation: observation.generation
        ))
        #expect(!String(reflecting: buttonHit).contains("never-expose-me"))

        // Hit on child inherits own-Versailles ownership and wins as innermost.
        let childHit = await detailed.hitTest(Point(x: 218, y: 22))
        #expect(childHit?.id == ownChild.id)
        #expect(childHit?.owner == own)
        #expect(childHit?.isOwnVersaillesUI == true)
        #expect(childHit?.generation == observation.generation)

        // Hit on Finder outside the own overlay resolves to Finder.
        let finderHit = await detailed.hitTest(Point(x: 600, y: 400))
        #expect(finderHit?.id == window.id)
        #expect(finderHit?.owner == finder)
        #expect(finderHit?.isOwnVersaillesUI == false)
        await observer.stop()
    }

    @Test func hitTestReportsSecureFieldUnderPointUsingRoundFourValuePolicy() async throws {
        let app = makeApp("Browser", pid: 902, bundleID: "com.example.browser")
        let secretValue = "hunter2-super-secret"
        let win = makeElement(
            "w",
            role: .window,
            rawRole: "AXWindow",
            frame: Rect(x: 0, y: 0, width: 800, height: 600),
            depth: 0
        )
        let secureGroup = makeElement(
            "secure-group",
            role: .group,
            rawRole: "AXGroup",
            frame: Rect(x: 40, y: 90, width: 220, height: 110),
            parent: win.id,
            depth: 1
        )
        let secureField = makeElement(
            "pw-role",
            role: .textField,
            rawRole: "AXSecureTextField",
            subrole: "AXSecureTextField",
            label: "Field",
            value: secretValue,
            frame: Rect(x: 50, y: 100, width: 200, height: 28),
            parent: secureGroup.id,
            depth: 2
        )
        let unicodeBypassField = makeElement(
            "pw-unicode",
            role: .textField,
            rawRole: "AXTextField",
            label: "Pass\u{200B}word",
            value: secretValue,
            frame: Rect(x: 50, y: 160, width: 200, height: 28),
            parent: secureGroup.id,
            depth: 2
        )
        let plainGroup = makeElement(
            "plain-group",
            role: .group,
            rawRole: "AXGroup",
            frame: Rect(x: 40, y: 250, width: 220, height: 50),
            parent: win.id,
            depth: 1
        )
        let plainField = makeElement(
            "name",
            role: .textField,
            rawRole: "AXTextField",
            label: "Nome",
            value: "Maria Silva",
            frame: Rect(x: 50, y: 260, width: 200, height: 28),
            parent: plainGroup.id,
            depth: 2
        )
        let snapshot = makeSnapshot(app: app, elements: [win, secureGroup, secureField, unicodeBypassField, plainGroup, plainField])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [snapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )
        let observation = try await observer.currentDetailedObservation()

        let roleHit = await observer.hitTest(Point(x: 100, y: 114))
        #expect(roleHit?.id == secureField.id)
        #expect(roleHit?.isSecure == true)
        #expect(roleHit?.rawRole == "AXSecureTextField")
        #expect(roleHit?.subrole == "AXSecureTextField")
        #expect(roleHit?.generation == observation.generation)
        #expect(!String(reflecting: roleHit).contains(secretValue))

        let unicodeHit = await observer.hitTest(Point(x: 100, y: 174))
        #expect(unicodeHit?.id == unicodeBypassField.id)
        #expect(unicodeHit?.isSecure == true)
        #expect(!String(reflecting: unicodeHit).contains(secretValue))

        let plainHit = await observer.hitTest(Point(x: 100, y: 274))
        #expect(plainHit?.id == plainField.id)
        #expect(plainHit?.isSecure == false)
        #expect(!String(reflecting: plainHit).contains("Maria Silva"))
        await observer.stop()
    }

    @Test func hitTestReturnsNilForEmptyPointBeforeObservationAndInvalidGeometry() async throws {
        let app = makeApp("Editor", pid: 903, bundleID: "com.example.editor")
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [
                makeSnapshot(app: app, elements: [
                    makeElement("no-frame", frame: nil),
                    makeElement("zero-size", frame: Rect(x: 0, y: 0, width: 0, height: 0)),
                    makeElement("neg-size", frame: Rect(x: 10, y: 10, width: -50, height: 30)),
                    makeElement("nan-origin", frame: Rect(x: .nan, y: 0, width: 50, height: 50)),
                    makeElement(
                        "secondary-display-btn",
                        role: .button,
                        rawRole: "AXButton",
                        frame: Rect(x: -1200, y: 100, width: 100, height: 40)
                    ),
                ]),
            ]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration()
        )

        // Before any observation completes.
        #expect(await observer.hitTest(Point(x: -1150, y: 120)) == nil)

        let observation = try await observer.currentDetailedObservation()
        #expect(observation.generation == 1)

        // Empty point, invalid points, and degenerate/invalid frames all return nil.
        #expect(await observer.hitTest(Point(x: 500, y: 500)) == nil)
        #expect(await observer.hitTest(Point(x: 0, y: 0)) == nil)
        #expect(await observer.hitTest(Point(x: .nan, y: 120)) == nil)
        #expect(await observer.hitTest(Point(x: .infinity, y: 120)) == nil)

        // Secondary display negative coordinates and inclusive max bounds match `Rect.contains`.
        let inside = await observer.hitTest(Point(x: -1150, y: 120))
        #expect(inside?.id == ElementID(rawValue: "secondary-display-btn"))
        let onMaxEdge = await observer.hitTest(Point(x: -1100, y: 140))
        #expect(onMaxEdge?.id == ElementID(rawValue: "secondary-display-btn"))
        let justOutside = await observer.hitTest(Point(x: -1099.5, y: 140))
        #expect(justOutside == nil)
        await observer.stop()
    }

    @Test func hitTestTracksGenerationAndSystemDialogsAndBreaksTiesDeterministically() async throws {
        let finder = makeApp("Finder", pid: 904, bundleID: "com.apple.finder")
        let tcc = makeApp("TCC", pid: 905, bundleID: "com.apple.tcc.authorizationpromptservice")
        let own = makeApp("Versailles", pid: 4242, bundleID: "dev.versailles.app")
        let sharedRect = Rect(x: 100, y: 100, width: 80, height: 30)

        let firstSnapshot = makeSnapshot(app: finder, elements: [
            makeElement("first-finder", frame: sharedRect, depth: 1, app: finder),
            makeElement("tcc-allow", frame: Rect(x: 300, y: 300, width: 90, height: 28), depth: 1, app: tcc),
        ])
        let secondSnapshot = makeSnapshot(app: finder, elements: [
            // Exact same rect and depth; own UI must win over non-own even when earlier in array.
            makeElement("own-overlay", frame: sharedRect, depth: 1, app: own),
            makeElement("second-finder", frame: sharedRect, depth: 1, app: finder),
        ])
        let observer = ScreenObserver(
            accessibilityReader: ControlledAccessibilityReader(snapshots: [firstSnapshot, secondSnapshot]),
            screenSource: ControlledScreenSource(),
            configuration: makeConfiguration(
                settleTimeout: .milliseconds(10),
                ownProcessID: 4242,
                ownBundleIdentifiers: ["dev.versailles.app"]
            )
        )

        let first = try await observer.currentDetailedObservation()
        #expect(first.generation == 1)
        let firstHit = await observer.hitTest(Point(x: 140, y: 115))
        #expect(firstHit?.id == ElementID(rawValue: "first-finder"))
        #expect(firstHit?.generation == 1)

        // System dialog remains visible to hitTest.
        let tccHit = await observer.hitTest(Point(x: 340, y: 315))
        #expect(tccHit?.id == ElementID(rawValue: "tcc-allow"))
        #expect(tccHit?.owner == tcc)
        #expect(tccHit?.isOwnVersaillesUI == false)
        #expect(tccHit?.generation == 1)

        // After reobserve, generation advances and hitTest queries the new raw snapshot.
        let second = try await observer.reobserveDetailed(after: .wait(milliseconds: 1))
        #expect(second.generation == 2)
        let secondHit = await observer.hitTest(Point(x: 140, y: 115))
        #expect(secondHit?.id == ElementID(rawValue: "own-overlay"))
        #expect(secondHit?.isOwnVersaillesUI == true)
        #expect(secondHit?.generation == 2)
        #expect(await observer.hitTest(Point(x: 340, y: 315)) == nil)
        await observer.stop()
    }

    @Test func hitTestScalesLinearlyNotQuadratically() async throws {
        func makeGridSnapshot(count: Int) -> AccessibilitySnapshot {
            let app = makeApp("LargeApp", pid: 910)
            var elements: [ScreenElement] = []
            elements.reserveCapacity(count)
            for index in 0..<count {
                let x = Double((index % 100) * 20)
                let y = Double((index / 100) * 20)
                elements.append(makeElement(
                    "el-\(index)",
                    role: .button,
                    rawRole: "AXButton",
                    frame: Rect(x: x, y: y, width: 18, height: 18),
                    depth: 1
                ))
            }
            return makeSnapshot(app: app, elements: elements)
        }

        // Scaling check over doubling scales. A linear scan roughly doubles per step; a
        // quadratic scan roughly quadruples. Wall-clock medians of `await observer.hitTest`
        // calls were flaky under a loaded parallel suite: every probe was an actor hop, so a
        // stalled executor or a core change inflated one scale and looked like a 3x step.
        // The scan itself is `RawHitTestIndex.hitTest` (the observer's `hitTest` only forwards to
        // the latest index), so this times the index directly, synchronously, with
        // `fastestThreadCPUTimes` (thread CPU time, interleaved scales, fastest round).
        // The 1 ms floor only stabilizes a tiny measured denominator on very fast machines --
        // every ceiling below is a multiple of a measured time, never an independent absolute
        // bound, so a quadratic mutant cannot hide under a fixed floor.
        // On a busy Mac one scale may still run on the slower cores, so the measure is taken up to
        // five times and one linear reading is enough. A quadratic scan is quadratic in all of them.
        let scales = [1_000, 2_000, 4_000]
        let ownBundleIdentifiers: Set<String> = []
        let indexes = scales.map { count -> RawHitTestIndex in
            let snapshot = makeGridSnapshot(count: count)
            return RawHitTestIndex(
                snapshot: snapshot,
                generation: 1,
                valueClassification: ObservationValuePolicy.classify(snapshot),
                ownProcessID: -1,
                ownBundleIdentifiers: ownBundleIdentifiers
            )
        }

        @Sendable func probeRound(on index: RawHitTestIndex) -> Int {
            var hits = 0
            for probe in 0..<200 {
                let x = Double((probe % 100) * 20 + 5)
                let y = Double((probe / 100) * 20 + 5)
                if index.hitTest(Point(x: x, y: y)) != nil {
                    hits += 1
                }
            }
            return hits
        }
        for index in indexes {
            #expect(probeRound(on: index) == 200)
        }
        #expect(indexes[indexes.count - 1].hitTest(Point(x: 9999, y: 9999)) == nil)

        let denominatorFloor = Duration.milliseconds(1)
        var readings: [[Duration]] = []
        var isLinear = false
        while !isLinear, readings.count < 5 {
            let durations = await fastestThreadCPUTimes(indexes.map { index in
                { @Sendable in _ = probeRound(on: index) }
            })
            readings.append(durations)
            // Linear: each step stays below 3x (quadratic would be ~4x) and the whole below 8x (~16x).
            isLinear = (0..<(durations.count - 1)).allSatisfy { durations[$0 + 1] < max(durations[$0], denominatorFloor) * 3 }
                && durations[durations.count - 1] < max(durations[0], denominatorFloor) * 8
        }
        #expect(isLinear, "hitTest is not linear from \(scales[0]) to \(scales[scales.count - 1]) elements in any reading; fastest CPU times: \(readings)")
    }
}
