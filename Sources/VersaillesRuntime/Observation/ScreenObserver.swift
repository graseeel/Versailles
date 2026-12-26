import Foundation
import VersaillesCore
import VersaillesPlatform

/// Configuration for the real-time screen observer.
public struct ScreenObserverConfiguration: Hashable, Sendable {
    /// Accessibility query used for current snapshots.
    public var snapshotQuery: AccessibilityQuery
    /// Low-resolution continuous capture used both for vision context and reduced-frame diffs.
    /// The observer always forces `excludeOwnWindows` on this value before using it.
    public var captureConfiguration: CaptureConfiguration
    /// How long a prefetch/current snapshot can be reused before another AX traversal is needed.
    public var snapshotReuseWindow: Duration
    /// How long a reading made while the person spoke serves the request, in an application that announces its changes
    /// and announced none since. What only the picture shows is not announced, so it is short.
    public var speechReuseWindow: Duration = .seconds(2)
    /// Maximum wait for post-action UI settlement.
    public var settleTimeout: Duration
    /// Reduced-frame ratio at or below which a frame is considered stable.
    public var frameSettleChangeRatio: Double
    /// Required quiet time after the last unstable frame before accepting a stable frame.
    public var frameSettleQuietWindow: Duration
    /// Quiet time, after the action and after its last signal, before a change heard during the action is read.
    public var heardQuietWindow: Duration
    /// Longest that quiet is waited for after the action when signals keep coming.
    public var heardSettleCeiling: Duration
    /// Delay between dropping capture to idle and cancelling the stream outside a session.
    public var idleStopDelay: Duration
    /// Process identity used only for diagnostic own-Versailles metadata.
    public var ownProcessID: Int32?
    /// Bundle identities used only for diagnostic own-Versailles metadata.
    public var ownBundleIdentifiers: Set<String>
    /// Whether the latest frame image is attached to observation updates.
    public var includeImageInUpdates: Bool
    /// Maximum extra wait for the platform frontmost-application lookup before falling back to the
    /// factual application that owns the accessibility snapshot.
    public var frontmostLookupTimeout: Duration
    /// The reading of a document's whole tree for instructions aimed at the agent (`PageInstructionScanning`):
    /// every element whatever its frame, far past the planner's bound. Read once per document, in the
    /// background, starting with its first observation. Nil turns the reading off.
    public var pageScanQuery: AccessibilityQuery?

    /// Whether an active observation keeps the frame stream on. Off until its cost is measured: pictures are then
    /// captured when a snapshot needs one.
    public var streamsFrames = false
    /// Whether the ordinary wait ends at the first accessibility notification. Off in the app: the first one is often
    /// only the start of a change, so the wait runs to the ceiling and only `showsSettledChange` shortens it.
    public var notificationsEndWait = true
    /// How old the last reading may be for listening to start before an action: an older screen may differ for
    /// reasons of its own.
    public var listeningSnapshotAge = Duration.seconds(1)
    /// The same for a screen whose application would have announced a change and announced none since
    /// (`isStillAsRead`): a model takes longer than the other limit to choose a step.
    public var unchangedSnapshotAge = Duration.seconds(3)
    /// How long an application that announces its changes must say nothing, after one, for the wait to end
    /// (`showsNewContent`); also the least time between two readings of the same wait.
    public var quietAfterChange = Duration.milliseconds(100)
    /// How long an application just started is left alone before it is read: its window may come before what it shows, and
    /// is still growing into place in a picture.
    public var quietAfterLaunch = Duration.milliseconds(200)

    public init(
        snapshotQuery: AccessibilityQuery = AccessibilityQuery(
            maxElements: 500,
            maxDepth: 32,
            interactiveOnly: false,
            includeOffscreen: false,
            maxShownInPage: 1_500
        ),
        captureConfiguration: CaptureConfiguration = CaptureConfiguration(
            display: nil,
            maxDimension: 768,
            format: .jpeg(quality: 0.55),
            idleFPS: 0.2,
            activeFPS: 15,
            changeThreshold: 0,
            excludeOwnWindows: true,
            showsCursor: false
        ),
        snapshotReuseWindow: Duration = .milliseconds(500),
        settleTimeout: Duration = .milliseconds(450),
        frameSettleChangeRatio: Double = 0.01,
        frameSettleQuietWindow: Duration = .milliseconds(30),
        heardQuietWindow: Duration = .milliseconds(80),
        heardSettleCeiling: Duration = .milliseconds(150),
        idleStopDelay: Duration = .seconds(30),
        ownProcessID: Int32? = ProcessInfo.processInfo.processIdentifier,
        ownBundleIdentifiers: Set<String> = [],
        includeImageInUpdates: Bool = true,
        frontmostLookupTimeout: Duration = .milliseconds(75),
        pageScanQuery: AccessibilityQuery? = AccessibilityQuery(
            maxElements: 3_000,
            maxDepth: 64,
            interactiveOnly: false,
            includeOffscreen: true
        )
    ) {
        self.snapshotQuery = snapshotQuery
        self.captureConfiguration = captureConfiguration
        self.snapshotReuseWindow = snapshotReuseWindow
        self.settleTimeout = settleTimeout
        self.frameSettleChangeRatio = frameSettleChangeRatio
        self.frameSettleQuietWindow = frameSettleQuietWindow
        self.heardQuietWindow = heardQuietWindow
        self.heardSettleCeiling = heardSettleCeiling
        self.idleStopDelay = idleStopDelay
        self.ownProcessID = ownProcessID
        self.ownBundleIdentifiers = ownBundleIdentifiers
        self.includeImageInUpdates = includeImageInUpdates
        self.frontmostLookupTimeout = frontmostLookupTimeout
        self.pageScanQuery = pageScanQuery
    }
}

/// Broadcasts measurement events to any number of bench or diagnostic subscribers.
final class ObservationMeasurementBroadcast: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers: [UUID: AsyncStream<ObservationMeasurement>.Continuation] = [:]
    private var finished = false

    func makeStream() -> AsyncStream<ObservationMeasurement> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            lock.lock()
            if finished {
                lock.unlock()
                continuation.finish()
                return
            }
            subscribers[id] = continuation
            lock.unlock()
            continuation.onTermination = { _ in
                self.lock.lock()
                _ = self.subscribers.removeValue(forKey: id)
                self.lock.unlock()
            }
        }
    }

    func yield(_ measurement: ObservationMeasurement) {
        lock.lock()
        let continuations = Array(subscribers.values)
        lock.unlock()
        for continuation in continuations {
            continuation.yield(measurement)
        }
    }

    func finish() {
        lock.lock()
        let continuations = Array(subscribers.values)
        subscribers.removeAll()
        finished = true
        lock.unlock()
        for continuation in continuations {
            continuation.finish()
        }
    }
}

/// Serializes capture activity transitions without making observer activation wait for the
/// platform capture object. Each queued transition awaits the previous one, so an idle transition
/// cannot overtake a newer active transition even when the underlying calls are slow.
private final class CaptureActivityController: @unchecked Sendable {
    private let screenSource: any ScreenSource
    private let lock = NSLock()
    private var tail: Task<Void, Never>?
    private var pendingTasks: [UUID: Task<Void, Never>] = [:]
    private var cancelledTasks: [Task<Void, Never>] = []
    private var stopped = false

    init(screenSource: any ScreenSource) {
        self.screenSource = screenSource
    }

    func setActivity(_ level: CaptureActivity) {
        let taskID = UUID()
        lock.lock()
        guard !stopped else {
            lock.unlock()
            return
        }
        let previous = tail
        let source = screenSource
        let task = Task { [weak self] in
            await previous?.value
            guard let self, self.shouldRun() else {
                self?.removeTask(taskID)
                return
            }
            await source.setActivity(level)
            self.removeTask(taskID)
        }
        tail = task
        pendingTasks[taskID] = task
        lock.unlock()
    }

    func stop() {
        lock.lock()
        stopped = true
        let pending = Array(pendingTasks.values)
        tail = nil
        pendingTasks.removeAll()
        cancelledTasks.append(contentsOf: pending)
        lock.unlock()
        for task in pending {
            task.cancel()
        }
    }

    func awaitStoppedTasks() async {
        let tasks = takeCancelledTasks()
        for task in tasks {
            await task.value
        }
    }

    private func takeCancelledTasks() -> [Task<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        let tasks = cancelledTasks
        cancelledTasks.removeAll()
        return tasks
    }

    private func removeTask(_ id: UUID) {
        lock.lock()
        pendingTasks.removeValue(forKey: id)
        lock.unlock()
    }

    private func shouldRun() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !stopped
    }
}

/// Bounded frontmost-application lookup. A platform reader that never answers cannot hold the whole
/// observation open; the timeout path (and a reader error) answer `.unknown`, which leaves the
/// snapshot's factual root application as fallback. Versailles in front stays `.ownProcess`.
private final class FrontmostApplicationLookup: @unchecked Sendable {
    private let waiter: ObserverValueWaiter<FrontmostResolution>
    private let sourceTask: Task<Void, Never>
    private let timeoutTask: Task<Void, Never>

    init(
        accessibilityReader: any AccessibilityReader,
        timeout: Duration,
        clock: any ObservationClock
    ) {
        let waiter = ObserverValueWaiter<FrontmostResolution>()
        self.waiter = waiter
        self.sourceTask = Task {
            let value = (try? await accessibilityReader.frontmostResolution()) ?? .unknown
            waiter.complete(value)
        }
        self.timeoutTask = Task {
            do {
                if timeout > .zero {
                    try await clock.sleep(for: timeout)
                }
                waiter.complete(.unknown)
            } catch {
                // A completed lookup cancels the timeout before it can publish the fallback.
            }
        }
    }

    func value() async -> FrontmostResolution {
        let value = await withTaskCancellationHandler {
            await waiter.wait()
        } onCancel: {
            waiter.complete(.unknown)
        }
        sourceTask.cancel()
        timeoutTask.cancel()
        return value
    }
}

/// Observes accessibility state and reduced screen frames for the real-time coordinator.
///
/// The portable `Observer` methods return the compact `ObservationUpdate` consumed by the current
/// coordinator port. The detailed methods additionally expose generation, raw gate metadata and
/// measurements without requiring older observer implementations to change.
public actor ScreenObserver: EarlyReadingObserver, PageInstructionScanning {
    private struct InflightObservation {
        var id: UInt64
        var task: Task<ScreenObservation, Error>
        var interestedWaiters: Set<UUID> = []
    }

    private let accessibilityReader: any AccessibilityReader
    private let screenSource: any ScreenSource
    private let configuration: ScreenObserverConfiguration
    private let clock: any ObservationClock
    private let settleCenter: SettleSignalCenter
    private let measurements = ObservationMeasurementBroadcast()
    private let ownBundleIdentifiers: Set<String>
    private let activityController: CaptureActivityController
    private let stableFrameRatio: Double

    /// Notifications and changed frames received since the observer exists; only for the log.
    private var heardChanges = 0
    /// The latest notifications, newest last, for the log of a wait (`SettleDiagnostics`); bounded.
    private var recentChanges: [(number: Int, at: ContinuousClock.Instant, kind: AccessibilityChange.Kind)] = []
    private static let recentChangesKept = 256
    /// When each application listened to last said that what it shows changed.
    private var contentChangedAt: [Int32: ContinuousClock.Instant] = [:]
    private var movedFrames = 0
    /// When the last of those came.
    private var signalAt: ContinuousClock.Instant?
    /// The reading made while the person speaks (`readWhileSpeaking`): under way, and the one that came of it.
    private var speechOperation: (id: UInt64, startedAt: ContinuousClock.Instant)?
    private var speechGeneration: UInt64?
    /// Told of the first signal after an early reading was handed out.
    private var earlyReader: (@Sendable (EarlyReading) -> Void)?

    private var isActive = false
    private var generation: UInt64 = 0
    private var invalidationEpoch: UInt64 = 0
    private var nextObservationOperationID: UInt64 = 0
    private var inflightObservation: InflightObservation?
    /// What was heard since just before the action now running (`listenBeforeAction`), until it is read.
    private var listening: ActionListening?
    private var latestObservation: ScreenObservation?
    /// `latestObservation` came from `controls()`: steps may point at it, and nobody else is handed it as the screen.
    private var latestIsControlsOnly = false
    /// `latestObservation` was read without the picture a model would be sent (`tree`).
    private var latestLacksPicture = false
    /// The application of `latestObservation` was already announcing its changes as that reading began.
    private var latestWasListenedTo = false
    private var latestHitTestIndex: RawHitTestIndex?
    private var latestSnapshotInstant: ContinuousClock.Instant?
    private var latestGenerationInvalidated = false
    private var latestFrame: ScreenFrame?
    /// What was in front when `latestFrame` arrived: it may be older than the application now in front.
    private var latestFrameFront = FrontmostResolution.unknown
    private var latestFrameReceptionSequence: UInt64 = 0
    private var frameMonitorTask: Task<Void, Never>?
    private var frameMonitorID: UInt64 = 0
    /// One change stream per application the requests touch, only while active.
    private var accessibilityMonitors: [Int32: (app: AppRef, askedAgain: Bool, task: Task<Void, Never>)] = [:]
    private var activeSince: ContinuousClock.Instant?
    private var nextMonitorID: UInt64 = 0
    private var idleStopTask: Task<Void, Never>?
    private var stopped = false
    /// Whole-tree readings for suspicious instructions, one per document (`PageInstructionScanning`).
    private var pageScans = PageScanCache()
    /// The document of the last reading: only its scan goes on.
    private var documentInFront: ScreenDocument?
    private var pageScanTask: Task<Void, Never>?
    /// The part being read now, cut short by any other reading.
    private var pagePart: Task<PageInstructionScan?, Never>?
    private var readingsUnderWay = 0

    public init(
        accessibilityReader: any AccessibilityReader,
        screenSource: any ScreenSource,
        configuration: ScreenObserverConfiguration = ScreenObserverConfiguration()
    ) {
        self.init(
            accessibilityReader: accessibilityReader,
            screenSource: screenSource,
            configuration: configuration,
            observationClock: ContinuousObservationClock()
        )
    }

    init(
        accessibilityReader: any AccessibilityReader,
        screenSource: any ScreenSource,
        configuration: ScreenObserverConfiguration,
        observationClock: any ObservationClock
    ) {
        var effectiveConfiguration = configuration
        effectiveConfiguration.captureConfiguration.excludeOwnWindows = true
        self.accessibilityReader = accessibilityReader
        self.screenSource = screenSource
        self.configuration = effectiveConfiguration
        self.clock = observationClock
        self.settleCenter = SettleSignalCenter(clock: observationClock)
        var bundleIdentifiers = configuration.ownBundleIdentifiers
        if let mainBundleIdentifier = Bundle.main.bundleIdentifier {
            bundleIdentifiers.insert(mainBundleIdentifier)
        }
        self.ownBundleIdentifiers = bundleIdentifiers
        self.activityController = CaptureActivityController(screenSource: screenSource)
        if configuration.frameSettleChangeRatio.isFinite {
            self.stableFrameRatio = min(1, max(0, configuration.frameSettleChangeRatio))
        } else {
            self.stableFrameRatio = 0.01
        }
    }

    deinit {
        inflightObservation?.task.cancel()
        frameMonitorTask?.cancel()
        for monitor in accessibilityMonitors.values { monitor.task.cancel() }
        idleStopTask?.cancel()
        activityController.stop()
        pageScans.removeAll()
        pageScanTask?.cancel()
        pagePart?.cancel()
    }

    /// Starts active capture and prefetches one accessibility snapshot without awaiting either operation.
    public func beginActiveObservation() async {
        await beginActiveObservation(readingAhead: true)
    }

    public func beginActiveObservation(readingAhead: Bool) async {
        guard !stopped else { return }
        prepareCapture()
        guard !isActive else {
            if readingAhead { startSnapshotIfNeeded(kind: .prefetch) }
            return
        }
        isActive = true
        idleStopTask?.cancel()
        idleStopTask = nil

        activeSince = clock.now
        if configuration.streamsFrames {
            activityController.setActivity(.active)
            startFrameMonitorIfNeeded()
        }
        startAccessibilityMonitorIfNeeded()
        if readingAhead { startSnapshotIfNeeded(kind: .prefetch) }
    }

    /// The person opened the panel or is speaking: a picture is likely soon.
    private func prepareCapture() {
        guard configuration.includeImageInUpdates, frameMonitorTask == nil else { return }
        let (source, capture) = (screenSource, configuration.captureConfiguration)
        Task { await source.prepareCapture(capture) }
    }

    /// Drops capture to idle and schedules stream shutdown outside the session.
    public func endActiveObservation() async {
        listening = nil
        guard !stopped, isActive else { return }
        isActive = false
        activityController.setActivity(.idle)
        cancelAccessibilityMonitors()
        scheduleIdleStopIfNeeded()
    }

    /// Stops all observer work permanently and finishes measurement streams.
    public func stop() async {
        stopped = true
        isActive = false
        activityController.stop()
        inflightObservation?.task.cancel()
        inflightObservation = nil
        frameMonitorTask?.cancel()
        frameMonitorTask = nil
        frameMonitorID = 0
        cancelAccessibilityMonitors()
        idleStopTask?.cancel()
        idleStopTask = nil
        pageScans.removeAll()
        pageScanTask?.cancel()
        pagePart?.cancel()
        settleCenter.completeAll(evidence: .cancelled)
        measurements.finish()
    }

    /// Returns the current snapshot generation. Zero means no snapshot has completed yet.
    public func currentGeneration() -> UInt64 {
        generation
    }

    func testingSettleWaiterCount() -> Int {
        settleCenter.waiterCount
    }

    func testingSettleWaiterVersions() -> [UInt64] {
        settleCenter.waiterVersions
    }

    func testingInflightInterestCount() -> Int {
        inflightObservation?.interestedWaiters.count ?? 0
    }

    func testingAwaitStoppedActivityTasks() async {
        await activityController.awaitStoppedTasks()
    }

    /// Notifications and changed frames taken in so far.
    func testingSignalsHeard() -> Int { heardChanges + movedFrames }

    // MARK: Whole-page reading for suspicious instructions

    /// The assessment alone, for whoever does not need to know whether the page was read whole.
    public func pageInstructionAssessment(for snapshot: AccessibilitySnapshot) async -> ScreenInstructionAssessment? {
        await pageInstructionScan(for: snapshot)?.assessment
    }

    public func pageInstructionScan(for snapshot: AccessibilitySnapshot) async -> PageInstructionScan? {
        guard !stopped, configuration.pageScanQuery != nil else { return nil }
        startPageScanIfNeeded(for: snapshot)
        let document = ScreenDocument(snapshot: snapshot)
        guard let entry = pageScans[document] else { return nil }
        if let latest = entry.latest { return latest }
        let first = await entry.first.value
        return pageScans[document]?.latest ?? first
    }

    /// Reads the whole tree of the document in front, beside the observation and without delaying it.
    private func lookForInstructions(in snapshot: AccessibilitySnapshot) {
        documentInFront = ScreenDocument(snapshot: snapshot)
        startPageScanIfNeeded(for: snapshot)
        goOnWithPageScan()
    }

    private func startPageScanIfNeeded(for snapshot: AccessibilitySnapshot) {
        guard !stopped, let baseQuery = configuration.pageScanQuery else { return }
        let document = ScreenDocument(snapshot: snapshot)
        guard pageScans[document] == nil else { return }
        let query = PageInstructionReading.query(for: snapshot.app, base: baseQuery)
        let read = readPagePart(query)
        pageScans.insert(.init(query: query, first: read), for: document)
        Task { [weak self] in
            guard let part = await read.value else { return }
            await self?.firstPartRead(part, of: document, sweep: query.sweep)
        }
    }

    private func readPagePart(_ query: AccessibilityQuery) -> Task<PageInstructionScan?, Never> {
        let reader = accessibilityReader
        let (ownProcessID, ownBundleIdentifiers) = (configuration.ownProcessID, ownBundleIdentifiers)
        return Task {
            guard let read = try? await reader.snapshot(query) else { return nil }
            var part = PageInstructionScan(
                assessment: PageInstructionReading.assess(read, ownProcessID: ownProcessID, ownBundleIdentifiers: ownBundleIdentifiers),
                isWhole: !read.truncated)
            part.elements = read.elements.count
            return part
        }
    }

    // A long page is read in parts, each within the limits of the first. The others wait for a pause: no reading under way,
    // and one that starts takes the application back at once.

    /// Between two parts, and between two looks for a pause.
    private static let pageScanRest = Duration.milliseconds(250)
    /// Past this many, what was not read stays unread, and the page is never said to be clean.
    private static let mostPageScanParts = 40

    private func firstPartRead(_ part: PageInstructionScan, of document: ScreenDocument, sweep: UUID?) {
        pageScans.update(document, sweep: sweep, with: part, counts: false)
        goOnWithPageScan()
    }

    /// Reads on the document in front, behind, when its reading was cut short.
    private func goOnWithPageScan() {
        guard pageScanTask == nil, isPageScanCutShort else { return }
        pageScanTask = Task { [weak self, clock] in
            while await self?.isPageScanCutShort == true, !Task.isCancelled {
                guard (try? await clock.sleep(for: Self.pageScanRest)) != nil else { break }
                await self?.readNextPagePart()
            }
            await self?.endPageScan()
        }
    }

    private var isPageScanCutShort: Bool {
        guard !stopped, let documentInFront, let entry = pageScans[documentInFront], let latest = entry.latest else { return false }
        return !latest.isWhole && !entry.isStuck && entry.parts < Self.mostPageScanParts
    }

    private func readNextPagePart() async {
        guard isPageScanCutShort, readingsUnderWay == 0, let document = documentInFront, let query = pageScans[document]?.query
        else { return }
        let read = readPagePart(query)
        pagePart = read
        let part = await read.value
        pagePart = nil
        if let part {
            pageScans.update(document, sweep: query.sweep, with: part, counts: !read.isCancelled)
        } else if !read.isCancelled {
            pageScans.partFailed(document, sweep: query.sweep)
        }
    }

    private func endPageScan() { pageScanTask = nil }

    /// A reading somebody waits for starts now.
    private func beginReading() {
        readingsUnderWay += 1
        pagePart?.cancel()
    }

    private func endReading() { readingsUnderWay -= 1 }

    /// Emits one measurement for each newly captured observation.
    public func measurementEvents() -> AsyncStream<ObservationMeasurement> {
        measurements.makeStream()
    }

    /// Validates that all element references in an action belong to the current generation and snapshot.
    ///
    /// Fails closed when the reference generation is zero/missing, no snapshot has been published,
    /// the current generation has been invalidated (including during the settle window), or the
    /// generations differ.
    public func validateElementReferences(in action: Action, generation referenceGeneration: UInt64) throws {
        let references = Self.elementReferences(in: action)
        guard !references.isEmpty else { return }
        guard referenceGeneration > 0,
              generation > 0,
              !latestGenerationInvalidated,
              referenceGeneration == generation,
              let current = latestObservation else {
            throw ScreenObserverError.staleElementReference(
                element: references[0],
                referenceGeneration: referenceGeneration,
                currentGeneration: generation
            )
        }
        for id in references where !current.update.snapshot.elements.contains(where: { $0.id == id }) {
            throw VersaillesError.elementNotFound(id)
        }
    }

    /// Hit-tests `point` (global screen coordinates, in points) against the unfiltered raw snapshot
    /// of the most recent published observation, including own Versailles UI and system dialogs.
    ///
    /// Never exposes element `value`. Returns `nil` before any observation completes, for
    /// non-finite points, or when no element with a valid positive frame contains `point`.
    public func hitTest(_ point: Point) -> ObservedHit? {
        latestHitTestIndex?.hitTest(point)
    }

    public func currentObservation() async throws -> ObservationUpdate {
        try await currentDetailedObservation().update
    }

    /// Returns a current detailed observation, reusing a very recent prefetch when it is still valid.
    public func currentDetailedObservation() async throws -> ScreenObservation {
        try throwIfStopped()
        // A reading kept from before is of a screen the person can no longer see.
        if let reason = screenSource.outOfReach { throw reason }
        if let cached = reusableCachedObservation() {
            return cached
        }
        if let kept = await keptFromSpeech() { return kept }
        // Something changed after the reading made during the speech began: it may hold what was there before.
        if let speechOperation, inflightObservation?.id == speechOperation.id, signalled(since: speechOperation.startedAt) {
            inflightObservation?.task.cancel()
            inflightObservation = nil
        }
        let task: Task<ScreenObservation, Error>
        let operationID: UInt64
        if let existing = inflightObservation, !existing.task.isCancelled {
            task = existing.task
            operationID = existing.id
        } else {
            task = startObservationTask(kind: .current)
            operationID = nextObservationOperationID
        }
        return try await value(of: task, operationID: operationID)
    }

    /// A reading this recent, with nothing announced since, is not made again.
    private static let speechReadingAge = Duration.milliseconds(300)

    public func readWhileSpeaking() async -> Bool {
        guard !stopped, isActive, inflightObservation == nil else { return false }
        if !latestGenerationInvalidated, let started = latestObservation?.measurement.snapshotStartedAt,
           started.duration(to: clock.now) <= Self.speechReadingAge, !signalled(since: started) { return false }
        prepareCapture()
        let task = startObservationTask(kind: .prefetch)
        let id = nextObservationOperationID
        speechOperation = (id, clock.now)
        let read = try? await task.value
        if speechOperation?.id == id {
            speechOperation = nil
            speechGeneration = read?.generation
        }
        return true
    }

    private func signalled(since instant: ContinuousClock.Instant) -> Bool { signalAt.map { $0 >= instant } ?? false }

    private var speechReading: ScreenObservation? {
        guard !latestGenerationInvalidated, let latestObservation, latestObservation.generation == speechGeneration,
              let latestSnapshotInstant,
              latestSnapshotInstant.duration(to: clock.now) <= configuration.speechReuseWindow,
              accessibilityReader.observesChanges(of: latestObservation.update.snapshot.app) == true,
              !signalled(since: latestObservation.measurement.snapshotStartedAt) else { return nil }
        return latestObservation
    }

    /// The reading made during the speech, when nothing changed since: no announcement, and the same application and
    /// window in front, asked now. A password field in focus or a system dialog is always read again.
    private func keptFromSpeech() async -> ScreenObservation? {
        guard let reading = speechReading, let now = await glance(), now.snapshot.app.pid == reading.update.snapshot.app.pid,
              now.snapshot.windowTitle == reading.update.snapshot.windowTitle,
              speechReading?.generation == reading.generation else { return nil }
        return reused(reading)
    }

    public func readNow() async throws -> ObservationUpdate {
        try throwIfStopped()
        invalidateLatestGeneration()
        inflightObservation?.task.cancel()
        inflightObservation = nil
        // With its number and owners, as any reading a step may point at.
        let read = try await currentDetailedObservation()
        var update = read.update
        update.generation = read.generation
        update.metadata = read.metadata
        return update
    }

    public func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await reobserveDetailed(after: action).update
    }

    /// Starts listening right before an action, so that a change that arrives while it runs is not lost. Only for
    /// actions that stay in the screen they act on: one that may open a window, a page or an app keeps the full wait.
    public func listenBeforeAction() async {
        pagePart?.cancel()
        guard !stopped, let latestObservation, !latestGenerationInvalidated, !latestIsControlsOnly else { return }
        // A screen read long ago may differ for reasons of its own, which would pass for the action's effect.
        guard let age = latestSnapshotInstant?.duration(to: clock.now),
              age <= configuration.listeningSnapshotAge
                || (age <= configuration.unchangedSnapshotAge && isStillAsRead(latestObservation)) else { return }
        listening = ActionListening(
            before: latestObservation.update.snapshot, generation: generation,
            frameSequence: latestFrameReceptionSequence, baseline: settleBaseline()
        )
    }

    /// Whether the application, listened to since before `reading`, would have said that its screen changed after it.
    /// A page may change without a word.
    private func isStillAsRead(_ reading: ScreenObservation) -> Bool {
        let snapshot = reading.update.snapshot
        return latestWasListenedTo && accessibilityReader.observesChanges(of: snapshot.app) == true
            && !signalled(since: reading.measurement.snapshotStartedAt)
            && !snapshot.elements.contains { $0.rawRole == "AXWebArea" }
    }

    /// How often, and how many times in a row, the next step's conditions must hold.
    private static let readinessPoll = Duration.milliseconds(20)
    private static let readinessAgreements = 2
    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    public func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? {
        guard !stopped else { return nil }
        // Nothing read before the action may be handed out after it.
        invalidateLatestGeneration()
        inflightObservation?.task.cancel()
        inflightObservation = nil
        let deadline = clock.now.advanced(by: configuration.settleTimeout)
        var agreed = 0
        while !Task.isCancelled {
            if let update = await probe(app, forTyping: forTyping) {
                agreed += 1
                if agreed >= Self.readinessAgreements { return .ready(update) }
            } else {
                agreed = 0
            }
            if clock.now >= deadline { break }
            try? await clock.sleep(for: Self.readinessPoll)
        }
        return .notReady
    }

    public func glance() async -> ObservationUpdate? {
        guard !stopped, let front = try? await accessibilityReader.frontmostApplication() else { return nil }
        return await probe(front, forTyping: false)
    }

    public func isStillSelected(_ tab: ScreenElement) async -> Bool? {
        // Of another reading, the same identifier may name another element.
        guard !stopped, latestObservation?.update.snapshot.elements.contains(tab) == true,
              let signs = await accessibilityReader.signs(of: [tab.id])?().first.flatMap({ $0 }) else { return nil }
        if signs.isGone { return false }
        return signs.isSelected == nil && signs.state == nil ? nil : signs.isSelected == true || signs.state == 1
    }

    /// The window around a page and the controls the page shows, without the picture: enough for a step the person's
    /// words already decide. Nil when a whole reading is at hand or on its way, which serves better.
    public func controls() async -> ObservationUpdate? {
        var query = configuration.snapshotQuery
        query.controlsOnly = true
        return await withoutPicture(query)
    }

    public func controlsNow() async -> ObservationUpdate? {
        guard !stopped, inflightObservation == nil else { return nil }
        invalidateLatestGeneration()
        return await controls()
    }

    /// Nothing here is asked of the application, which may be too busy to answer: the system says which one is in front
    /// and where its window is.
    public func frontNow() async -> ObservationUpdate? {
        guard !stopped, let front = try? await accessibilityReader.frontmostApplication(),
              front.pid != configuration.ownProcessID else { return nil }
        let window = await accessibilityReader.windowInFront(of: front, at: nil).map {
            ScreenElement(id: ElementID(rawValue: "front-window"), role: .window, rawRole: "AXWindow", frame: $0, app: front)
        }
        return ObservationUpdate(
            snapshot: AccessibilitySnapshot(app: front, elements: window.map { [$0] } ?? [], capturedAt: Date()),
            metadata: ObservationMetadata(focusedApp: front))
    }

    public func tree() async -> ObservationUpdate? { await withoutPicture(configuration.snapshotQuery) }

    private func withoutPicture(_ query: AccessibilityQuery) async -> ObservationUpdate? {
        guard !stopped, inflightObservation == nil, reusableCachedObservation() == nil, speechReading == nil else { return nil }
        let read = try? await captureSnapshotBody(
            kind: .current, operationStartedAt: clock.now, settleDuration: nil, settleEvidence: nil,
            staleFrameSequence: nil, query: query, wantsPicture: false)
        guard let read else { return nil }
        var update = read.update
        update.generation = read.generation
        update.metadata = read.metadata
        return update
    }

    /// How often the screen is looked at while a change or an application is waited for, and the least time between two
    /// looks when notifications keep coming. The looks end with the wait.
    private static let lookInterval = Duration.milliseconds(30)
    private static let leastLookInterval = Duration.milliseconds(15)

    /// The application in front, its window and the focus. Nil when nobody is known to be in front, or it is not the one
    /// `expected`: then nothing is asked of it.
    private func look(expecting expected: Int32? = nil, asking signs: (@Sendable () async -> [ElementSigns?])? = nil) async -> ScreenLook? {
        beginReading()
        defer { endReading() }
        guard let front = try? await accessibilityReader.frontmostApplication(),
              front.pid != configuration.ownProcessID, expected == nil || front.pid == expected else { return nil }
        var look = ScreenLook(pid: front.pid)
        if let tree = try? await accessibilityReader.snapshot(AccessibilityQuery(shortCheckOf: front)), tree.app.pid == front.pid {
            (look.windowTitle, look.windowIdentity) = (tree.windowTitle, tree.windowIdentity)
            look.windowFrame = tree.elements.first { $0.rawRole == "AXWindow" }?.frame
        }
        look.focus = (try? await accessibilityReader.focusedElementNow(in: front)).flatMap { $0 }.map(ScreenLook.Focus.init)
        if let read = await signs?(), read.count == 2 { (look.page, look.target) = (read[0], read[1]) }
        return look
    }

    public func watchBeforeAction(on target: ElementID?) async -> ScreenWatch? {
        guard !stopped else { return nil }
        let heard = heardChanges
        // The first element is the page, the second what is about to be clicked; an identifier nobody has stands for none.
        let none = ElementID(rawValue: "none")
        let page = latestObservation?.update.snapshot.elements.first { $0.rawRole == "AXWebArea" }?.id
        let signs = await accessibilityReader.signs(of: [page ?? none, target ?? none])
        guard let before = await look(asking: signs) else { return nil }
        return ScreenWatch(before: before, heard: heard, signs: signs)
    }

    public func firstChange(since watch: ScreenWatch) async -> ScreenChangeSign? {
        let ceiling = clock.now.advanced(by: configuration.settleTimeout)
        var heard = watch.heard
        var lastLook: ContinuousClock.Instant?
        while !stopped, !Task.isCancelled {
            // These say by themselves what happened. The others (a value, something in the tree) come from any clock or
            // video on the page: they only bring the next look forward.
            for change in recentChanges where change.number > watch.heard {
                switch change.kind {
                case .windowCreated, .windowClosed: return .window
                case .applicationActivated, .applicationDeactivated: return .application
                case .focusChanged: return .focus
                case .treeChanged, .valueChanged: break
                }
            }
            let now = clock.now
            let since = lastLook.map { $0.duration(to: now) } ?? Self.lookInterval
            if since >= Self.lookInterval || (heard != heardChanges && since >= Self.leastLookInterval) {
                heard = heardChanges
                if let sign = await look(asking: watch.signs).flatMap({ watch.before.sign(in: $0) }) { return sign }
                lastLook = clock.now
            }
            guard clock.now < ceiling else { return nil }
            try? await clock.sleep(for: .milliseconds(10))
        }
        return nil
    }

    public func watchFields(_ fields: [ScreenElement], title: Bool) async -> (@Sendable () async -> Bool)? {
        guard !stopped, !fields.isEmpty else { return nil }
        let reader = accessibilityReader
        let window = title ? latestObservation?.update.snapshot.elements.first { $0.rawRole == "AXWindow" }?.id : nil
        // A field that is gone was put away with what it held; its name may say whom it writes to.
        let signs = await reader.signs(of: fields.map(\.id) + [window].compactMap { $0 }), before = await signs?()
        let selected = await reader.selection(in: fields[0])
        var held: [(field: ScreenElement, value: String?)] = []
        for field in fields {
            // One that does not answer took its whole time: the others are not asked.
            guard let pinned = try? await reader.pin(field), case let .read(value, _)? = try? await reader.readWrittenField(pinned) else { break }
            held.append((pinned, value))
        }
        guard before != nil || !held.isEmpty else { return nil }
        return { [held] in
            if let before, let now = await signs?(), zip(before, now).contains(where: { old, new in
                old.flatMap { old in new.map(old.changed(to:)) } == true
            }) { return true }
            for (field, value) in held {
                guard case let .read(now, _)? = try? await reader.readWrittenField(field) else { return false }
                if now != value { return true }
            }
            guard let selected, let now = await reader.selection(in: fields[0]) else { return false }
            return now != selected
        }
    }

    private func probe(_ app: AppRef, forTyping: Bool) async -> ObservationUpdate? {
        beginReading()
        defer { endReading() }
        // Two elements: the window and, when there is one, the focused element, which a real reader puts in even
        // when the limit is reached.
        guard let front = try? await accessibilityReader.frontmostApplication(),
              front.pid == app.pid, front.pid != configuration.ownProcessID,
              let tree = try? await accessibilityReader.snapshot(AccessibilityQuery(
                  shortCheckOf: front
              )),
              tree.app.pid == front.pid,
              var window = tree.elements.first(where: { $0.rawRole == "AXWindow" }),
              window.subrole != "AXSystemDialog" else { return nil }
        window.value = nil
        var focus = try? await accessibilityReader.focusedElementNow(in: front)
        // A password field is never typed into nor sent keys to on this short check.
        if let found = focus, found.rawRole.contains("Secure") || found.subrole?.contains("Secure") == true { return nil }
        if forTyping {
            guard let found = focus, Self.textRoles.contains(found.rawRole), found.isEnabled else { return nil }
        }
        focus?.value = nil
        focus?.id = ElementID(rawValue: "ready-focus")
        focus?.isFocused = true
        let target = focus ?? window
        var snapshot = AccessibilitySnapshot(
            app: front, windowTitle: tree.windowTitle, elements: [window] + (focus.map { [$0] } ?? []), capturedAt: Date()
        )
        snapshot.windowIdentity = tree.windowIdentity
        let metadata = ObservationMetadata(
            focusedApp: front,
            focusedElement: ObservedFocusedElement(id: target.id, owner: front, rawRole: target.rawRole,
                                                   subrole: target.subrole),
            elementOwners: Dictionary(snapshot.elements.map { ($0.id, front) }, uniquingKeysWith: { first, _ in first })
        )
        // No generation: this is not a screen any element reference or later plan may point at.
        return ObservationUpdate(snapshot: snapshot, metadata: metadata)
    }

    /// Invalidates the current generation, waits for UI settlement and captures a fresh snapshot.
    public func reobserveDetailed(after action: Action) async throws -> ScreenObservation {
        try await reobserve(after: action, early: nil)
    }

    public func reobserveDetailed(after action: Action, picture: Bool) async throws -> ScreenObservation {
        try await reobserve(after: action, early: nil, picture: picture)
    }

    public func reobserveDetailed(
        after action: Action, picture: Bool, bringing brought: BroughtApplication
    ) async throws -> ScreenObservation {
        try await reobserve(after: action, early: nil, picture: picture, bringing: brought)
    }

    public func reobserveDetailed(
        after action: Action, early: @escaping @Sendable (EarlyReading) -> Void
    ) async throws -> ScreenObservation {
        try await reobserve(after: action, early: early)
    }

    private func reobserve(
        after action: Action, early: (@Sendable (EarlyReading) -> Void)?, picture: Bool = true, bringing brought: BroughtApplication? = nil
    ) async throws -> ScreenObservation {
        try throwIfStopped()
        if let reason = screenSource.outOfReach { throw reason }
        invalidateLatestGeneration()

        if let existing = inflightObservation {
            existing.task.cancel()
        }

        nextObservationOperationID += 1
        let operationID = nextObservationOperationID
        let operationStartedAt = clock.now
        let accessibilitySignalCutoff = Date()
        // The controls alone against a whole screen would pass for a change.
        let before = latestIsControlsOnly ? nil : latestObservation?.update.snapshot
        // Listening left over from an action that was never re-observed says nothing about this one.
        if listening?.generation != generation { listening = nil }
        // A frame that arrived while the action ran is the screen as it is now, not a stale one.
        let staleFrameSequence = listening?.frameSequence ?? latestFrameReceptionSequence
        let task = Task {
            try await self.runReobserveOperation(
                after: action,
                operationID: operationID,
                operationStartedAt: operationStartedAt,
                staleFrameSequence: staleFrameSequence,
                accessibilitySignalCutoff: accessibilitySignalCutoff,
                before: before,
                early: early,
                picture: picture,
                bringing: brought
            )
        }
        let baseline = listening?.baseline ?? settleBaseline()
        inflightObservation = InflightObservation(id: operationID, task: task)
        var observation = try await value(of: task, operationID: operationID)
        observation.measurement.settleDiagnostics = settleDiagnostics(
            since: baseline, actionEnded: operationStartedAt, before: before, after: observation.update.snapshot
        )
        return observation
    }

    private func settleBaseline() -> SettleBaseline {
        SettleBaseline(
            heard: heardChanges, frames: latestFrameReceptionSequence, movedFrames: movedFrames,
            registered: latestObservation.flatMap { accessibilityReader.observesChanges(of: $0.update.snapshot.app) }
        )
    }

    private func settleDiagnostics(
        since baseline: SettleBaseline, actionEnded: ContinuousClock.Instant,
        before: AccessibilitySnapshot?, after: AccessibilitySnapshot
    ) -> SettleDiagnostics {
        let heard = recentChanges.filter { $0.number > baseline.heard }
        func offset(_ instant: ContinuousClock.Instant) -> Int { Self.milliseconds(actionEnded.duration(to: instant)) }
        return SettleDiagnostics(
            heard: heardChanges - baseline.heard, frames: Int(latestFrameReceptionSequence - baseline.frames),
            movedFrames: movedFrames - baseline.movedFrames,
            changed: before.map { Self.differs($0, after) },
            registeredBefore: baseline.registered, registeredAfter: accessibilityReader.observesChanges(of: after.app),
            app: after.app.bundleID,
            installMs: accessibilityReader.observationInstallMilliseconds(of: after.app),
            since: activeSince.map { Self.milliseconds($0.duration(to: clock.now)) },
            firstMs: heard.first.map { offset($0.at) },
            lastMs: heard.last.map { offset($0.at) },
            kinds: Set(heard.map(\.kind.rawValue)).sorted()
        )
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds) * 1000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// Element identifiers are left out: a new reading may number the same screen again.
    private static func differs(_ before: AccessibilitySnapshot, _ after: AccessibilitySnapshot) -> Bool {
        before.app != after.app || before.windowTitle != after.windowTitle
            || before.elements.count != after.elements.count
            || zip(before.elements, after.elements).contains { old, new in
                old.role != new.role || old.title != new.title || old.label != new.label || old.value != new.value
                    || old.frame != new.frame || old.isEnabled != new.isEnabled
                    || old.isSelected != new.isSelected || old.isFocused != new.isFocused
            }
    }

    private func value(of task: Task<ScreenObservation, Error>, operationID: UInt64) async throws -> ScreenObservation {
        let interestID = UUID()
        addInterest(interestID, to: operationID)
        let waiter = ObserverValueWaiter<Result<ScreenObservation, Error>>()
        let forwardingTask = Task {
            waiter.complete(await task.result)
        }
        let result = await withTaskCancellationHandler {
            await waiter.wait()
        } onCancel: {
            waiter.complete(.failure(CancellationError()))
        }
        forwardingTask.cancel()
        removeInterest(interestID, from: operationID)
        return try result.get()
    }

    private func addInterest(_ interestID: UUID, to operationID: UInt64) {
        guard var inflight = inflightObservation, inflight.id == operationID else { return }
        inflight.interestedWaiters.insert(interestID)
        inflightObservation = inflight
    }

    private func removeInterest(_ interestID: UUID, from operationID: UInt64) {
        guard var inflight = inflightObservation, inflight.id == operationID else { return }
        guard inflight.interestedWaiters.remove(interestID) != nil else { return }
        if inflight.interestedWaiters.isEmpty {
            // Clear `inflightObservation` synchronously so a new non-cancelled caller cannot
            // attach to the cancelled task while it is unwinding.
            inflightObservation = nil
            inflight.task.cancel()
        } else {
            inflightObservation = inflight
        }
    }

    private func throwIfStopped() throws {
        if stopped { throw CancellationError() }
    }

    private func invalidateLatestGeneration() {
        invalidationEpoch += 1
        latestGenerationInvalidated = true
    }

    private func reusableCachedObservation() -> ScreenObservation? {
        guard !latestGenerationInvalidated, !latestIsControlsOnly, !latestLacksPicture,
              let latestObservation,
              let latestSnapshotInstant,
              latestSnapshotInstant.duration(to: clock.now) <= configuration.snapshotReuseWindow else {
            return nil
        }
        return reused(latestObservation)
    }

    private func reused(_ observation: ScreenObservation) -> ScreenObservation {
        var measurement = observation.measurement
        measurement.reusedSnapshot = true
        measurement.reusedAt = clock.now
        return ScreenObservation(
            update: observation.update,
            generation: observation.generation,
            metadata: observation.metadata,
            measurement: measurement,
            imageFrameInPoints: observation.imageFrameInPoints
        )
    }

    private func startSnapshotIfNeeded(kind: ObservationMeasurementKind) {
        guard inflightObservation == nil, reusableCachedObservation() == nil, speechReading == nil else { return }
        _ = startObservationTask(kind: kind)
    }

    private func startObservationTask(kind: ObservationMeasurementKind) -> Task<ScreenObservation, Error> {
        nextObservationOperationID += 1
        let operationID = nextObservationOperationID
        let operationStartedAt = clock.now
        let task = Task {
            try await self.runSnapshotOperation(
                operationID: operationID,
                kind: kind,
                operationStartedAt: operationStartedAt
            )
        }
        inflightObservation = InflightObservation(id: operationID, task: task)
        return task
    }

    private func runSnapshotOperation(
        operationID: UInt64,
        kind: ObservationMeasurementKind,
        operationStartedAt: ContinuousClock.Instant
    ) async throws -> ScreenObservation {
        defer {
            if inflightObservation?.id == operationID {
                inflightObservation = nil
            }
        }
        return try await captureSnapshotBody(
            kind: kind,
            operationStartedAt: operationStartedAt,
            settleDuration: nil,
            settleEvidence: nil,
            staleFrameSequence: nil
        )
    }

    private func runReobserveOperation(
        after action: Action,
        operationID: UInt64,
        operationStartedAt: ContinuousClock.Instant,
        staleFrameSequence: UInt64,
        accessibilitySignalCutoff: Date,
        before: AccessibilitySnapshot?,
        early: (@Sendable (EarlyReading) -> Void)?,
        picture: Bool,
        bringing brought: BroughtApplication?
    ) async throws -> ScreenObservation {
        defer {
            if inflightObservation?.id == operationID {
                inflightObservation = nil
            }
        }

        defer {
            listening = nil
            earlyReader = nil
        }
        // Listened to before it is read, an application just opened may be trusted to have stayed as it was read.
        if case .openApplication = action, case let .external(front) = await FrontmostApplicationLookup(
            accessibilityReader: accessibilityReader, timeout: configuration.frontmostLookupTimeout, clock: clock
        ).value() {
            observeChanges(of: front)
        }
        if let brought, let observation = try await readOnceReady(
            brought, startedAt: operationStartedAt, staleFrameSequence: staleFrameSequence, picture: picture
        ) {
            return observation
        }
        // Where a notification or a frame ends the wait, there is nothing to read ahead of.
        if configuration.notificationsEndWait || configuration.streamsFrames {
            if let observation = try await readAfterHeardChange(
                after: action, operationStartedAt: operationStartedAt, staleFrameSequence: staleFrameSequence,
                picture: picture
            ) {
                return observation
            }
        } else {
            if let observation = try await readDuringWait(
                after: action, startedAt: operationStartedAt, staleFrameSequence: staleFrameSequence,
                before: before, early: early, picture: picture
            ) {
                return observation
            }
        }

        let settleStarted = operationStartedAt
        // After a first read that showed no change yet, only what is left of the ceiling is waited.
        let waited = settleStarted.duration(to: clock.now)
        let evidence = await waitForSettle(
            accessibilitySignalCutoff: listening?.readAt ?? accessibilitySignalCutoff,
            ceiling: configuration.settleTimeout - waited
        )
        let settleDuration = settleStarted.duration(to: clock.now)
        if evidence == .cancelled {
            throw CancellationError()
        }
        try Task.checkCancellation()
        return try await captureSnapshotBody(
            kind: .reobserve,
            operationStartedAt: operationStartedAt,
            settleDuration: settleDuration,
            settleEvidence: evidence,
            staleFrameSequence: staleFrameSequence,
            wantsPicture: picture
        )
    }

    /// For how long an application brought forward shows the same window and focus before the next step.
    private static let steadyTime = Duration.milliseconds(80)

    /// The read after an application was opened or brought forward: as soon as it is in front with its window and a focus,
    /// provided that a look after the reading, `steadyTime` or more after the first, finds the same window and the same
    /// focus: the time an application gets to show that it was not done.
    ///
    /// For a step on what the window shows, the application must also announce its changes, and announce none from the
    /// first look to the last, and the reading must look whole (`BroughtApplication.mayBeWhole`).
    ///
    /// Nil leaves the rest of the wait to the ceiling, as always: the application came forward without a window (it is
    /// making or restoring one), a window came, went or took the place of the first, it could not be read, or it was not
    /// ready in time.
    private func readOnceReady(
        _ brought: BroughtApplication, startedAt: ContinuousClock.Instant, staleFrameSequence: UInt64, picture: Bool
    ) async throws -> ScreenObservation? {
        let app = brought.app
        // Listened to from now on, so that a window it opens meanwhile is heard; it ends with the request, like the others.
        observeChanges(of: app)
        let listener = accessibilityMonitors[app.pid]?.task
        // Its page is waited for anyway: a reading now would be thrown away.
        guard brought.needsOnlyFocus || !KnownApplications.isBrowser(app.bundleID) else { return nil }
        let heard = heardChanges
        func windowsCameOrWent() -> Bool {
            recentChanges.contains { $0.number > heard && [.windowCreated, .windowClosed].contains($0.kind) }
        }
        /// Listened to all along, it announced nothing after `instant`. What was heard goes when the request ends.
        func isQuiet(since instant: ContinuousClock.Instant) -> Bool {
            accessibilityMonitors[app.pid]?.task == listener && accessibilityReader.observesChanges(of: app) == true
                && contentChangedAt[app.pid].map { $0 <= instant } ?? true
        }
        let readsFrom = brought.wasRunning ? startedAt : startedAt.advanced(by: configuration.quietAfterLaunch)
        let steadyTime = brought.needsOnlyFocus ? Self.steadyTime : configuration.quietAfterChange
        let ceiling = startedAt.advanced(by: configuration.settleTimeout)
        // A reading started now must end by the ceiling: what is not ready by then is read there.
        func hasTimeToRead() -> Bool {
            clock.now.advanced(by: maxDuration(latestObservation?.measurement.snapshotDuration ?? .zero, steadyTime)) <= ceiling
        }
        var window: ScreenLook?
        var readings = 0
        // The last reading that was given up.
        var earlier: AccessibilitySnapshot?
        while clock.now < ceiling {
            try Task.checkCancellation()
            let lookedAt = clock.now
            let mayRead = brought.needsOnlyFocus || (lookedAt >= readsFrom && hasTimeToRead()
                && isQuiet(since: lookedAt.advanced(by: .zero - configuration.quietAfterChange)))
            if mayRead, let found = await look(expecting: app.pid) {
                guard found.windowFrame != nil, !windowsCameOrWent(), window?.isSameWindow(as: found) ?? true else { return nil }
                window = found
                if found.focus != nil || !brought.needsOnlyFocus, hasTimeToRead() {
                    let observation: ScreenObservation
                    do {
                        observation = try await captureSnapshotBody(
                            kind: .reobserve, operationStartedAt: startedAt, settleDuration: startedAt.duration(to: clock.now),
                            settleEvidence: .ready, staleFrameSequence: staleFrameSequence, wantsPicture: picture,
                            mayBeGivenUp: !brought.needsOnlyFocus)
                    } catch where !brought.needsOnlyFocus && !(error is CancellationError) {
                        // Its window may be giving its place to another.
                        return nil
                    }
                    let read = observation.update.snapshot
                    let epoch = invalidationEpoch
                    // No element of it may be acted on until the look after it agrees.
                    latestGenerationInvalidated = true
                    guard brought.needsOnlyFocus || BroughtApplication.mayBeWhole(read, since: earlier) else { return nil }
                    let left = clock.now.duration(to: lookedAt.advanced(by: steadyTime))
                    if left > .zero { try await clock.sleep(for: left) }
                    let after = await look(expecting: app.pid)
                    try Task.checkCancellation()
                    guard epoch == invalidationEpoch else { throw CancellationError() }
                    let staysAsRead = brought.needsOnlyFocus || isQuiet(since: lookedAt)
                    if after == found, staysAsRead, !windowsCameOrWent(), read.app.pid == app.pid,
                       read.windowTitle == found.windowTitle, read.windowIdentity == found.windowIdentity {
                        latestGenerationInvalidated = false
                        lookForInstructions(in: read)
                        return observation
                    }
                    if let after, !after.isSameWindow(as: found) { return nil }
                    (readings, earlier) = (readings + 1, read)
                    // Two at most before the one at the ceiling: a window that keeps changing is not read again and again.
                    if !brought.needsOnlyFocus, readings == 2 { return nil }
                }
            }
            try await clock.sleep(for: min(Self.readinessPoll, maxDuration(clock.now.duration(to: ceiling), .zero)))
        }
        return nil
    }

    /// The read for an action whose change was heard while it ran: once the signals go quiet (`heardQuietWindow`,
    /// at most `heardSettleCeiling` after the action) the tree is read, and kept when it already shows the whole
    /// effect (`showsSettledChange`). Nil when nothing was heard, a window or app changed, or the effect may still be
    /// coming: the ordinary wait goes on.
    private func readAfterHeardChange(
        after action: Action,
        operationStartedAt: ContinuousClock.Instant,
        staleFrameSequence: UInt64,
        picture: Bool
    ) async throws -> ScreenObservation? {
        guard listening != nil else { return nil }
        // Never past the ordinary ceiling, which this wait is part of.
        let cap = operationStartedAt.advanced(by: min(configuration.heardSettleCeiling, configuration.settleTimeout))
        while true {
            guard let heard = listening, !heard.sawNewSurface else { return nil }
            let now = clock.now
            // Signals still arriving at the cap, or none at all: in doubt, the ordinary wait.
            var until = now.advanced(by: .milliseconds(10))
            if let signal = heard.lastSignalAt {
                until = max(signal, operationStartedAt).advanced(by: configuration.heardQuietWindow)
                if now >= until { break }
            }
            if now >= cap { return nil }
            try await clock.sleep(for: now.duration(to: min(until, cap)))
        }
        guard let heard = listening, !heard.sawNewSurface else { return nil }
        let readAt = Date()
        let observation = try await captureSnapshotBody(
            kind: .reobserve,
            operationStartedAt: operationStartedAt,
            settleDuration: operationStartedAt.duration(to: clock.now),
            settleEvidence: .heardDuringAction,
            staleFrameSequence: staleFrameSequence,
            wantsPicture: picture
        )
        if listening?.sawNewSurface != true,
           Self.showsSettledChange(from: heard.before, to: observation.update.snapshot, after: action) {
            return observation
        }
        latestGenerationInvalidated = true
        listening?.readAt = readAt
        return nil
    }

    /// Reads the tree while the wait runs, whenever the signals go quiet, and never so late that the reading at the
    /// ceiling would start after it. Returns the one that ends the wait:
    /// - it shows the whole effect (`showsSettledChange`), after a signal, as `readAfterHeardChange` does;
    /// - the application announces its changes, showed new content and stayed quiet (`showsNewContent`);
    /// - after a change that voided the reading handed out, it says the same as the one before it.
    ///
    /// None of them applies to an action that may open something (nobody listened before it) nor once a window or an
    /// application came or went. Nil leaves the reading at the ceiling, as always.
    ///
    /// `early` gets the first reading that shows the action's effect, or the second one when nothing shows.
    private func readDuringWait(
        after action: Action,
        startedAt: ContinuousClock.Instant,
        staleFrameSequence: UInt64,
        before: AccessibilitySnapshot?,
        early: (@Sendable (EarlyReading) -> Void)?,
        picture: Bool
    ) async throws -> ScreenObservation? {
        guard early != nil || listening != nil else { return nil }
        let ceiling = startedAt.advanced(by: configuration.settleTimeout)
        var handedOut = false
        var previous: AccessibilitySnapshot?
        // Without anyone to read early for, only something heard is worth a reading.
        var heardAlready = early == nil ? listening.map { $0.baseline.heard + $0.baseline.movedFrames } : nil
        var notBefore = startedAt
        while true {
            let readTime = maxDuration(latestObservation?.measurement.snapshotDuration ?? .zero, .zero)
            guard try await quiet(after: heardAlready, notBefore: notBefore, by: ceiling.advanced(by: .zero - readTime)) else {
                return nil
            }
            let heard = heardChanges + movedFrames
            notBefore = clock.now.advanced(by: configuration.quietAfterChange)
            var observation = try await captureSnapshotBody(
                kind: .reobserve,
                operationStartedAt: startedAt,
                settleDuration: startedAt.duration(to: clock.now),
                settleEvidence: .heardDuringAction,
                staleFrameSequence: staleFrameSequence,
                wantsPicture: picture
            )
            let snapshot = observation.update.snapshot
            let epoch = invalidationEpoch
            // It may still change: no element of it may be acted on, unless it ends the wait.
            latestGenerationInvalidated = true
            guard heard == heardChanges + movedFrames else {
                // Something moved while it was read: it may show half of each.
                previous = nil
                heardAlready = nil
                continue
            }
            if let evidence = await whatEndsWait(action, before: before, now: snapshot, heard: heard,
                                                 repeating: handedOut ? previous : nil) {
                guard epoch == invalidationEpoch else { throw CancellationError() }
                latestGenerationInvalidated = false
                observation.measurement.settleEvidence = evidence
                return observation
            }
            if !handedOut, let early {
                if previous != nil || before.map({ Self.differs($0, snapshot) }) ?? true {
                    guard heard == heardChanges + movedFrames else { continue }
                    handedOut = true
                    previous = nil
                    earlyReader = early
                    early(.screen(observation))
                    heardAlready = heard
                    continue
                }
                heardAlready = nil
            } else {
                heardAlready = handedOut ? nil : heard
            }
            previous = snapshot
        }
    }

    /// Waits until the last signal is `heardQuietWindow` old (at once when there was none), and for a new one first when
    /// `count` is given. False when that did not happen `by` then.
    private func quiet(
        after count: Int?, notBefore: ContinuousClock.Instant, by limit: ContinuousClock.Instant
    ) async throws -> Bool {
        while true {
            try Task.checkCancellation()
            let now = clock.now
            guard now <= limit else { return false }
            var wake = now.advanced(by: .milliseconds(10))
            if count != heardChanges + movedFrames {
                let ready = max(notBefore, signalAt?.advanced(by: configuration.heardQuietWindow) ?? notBefore)
                if now >= ready { return true }
                wake = min(ready, wake)
            }
            try await clock.sleep(for: now.duration(to: wake))
        }
    }

    private func whatEndsWait(
        _ action: Action, before: AccessibilitySnapshot?, now: AccessibilitySnapshot, heard: Int,
        repeating previous: AccessibilitySnapshot?
    ) async -> ObservationSettleEvidence? {
        guard let listened = listening, !listened.sawNewSurface, let signal = listened.lastSignalAt else { return nil }
        if Self.showsSettledChange(from: listened.before, to: now, after: action) { return .heardDuringAction }
        if let previous, !Self.differs(previous, now) { return .sameTwice }
        guard listened.baseline.registered == true, accessibilityReader.observesChanges(of: now.app) == true,
              Self.showsNewContent(from: listened.before, to: now, after: action) else { return nil }
        let quietAt = signal.advanced(by: configuration.quietAfterChange)
        if clock.now < quietAt { try? await clock.sleep(for: clock.now.duration(to: quietAt)) }
        return heard == heardChanges + movedFrames && listening?.sawNewSurface == false ? .quietAfterChange : nil
    }

    /// Whether a screen gone quiet already shows what a key, a text or a button brought: elements that came, went or were
    /// renamed, or a new text. Focus and selection do not count, and neither does a scroll, a press on a row or a tab, or
    /// something that says it is busy, with an indicator or in words: what they bring comes later, and an application need not announce that it is coming.
    static func showsNewContent(
        from before: AccessibilitySnapshot, to after: AccessibilitySnapshot, after action: Action
    ) -> Bool {
        guard before.app == after.app, before.windowTitle == after.windowTitle else { return false }
        switch action {
        case .scroll:
            return false
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            guard before.elements.first(where: { $0.id == id })?.role == .button else { return false }
        default:
            break
        }
        // A page comes empty, and may fill up without a word.
        func hasPage(_ snapshot: AccessibilitySnapshot) -> Bool { snapshot.elements.contains { $0.rawRole == "AXWebArea" } }
        guard hasPage(before) || !hasPage(after) else { return false }
        func indicators(_ snapshot: AccessibilitySnapshot) -> Int {
            snapshot.elements.count { ["AXBusyIndicator", "AXProgressIndicator"].contains($0.rawRole) }
        }
        // Some only say it in words: "Salvando…". Counted apart: the button that started it, "Exportar…", may be gone.
        func words(_ snapshot: AccessibilitySnapshot) -> Set<String> {
            Set(snapshot.elements.flatMap { [$0.value, $0.title, $0.label] }.compactMap(\.self).filter { $0.hasSuffix("…") || $0.hasSuffix("...") })
        }
        guard indicators(after) <= indicators(before), words(after).isSubset(of: words(before)) else { return false }
        guard before.elements.count == after.elements.count else { return true }
        return zip(before.elements, after.elements).contains { old, new in
            old.role != new.role || old.title != new.title || old.label != new.label
                || (old.value != new.value && showsWhatWasDone(new) && !changesByItself(new.value))
        }
    }

    /// Whether the tree already shows the whole effect of `action`. Focus does not count: a pressed button may take
    /// it before anything else happens. Only new values do, on a text that shows what was done (a display, a field, a document): an
    /// element that came, went, was renamed or disabled may be the first stage of something longer (a spinner, a
    /// sheet, suggestions), and a new selection or a search typed announce content that is yet to come. A press on
    /// anything but a button (a row, a cell, a tab) goes to other content too. All of those are waited for.
    static func showsSettledChange(
        from before: AccessibilitySnapshot, to after: AccessibilitySnapshot, after action: Action
    ) -> Bool {
        guard before.app == after.app, before.windowTitle == after.windowTitle else { return false }
        // A scroll may still be gliding when it is first read.
        if case .scroll = action { return false }
        let pairs = zip(before.elements, after.elements)
        let sameShape = before.elements.count == after.elements.count && pairs.allSatisfy { old, new in
            old.role == new.role && old.title == new.title && old.label == new.label
                && old.placeholder == new.placeholder && old.isEnabled == new.isEnabled
                // A new value may resize its own element (a longer number on a display), and nothing else.
                && (old.frame == new.frame || old.value != new.value)
        }
        switch action {
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            guard before.elements.first(where: { $0.id == id })?.role == .button else { return false }
        default:
            break
        }
        guard sameShape, pairs.allSatisfy({ $0.isSelected == $1.isSelected }) else { return false }
        let changed = pairs.filter { $0.value != $1.value }.map(\.1)
        if case let .typeText(text, _) = action, !changed.contains(where: { $0.value?.contains(text) == true }) {
            return false
        }
        return !changed.isEmpty && changed.allSatisfy { showsWhatWasDone($0) && !changesByItself($0.value) }
    }

    /// A running time or a percentage: it moves whether or not the action did anything.
    private static func changesByItself(_ value: String?) -> Bool {
        value?.range(of: #"[0-9]:[0-9][0-9]|[0-9] ?%"#, options: .regularExpression) != nil
    }

    /// A text or a field whose new value is itself the effect. A search field is not: its results come after. The
    /// words are matched loosely on purpose, because taking a field for a search field only costs the ordinary wait.
    private static func showsWhatWasDone(_ element: ScreenElement) -> Bool {
        guard [.staticText, .textField, .textArea].contains(element.role), element.subrole != "AXSearchField",
              element.rawRole != "AXSearchField" else { return false }
        // A sentence may announce what is still coming ("Carregando…") or change by itself ("há 2 min"); a number that
        // a button changed is a display.
        guard element.role != .staticText else {
            return element.value.map { $0.contains(where: \.isNumber) && !$0.contains(where: \.isLetter) } ?? false
        }
        let hints = TextNormalizer.normalize(
            [element.label, element.title, element.placeholder, element.help].compactMap { $0 }.joined(separator: " ")
        )
        return !["search", "find", "filter", "pesquis", "busc", "procur", "filtr"].contains { hints.contains($0) }
    }

    private func captureSnapshotBody(
        kind: ObservationMeasurementKind,
        operationStartedAt: ContinuousClock.Instant,
        settleDuration: Duration?,
        settleEvidence: ObservationSettleEvidence?,
        staleFrameSequence: UInt64?,
        query: AccessibilityQuery? = nil,
        wantsPicture: Bool = true,
        mayBeGivenUp: Bool = false
    ) async throws -> ScreenObservation {
        beginReading()
        defer { endReading() }
        // What would be read is behind what the person sees, and no step reaches it.
        if let reason = screenSource.outOfReach { throw reason }
        let operationEpoch = invalidationEpoch
        let snapshotStarted = clock.now
        let listenedTo = accessibilityMonitors.filter { accessibilityReader.observesChanges(of: $0.value.app) == true }
        let frontmostLookup = FrontmostApplicationLookup(
            accessibilityReader: accessibilityReader,
            timeout: configuration.frontmostLookupTimeout,
            clock: clock
        )
        // The picture is taken while the tree is read: it used to start when the tree was done, and everyone waited for
        // one after the other. What is decided without a model goes without it.
        // Where the person did not allow pictures the tree is all there is: none is tried, and none is missed later.
        let takesPicture = wantsPicture && self.screenSource.isCaptureAllowed
        let needsCapture = takesPicture && frameMonitorTask == nil
            && (latestFrame == nil || staleFrameSequence.map { $0 == latestFrameReceptionSequence } == true)
        let (screenSource, captureConfiguration) = (screenSource, configuration.captureConfiguration)
        let picture = needsCapture ? Task { try? await screenSource.capture(captureConfiguration) } : nil
        defer { picture?.cancel() }
        var query = query ?? configuration.snapshotQuery
        // A page is waited for in any case, and may be slow to read.
        query.stopsAtPage = mayBeGivenUp
        let rawSnapshot = try await accessibilityReader.snapshot(query)
        let treeDuration = snapshotStarted.duration(to: clock.now)
        // The document's whole tree is read once: as it is in a reading that counts, not in one that may be given up.
        if !mayBeGivenUp { lookForInstructions(in: rawSnapshot) }
        var frontmost = await frontmostLookup.value()
        let frontAtStart = frontmost
        if case let .ownProcess(own) = frontmost, rawSnapshot.app.pid != own.pid {
            // The lookup started before the snapshot, so an own-process answer may predate an external
            // snapshot (Versailles just handed the focus back). Ask again now that the snapshot is done;
            // only an answer newer than the snapshot may override it, and no answer keeps the safe side.
            let recheck = await FrontmostApplicationLookup(
                accessibilityReader: accessibilityReader,
                timeout: configuration.frontmostLookupTimeout,
                clock: clock
            ).value()
            if recheck != .unknown { frontmost = recheck }
        }
        try Task.checkCancellation()
        guard operationEpoch == invalidationEpoch else { throw CancellationError() }

        let pictureWaitStarted = clock.now
        var frame = wantsPicture ? latestFrame : nil
        var frameFront: FrontmostResolution? = latestFrameFront
        if let staleFrameSequence, latestFrameReceptionSequence == staleFrameSequence {
            frame = nil
        }
        if frame == nil, takesPicture, frameMonitorTask == nil {
            // What was in front when it was taken must be the application of the tree, as for a frame that arrived by
            // itself. Not known: it is taken again, now that the tree says whose it is.
            if frontAtStart != .unknown, let taken = await picture?.value {
                (frame, frameFront) = (taken, frontAtStart)
            } else {
                frame = try? await screenSource.capture(configuration.captureConfiguration)
                frameFront = nil
            }
        }
        // The tree says one application and the picture may show another, one that came forward in between: a
        // password manager, say. Then only the tree goes on.
        let valueClassification = ObservationValuePolicy.classify(rawSnapshot)
        var mayUsePicture = configuration.includeImageInUpdates && frame?.image != nil
        if mayUsePicture {
            mayUsePicture = await pictureShowsOnly(
                rawSnapshot, frameFront: frameFront,
                secureFocusKnown: Self.focusIsSecure(rawSnapshot, valueClassification)
            )
        }
        try Task.checkCancellation()
        guard operationEpoch == invalidationEpoch else { throw CancellationError() }

        let hadPreviousGeneration = generation > 0
        generation += 1
        let snapshotDuration = snapshotStarted.duration(to: clock.now)
        // Pair `image` and `imageFrameInPoints` from the exact same `ScreenFrame` local so
        // normalized boxes can never be converted against a different frame.
        let image = mayUsePicture ? frame?.image : nil
        let imageFrameInPoints = image == nil ? nil : frame?.frameInPoints
        let hitTestIndex = RawHitTestIndex(
            snapshot: rawSnapshot,
            generation: generation,
            valueClassification: valueClassification,
            ownProcessID: configuration.ownProcessID,
            ownBundleIdentifiers: ownBundleIdentifiers
        )
        let plannerSnapshot = plannerFacingSnapshot(from: rawSnapshot, valueClassification: valueClassification)
        var metadata = ObservationMetadataExtractor.make(
            snapshot: rawSnapshot,
            frontmost: frontmost,
            image: image,
            ownProcessID: configuration.ownProcessID,
            ownBundleIdentifiers: ownBundleIdentifiers,
            valueClassification: valueClassification
        )
        metadata.containsScreenReadText =
            ObservationMetadataExtractor.containsScreenReadText(snapshot: plannerSnapshot) || image != nil
        let update = ObservationUpdate(
            snapshot: plannerSnapshot,
            image: image,
            changeRatio: frame?.changeRatio,
            elementsInvalidated: hadPreviousGeneration,
            imageFrameInPoints: imageFrameInPoints
        )
        let snapshotFinishedAt = clock.now
        var measurement = ObservationMeasurement(
            kind: kind,
            generation: generation,
            operationStartedAt: operationStartedAt,
            operationFinishedAt: snapshotFinishedAt,
            snapshotStartedAt: snapshotStarted,
            snapshotFinishedAt: snapshotFinishedAt,
            snapshotDuration: snapshotDuration,
            settleDuration: settleDuration,
            settleEvidence: settleEvidence,
            emittedElementCount: plannerSnapshot.elements.count,
            snapshotTruncated: rawSnapshot.truncated,
            imageIncluded: image != nil,
            frameID: frame?.id,
            reusedSnapshot: false
        )
        measurement.treeDuration = treeDuration
        measurement.pictureWait = pictureWaitStarted.duration(to: snapshotFinishedAt)
        let observation = ScreenObservation(
            update: update,
            generation: generation,
            metadata: metadata,
            measurement: measurement,
            imageFrameInPoints: imageFrameInPoints
        )
        latestObservation = observation
        latestIsControlsOnly = query.controlsOnly
        latestLacksPicture = !wantsPicture && configuration.includeImageInUpdates && screenSource.isCaptureAllowed
        let app = observation.update.snapshot.app
        // The same listening all along: a request that ended during the reading heard nothing after it.
        latestWasListenedTo = listenedTo[app.pid].map { $0.task == accessibilityMonitors[app.pid]?.task } ?? false
        // The application this request opened or brought forward is listened to from its first reading on.
        observeChanges(of: app, askingAgain: true)
        latestHitTestIndex = hitTestIndex
        latestSnapshotInstant = clock.now
        latestGenerationInvalidated = false
        measurements.yield(measurement)
        return observation
    }

    // MARK: Whether the picture may be sent

    public func mayStillSendPicture(of update: ObservationUpdate) async -> Bool {
        guard update.image != nil else { return true }
        return await pictureShowsOnly(
            update.snapshot, frameFront: nil, secureFocusKnown: update.metadata?.focusedElementIsSecure == true
        )
    }

    /// Whether what is in front now, and was when the frame arrived (`frameFront`, nil when it was just taken), is
    /// still the application of the tree, with no secure field newly in focus.
    ///
    /// Versailles in front changes nothing: its windows are left out of the capture. Not knowing what is in front
    /// counts as a change; a focus that cannot be read does not, the application was recognised.
    private func pictureShowsOnly(
        _ snapshot: AccessibilitySnapshot, frameFront: FrontmostResolution?, secureFocusKnown: Bool
    ) async -> Bool {
        let app = snapshot.app
        guard !SurfaceClassifier.isPasswordManagerSurface(app: app) else { return false }
        let treeIsOwn = ObservationMetadataExtractor.isOwnVersailles(
            owner: app, ownProcessID: configuration.ownProcessID, ownBundleIdentifiers: ownBundleIdentifiers)
        func agrees(_ front: FrontmostResolution) -> Bool {
            switch front {
            case let .external(other):
                return !SurfaceClassifier.isPasswordManagerSurface(app: other) && (treeIsOwn || other.pid == app.pid)
            case .ownProcess: return true
            case .unknown: return false
            }
        }
        if let frameFront, !agrees(frameFront) { return false }
        let front = await FrontmostApplicationLookup(
            accessibilityReader: accessibilityReader, timeout: configuration.frontmostLookupTimeout, clock: clock
        ).value()
        guard agrees(front) else { return false }
        guard !treeIsOwn, !secureFocusKnown,
              let focus = try? await accessibilityReader.focusedElementNow(in: app) else { return true }
        return !ObservationValuePolicy.isSecureSingleElement(focus)
    }

    private static func focusIsSecure(_ snapshot: AccessibilitySnapshot, _ values: ObservationValueClassification) -> Bool {
        (snapshot.focusedElement ?? snapshot.elements.first(where: \.isFocused)?.id)
            .map(values.secureElementIDs.contains) ?? false
    }

    private func plannerFacingSnapshot(
        from snapshot: AccessibilitySnapshot,
        valueClassification: ObservationValueClassification
    ) -> AccessibilitySnapshot {
        var removedIDs: Set<ElementID> = []
        for element in snapshot.elements {
            let owner = element.app ?? snapshot.app
            if ObservationMetadataExtractor.isOwnVersailles(
                owner: owner,
                ownProcessID: configuration.ownProcessID,
                ownBundleIdentifiers: ownBundleIdentifiers
            ) {
                removedIDs.insert(element.id)
            }
        }

        var propagatedRemoval = true
        while propagatedRemoval {
            propagatedRemoval = false
            for element in snapshot.elements where !removedIDs.contains(element.id) {
                if let parent = element.parent, removedIDs.contains(parent) {
                    removedIDs.insert(element.id)
                    propagatedRemoval = true
                }
            }
        }

        let redactor = PrivacyRedactor()
        var elements: [ScreenElement] = []
        elements.reserveCapacity(snapshot.elements.count)
        for element in snapshot.elements where !removedIDs.contains(element.id) {
            var exposedElement = element
            // Apply the same allowlist classification that feeds `metadata.secureElementIDs` and
            // `metadata.hiddenValueElementIDs` across every path (current, reobserve, speculation).
            // Hidden values keep only their length (`<hidden len=N>`). Exposed values (non-editable
            // and allowlisted editable) pass through `PrivacyRedactor`.
            if let value = exposedElement.value {
                if valueClassification.hiddenElementIDs.contains(element.id) {
                    exposedElement.value = ObservationValuePolicy.hiddenValueMarker(for: value)
                } else {
                    exposedElement.value = redactor.redactText(value).text
                }
            }
            elements.append(exposedElement)
        }

        let includedIDs = Set(elements.map(\.id))
        for index in elements.indices {
            if let parent = elements[index].parent, !includedIDs.contains(parent) {
                elements[index].parent = nil
            }
        }

        var result = snapshot
        result.elements = elements
        if let focused = result.focusedElement, !includedIDs.contains(focused) {
            result.focusedElement = nil
        }
        if ObservationMetadataExtractor.isOwnVersailles(
            owner: snapshot.app,
            ownProcessID: configuration.ownProcessID,
            ownBundleIdentifiers: ownBundleIdentifiers
        ) {
            result.windowTitle = nil
        }
        return result
    }

    private func waitForSettle(accessibilitySignalCutoff: Date, ceiling: Duration) async -> ObservationSettleEvidence {
        let waiter = SettleWaiter(
            id: UUID(),
            baselineFrameReceptionSequence: latestFrame == nil ? nil : latestFrameReceptionSequence,
            baselineAccessibilityChangeAt: accessibilitySignalCutoff,
            startedAt: clock.now
        )
        let center = settleCenter
        let clock = clock
        center.addWaiter(waiter)
        let timeout = maxDuration(ceiling, .zero)
        let timeoutTask = Task {
            do {
                if timeout > .zero {
                    try await clock.sleep(for: timeout)
                }
                center.complete(waiter, evidence: .timeout)
            } catch {
                // Cancellation of the timeout task means a real signal won the race.
            }
        }

        let evidence = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.attach(continuation)
            }
        } onCancel: {
            center.complete(waiter, evidence: .cancelled)
        }
        timeoutTask.cancel()
        return evidence
    }

    private func startFrameMonitorIfNeeded() {
        guard frameMonitorTask == nil, !stopped, screenSource.isCaptureAllowed else { return }
        nextMonitorID += 1
        let monitorID = nextMonitorID
        let stream = screenSource.frames(configuration.captureConfiguration)
        frameMonitorID = monitorID
        let reader = accessibilityReader
        frameMonitorTask = Task { [weak self] in
            do {
                for try await frame in stream {
                    guard !Task.isCancelled else { break }
                    // Asked here, before the actor: the frame is kept together with what was in front.
                    let front = (try? await reader.frontmostResolution()) ?? .unknown
                    await self?.ingestFrame(frame, front: front)
                }
            } catch {
                await self?.frameMonitorFinished(id: monitorID, clearLatestFrame: true)
                return
            }
            await self?.frameMonitorFinished(id: monitorID, clearLatestFrame: false)
        }
    }

    private func ingestFrame(_ frame: ScreenFrame, front: FrontmostResolution) {
        latestFrame = frame
        latestFrameFront = front
        latestFrameReceptionSequence += 1
        if frame.changeRatio != 0 {
            listening?.lastSignalAt = clock.now
            movedFrames += 1
            noteSignal()
        }
        settleCenter.handleFrame(
            frame,
            receptionSequence: latestFrameReceptionSequence,
            stableThreshold: stableFrameRatio,
            quietWindow: maxDuration(configuration.frameSettleQuietWindow, .zero)
        )
    }

    private func frameMonitorFinished(id: UInt64, clearLatestFrame: Bool) {
        guard frameMonitorID == id else { return }
        frameMonitorTask = nil
        frameMonitorID = 0
        if clearLatestFrame {
            latestFrame = nil
        }
    }

    /// Listens to the application in front, without keeping the caller waiting.
    private func startAccessibilityMonitorIfNeeded() {
        if let latestObservation { observeChanges(of: latestObservation.update.snapshot.app) }
        let reader = accessibilityReader
        Task { [weak self] in
            if let front = try? await reader.frontmostApplication() { await self?.observeChanges(of: front) }
        }
    }

    /// - Parameter askingAgain: once more, where the application refused, as one still starting may.
    private func observeChanges(of app: AppRef, askingAgain: Bool = false) {
        guard isActive, !stopped, app.pid != configuration.ownProcessID else { return }
        let earlier = accessibilityMonitors[app.pid]
        if let earlier {
            guard askingAgain, !earlier.askedAgain, accessibilityReader.observesChanges(of: app) == false else { return }
            earlier.task.cancel()
        }
        let stream = accessibilityReader.changes(for: app)
        accessibilityMonitors[app.pid] = (app, earlier != nil, Task { [weak self] in
            for await change in stream {
                guard !Task.isCancelled else { break }
                await self?.ingestAccessibilityChange(change)
            }
        })
    }

    private func cancelAccessibilityMonitors() {
        for monitor in accessibilityMonitors.values { monitor.task.cancel() }
        accessibilityMonitors = [:]
        contentChangedAt = [:]
        latestWasListenedTo = false
        activeSince = nil
    }

    private func ingestAccessibilityChange(_ change: AccessibilityChange) {
        heardChanges += 1
        recentChanges.append((heardChanges, clock.now, change.kind))
        if recentChanges.count > Self.recentChangesKept {
            recentChanges.removeFirst(recentChanges.count - Self.recentChangesKept)
        }
        noteSignal()
        listening?.lastSignalAt = clock.now
        switch change.kind {
        case .windowCreated, .windowClosed, .applicationActivated, .applicationDeactivated:
            listening?.sawNewSurface = true
            // It left the front: what was read of it is not what the person sees.
            if change.kind == .applicationDeactivated, let app = change.app { contentChangedAt[app.pid] = clock.now }
        case .treeChanged, .focusChanged, .valueChanged:
            if let app = change.app { contentChangedAt[app.pid] = clock.now }
        }
        if configuration.notificationsEndWait { settleCenter.handleAccessibilityChange(change) }
    }

    private func noteSignal() {
        signalAt = clock.now
        earlyReader?(.changed)
        earlyReader = nil
    }

    private func scheduleIdleStopIfNeeded() {
        idleStopTask?.cancel()
        let delay = maxDuration(configuration.idleStopDelay, .zero)
        let clock = clock
        idleStopTask = Task { [weak self] in
            do {
                if delay > .zero {
                    try await clock.sleep(for: delay)
                }
                await self?.stopFrameCaptureIfIdle()
            } catch {
                // A new active session cancelled the idle shutdown.
            }
        }
    }

    private func stopFrameCaptureIfIdle() {
        guard !isActive else { return }
        frameMonitorTask?.cancel()
        frameMonitorTask = nil
        frameMonitorID = 0
        latestFrame = nil
    }

    private func maxDuration(_ lhs: Duration, _ rhs: Duration) -> Duration {
        lhs >= rhs ? lhs : rhs
    }

    private static func elementReferences(in action: Action) -> [ElementID] {
        func targetElement(_ target: ActionTarget) -> ElementID? {
            guard case let .element(id) = target else { return nil }
            return id
        }

        switch action {
        case let .click(target, _, _):
            return targetElement(target).map { [$0] } ?? []
        case let .scroll(target, _, _):
            return targetElement(target).map { [$0] } ?? []
        case let .typeText(_, target):
            guard let target, case let .element(id) = target else { return [] }
            return [id]
        case let .performElementAction(id, _):
            return [id]
        case let .setValue(id, _):
            return [id]
        case .moveMouse, .drag, .press, .openApplication, .openURL, .activate, .wait:
            return []
        }
    }
}

/// The signals heard since just before an action.
/// The counters when the wait after an action started to count (`SettleDiagnostics`).
private struct SettleBaseline {
    var heard: Int
    var frames: UInt64
    var movedFrames: Int
    var registered: Bool?
}

private struct ActionListening {
    /// The tree the action was planned on, and its generation.
    var before: AccessibilitySnapshot
    var generation: UInt64
    var frameSequence: UInt64
    var baseline: SettleBaseline
    var lastSignalAt: ContinuousClock.Instant?
    /// A window, a sheet or another app came or went: the full wait applies.
    var sawNewSurface = false
    /// When a read found the tree still unchanged; the ordinary wait then listens from here.
    var readAt: Date?
}
