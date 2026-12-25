import AppKit
import ApplicationServices
import CoreFoundation
import CoreGraphics
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Performance measurements collected by `AXAccessibilityReader` for successful snapshots.
public struct AccessibilitySnapshotPerformance: Hashable, Sendable {
    /// Number of successful snapshot samples retained.
    public var sampleCount: Int
    /// Median snapshot latency in milliseconds.
    public var p50Milliseconds: Double?
    /// 95th-percentile snapshot latency in milliseconds.
    public var p95Milliseconds: Double?
    /// Most recent snapshot latency in milliseconds.
    public var lastMilliseconds: Double?
    /// Number of AX nodes scanned in the most recent snapshot.
    public var lastScannedNodeCount: Int
    /// Number of elements emitted in the most recent snapshot.
    public var lastEmittedElementCount: Int
    /// Whether the most recent snapshot was truncated.
    public var lastTruncated: Bool

    public init(
        sampleCount: Int,
        p50Milliseconds: Double?,
        p95Milliseconds: Double?,
        lastMilliseconds: Double?,
        lastScannedNodeCount: Int,
        lastEmittedElementCount: Int,
        lastTruncated: Bool
    ) {
        self.sampleCount = sampleCount
        self.p50Milliseconds = p50Milliseconds
        self.p95Milliseconds = p95Milliseconds
        self.lastMilliseconds = lastMilliseconds
        self.lastScannedNodeCount = lastScannedNodeCount
        self.lastEmittedElementCount = lastEmittedElementCount
        self.lastTruncated = lastTruncated
    }
}

/// Reads the macOS accessibility tree and performs accessibility actions.
///
/// The implementation separates platform access from pure role mapping, coordinate conversion and
/// pruning. Element identifiers are deterministic (`e1`, `e2`, …) inside each depth-first snapshot;
/// handles for those identifiers are replaced whenever a new snapshot is captured. Snapshot traversal
/// has a configurable wall-clock budget, while every AX element receives a per-call messaging timeout.
public final class AXAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    private struct SnapshotMeasurement: Sendable {
        var milliseconds: Double
        var scannedNodes: Int
        var emittedElements: Int
        var truncated: Bool
    }

    private struct ReaderState {
        var handles: [ElementID: AXUIElement] = [:]
        var latestSnapshot: AccessibilitySnapshot?
        /// The last reading made beside it (`AccessibilityQuery.Record.beside`), whose ids are never the same.
        var beside: (snapshot: AccessibilitySnapshot, handles: [ElementID: AXUIElement])?
        var nextHitIndex: UInt64 = 0
        /// Handles bound by `pin`, oldest first. Kept apart from `handles` so a later snapshot cannot
        /// make a pinned id name another control.
        /// `window`, `screen` and `origin` (the element's id on it) are what a replacement is looked for with,
        /// should the handle die.
        var pinned: [(recorded: ScreenElement, handle: AXUIElement, window: AXUIElement?, screen: [ScreenElement],
                      origin: ElementID)] = []
        var nextPinIndex: UInt64 = 0
        var measurements: [SnapshotMeasurement] = []
        var changeCenter: AccessibilityChangeCenter?
        /// The sweeps that are not over (`AccessibilityQuery.sweep`), oldest first.
        var sweeps: [(id: UUID, sweep: HiddenTextSweep)] = []
    }

    /// The page in front and the one the person just left.
    private static let sweepsKept = 2

    private struct TraversalResult {
        var drafts: [AccessibilityDraftElement]
        var handles: [ElementID: AXUIElement]
        var truncated: Bool
        var offscreenLeftOut: Bool
        var report: AccessibilityReadingReport
        var focusedID: ElementID?
        var pageFingerprint: UInt64?
        /// Whether a page with something in it was read; nil when the reading did not get to know.
        var hasPage: Bool?
        var isSweep = false
    }

    private struct Reading {
        var snapshot: AccessibilitySnapshot
        var window: AXUIElement?
        var hasPage: Bool?
    }

    private struct FocusedElement {
        var handle: AXUIElement
        var draft: AccessibilityDraftElement
    }

    private let state = MacLockedState(ReaderState())
    private let snapshotCriticalSection = SynchronousCriticalSection()
    private let snapshotTimeBudgetNanos: UInt64
    private let axMessagingTimeout: Float
    /// How long `perform` waits for the app to answer the action itself. Longer than reads: a timeout is never
    /// repeated and is reported as "may have worked", so a slow button ("Nova nota") would otherwise look
    /// like a failure. Reads before the action keep `axMessagingTimeout`.
    private static let actionMessagingTimeout: Float = 0.4
    private let maximumScanNodes: Int
    private let logSink: any LogSink
    private let nowNanoseconds: @Sendable () -> UInt64
    private let environment: AccessibilityProcessEnvironment
    private let webEngines: WebEngineAccessibility
    private let requests: AccessibilityRequests
    private let ownProcessID = OwnProcessAccessibility.processID

    var testingSnapshotTimeBudgetMilliseconds: Double {
        Double(snapshotTimeBudgetNanos) / 1_000_000
    }

    var testingMaximumScanNodes: Int {
        maximumScanNodes
    }

    var testingUsesDefaultStderrLogSink: Bool {
        logSink is StderrLogSink
    }

    /// Records a reading as `snapshot` does, so `pin` can be tested without the Accessibility permission.
    func testingRecord(_ snapshot: AccessibilitySnapshot, handles: [ElementID: AXUIElement]) {
        state.withValue { value in
            value.latestSnapshot = snapshot
            value.handles = handles
        }
    }

    /// What the next step would be bound to.
    var testingLatestSnapshot: AccessibilitySnapshot? { state.read { $0.latestSnapshot } }

    /// Whether a step can be bound to `element`.
    func testingKnows(_ element: ElementID) -> Bool { (try? handle(for: element)) != nil }

    var testingMessagingTimeout: Float { axMessagingTimeout }

    var testingActionMessagingTimeout: Float { Self.actionMessagingTimeout }

    var testingHasChangeCenter: Bool {
        state.read { $0.changeCenter != nil }
    }

    /// Creates a reader.
    ///
    /// - Parameters:
    ///   - snapshotTimeBudgetMilliseconds: wall-clock budget for one traversal, clamped between 10 ms
    ///     and the phase ceiling of 150 ms;
    ///   - axMessagingTimeoutSeconds: per-element AX messaging timeout, clamped between 0.02 s and 1 s;
    ///   - maximumScanNodes: additional safety cap for pathological trees, clamped between 100 and
    ///     the phase ceiling of 2,000 nodes;
    ///   - logSink: destination for diagnostics about otherwise silent change-stream outcomes.
    ///     Defaults to a non-nil stderr sink so `changes` without permission is never silent;
    ///     diagnostics carry only fixed text and application name/pid, never element content.
    public convenience init(
        snapshotTimeBudgetMilliseconds: Double = 150,
        axMessagingTimeoutSeconds: Float = 0.08,
        maximumScanNodes: Int = 2_000,
        logSink: any LogSink = StderrLogSink()
    ) {
        self.init(
            snapshotTimeBudgetMilliseconds: snapshotTimeBudgetMilliseconds,
            axMessagingTimeoutSeconds: axMessagingTimeoutSeconds,
            maximumScanNodes: maximumScanNodes,
            logSink: logSink,
            nowNanoseconds: { DispatchTime.now().uptimeNanoseconds }
        )
    }

    init(
        snapshotTimeBudgetMilliseconds: Double = 150,
        axMessagingTimeoutSeconds: Float = 0.08,
        maximumScanNodes: Int = 2_000,
        logSink: any LogSink = StderrLogSink(),
        nowNanoseconds: @escaping @Sendable () -> UInt64,
        environment: AccessibilityProcessEnvironment = .live,
        webEngines: WebEngineAccessibility = WebEngineAccessibility(),
        requests: AccessibilityRequests = .live
    ) {
        let budgetMilliseconds = AccessibilitySnapshotLimits.clampedTimeBudgetMilliseconds(snapshotTimeBudgetMilliseconds)
        self.snapshotTimeBudgetNanos = UInt64(budgetMilliseconds * 1_000_000)
        self.axMessagingTimeout = min(1.0, max(0.02, axMessagingTimeoutSeconds))
        self.maximumScanNodes = AccessibilitySnapshotLimits.clampedMaximumScanNodes(maximumScanNodes)
        self.logSink = logSink
        self.nowNanoseconds = nowNanoseconds
        self.environment = environment
        self.webEngines = webEngines
        self.requests = requests
    }

    deinit {
        let center = state.read { $0.changeCenter }
        center?.stop()
    }

    /// Returns the application in front, or nil when Versailles itself is in front.
    ///
    /// The own process is never returned: the observer would otherwise point AX at it. While a Versailles
    /// window is active, `snapshot` with `app == nil` reports an empty snapshot of the own application so
    /// the safety gate still sees that its own UI holds the focus.
    public func frontmostApplication() async throws -> AppRef? {
        guard case let .external(app) = await resolveFrontmost() else { return nil }
        return app
    }

    public func windowInFront(of app: AppRef, at point: Point?) async -> Rect? {
        guard let windows = await environment.windowsFrontToBack() else { return nil }
        // Above the ordinary windows are the menu bar, the Dock and our own pill, which hold no page.
        let front = windows.first { $0.layer == 0 && $0.alpha > 0 }
        guard let front, front.ownerPID == app.pid else { return nil }
        if let point {
            guard front.frame.contains(point), OwnProcessAccessibility.foreignWindowTakingTheMouse(
                at: point, approvedPID: app.pid, in: windows, screens: await environment.displayFrames(),
                mouseTarget: await environment.windowTakingTheMouse(point), ownPID: ownProcessID) == nil else { return nil }
        }
        return front.frame
    }

    public func windowCover(over element: ScreenElement) async -> WindowCover? {
        guard let app = element.app, app.pid != ownProcessID, let handle = try? handle(for: element.id) else { return nil }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        let window = attributes.string(handle, "AXRole") == "AXWindow" ? handle : attributes.element(handle, "AXWindow")
        guard let home = window.flatMap({ attributes.frame(of: $0) }) else { return nil }
        return await windowCover(of: app) { $0.ownerPID == app.pid && WindowStack.isSame($0.frame, home) }
    }

    public func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? {
        guard app.pid != ownProcessID else { return nil }
        return await windowCover(of: app) { $0.layer == 0 && $0.alpha > 0 && $0.ownerPID == app.pid }
    }

    public func isAnotherControl(at point: Point, inside element: ScreenElement) async -> Bool {
        guard let app = element.app, app.pid != ownProcessID, let handle = try? handle(for: element.id),
              let hit = try? copyHit(AXUIElementCreateApplication(app.pid), at: point) else { return true }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        return AccessibilityAncestry.isOfAnotherControl(
            hit, inside: handle, parent: { attributes.element($0, "AXParent") }, isSame: { CFEqual($0, $1) },
            isControl: { AccessibilityRoleMapper.role(rawRole: attributes.string($0, "AXRole")).isControl })
    }

    private func windowCover(
        of app: AppRef, home isHome: (OwnProcessAccessibility.WindowInfo) -> Bool
    ) async -> WindowCover? {
        guard let windows = await environment.windowsFrontToBack(), let index = windows.firstIndex(where: isHome) else { return nil }
        let home = windows[index]
        let over = await WindowStack.takingTheMouse(
            over: home.frame, in: Array(windows[..<index]), below: Array(windows[index...]),
            screens: await environment.displayFrames(), ownPID: ownProcessID, mouseTarget: environment.windowTakingTheMouse)
        // Our own ones that take the mouse count wherever they are, as in the check of the point.
        let own = await environment.clickableOwnWindows().filter { $0.frame.intersection(home.frame) != nil }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        lazy var known = attributes.elements(AXUIElementCreateApplication(app.pid), "AXWindows").map { window in
            (frame: attributes.frame(of: window), isModal: attributes.bool(window, "AXModal", default: false),
             subrole: attributes.string(window, "AXSubrole"))
        }
        return WindowCover(home: home.frame, windows: over.map { window in
            var asks = window.layer == WindowStack.modalLayer
            if window.ownerPID == app.pid, !asks {
                // Over its own page an application shows floating windows, and also sheets and dialogs. A sheet is not
                // among the windows it names; what is neither named nor floating is taken for one.
                let named = known.first { $0.frame.map { WindowStack.isSame($0, window.frame) } == true }
                asks = named?.isModal == true || named?.subrole == "AXSystemDialog"
                    || (window.layer == 0 && (named == nil || named?.subrole == "AXDialog"))
            }
            let owner = WindowStack.owner(of: window)
            return WindowCover.Window(frame: window.frame, app: owner, asksForAnAnswer: asks || owner == nil)
        } + own.map { WindowCover.Window(frame: $0.frame, app: nil) })
    }

    /// Returns the frontmost application, reporting Versailles itself as `.ownProcess` rather than nil.
    public func frontmostResolution() async throws -> FrontmostResolution {
        await resolveFrontmost()
    }

    /// Resolves the frontmost application from process identity first. The AX fallback runs only when
    /// `NSWorkspace` has no answer and the own process is not active, and it rejects the own pid.
    func resolveFrontmost() async -> FrontmostResolution {
        if let frontmost = await environment.frontmostApplication() {
            return frontmost.pid == ownProcessID ? .ownProcess(frontmost) : .external(frontmost)
        }
        if await environment.isOwnProcessActive() {
            return .ownProcess(await applicationReference(forPID: ownProcessID))
        }

        let systemWide = AXUIElementCreateSystemWide()
        applyMessagingTimeout(to: systemWide)
        var focusedApplicationValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            systemWide,
            "AXFocusedApplication" as CFString,
            &focusedApplicationValue
        ) == .success,
              let focusedApplicationValue,
              CFGetTypeID(focusedApplicationValue) == AXUIElementGetTypeID() else {
            return .unknown
        }
        let focusedApplication = focusedApplicationValue as! AXUIElement
        var pid = pid_t(0)
        guard AXUIElementGetPid(focusedApplication, &pid) == .success else { return .unknown }
        guard pid != ownProcessID else { return .ownProcess(await applicationReference(forPID: pid)) }
        return .external(await applicationReference(forPID: pid))
    }

    /// Captures the AX tree of `query.app`, or of the frontmost application when it is nil.
    ///
    /// When the target is Versailles' own process, the result is an empty snapshot of the own
    /// application, built without any AX request; previous element handles are discarded. This is the
    /// "elided own UI" shape the observer and router already handle (`ScreenObserver` removes own
    /// elements, `InvokedRouter.externalSnapshot` drops an own-app snapshot), and it keeps the own app as
    /// `snapshot.app` so the gate's self-approval rule still applies.
    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        if let requested = query.app, requested.pid == ownProcessID {
            try validate(query)
            return ownProcessSnapshot(for: requested)
        }
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        try validate(query)

        // Chromium and Electron build their tree only when asked (`WebEngineAccessibility`). Once per process,
        // before the time budget of the reading starts: the first reading of such an app may wait for it.
        var query = query
        var engineMilliseconds = 0
        var hasWaited = false
        let isShortCheck = query.maxDepth == 0
        if let target = try await webEngineTarget(query.app) {
            // Asked once: the reading is of the application the engine was looked up for.
            query.app = target
            let started = nowNanoseconds()
            hasWaited = await webEngines.prepare(target, isShortCheck: isShortCheck) != .unchanged
            engineMilliseconds = Int((nowNanoseconds() - started) / 1_000_000)
        }
        let reading = try await readTree(query, engineMilliseconds: engineMilliseconds)
        let snapshot = reading.snapshot
        if !isShortCheck, let window = reading.window, let hasPage = reading.hasPage {
            if hasPage {
                webEngines.pageWasRead(snapshot.app, window: window)
            } else if !hasWaited {
                // One try for each reading, and none after `prepare` has just waited for the same page.
                let started = nowNanoseconds()
                if await webEngines.retryForPage(snapshot.app, window: window) {
                    engineMilliseconds += Int((nowNanoseconds() - started) / 1_000_000)
                    query.app = snapshot.app
                    return try await readTree(query, engineMilliseconds: engineMilliseconds, isSecondTry: true).snapshot
                }
            }
        }
        // Not recognised from its bundle, but its window came back nearly empty: one try, then read again.
        let app = snapshot.app
        if app.pid != ownProcessID,
           await webEngines.retryIfSparse(
               app,
               elementCount: snapshot.elements.count,
               hasWindow: snapshot.windowTitle != nil || snapshot.elements.contains { $0.rawRole == "AXWindow" }
           ) {
            query.app = app
            return try await readTree(query, engineMilliseconds: engineMilliseconds).snapshot
        }
        return snapshot
    }

    /// Switches on the tree of the application in front before anybody reads it: the person just called, and a browser
    /// takes 2 s to build the whole one. Nothing is read, and nothing is done when Versailles itself is in front.
    public func prepareApplicationInFront() async {
        guard environment.isProcessTrusted(), let app = try? await webEngineTarget(nil) else { return }
        _ = await webEngines.prepare(app)
    }

    /// The external application a reading is about to target, nil for the own process or when unknown.
    private func webEngineTarget(_ requested: AppRef?) async throws -> AppRef? {
        if let requested { return requested.pid == ownProcessID ? nil : requested }
        guard case let .external(app) = await resolveFrontmost() else { return nil }
        return app
    }

    /// What was set to switch on the tree of `pid`, nil when that process was not read yet.
    func webEngineActivation(for pid: pid_t) -> WebEngineAccessibility.Activation? {
        webEngines.activation(for: pid)
    }

    private func readTree(
        _ query: AccessibilityQuery, engineMilliseconds: Int, isSecondTry: Bool = false
    ) async throws -> Reading {
        try await withSnapshotBudget(waitsItsTurn: query.record == .steps, resolve: {
            try await resolveApplication(query.app)
        }) { app, budget, snapshotStartedNanos in
            guard app.pid != ownProcessID else {
                return Reading(snapshot: ownProcessSnapshot(for: app))
            }
            let applicationElement = AXUIElementCreateApplication(app.pid)
            applyMessagingTimeout(to: applicationElement)
            let attributes = AXAttributeReader(
                messagingTimeout: axMessagingTimeout, timeBudget: budget, requests: requests, count: AccessibilityRequestCount())

            var selectionTruncated = false
            let rootWindow: AXUIElement?
            if budget.isExhausted() {
                selectionTruncated = true
                rootWindow = nil
            } else {
                rootWindow = selectRootWindow(applicationElement: applicationElement, attributes: attributes)
                if budget.isExhausted() {
                    selectionTruncated = true
                }
            }

            // Read before the tree, which may use up the whole time budget.
            let focused = readFocusedElement(applicationElement: applicationElement, attributes: attributes)
            // An application without a window can still have a focused element (the Finder desktop).
            guard let root = rootWindow ?? focused?.handle else {
                let empty = AccessibilitySnapshot(
                    app: app,
                    windowTitle: nil,
                    elements: [],
                    capturedAt: Date(),
                    truncated: selectionTruncated,
                    focusedElement: nil
                )
                keep(empty, handles: [:], as: query.record)
                recordMeasurement(SnapshotMeasurement(
                    milliseconds: Double(nowNanoseconds() - snapshotStartedNanos) / 1_000_000,
                    scannedNodes: 0,
                    emittedElements: 0,
                    truncated: empty.truncated
                ))
                return Reading(snapshot: empty)
            }

            let capturedAt = Date()
            let (named, traversal) = Self.nameThenTree(
                budget: budget,
                name: { rootWindow.flatMap { attributes.string($0, "AXTitle") } },
                tree: { traverse(root: root, query: query, focused: focused, attributes: attributes) })
            let pruneResult = AccessibilityTreePruner.prune(
                drafts: traversal.drafts,
                query: traversal.isSweep ? query.unlimited : query,
                app: app,
                focusedID: traversal.focusedID
            )

            var truncated = traversal.truncated || pruneResult.truncated
            let floating = floatingPlayerButtons(applicationElement: applicationElement, attributes: attributes)
            let floatingElements = AccessibilityTreePruner.prune(
                drafts: floating.map(\.draft), query: query, app: app, focusedID: nil
            ).elements
            if named.cut || budget.isExhausted() {
                truncated = true
            }

            var snapshot = AccessibilitySnapshot(
                app: app,
                windowTitle: named.title,
                elements: pruneResult.elements + floatingElements,
                capturedAt: capturedAt,
                truncated: truncated,
                focusedElement: pruneResult.focusedElement,
                pageFingerprint: traversal.pageFingerprint
            )

            snapshot.windowIdentity = rootWindow.map { UInt64(CFHash($0)) }
            if traversal.offscreenLeftOut { snapshot.offscreenLeftOut = true }

            var handles = traversal.handles.merging(floating.map { ($0.draft.id, $0.handle) }) { first, _ in first }
            if query.record == .beside { Self.numberApart(&snapshot, &handles) }
            keep(snapshot, handles: handles, as: query.record)
            let snapshotElapsedNanos = nowNanoseconds() - snapshotStartedNanos
            // The short check of the window and the focus is made many times in a row: only readings are logged.
            if query.maxDepth > 0 {
                var report = traversal.report
                report.milliseconds = Int(snapshotElapsedNanos / 1_000_000)
                report.engineMilliseconds = engineMilliseconds
                report.requests = attributes.count?.made ?? 0
                report.cut = truncated
                if isSecondTry, traversal.hasPage == true, [nil, .offscreen].contains(report.reason) { report.reason = .secondTry }
                logSink.log(.info, category: "Accessibility", report.line)
            }
            recordMeasurement(SnapshotMeasurement(
                milliseconds: Double(snapshotElapsedNanos) / 1_000_000,
                scannedNodes: traversal.report.nodes,
                emittedElements: snapshot.elements.count,
                truncated: snapshot.truncated
            ))
            return Reading(snapshot: snapshot, window: rootWindow, hasPage: traversal.hasPage)
        }
    }

    private func keep(
        _ snapshot: AccessibilitySnapshot, handles: [ElementID: AXUIElement], as record: AccessibilityQuery.Record
    ) {
        state.withValue { value in
            switch record {
            case .steps:
                value.handles = handles
                value.latestSnapshot = snapshot
            case .beside:
                value.beside = (snapshot, handles)
            case .nothing:
                break
            }
        }
    }

    /// `e1` becomes `beside-e1`: the reading steps point at has an `e1` of its own.
    private static func numberApart(_ snapshot: inout AccessibilitySnapshot, _ handles: inout [ElementID: AXUIElement]) {
        func apart(_ id: ElementID) -> ElementID { ElementID(rawValue: "beside-\(id.rawValue)") }
        for index in snapshot.elements.indices {
            snapshot.elements[index].id = apart(snapshot.elements[index].id)
            snapshot.elements[index].parent = snapshot.elements[index].parent.map(apart)
        }
        snapshot.focusedElement = snapshot.focusedElement.map(apart)
        handles = Dictionary(uniqueKeysWithValues: handles.map { (apart($0.key), $0.value) })
    }

    /// Hit test without a known target application.
    ///
    /// A system-wide hit test is routed by the window server, and over a Versailles window it is
    /// answered inside this process. So it runs only when no own window contains the point (fail-closed,
    /// `OwnProcessAccessibility.ownWindow(at:in:)`); otherwise the own surface is reported without AX.
    /// One race remains (A2): an own window that appears at the point after the window list was read and
    /// before the hit test. Callers that know the target application use `element(at:in:)`, which has no
    /// such race.
    public func element(at point: Point) async throws -> ScreenElement? {
        try validateHitTestPoint(point)
        if let ownWindow = OwnProcessAccessibility.ownWindow(
            at: point,
            in: await environment.windows(),
            ownPID: ownProcessID
        ) {
            return await ownSurfaceElement(frame: ownWindow.frame)
        }
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        return try await hitTest(AXUIElementCreateSystemWide(), at: point)
    }

    /// Hit test addressed to `app` alone. The receiving process is decided before the request, so it can
    /// never be answered inside Versailles; for the own application the own surface is reported without AX.
    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        try validateHitTestPoint(point)
        guard app.pid != ownProcessID else {
            let ownWindow = OwnProcessAccessibility.ownWindow(at: point, in: await environment.windows(), ownPID: ownProcessID)
            return await ownSurfaceElement(frame: ownWindow?.frame)
        }
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        return try await hitTest(AXUIElementCreateApplication(app.pid), at: point)
    }

    private func validateHitTestPoint(_ point: Point) throws {
        guard point.x.isFinite, point.y.isFinite else {
            throw VersaillesError.invalidInput("Hit-test coordinates must be finite")
        }
    }

    /// The raw element at `point` below `root`, which must not be the own process.
    private func copyHit(_ root: AXUIElement, at point: Point) throws -> AXUIElement? {
        applyMessagingTimeout(to: root)
        var hit: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(
            root,
            Float(point.x),
            Float(point.y),
            &hit
        )
        if error == .noValue {
            return nil
        }
        guard error == .success else {
            throw axError(error, operation: "hit test", element: nil)
        }
        return hit
    }

    private func hitTest(_ root: AXUIElement, at point: Point) async throws -> ScreenElement? {
        guard let hit = try copyHit(root, at: point) else { return nil }
        if OwnProcessAccessibility.isOwnProcess(hit, ownPID: ownProcessID) {
            // Only the documented race of `element(at:)` gets here: an own window appeared at the point
            // after the window list was read. The hit test already ran; never read the element.
            logSink.log(
                .warning,
                category: "Accessibility",
                "Accessibility hit test reached Versailles' own process; reporting the own surface"
            )
            return await ownSurfaceElement(frame: nil)
        }
        applyMessagingTimeout(to: hit)

        if let existing = existingElement(matching: hit) {
            return existing
        }

        var pid = pid_t(0)
        let app: AppRef?
        if AXUIElementGetPid(hit, &pid) == .success {
            app = await applicationReference(forPID: pid)
        } else {
            app = nil
        }

        let id = state.withValue { value -> ElementID in
            value.nextHitIndex += 1
            return ElementID(rawValue: "hit-\(value.nextHitIndex)")
        }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        let draft = attributes.draft(element: hit, id: id, parent: nil, depth: 0)
        let element = ScreenElement(draft: draft, app: app)
        state.withValue { $0.handles[id] = hit }
        return element
    }

    /// Pinned handles kept at once; the executor acts on one at a time.
    private static let maximumPinnedHandles = 8

    /// Binds an approved element to the handle recorded with it and re-reads that element only.
    ///
    /// Two checks: the latest snapshot must still record the approved element under its id (a newer
    /// snapshot may have recycled the id), and the live attributes must match what was recorded. An id that
    /// came from an earlier pin skips the snapshot: it keeps naming its own handle.
    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        typealias Entry = (recorded: ScreenElement, handle: AXUIElement, window: AXUIElement?, screen: [ScreenElement],
                           origin: ElementID, isPinned: Bool)
        let entry = state.read { value -> Entry? in
            if let pinned = value.pinned.first(where: { $0.recorded.id == approved.id }) {
                return (pinned.recorded, pinned.handle, pinned.window, pinned.screen, pinned.origin, true)
            }
            let isBeside = value.beside?.handles[approved.id] != nil
            let handles = isBeside ? value.beside?.handles ?? [:] : value.handles
            guard let screen = isBeside ? value.beside?.snapshot.elements : value.latestSnapshot?.elements,
                  let recorded = screen.first(where: { $0.id == approved.id }),
                  let handle = handles[approved.id] else { return nil }
            // The traversal starts at the window in front, so the first element is that window.
            let isWindow = ["AXWindow", "AXSheet"].contains(screen.first?.rawRole)
            return (recorded, handle, isWindow ? screen.first.flatMap { handles[$0.id] } : nil, screen, recorded.id, false)
        }
        guard let entry else { throw ApprovedElementError.vanished(approved.id) }
        // The approved copy went through the observer, which redacts values.
        if let attribute = ElementIdentity.mismatch(
            approved: approved,
            live: entry.recorded,
            approvedValueIsRedacted: true
        ) {
            throw ApprovedElementError.changed(approved.id, attribute: attribute)
        }
        try requireExternal(entry.handle, operation: "re-read approved element", element: approved.id)
        var handle = entry.handle
        if try isDead(handle, recorded: entry.recorded, approvedID: approved.id) {
            guard let center = entry.recorded.frame?.center, let other = replacement(
                for: entry.recorded, origin: entry.origin, on: entry.screen, in: entry.window, at: center
            ) else { throw ApprovedElementError.vanished(approved.id) }
            handle = other
        }

        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: makeSnapshotBudget(startedNanoseconds: nowNanoseconds())
        )
        guard let live = liveElement(at: handle, id: approved.id, recorded: entry.recorded, attributes: attributes) else {
            throw VersaillesError.timeout
        }
        if let attribute = ElementIdentity.mismatch(approved: entry.recorded, live: live) {
            throw ApprovedElementError.changed(approved.id, attribute: attribute)
        }

        return state.withValue { value -> ScreenElement in
            var pinned = live
            if entry.isPinned {
                if let index = value.pinned.firstIndex(where: { $0.recorded.id == approved.id }) {
                    value.pinned[index].recorded = pinned
                    value.pinned[index].handle = handle
                }
                return pinned
            }
            value.nextPinIndex += 1
            pinned.id = ElementID(rawValue: "pin-\(value.nextPinIndex)")
            value.pinned.append((pinned, handle, entry.window, entry.screen, entry.origin))
            if value.pinned.count > Self.maximumPinnedHandles { value.pinned.removeFirst() }
            return pinned
        }
    }

    /// Reads once more the value and the focus of a field just written into (N3), by the handle `pin` gave
    /// it. Identity is not checked again: the step already acted on that handle, and only what it holds now is
    /// asked. A secure field is never read (decided from what was recorded, before any request), and a value
    /// shown masked is not given back. An element the reader no longer knows is not read.
    public func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        guard let entry = recordedField(element) else { return .notRead }
        guard !WrittenFieldReading.isSecure(rawRole: entry.recorded.rawRole, subrole: entry.recorded.subrole),
              !WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole) else { return .notRead }
        try requireExternal(entry.handle, operation: "re-read written field", element: element.id)

        // A short reading of its own, never the snapshot's budget: the executor's pause and this stay within 150 ms.
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(
                limitNanoseconds: Self.writtenFieldReadNanoseconds, nowNanoseconds: nowNanoseconds
            ),
            requests: requests
        )
        let read = attributes.draftRead(element: entry.handle, id: element.id, parent: nil, depth: entry.recorded.depth)
        guard !read.incomplete else { throw VersaillesError.timeout }
        // Same rule as `pin`: some fields have the focus without saying so themselves.
        var focusedInApplication: Bool?
        if !read.draft.isFocused, let app = entry.recorded.app, app.pid != ownProcessID,
           let focused = attributes.element(AXUIElementCreateApplication(app.pid), "AXFocusedUIElement") {
            focusedInApplication = CFEqual(focused, entry.handle)
        }
        return Self.writtenFieldReading(draft: read.draft, focusedInApplication: focusedInApplication)
    }

    private func recordedField(_ element: ScreenElement) -> (recorded: ScreenElement, handle: AXUIElement)? {
        state.read { value in
            if let pinned = value.pinned.first(where: { $0.recorded.id == element.id }) {
                return (pinned.recorded, pinned.handle)
            }
            guard let recorded = value.latestSnapshot?.elements.first(where: { $0.id == element.id }),
                  let handle = value.handles[element.id] else { return nil }
            return (recorded, handle)
        }
    }

    /// By the handle `pin` gave the field, like `readWrittenField`. What was asked for is read back: an editor may put the cursor
    /// elsewhere, or count its text in another way, and what is typed next takes the place of what is selected.
    public func place(_ placement: TextPlacement, in element: ScreenElement) async throws -> TextSelection? {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        guard let (field, attributes) = try cursorReading(element, operation: "place the cursor"),
              let value = attributes.string(field, "AXValue"), !WrittenFieldReading.isMasked(value) else { return nil }
        let selected = attributes.selectedRange(of: field)
        let place = placement.selection(in: value, selected: selected)
        switch placement {
        // The cursor is already there.
        case .beside: return selected == nil ? nil : place
        // Nothing is to be typed, so nothing moves.
        case .instead where !place.foundText: return place
        default: break
        }
        func isSelected(_ range: Range<Int>) -> Bool { attributes.select(range, in: field) && attributes.selectedRange(of: field) == range }
        // For the cursor alone the number is all that comes back, and it is the one asked for: the words next to it tell where it is.
        let words = place.range.isEmpty ? place.words(in: value) : place.range
        let isThere = words.map { isSelected($0) && isWhat(attributes, selects: $0, of: value, in: field) } != false
            && (!place.range.isEmpty || isSelected(place.range))
        // With nothing to be typed there, the next key of the person must not take the place of the words selected to look.
        if !isThere, let selected { _ = attributes.select(selected, in: field) }
        // Not typed again, wherever the cursor is.
        if case .unlessThere = placement, place.foundText { return place }
        return isThere ? place : nil
    }

    public func selectedRange(in element: ScreenElement, holding value: String) async -> Range<Int>? {
        guard environment.isProcessTrusted(), let (field, attributes) = try? cursorReading(element, operation: "read the selection"),
              let range = attributes.selectedRange(of: field) else { return nil }
        return range.isEmpty ? range.lowerBound <= value.utf16.count ? range : nil : isWhat(attributes, selects: range, of: value, in: field) ? range : nil
    }

    /// Whether the words selected in `field` are the ones `value` has in `range`.
    private func isWhat(_ attributes: AXAttributeReader, selects range: Range<Int>, of value: String, in field: AXUIElement) -> Bool {
        let place = TextSelection(range: range, before: "", foundText: true)
        return attributes.string(field, "AXSelectedText").map { place.isWhat($0, selectedIn: value) } == true
    }

    /// A text field that may be asked where its cursor is, and a short reading of its own; nil for a secure one.
    private func cursorReading(_ element: ScreenElement, operation: String) throws -> (field: AXUIElement, attributes: AXAttributeReader)? {
        guard let entry = recordedField(element),
              !WrittenFieldReading.isSecure(rawRole: entry.recorded.rawRole, subrole: entry.recorded.subrole),
              !WrittenFieldReading.isSecure(rawRole: element.rawRole, subrole: element.subrole) else { return nil }
        try requireExternal(entry.handle, operation: operation, element: element.id)
        return (entry.handle, AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(limitNanoseconds: Self.placingNanoseconds, nowNanoseconds: nowNanoseconds),
            requests: requests
        ))
    }

    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        guard app.pid != ownProcessID, environment.isProcessTrusted() else { return nil }
        let application = AXUIElementCreateApplication(app.pid)
        applyMessagingTimeout(to: application)
        // A short reading of its own, like the one after writing: a request to the text model waits for it.
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(
                limitNanoseconds: Self.writtenFieldReadNanoseconds, nowNanoseconds: nowNanoseconds
            )
        )
        return readFocusedElement(applicationElement: application, attributes: attributes).map {
            ScreenElement(draft: $0.draft, app: app)
        }
    }

    /// Where to ask `approved` more, in a short reading of its own. Nil when it is no longer the element approved.
    private func stillThere(_ approved: ScreenElement, to operation: String, within limit: UInt64) -> (handle: AXUIElement, attributes: AXAttributeReader)? {
        guard approved.app?.pid != ownProcessID, environment.isProcessTrusted() else { return nil }
        let entry = state.read { value -> (recorded: ScreenElement, handle: AXUIElement)? in
            if let pinned = value.pinned.first(where: { $0.recorded.id == approved.id }) { return (pinned.recorded, pinned.handle) }
            guard let recorded = value.latestSnapshot?.elements.first(where: { $0.id == approved.id }),
                  let handle = value.handles[approved.id] else { return nil }
            return (recorded, handle)
        }
        guard let entry, (try? requireExternal(entry.handle, operation: operation, element: approved.id)) != nil else { return nil }
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(limitNanoseconds: limit, nowNanoseconds: nowNanoseconds),
            requests: requests
        )
        // A page draws itself again all the time: an id of the last reading may name another element by now.
        guard let live = liveElement(at: entry.handle, id: approved.id, recorded: entry.recorded, attributes: attributes),
              ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) == nil else { return nil }
        return (entry.handle, attributes)
    }

    public func surroundings(of approved: ScreenElement) async -> AccessibilitySnapshot? {
        guard let app = approved.app,
              let (handle, attributes) = stillThere(approved, to: "read around", within: AccessibilityNeighborhoodWalk.nanoseconds) else { return nil }
        var walk = AccessibilityNeighborhoodWalk(control: handle, app: app, attributes: attributes)
        return walk.read(as: approved.id).map { AccessibilitySnapshot(app: app, windowTitle: nil, elements: $0, capturedAt: Date()) }
    }

    public func address(of approved: ScreenElement) async -> URL? {
        guard let entry = stillThere(approved, to: "read link address", within: Self.writtenFieldReadNanoseconds) else { return nil }
        let attributes = entry.attributes
        return attributes.url(entry.handle, "AXURL")
    }

    public func selection(in approved: ScreenElement) async -> ElementSelection? {
        guard !WrittenFieldReading.isSecure(rawRole: approved.rawRole, subrole: approved.subrole),
              let asked = asking(approved, "read a selection", within: Self.writtenFieldReadNanoseconds) else { return nil }
        switch approved.role {
        case .textField, .textArea, .comboBox:
            guard let text = asked.attributes.string(asked.handle, "AXSelectedText"), !WrittenFieldReading.isMasked(text) else { return nil }
            // Only its beginning is ever shown.
            return .text(String(text.prefix(1_000)))
        case .list:
            // A list of rows says which are selected; one of pictures, which of what it holds.
            guard let selected = asked.attributes.optionalElements(asked.handle, "AXSelectedRows")
                ?? asked.attributes.optionalElements(asked.handle, "AXSelectedChildren") else { return nil }
            return .items(selected.count, first: selected.first.flatMap { Self.firstText(in: $0, asked.attributes) })
        default:
            return nil
        }
    }

    /// What a person reads first in an item of a list, its fields too. Nil when a part of it did not answer.
    private static func firstText(in item: AXUIElement, _ attributes: AXAttributeReader) -> String? {
        var level = [item], texts: [ListRowName.Text] = [], count = 0
        while !level.isEmpty, count <= ListRowName.maximumDescendants {
            count += level.count
            var next: [AXUIElement] = []
            for answer in attributes.sweepElements(level) {
                guard case let .read(values) = answer else { return nil }
                let draft = values.draft(depth: 0, actions: [])
                if ["AXStaticText", "AXTextField", "AXTextArea"].contains(draft.rawRole), let text = draft.value,
                   !WrittenFieldReading.isSecure(rawRole: draft.rawRole, subrole: draft.subrole), !WrittenFieldReading.isMasked(text) {
                    texts.append(.init(text: text, frame: draft.frame))
                }
                next += values.children ?? []
            }
            level = next
        }
        return ListRowName.name(from: texts)
    }

    public func textFields(around approved: ScreenElement) async -> [ScreenElement]? {
        guard let asked = asking(approved, "read the text fields around an element", within: Self.textFieldSweepNanoseconds) else { return nil }
        // The reading starts at the window in front.
        let tree = ScreenTree(asked.screen)
        guard let whole = tree.page(of: approved) ?? asked.screen.elements.first(where: { ["AXWindow", "AXSheet"].contains($0.rawRole) })
        else { return nil }
        // The search of a page may not go into one that another process draws: the ones the reading saw are asked too.
        let parts = ([whole] + tree.inside(whole).filter(ScreenTree.isPage)).map { asked.handles[$0.id] }
        guard !parts.contains(where: { $0 == nil }) else { return nil }
        var sweep = TextFieldSweep(attributes: asked.attributes, app: asked.screen.app)
        return sweep.fields(in: parts.compactMap { $0 })
    }

    /// Longer than the reading of one field: it only happens when the reading of the screen left a part out.
    private static let textFieldSweepNanoseconds: UInt64 = 150_000_000

    /// The handle of `approved` in the last reading, when it still is what was approved, with that reading and a way to ask more
    /// until the time is over.
    private func asking(
        _ approved: ScreenElement, _ operation: String, within limit: UInt64
    ) -> (handle: AXUIElement, screen: AccessibilitySnapshot, handles: [ElementID: AXUIElement], attributes: AXAttributeReader)? {
        guard approved.app?.pid != ownProcessID, environment.isProcessTrusted() else { return nil }
        let entry = state.read { value -> (screen: AccessibilitySnapshot, handles: [ElementID: AXUIElement])? in
            if let beside = value.beside, beside.handles[approved.id] != nil { return (beside.snapshot, beside.handles) }
            return value.latestSnapshot.map { ($0, value.handles) }
        }
        guard let entry, let recorded = entry.screen.elements.first(where: { $0.id == approved.id }), let handle = entry.handles[approved.id],
              (try? requireExternal(handle, operation: operation, element: approved.id)) != nil else { return nil }
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(limitNanoseconds: limit, nowNanoseconds: nowNanoseconds), requests: requests)
        guard let live = liveElement(at: handle, id: approved.id, recorded: recorded, attributes: attributes),
              ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) == nil else { return nil }
        return (handle, entry.screen, entry.handles, attributes)
    }

    /// The handles are taken now, so that a reading that numbers the screen again changes nothing here.
    public func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? {
        guard environment.isProcessTrusted() else { return nil }
        let handles = state.read { value in elements.map { value.handles[$0].map(WatchedElement.init) } }
        guard handles.contains(where: { $0 != nil }) else { return nil }
        let (requests, timeout) = (requests, axMessagingTimeout)
        return { handles.map { $0?.signs(requests: requests, messagingTimeout: timeout) } }
    }

    public func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? {
        guard let app = approved.app, app.pid != ownProcessID, environment.isProcessTrusted() else { return nil }
        let handle = state.read { value -> AXUIElement? in
            value.pinned.first(where: { $0.recorded.id == approved.id })?.handle ?? value.handles[approved.id]
                ?? value.beside?.handles[approved.id]
        }
        guard let handle else { return nil }
        let application = AXUIElementCreateApplication(app.pid)
        applyMessagingTimeout(to: application)
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(
                limitNanoseconds: Self.writtenFieldReadNanoseconds, nowNanoseconds: nowNanoseconds
            )
        )
        guard let focused = readFocusedElement(applicationElement: application, attributes: attributes),
              let mine = Self.window(of: handle, attributes), let theirs = Self.window(of: focused.handle, attributes),
              CFEqual(mine, theirs) else { return nil }
        return ScreenElement(draft: focused.draft, app: app)
    }

    /// What `element` is in. A sheet, a dialog, a popover or a menu over the window is somewhere else.
    private static func window(of element: AXUIElement, _ attributes: AXAttributeReader) -> AXUIElement? {
        var current: AXUIElement? = element
        for _ in 0..<60 {
            guard let found = current else { return nil }
            if let role = attributes.string(found, "AXRole"),
               ["AXWindow", "AXSheet", "AXDrawer", "AXPopover", "AXMenu"].contains(role) { return found }
            current = attributes.element(found, "AXParent")
        }
        return nil
    }

    public func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? {
        guard let app = approved.app, app.pid != ownProcessID, environment.isProcessTrusted() else { return nil }
        typealias Entry = (handle: AXUIElement, window: AXUIElement?, screen: [ScreenElement], origin: ElementID)
        let entry = state.read { value -> Entry? in
            if let pinned = value.pinned.first(where: { $0.recorded.id == approved.id }) {
                return (pinned.handle, pinned.window, pinned.screen, pinned.origin)
            }
            let isBeside = value.beside?.handles[approved.id] != nil
            let handles = isBeside ? value.beside?.handles ?? [:] : value.handles
            guard let screen = isBeside ? value.beside?.snapshot.elements : value.latestSnapshot?.elements,
                  let handle = handles[approved.id] else { return nil }
            let isWindow = ["AXWindow", "AXSheet"].contains(screen.first?.rawRole)
            return (handle, isWindow ? screen.first.flatMap { handles[$0.id] } : nil, screen, approved.id)
        }
        guard let entry else { return nil }
        let application = AXUIElementCreateApplication(app.pid)
        applyMessagingTimeout(to: application)
        let attributes = AXAttributeReader(
            messagingTimeout: axMessagingTimeout,
            timeBudget: AccessibilityTimeBudget(
                limitNanoseconds: Self.writtenFieldReadNanoseconds, nowNanoseconds: nowNanoseconds
            ),
            requests: requests
        )
        // The window as it was read: a field that is gone has no parents to ask.
        guard let focused = readFocusedElement(applicationElement: application, attributes: attributes),
              !WrittenFieldReading.isSecure(rawRole: focused.draft.rawRole, subrole: focused.draft.subrole),
              !WrittenFieldReading.isMasked(focused.draft.value),
              let mine = entry.window ?? Self.window(of: entry.handle, attributes),
              let theirs = Self.window(of: focused.handle, attributes), CFEqual(mine, theirs) else { return nil }
        return state.withValue { value -> ScreenElement in
            var pinned = ScreenElement(draft: focused.draft, app: app)
            pinned.isFocused = true
            // Asked again and again while a page moves its focus: the same field keeps its id, and pushes no other one out.
            if let index = value.pinned.firstIndex(where: {
                CFEqual($0.handle, focused.handle) && ElementIdentity.mismatch(approved: $0.recorded, live: pinned) == nil
            }) {
                pinned.id = value.pinned[index].recorded.id
                value.pinned[index].recorded = pinned
                return pinned
            }
            value.nextPinIndex += 1
            pinned.id = ElementID(rawValue: "pin-\(value.nextPinIndex)")
            value.pinned.append((pinned, focused.handle, entry.window, entry.screen, entry.origin))
            if value.pinned.count > Self.maximumPinnedHandles { value.pinned.removeFirst() }
            return pinned
        }
    }

    /// This reader reads a field again after writing (N3).
    public var readsWrittenFields: Bool { true }

    /// The longest the reading after writing may take (N3).
    static let writtenFieldReadNanoseconds: UInt64 = 100_000_000
    /// The longest `place` may take, with its five requests: a long document is read whole.
    static let placingNanoseconds: UInt64 = 300_000_000

    /// The reading of a field read again after writing: nothing from a secure or masked field; otherwise its value,
    /// and whether it has the focus (its own word, or the application's focused element, when that was asked).
    static func writtenFieldReading(draft: AccessibilityDraftElement, focusedInApplication: Bool?) -> WrittenFieldReading {
        WrittenFieldReading.reading(
            rawRole: draft.rawRole, subrole: draft.subrole, value: draft.value,
            isFocused: draft.isFocused || focusedInApplication == true
        )
    }

    /// The name `ListRowName` gives the row at `handle`, read from its subtree as it is now. Nil when nothing in
    /// it names it, or when the time budget cut the reading short (the label then differs, and the row is not
    /// acted on).
    private func liveRowName(_ handle: AXUIElement, element: ScreenElement, attributes: AXAttributeReader) -> String? {
        var elements = [element]
        var queue: [(handle: AXUIElement, parent: ElementID, depth: Int)] = attributes.children(of: handle).map {
            ($0, element.id, 1)
        }
        var position = 0
        while position < queue.count, elements.count <= ListRowName.maximumDescendants {
            let item = queue[position]
            position += 1
            let id = ElementID(rawValue: "\(element.id.rawValue)-r\(elements.count)")
            let read = attributes.draftRead(element: item.handle, id: id, parent: item.parent, depth: item.depth)
            guard !read.incomplete else { return nil }
            var child = ScreenElement(draft: read.draft, app: element.app)
            child.parent = item.parent
            elements.append(child)
            guard item.depth < Self.liveRowNameDepth else { continue }
            let grandchildren = read.batchedChildren ?? attributes.children(of: item.handle)
            queue.append(contentsOf: grandchildren.map { ($0, id, item.depth + 1) })
        }
        return ListRowName.names(in: elements)[element.id]
    }

    /// Levels below a row read again by `liveRowName`: a row's texts sit one to three levels down, with room to spare.
    private static let liveRowNameDepth = 6

    /// A dead handle answers every attribute with nothing, which must not be read as an element that has
    /// none of them. Other failures are thrown.
    private func isDead(_ handle: AXUIElement, recorded: ScreenElement, approvedID: ElementID) throws -> Bool {
        applyMessagingTimeout(to: handle)
        var role: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(handle, "AXRole" as CFString, &role)
        if AccessibilityReplacement.isDead(error: error, role: role as? String, recordedRole: recorded.rawRole) {
            return true
        }
        guard error == .success else {
            throw axError(error, operation: "re-read approved element", element: approvedID)
        }
        return false
    }

    /// The element at `handle` as it is now, read as the snapshot reads it. Nil when the time budget cut it short.
    private func liveElement(
        at handle: AXUIElement, id: ElementID, recorded: ScreenElement, attributes: AXAttributeReader
    ) -> ScreenElement? {
        let read = attributes.draftRead(element: handle, id: id, parent: nil, depth: recorded.depth)
        guard !read.incomplete else { return nil }
        var live = ScreenElement(draft: read.draft, app: recorded.app)
        // Same rule as the snapshot: some elements have the focus without saying so themselves.
        if !live.isFocused, let app = live.app, app.pid != ownProcessID,
           let focused = attributes.element(AXUIElementCreateApplication(app.pid), "AXFocusedUIElement") {
            live.isFocused = CFEqual(focused, handle)
        }
        // A row named by its texts (`ListRowName`) is named again from the texts it holds now: a row that
        // moved under the same frame shows another title, and the label tells them apart.
        if ListRowName.needsName(live), recorded.label != nil {
            live.label = liveRowName(handle, element: live, attributes: attributes)
        }
        return live
    }

    /// The longest the search for a replacement may take.
    private static let replacementNanoseconds: UInt64 = 30_000_000

    /// The node that took the place of a dead or detached handle: asked of the application at `point`, walking up,
    /// inside the recorded window (`AccessibilityReplacement`). Nil when there is not exactly one.
    private func replacement(
        for recorded: ScreenElement, origin: ElementID, on screen: [ScreenElement], in window: AXUIElement?, at point: Point,
        budget given: AccessibilityTimeBudget? = nil
    ) -> AXUIElement? {
        // A pinned element has an id of its own: the rules about the screen are asked about the element as read there.
        guard let window, let app = recorded.app, app.pid != ownProcessID,
              let original = screen.first(where: { $0.id == origin }),
              AccessibilityReplacement.mayReplace(original, on: screen) else { return nil }
        let isContainer = AccessibilityReplacement.containerRoles.contains(original.role)
        let neighbors = isContainer ? nil : AccessibilitySurroundings.levels(of: origin, on: screen)
        let budget = given ?? AccessibilityTimeBudget(
            limitNanoseconds: Self.replacementNanoseconds, nowNanoseconds: nowNanoseconds
        )
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout, timeBudget: budget)
        // The application's own hit test: a window of another application at the point is never answered.
        let root = AXUIElementCreateApplication(app.pid)
        guard let timeout = budget.timeoutSeconds(defaultTimeout: axMessagingTimeout) else { return nil }
        _ = AXUIElementSetMessagingTimeout(root, timeout)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(root, Float(point.x), Float(point.y), &hit) == .success, let hit,
              !OwnProcessAccessibility.isOwnProcess(hit, ownPID: ownProcessID) else { return nil }
        return AccessibilityReplacement.find(
            from: hit,
            window: window,
            recordedRole: recorded.rawRole,
            parent: { attributes.element($0, "AXParent") },
            isSame: { CFEqual($0, $1) },
            role: { attributes.string($0, "AXRole") },
            matches: { node in
                liveElement(at: node, id: recorded.id, recorded: recorded, attributes: attributes)
                    .map { ElementIdentity.mismatch(approved: recorded, live: $0) == nil } ?? false
            },
            isOutOfTime: { budget.isExhausted() },
            isBetweenTheSameNeighbors: { node in
                isContainer || AccessibilitySurroundings.isSame(recorded: neighbors, live: AccessibilitySurroundings.levels(
                    of: node,
                    parent: { attributes.element($0, "AXParent") },
                    read: { handle in
                        let read = attributes.draftRead(element: handle, id: origin, parent: nil, depth: 0)
                        return read.incomplete ? nil : ScreenElement(draft: read.draft, app: app)
                    },
                    children: { attributes.children(of: $0) },
                    isSame: { CFEqual($0, $1) }
                ))
            }
        )
    }

    /// `pin`, plus a hit test at `point`.
    ///
    /// The system-wide hit test is the one that sees windows of other applications in front, but over an own
    /// window it would be answered in this process (see `element(at:)`). The highlight and the drawn cursor
    /// are own windows too, and the mouse goes through them, so there the request goes to the application of
    /// the element instead: that still finds its dialogs and popovers, but not another application's window.
    /// An own window that takes the mouse always counts as covering. So does a window of another
    /// application that takes the mouse at the point, which the request to the element's application alone
    /// would miss: the window server's hit test says which window that is, and without it the first one the
    /// window list has there counts. A list that cannot be read counts as covering too.
    public func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        try validateHitTestPoint(point)
        let live = try await pin(approved)
        let covered = ApprovedElementError.covered(approved.id)
        let root = try await hitTestRoot(for: live, at: point, covered: covered)
        guard let hit = try copyHit(root, at: point),
              !OwnProcessAccessibility.isOwnProcess(hit, ownPID: ownProcessID) else {
            throw covered
        }
        let isReached = {
            guard let again = try self.copyHit(root, at: point) else { return false }
            return try self.isReached(live, by: again, at: point)
        }
        let sleep = { (time: Duration) in try await Task.sleep(for: time) }
        if try self.isReached(live, by: hit, at: point) {
            guard live.role == .slider else { return live }
            if try await !SettledHitTest.holds(isReached: isReached, sleep: sleep) {
                // The first answer was a guess, and this is what is there.
                guard let next = try copyHit(root, at: point),
                      try await isPlayersOwn(live, answering: next, at: point, from: root, sleep: sleep) else { throw covered }
            }
        } else {
            // The answer may be an old one (see `SettledHitTest`), but never about another application.
            var owner = pid_t(0)
            guard AXUIElementGetPid(hit, &owner) == .success, owner == live.app?.pid else { throw covered }
            if try await !isPlayersOwn(live, answering: hit, at: point, from: root, sleep: sleep) {
                let screen = state.read { $0.pinned.first { $0.recorded.id == live.id }?.screen } ?? []
                guard try await SettledHitTest.reaches(
                    clearing: SettledHitTest.places(on: screen, awayFrom: live.frame, point: point),
                    ask: { _ = try self.copyHit(root, at: $0) }, isReached: isReached, sleep: sleep
                ) else { throw covered }
            }
        }
        // Time went by: a window may have opened over the point meanwhile.
        _ = try await hitTestRoot(for: live, at: point, covered: covered)
        return live
    }

    /// Whether `bar` is a slider of a player that answers for all that is drawn in it (`SettledHitTest.isBlind`): nothing says then
    /// that the bar is covered, and what a click there does is read back from it. The page answers for all of it too, under a layer
    /// that has no element: that is no player (`SettledHitTest.isAPlayer`). Who holds it is asked twice: controls that just came up
    /// are first answered for by what was there before them.
    private func isPlayersOwn(
        _ bar: ScreenElement, answering hit: AXUIElement, at point: Point, from root: AXUIElement, sleep: (Duration) async throws -> Void
    ) async throws -> Bool {
        guard bar.role == .slider else { return false }
        var holder = hit
        var inside = buttons(in: hit, heldWith: bar, near: point)
        if inside == nil {
            try await sleep(SettledHitTest.lookup)
            guard let again = try copyHit(root, at: point) else { return false }
            (holder, inside) = (again, buttons(in: again, heldWith: bar, near: point))
        }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        guard let inside, SettledHitTest.isAPlayer(
            role: attributes.string(holder, "AXRole"), frame: attributes.frame(of: holder), of: bar.frame
        ), try await SettledHitTest.isBlind(
            inside: inside, ask: { _ = try self.copyHit(root, at: $0) },
            answersTheHolder: { try self.copyHit(root, at: $0).map { CFEqual($0, holder) } == true }, sleep: sleep
        ) else { return false }
        return try copyHit(root, at: point).map { CFEqual($0, holder) } == true
    }

    /// The middle of the buttons that `holder` holds together with `bar`, the nearest to `point` first. Nil when it does not hold
    /// the bar: it is something else, drawn over it.
    private func buttons(in holder: AXUIElement, heldWith bar: ScreenElement, near point: Point) -> [Point]? {
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        guard let own = try? handle(for: bar.id), !CFEqual(own, holder), AccessibilityAncestry.contains(
            holder, descendant: own, parent: { attributes.element($0, "AXParent") }, isSame: { CFEqual($0, $1) }
        ) else { return nil }
        var (places, next, asked) = ([Point](), [holder], 0)
        while !next.isEmpty, asked < Self.mostAskedInAPlayer {
            let element = next.removeFirst()
            asked += 1
            if attributes.string(element, "AXRole") == "AXButton" {
                if let frame = attributes.frame(of: element), frame.size.width >= 4, frame.size.height >= 4, bar.frame?.contains(frame.center) != true {
                    places.append(frame.center)
                }
            } else {
                next += attributes.elements(element, "AXChildren")
            }
        }
        func away(_ place: Point) -> Double { hypot(place.x - point.x, place.y - point.y) }
        return places.sorted { away($0) < away($1) }
    }

    /// A player has some twenty elements in it; a whole page is not looked through.
    private static let mostAskedInAPlayer = 60

    /// What the hit test at `point` is asked of. Throws `covered` when a window there would take the mouse.
    private func hitTestRoot(for live: ScreenElement, at point: Point, covered: ApprovedElementError) async throws -> AXUIElement {
        guard !(await environment.clickableOwnWindows()).contains(where: { $0.frame.contains(point) }) else {
            throw covered
        }
        guard let app = live.app, let windows = await environment.windowsFrontToBack(),
              OwnProcessAccessibility.foreignWindowTakingTheMouse(
                  at: point,
                  approvedPID: app.pid,
                  in: windows,
                  screens: await environment.displayFrames(),
                  mouseTarget: await environment.windowTakingTheMouse(point),
                  ownPID: ownProcessID
              ) == nil else {
            throw covered
        }
        if OwnProcessAccessibility.ownWindow(at: point, in: await environment.windows(), ownPID: ownProcessID) == nil {
            return AXUIElementCreateSystemWide()
        }
        guard app.pid != ownProcessID else { throw covered }
        return AXUIElementCreateApplication(app.pid)
    }

    /// Whether what the hit test found is the approved element, or inside it.
    private func isReached(_ live: ScreenElement, by hit: AXUIElement, at point: Point) throws -> Bool {
        let handle = try handle(for: live.id)
        if CFEqual(hit, handle) { return true }
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        let isInside = AccessibilityAncestry.contains(
            handle, descendant: hit, parent: { attributes.element($0, "AXParent") }, isSame: { CFEqual($0, $1) }
        )
        // A password field inside the approved element is not what was approved.
        let hitIsSecure = attributes.string(hit, "AXSubrole") == "AXSecureTextField"
        if isInside, !hitIsSecure { return true }
        // The window checks above are about this point; the new node still has to be what the point reaches.
        guard !hitIsSecure, let replaced = replacingOrphan(live, at: point) else { return false }
        return CFEqual(hit, replaced) || AccessibilityAncestry.contains(
            replaced, descendant: hit, parent: { attributes.element($0, "AXParent") }, isSame: { CFEqual($0, $1) }
        )
    }

    /// The other cause of "covered": the node was rebuilt and the old handle, which still answers, hangs from
    /// nothing, so the hit test names the new one. Binds the pin to the new node and returns it.
    private func replacingOrphan(_ live: ScreenElement, at point: Point) -> AXUIElement? {
        let entry = state.read { $0.pinned.first { $0.recorded.id == live.id } }
        guard let entry else { return nil }
        // One budget for the check and the search.
        let budget = AccessibilityTimeBudget(
            limitNanoseconds: Self.replacementNanoseconds, nowNanoseconds: nowNanoseconds
        )
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout, timeBudget: budget)
        let isOrphan = AccessibilityReplacement.isOrphan(
            entry.handle,
            parent: { attributes.element($0, "AXParent") },
            children: { holder in
                let listed = attributes.children(of: holder)
                return listed.isEmpty ? nil : listed
            },
            isSame: { CFEqual($0, $1) }
        )
        guard isOrphan, let other = replacement(
            for: entry.recorded, origin: entry.origin, on: entry.screen, in: entry.window, at: point, budget: budget
        ), !CFEqual(other, entry.handle) else { return nil }
        state.withValue { value in
            if let index = value.pinned.firstIndex(where: { $0.recorded.id == live.id }) {
                value.pinned[index].handle = other
            }
        }
        return other
    }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        guard !actionName.isEmpty else {
            throw VersaillesError.invalidInput("Accessibility action name must not be empty")
        }
        let handle = try handle(for: element)
        try requireExternal(handle, operation: "perform action", element: element)
        applyMessagingTimeout(to: handle)

        var names: CFArray?
        let copyError = AXUIElementCopyActionNames(handle, &names)
        guard copyError == .success else {
            if let notSent = AccessibilityActionAnswer.notSent(after: copyError, action: actionName, element: element) {
                throw notSent
            }
            throw axError(copyError, operation: "copy action names", element: element)
        }
        let actions = names as? [String] ?? []
        guard actions.contains(actionName) else {
            // A refusal, known before anything was sent (`VersaillesError.unsupported`, as the executor reads it).
            throw VersaillesError.unsupported("Element \(element.rawValue) does not offer action \(actionName)")
        }

        // Everything above runs before the action is sent; from here on, an error may follow an action that
        // happened (`AccessibilityActionAnswer`).
        _ = AXUIElementSetMessagingTimeout(handle, Self.actionMessagingTimeout)
        defer { applyMessagingTimeout(to: handle) }
        let error = AXUIElementPerformAction(handle, actionName as CFString)
        guard error == .success else {
            throw AccessibilityActionAnswer.error(after: error, action: actionName, element: element)
        }
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        let handle = try handle(for: element)
        try requireExternal(handle, operation: "set AXValue", element: element)
        try validateAttributeSettable(handle, "AXValue", element: element)
        let error = AXUIElementSetAttributeValue(handle, "AXValue" as CFString, value as CFString)
        guard error == .success else {
            throw axError(error, operation: "set AXValue", element: element)
        }
    }

    /// Selects a row or cell (M14): `AXSelected` on the element or the row that holds it, else `AXSelectedRows`
    /// on the list, set to that row. Lists in Notes and other apps select a row this way without a click, which
    /// a real click at the wrong point did not do.
    public func select(_ element: ElementID) async throws {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        let handle = try handle(for: element)
        try requireExternal(handle, operation: "select", element: element)
        let attributes = AXAttributeReader(messagingTimeout: axMessagingTimeout)
        var chain: [(handle: AXUIElement, role: String?)] = [(handle, attributes.string(handle, "AXRole"))]
        while chain.count < AccessibilityAncestry.maximumDepth,
              let last = chain.last, !AccessibilitySelection.listRoles.contains(last.role ?? ""),
              let parent = attributes.element(last.handle, "AXParent") {
            chain.append((parent, attributes.string(parent, "AXRole")))
        }
        let plan = AccessibilitySelection.plan(
            roles: chain.map(\.role),
            isSettable: { index, attribute in isSettable(chain[index].handle, attribute) }
        )
        let target: AXUIElement
        let attribute: String
        let value: CFTypeRef
        switch plan {
        case let .selected(index):
            (target, attribute, value) = (chain[index].handle, "AXSelected", kCFBooleanTrue)
        case let .selectedRows(list, row):
            (target, attribute, value) = (chain[list].handle, "AXSelectedRows", [chain[row].handle] as CFArray)
        case nil:
            throw VersaillesError.unsupported("Element \(element.rawValue) cannot be selected through accessibility")
        }
        applyMessagingTimeout(to: target)
        let error = AXUIElementSetAttributeValue(target, attribute as CFString, value)
        guard error == .success else {
            throw axError(error, operation: "set \(attribute)", element: element)
        }
    }

    private func isSettable(_ handle: AXUIElement, _ attribute: String) -> Bool {
        applyMessagingTimeout(to: handle)
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(handle, attribute as CFString, &settable) == .success && settable.boolValue
    }

    public func focus(_ element: ElementID) async throws {
        guard environment.isProcessTrusted() else {
            throw VersaillesError.permissionDenied(.accessibility)
        }
        let handle = try handle(for: element)
        try requireExternal(handle, operation: "set AXFocused", element: element)
        try validateAttributeSettable(handle, "AXFocused", element: element)
        let error = AXUIElementSetAttributeValue(handle, "AXFocused" as CFString, kCFBooleanTrue)
        guard error == .success else {
            throw axError(error, operation: "set AXFocused", element: element)
        }
    }

    /// Streams AX notifications. The own process is never observed: a request for it finishes at once,
    /// and the all-applications stream skips it.
    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        if let app, app.pid == ownProcessID {
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
        guard environment.isProcessTrusted() else {
            logSink.log(
                .warning,
                category: "Accessibility",
                "Returning an empty accessibility change stream because accessibility permission is not granted"
            )
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
        return changeCenter().makeStream(for: app)
    }

    public func observesChanges(of app: AppRef) -> Bool? {
        state.read { $0.changeCenter }?.isObserving(app.pid) ?? false
    }

    public func observationInstallMilliseconds(of app: AppRef) -> Int? {
        state.read { $0.changeCenter }?.installMilliseconds(app.pid)
    }

    /// Returns aggregate latency measurements for successful snapshots.
    public func snapshotPerformance() -> AccessibilitySnapshotPerformance {
        state.read { value in
            let durations = value.measurements.map(\.milliseconds).sorted()
            let last = value.measurements.last
            return AccessibilitySnapshotPerformance(
                sampleCount: durations.count,
                p50Milliseconds: percentile(0.50, in: durations),
                p95Milliseconds: percentile(0.95, in: durations),
                lastMilliseconds: last?.milliseconds,
                lastScannedNodeCount: last?.scannedNodes ?? 0,
                lastEmittedElementCount: last?.emittedElements ?? 0,
                lastTruncated: last?.truncated ?? false
            )
        }
    }

    /// Runs application resolution and the snapshot critical section under a single budget born
    /// before resolution begins, so resolve time and lock wait are charged end to end.
    ///
    /// `waitsItsTurn`: false for a reading that records nothing, which must not keep the next one waiting.
    func withSnapshotBudget<T>(
        waitsItsTurn: Bool = true,
        resolve: () async throws -> AppRef,
        body: (AppRef, AccessibilityTimeBudget, UInt64) throws -> T
    ) async rethrows -> T {
        let snapshotStartedNanos = nowNanoseconds()
        // The budget clock is born before application resolution and before waiting for the
        // snapshot lock, so resolve time and lock wait are charged end to end.
        let budget = makeSnapshotBudget(startedNanoseconds: snapshotStartedNanos)
        let app = try await resolve()

        guard waitsItsTurn else { return try body(app, budget, snapshotStartedNanos) }
        return try snapshotCriticalSection.withLock {
            try body(app, budget, snapshotStartedNanos)
        }
    }

    func testingWithSnapshotLock<T>(_ body: () throws -> T) rethrows -> T {
        try snapshotCriticalSection.withLock(body)
    }

    /// Builds the end-to-end snapshot budget anchored at `startedNanoseconds` (the moment the
    /// caller began resolving the application), minus the post-processing reserve.
    func makeSnapshotBudget(startedNanoseconds: UInt64) -> AccessibilityTimeBudget {
        let postProcessingReserve = min(
            AccessibilitySnapshotLimits.postProcessingReserveNanoseconds,
            snapshotTimeBudgetNanos / 10
        )
        return AccessibilityTimeBudget(
            limitNanoseconds: snapshotTimeBudgetNanos - postProcessingReserve,
            startedNanoseconds: startedNanoseconds,
            nowNanoseconds: nowNanoseconds
        )
    }

    private func validate(_ query: AccessibilityQuery) throws {
        guard query.maxElements >= 0 else {
            throw VersaillesError.invalidInput("AccessibilityQuery.maxElements must be non-negative")
        }
        guard query.maxDepth >= 0 else {
            throw VersaillesError.invalidInput("AccessibilityQuery.maxDepth must be non-negative")
        }
    }

    private func resolveApplication(_ requested: AppRef?) async throws -> AppRef {
        if let requested { return requested }
        switch await resolveFrontmost() {
        case let .external(app), let .ownProcess(app):
            return app
        case .unknown:
            throw VersaillesError.invalidInput("No frontmost application is available for an accessibility snapshot")
        }
    }

    /// The empty snapshot reported for the own process. Old handles, pinned ones included, are dropped so no
    /// element id from a previous snapshot can be acted on while Versailles is the target.
    private func ownProcessSnapshot(for app: AppRef) -> AccessibilitySnapshot {
        let empty = AccessibilitySnapshot(
            app: app,
            windowTitle: nil,
            elements: [],
            capturedAt: Date(),
            truncated: false,
            focusedElement: nil
        )
        state.withValue { value in
            value.handles.removeAll()
            value.beside = nil
            value.pinned.removeAll()
            value.latestSnapshot = empty
        }
        return empty
    }

    /// A hit-test result for a Versailles window. It carries no AX handle, so actions on it fail with
    /// `elementNotFound`; its owner lets the gate apply the self-approval rule.
    private func ownSurfaceElement(frame: Rect?) async -> ScreenElement {
        let app = await applicationReference(forPID: ownProcessID)
        let id = state.withValue { value -> ElementID in
            value.nextHitIndex += 1
            return ElementID(rawValue: "hit-\(value.nextHitIndex)")
        }
        return ScreenElement(
            id: id,
            role: AccessibilityRoleMapper.role(rawRole: "AXWindow"),
            rawRole: "AXWindow",
            frame: frame,
            isEnabled: false,
            app: app
        )
    }

    private func requireExternal(_ handle: AXUIElement, operation: String, element: ElementID) throws {
        guard OwnProcessAccessibility.permitsRequest(to: handle, operation: operation) else {
            throw VersaillesError.unsupported("Accessibility \(operation) on Versailles' own UI is not allowed")
        }
    }

    /// The window's name and then its tree, in that order: a big page uses up the whole time budget, and a name
    /// asked after it came back empty. `cut` when the budget ran out before or during the name.
    static func nameThenTree<Tree>(
        budget: AccessibilityTimeBudget, name: () -> String?, tree: () -> Tree
    ) -> (named: (title: String?, cut: Bool), tree: Tree) {
        var named: (title: String?, cut: Bool) = (nil, true)
        if !budget.isExhausted() {
            named = (name(), budget.isExhausted())
        }
        return (named, tree())
    }

    private func selectRootWindow(
        applicationElement: AXUIElement,
        attributes: AXAttributeReader
    ) -> AXUIElement? {
        if let focused = attributes.element(applicationElement, "AXFocusedWindow") {
            return focused
        }
        if let main = attributes.element(applicationElement, "AXMainWindow") {
            return main
        }
        // A video's floating picture-in-picture window comes first in the list: it is not the app's window.
        return attributes.elements(applicationElement, "AXWindows").first {
            attributes.string($0, "AXSubrole") != "AXSystemFloatingWindow"
        }
    }

    /// The buttons of the app's floating video window, when it has one. That window is not the one read: these are
    /// added beside it, marked, so that "pause" can press there without going to the video's tab.
    private func floatingPlayerButtons(
        applicationElement: AXUIElement, attributes: AXAttributeReader
    ) -> [(draft: AccessibilityDraftElement, handle: AXUIElement)] {
        guard let window = attributes.elements(applicationElement, "AXWindows").first(where: {
            attributes.string($0, "AXSubrole") == "AXSystemFloatingWindow"
        }) else { return [] }
        var found: [(draft: AccessibilityDraftElement, handle: AXUIElement)] = []
        var stack = [window]
        var scanned = 0
        while let next = stack.popLast(), scanned < 40, !(attributes.timeBudget?.isExhausted() ?? false) {
            scanned += 1
            if attributes.string(next, "AXRole") == "AXButton" {
                let id = ElementID(rawValue: "floating\(found.count + 1)")
                var draft = attributes.draftRead(element: next, id: id, parent: nil, depth: 1, actionPolicy: .all).draft
                draft.subrole = ScreenElement.floatingPlayerSubrole
                found.append((draft, next))
            } else {
                stack.append(contentsOf: attributes.children(of: next).reversed())
            }
        }
        return found
    }

    /// The element the application itself names as having the keyboard focus.
    private func readFocusedElement(
        applicationElement: AXUIElement,
        attributes: AXAttributeReader
    ) -> FocusedElement? {
        guard let handle = attributes.element(applicationElement, "AXFocusedUIElement"),
              !CFEqual(handle, applicationElement),
              !OwnProcessAccessibility.isOwnProcess(handle, ownPID: ownProcessID) else { return nil }
        let read = attributes.draftRead(element: handle, id: ElementID(rawValue: "focused"), parent: nil, depth: 0)
        return read.incomplete ? nil : FocusedElement(handle: handle, draft: read.draft)
    }

    /// Reads the tree below `root` (`AccessibilityWindowWalk`). When the walk ends without meeting `focused` (limits,
    /// time, another window of the application), it is added at the end under the next id.
    private func traverse(
        root: AXUIElement,
        query: AccessibilityQuery,
        focused: FocusedElement?,
        attributes: AXAttributeReader
    ) -> TraversalResult {
        if query.includeOffscreen, query.record == .nothing {
            return sweep(root: root, query: query, focused: focused, attributes: attributes)
        }
        var walk = AccessibilityWindowWalk(query: query, attributes: attributes, maximumNodes: maximumScanNodes)
        walk.read(from: root)
        var elements = walk.numbered()

        var focusedID: ElementID?
        if let focused {
            if let met = elements.first(where: { CFEqual($0.handle, focused.handle) }) {
                focusedID = met.draft.id
            } else {
                var draft = focused.draft
                draft.id = ElementID(rawValue: "e\(elements.count + 1)")
                elements.append((draft, focused.handle))
                focusedID = draft.id
            }
        }
        var report = walk.report
        report.cut = walk.truncated
        return TraversalResult(
            drafts: elements.map(\.draft),
            handles: Dictionary(uniqueKeysWithValues: elements.map { ($0.draft.id, $0.handle) }),
            truncated: walk.truncated,
            offscreenLeftOut: walk.offscreenLeftOut,
            report: report,
            focusedID: focusedID,
            pageFingerprint: walk.pageFingerprint,
            hasPage: walk.hasPage ? true : walk.truncated ? nil : false
        )
    }

    /// Everything in the window, for hidden texts: on from where the reading with the same `sweep` stopped. What is read
    /// is all that was read since the first.
    private func sweep(
        root: AXUIElement, query: AccessibilityQuery, focused: FocusedElement?, attributes: AXAttributeReader
    ) -> TraversalResult {
        let kept = state.withValue { value -> HiddenTextSweep? in
            value.sweeps.firstIndex { $0.id == query.sweep }.map { value.sweeps.remove(at: $0).sweep }
        }
        var sweep = kept ?? HiddenTextSweep(root: root)
        sweep.read(with: attributes, maximumNodes: maximumScanNodes) { Task.isCancelled }
        if !sweep.isWhole, let id = query.sweep {
            state.withValue { value in
                value.sweeps.append((id, sweep))
                if value.sweeps.count > Self.sweepsKept { value.sweeps.removeFirst() }
            }
        }
        var elements = sweep.numbered(deepest: query.maxDepth)
        var focusedID = focused.flatMap { focused in elements.first { CFEqual($0.handle, focused.handle) }?.draft.id }
        if focusedID == nil, var draft = focused?.draft, let handle = focused?.handle {
            draft.id = ElementID(rawValue: "e\(elements.count + 1)")
            elements.append((draft, handle))
            focusedID = draft.id
        }
        var report = sweep.report
        report.cut = !sweep.isWhole
        return TraversalResult(
            drafts: elements.map(\.draft), handles: [:], truncated: !sweep.isWhole, offscreenLeftOut: false, report: report,
            focusedID: focusedID, pageFingerprint: sweep.pageFingerprint, isSweep: true)
    }

    private func recordMeasurement(_ measurement: SnapshotMeasurement) {
        state.withValue { value in
            value.measurements.append(measurement)
            if value.measurements.count > 200 {
                value.measurements.removeFirst(value.measurements.count - 200)
            }
        }
    }

    private func percentile(_ percentile: Double, in sortedValues: [Double]) -> Double? {
        guard !sortedValues.isEmpty else { return nil }
        let index = max(0, min(sortedValues.count - 1, Int((percentile * Double(sortedValues.count)).rounded(.up)) - 1))
        return sortedValues[index]
    }

    private func handle(for element: ElementID) throws -> AXUIElement {
        guard let handle = state.read({ value in
            value.pinned.first { $0.recorded.id == element }?.handle ?? value.handles[element] ?? value.beside?.handles[element]
        }) else {
            throw VersaillesError.elementNotFound(element)
        }
        return handle
    }

    private func validateAttributeSettable(
        _ handle: AXUIElement,
        _ attribute: String,
        element: ElementID
    ) throws {
        applyMessagingTimeout(to: handle)
        var settable = DarwinBoolean(false)
        let checkError = AXUIElementIsAttributeSettable(handle, attribute as CFString, &settable)
        guard checkError == .success else {
            throw axError(checkError, operation: "check whether \(attribute) is settable", element: element)
        }
        guard settable.boolValue else {
            throw VersaillesError.invalidInput("Attribute \(attribute) is not settable on element \(element.rawValue)")
        }
    }

    private func existingElement(matching hit: AXUIElement) -> ScreenElement? {
        state.read { value in
            for (id, handle) in value.handles where CFEqual(handle, hit) {
                return value.latestSnapshot?.elements.first { $0.id == id }
            }
            return nil
        }
    }

    private func changeCenter() -> AccessibilityChangeCenter {
        state.withValue { value in
            if let center = value.changeCenter { return center }
            let center = AccessibilityChangeCenter(logSink: logSink, excludedProcessID: ownProcessID)
            value.changeCenter = center
            return center
        }
    }

    private func applyMessagingTimeout(to element: AXUIElement) {
        _ = AXUIElementSetMessagingTimeout(element, axMessagingTimeout)
    }

    private func applicationReference(forPID pid: pid_t) async -> AppRef {
        await MainActor.run {
            guard let application = NSRunningApplication(processIdentifier: pid) else {
                return AppRef(bundleID: nil, name: "pid \(pid)", pid: pid)
            }
            return AppRef(runningApplication: application)
        }
    }

    private func axError(
        _ error: AXError,
        operation: String,
        element: ElementID?
    ) -> VersaillesError {
        switch error {
        case .apiDisabled:
            return .permissionDenied(.accessibility)
        case .cannotComplete:
            return .timeout
        case .invalidUIElement:
            if let element { return .elementNotFound(element) }
            return .invalidInput("AX \(operation) failed because the element is invalid")
        case .actionUnsupported, .attributeUnsupported, .notImplemented, .noValue:
            return .invalidInput("AX \(operation) is unsupported")
        default:
            return .invalidInput("AX \(operation) failed with error \(error.rawValue)")
        }
    }
}

extension ScreenElement {
    /// A parentless element built from one live read.
    init(draft: AccessibilityDraftElement, app: AppRef?) {
        self.init(
            id: draft.id,
            role: AccessibilityRoleMapper.role(rawRole: draft.rawRole, subrole: draft.subrole),
            rawRole: draft.rawRole,
            subrole: draft.subrole,
            title: draft.title,
            label: draft.label,
            value: draft.value,
            placeholder: draft.placeholder,
            help: draft.help,
            frame: draft.frame,
            isEnabled: draft.isEnabled,
            isFocused: draft.isFocused,
            isSelected: draft.isSelected,
            actions: draft.actions,
            parent: nil,
            depth: draft.depth,
            app: app
        )
    }
}

/// One budget-aware AX attribute read.
struct AXAttributeCopyResult {
    var value: CFTypeRef?
    var error: AXError?
    var skippedForBudget: Bool
}

/// A draft element plus a flag indicating that the time budget cut part of its reads short.
struct AccessibilityDraftRead {
    var draft: AccessibilityDraftElement
    var incomplete: Bool
    var batchedChildren: [AXUIElement]?
}

/// What an element of a page answered in one request, before its place in the tree is known.
struct AXPageElementValues {
    let rawRole: String
    let parent: AXUIElement?
    /// Only a sweep asks for them.
    var children: [AXUIElement]?
    let makeDraft: (_ depth: Int, _ actions: [String]) -> AccessibilityDraftElement

    init(
        rawRole: String, parent: AXUIElement?,
        makeDraft: @escaping (_ depth: Int, _ actions: [String]) -> AccessibilityDraftElement
    ) {
        self.rawRole = rawRole
        self.parent = parent
        self.makeDraft = makeDraft
    }

    func draft(depth: Int, actions: [String]) -> AccessibilityDraftElement { makeDraft(depth, actions) }
}

/// Requests made in one reading, some of them two at a time.
final class AccessibilityRequestCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var made: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

/// Controls when the extra AX round trip for action names is worthwhile.
enum AccessibilityActionReadPolicy {
    case all
    case interactiveQuery
    /// Only the texts are looked at.
    case none

    init(for query: AccessibilityQuery) {
        self = query.record == .nothing ? .none : query.interactiveOnly ? .interactiveQuery : .all
    }

    func shouldReadActions(rawRole: String?) -> Bool {
        switch self {
        case .none:
            return false
        case .all:
            return true
        case .interactiveQuery:
            if AccessibilityRoleMapper.interactiveRoles.contains(AccessibilityRoleMapper.role(rawRole: rawRole)) {
                return true
            }
            switch rawRole {
            case "AXStaticText", "AXImage", "AXColumn", "AXScrollBar", "AXSplitter", "AXValueIndicator":
                return false
            default:
                return true
            }
        }
    }
}

/// Synchronous, side-effect-only access to AX attributes for one traversal.
struct AXAttributeReader {
    let messagingTimeout: Float
    let timeBudget: AccessibilityTimeBudget?
    let requests: AccessibilityRequests
    let count: AccessibilityRequestCount?

    init(
        messagingTimeout: Float, timeBudget: AccessibilityTimeBudget? = nil,
        requests: AccessibilityRequests = .live, count: AccessibilityRequestCount? = nil
    ) {
        self.messagingTimeout = messagingTimeout
        self.timeBudget = timeBudget
        self.requests = requests
        self.count = count
    }

    @discardableResult
    private func applyBudgetedTimeout(to element: AXUIElement) -> Bool {
        let timeout: Float?
        if let timeBudget {
            timeout = timeBudget.timeoutSeconds(defaultTimeout: messagingTimeout)
        } else {
            timeout = messagingTimeout
        }
        guard let timeout else { return false }
        _ = AXUIElementSetMessagingTimeout(element, timeout)
        return true
    }

    private func budgetExhausted() -> Bool {
        timeBudget?.isExhausted() ?? false
    }

    func copyAttributeResult(_ element: AXUIElement, _ attribute: String) -> AXAttributeCopyResult {
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "read \(attribute)") else {
            return AXAttributeCopyResult(value: nil, error: .cannotComplete, skippedForBudget: false)
        }
        guard applyBudgetedTimeout(to: element) else {
            return AXAttributeCopyResult(value: nil, error: nil, skippedForBudget: true)
        }
        count?.add()
        let (value, error) = requests.attribute(element, attribute)
        guard error == .success else {
            return AXAttributeCopyResult(value: nil, error: error, skippedForBudget: false)
        }
        return AXAttributeCopyResult(value: value, error: nil, skippedForBudget: false)
    }

    func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        copyAttributeResult(element, attribute).value
    }

    func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        let child = value as! AXUIElement
        _ = AXUIElementSetMessagingTimeout(child, messagingTimeout)
        return child
    }

    /// Returns an array when the attribute read succeeds, including a valid empty array,
    /// and `nil` when the attribute is absent or the read fails.
    func optionalElements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement]? {
        let result = copyAttributeResult(element, attribute)
        guard !result.skippedForBudget,
              result.error == nil,
              let values = result.value as? [AXUIElement] else {
            return nil
        }
        for value in values {
            _ = AXUIElementSetMessagingTimeout(value, messagingTimeout)
        }
        return values
    }

    func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        optionalElements(element, attribute) ?? []
    }

    func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copyAttribute(element, attribute) as? String
    }

    func url(_ element: AXUIElement, _ attribute: String) -> URL? {
        let value = copyAttribute(element, attribute)
        return value as? URL ?? (value as? String).flatMap(URL.init(string:))
    }

    func stringValue(_ element: AXUIElement, _ attribute: String) -> String? {
        let value = copyAttribute(element, attribute)
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        if let number = value as? NSNumber { return number.stringValue }
        if let url = value as? URL { return url.absoluteString }
        return nil
    }

    func bool(_ element: AXUIElement, _ attribute: String, default defaultValue: Bool) -> Bool {
        guard let number = copyAttribute(element, attribute) as? NSNumber else { return defaultValue }
        return number.boolValue
    }

    func frame(of element: AXUIElement) -> Rect? {
        guard let positionObject = copyAttribute(element, "AXPosition"),
              CFGetTypeID(positionObject) == AXValueGetTypeID(),
              let sizeObject = copyAttribute(element, "AXSize"),
              CFGetTypeID(sizeObject) == AXValueGetTypeID() else {
            return nil
        }
        let positionValue = positionObject as! AXValue
        let sizeValue = sizeObject as! AXValue
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return AccessibilityGeometry.rect(position: position, size: size)
    }

    /// What is selected in a field, in the units of `NSString`; empty where the cursor is.
    func selectedRange(of element: AXUIElement) -> Range<Int>? {
        guard let value = copyAttribute(element, "AXSelectedTextRange"), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return range.location..<(range.location + range.length)
    }

    /// Whether the application took it, which says nothing of what is selected then.
    func select(_ range: Range<Int>, in element: AXUIElement) -> Bool {
        var wanted = CFRange(location: range.lowerBound, length: range.count)
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "set AXSelectedTextRange"),
              let value = AXValueCreate(.cfRange, &wanted), applyBudgetedTimeout(to: element) else { return false }
        return requests.setAttribute(element, "AXSelectedTextRange", value) == .success
    }

    func actionNames(_ element: AXUIElement) -> [String] {
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "read action names"),
              applyBudgetedTimeout(to: element) else { return [] }
        count?.add()
        return requests.actionNames(element) ?? []
    }

    func children(of element: AXUIElement) -> [AXUIElement] {
        if let children = optionalElements(element, "AXChildren") {
            return children
        }
        if budgetExhausted() { return [] }
        if let visibleChildren = optionalElements(element, "AXVisibleChildren") {
            return visibleChildren
        }
        if budgetExhausted() { return [] }
        return optionalElements(element, "AXWindows") ?? []
    }

    private static let draftAttributes = [
        "AXRole",
        "AXSubrole",
        "AXTitle",
        "AXDescription",
        "AXValue",
        "AXPlaceholderValue",
        "AXHelp",
        "AXPosition",
        "AXSize",
        "AXEnabled",
        "AXFocused",
        "AXSelected",
        "AXChildren",
    ]

    /// Copies the scalar attributes needed for one element in a single AX round trip.
    func copyDraftAttributeValues(_ element: AXUIElement) -> [String: CFTypeRef]? {
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "read element attributes"),
              applyBudgetedTimeout(to: element) else { return nil }
        count?.add()
        return requests.attributes(element, Self.draftAttributes).values.map { usable($0, of: Self.draftAttributes) }
    }

    private func usable(_ objects: [CFTypeRef], of attributes: [String]) -> [String: CFTypeRef] {
        var values: [String: CFTypeRef] = [:]
        for (attribute, object) in zip(attributes, objects) where isUsableBatchValue(object) {
            values[attribute] = object
        }
        return values
    }

    // MARK: Pages

    /// The attributes of an element a page's search returned: its parent instead of its children, which are in the
    /// answer of the search already.
    private static let pageAttributes = draftAttributes.filter { $0 != "AXChildren" } + ["AXParent"]

    enum PageElement {
        case read(AXPageElementValues)
        /// It is no longer in the page.
        case gone
        case unanswered
    }

    /// Each of `handles`, in their order, with its children and without its actions, two requests at a time.
    func sweepElements(_ handles: [AXUIElement]) -> [PageElement] {
        var answers = [PageElement](repeating: .unanswered, count: handles.count)
        inPairs(&answers) { index, answer in
            answer = pageElement(handles[index], asking: Self.draftAttributes)
            // Some applications keep them under another name.
            guard case var .read(values) = answer, values.children == nil, values.rawRole != "AXStaticText" else { return }
            values.children = children(of: handles[index])
            answer = .read(values)
        }
        return answers
    }

    func pageElement(_ element: AXUIElement, asking attributes: [String] = pageAttributes) -> PageElement {
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "read element attributes"),
              applyBudgetedTimeout(to: element) else { return .unanswered }
        count?.add()
        let answer = requests.attributes(element, attributes)
        guard let objects = answer.values else { return answer.error == .invalidUIElement ? .gone : .unanswered }
        let values = usable(objects, of: attributes)
        // An element that dies between the search and this request may still answer, with nothing in it.
        guard let role = string(from: values["AXRole"]) else { return .gone }
        let parent = values["AXParent"].flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
        var read = AXPageElementValues(rawRole: role, parent: parent) { depth, actions in
            draft(from: values, id: ElementID(rawValue: ""), parent: nil, depth: depth, actions: actions)
        }
        read.children = values["AXChildren"] as? [AXUIElement]
        return .read(read)
    }

    struct PageAnswer {
        var element = PageElement.unanswered
        /// Nil when they were not asked for.
        var actions: [String]?
    }

    /// `pageElement` for each of `handles`, in their order, with the names of its actions. Two requests are made at a time:
    /// measured on real pages, that takes half the time, and four take no less.
    ///
    /// The text of what is pressed has no actions of its own worth a request; `isPressed` knows the elements read before.
    func pageElements(
        _ handles: [AXUIElement], actions policy: AccessibilityActionReadPolicy, isPressed: (AXUIElement) -> Bool
    ) -> [PageAnswer] {
        var answers = [PageAnswer](repeating: PageAnswer(), count: handles.count)
        inPairs(&answers) { index, answer in
            answer.element = pageElement(handles[index])
            guard case let .read(values) = answer.element, values.rawRole != "AXStaticText",
                  policy.shouldReadActions(rawRole: values.rawRole) else { return }
            answer.actions = actionNames(handles[index])
        }
        guard policy.shouldReadActions(rawRole: "AXStaticText") else { return answers }
        let pressed = Set(zip(handles, answers).compactMap { handle, answer -> AccessibilityHandle? in
            guard case let .read(values) = answer.element, values.rawRole != "AXStaticText",
                  AccessibilityWindowWalk.isPressed(values.rawRole, answer.actions) else { return nil }
            return AccessibilityHandle(handle)
        })
        inPairs(&answers) { index, answer in
            guard case let .read(values) = answer.element, values.rawRole == "AXStaticText" else { return }
            if let parent = values.parent, pressed.contains(AccessibilityHandle(parent)) || isPressed(parent) { return }
            answer.actions = actionNames(handles[index])
        }
        return answers
    }

    /// Runs `body` on every item, by two threads at a time, this one included.
    private func inPairs<Item>(_ items: inout [Item], _ body: (Int, inout Item) -> Void) {
        let next = MacLockedState(0)
        items.withUnsafeMutableBufferPointer { items in
            withoutActuallyEscaping(body) { body in
                // Each index is handed out once, so no two threads touch the same item, and both are done on return.
                nonisolated(unsafe) let (items, body) = (items, body)
                DispatchQueue.concurrentPerform(iterations: min(2, items.count)) { _ in
                    while true {
                        let index = next.withValue { next in
                            defer { next += 1 }
                            return next
                        }
                        guard index < items.count else { return }
                        body(index, &items[index])
                    }
                }
            }
        }
    }

    func search(_ page: AXUIElement, _ search: WebPageSearch) -> (found: [AXUIElement]?, error: AXError) {
        guard OwnProcessAccessibility.permitsRequest(to: page, operation: "search a page"),
              applyBudgetedTimeout(to: page) else { return (nil, .cannotComplete) }
        count?.add()
        return requests.search(page, search)
    }

    /// A slider also says where its ends are, and often its value in words.
    func addSliderRange(to draft: inout AccessibilityDraftElement, of element: AXUIElement) {
        guard draft.rawRole == "AXSlider" else { return }
        draft.minValue = stringValue(element, "AXMinValue").flatMap(Double.init)
        draft.maxValue = stringValue(element, "AXMaxValue").flatMap(Double.init)
        draft.valueDescription = string(element, "AXValueDescription")
    }

    private func isUsableBatchValue(_ object: CFTypeRef) -> Bool {
        if CFGetTypeID(object) == CFNullGetTypeID() { return false }
        guard CFGetTypeID(object) == AXValueGetTypeID() else { return true }
        let axValue = object as! AXValue
        return AXValueGetType(axValue) != .axError
    }

    private func string(from value: CFTypeRef?) -> String? {
        value as? String
    }

    private func lossyString(from value: CFTypeRef?) -> String? {
        if let string = value as? String { return string }
        if let attributed = value as? NSAttributedString { return attributed.string }
        if let number = value as? NSNumber { return number.stringValue }
        if let url = value as? URL { return url.absoluteString }
        return nil
    }

    private func bool(from value: CFTypeRef?, default defaultValue: Bool) -> Bool {
        guard let number = value as? NSNumber else { return defaultValue }
        return number.boolValue
    }

    private func frame(positionObject: CFTypeRef?, sizeObject: CFTypeRef?) -> Rect? {
        guard let positionObject,
              CFGetTypeID(positionObject) == AXValueGetTypeID(),
              let sizeObject,
              CFGetTypeID(sizeObject) == AXValueGetTypeID() else {
            return nil
        }
        let positionValue = positionObject as! AXValue
        let sizeValue = sizeObject as! AXValue
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return AccessibilityGeometry.rect(position: position, size: size)
    }

    func draft(
        element: AXUIElement,
        id: ElementID,
        parent: ElementID?,
        depth: Int
    ) -> AccessibilityDraftElement {
        draftRead(element: element, id: id, parent: parent, depth: depth).draft
    }

    private func draft(
        from values: [String: CFTypeRef], id: ElementID, parent: ElementID?, depth: Int, actions: [String]
    ) -> AccessibilityDraftElement {
        AccessibilityDraftElement(
            id: id,
            parent: parent,
            depth: depth,
            rawRole: string(from: values["AXRole"]) ?? "AXUnknown",
            subrole: string(from: values["AXSubrole"]),
            title: string(from: values["AXTitle"]),
            label: string(from: values["AXDescription"]),
            value: lossyString(from: values["AXValue"]),
            placeholder: lossyString(from: values["AXPlaceholderValue"]),
            help: string(from: values["AXHelp"]),
            frame: frame(positionObject: values["AXPosition"], sizeObject: values["AXSize"]),
            isEnabled: bool(from: values["AXEnabled"], default: true),
            isFocused: bool(from: values["AXFocused"], default: false),
            isSelected: bool(from: values["AXSelected"], default: false),
            actions: actions
        )
    }

    func draftRead(
        element: AXUIElement,
        id: ElementID,
        parent: ElementID?,
        depth: Int,
        actionPolicy: AccessibilityActionReadPolicy = .all
    ) -> AccessibilityDraftRead {
        var incomplete = false
        var values: [String: CFTypeRef]?
        if budgetExhausted() {
            incomplete = true
        } else {
            values = copyDraftAttributeValues(element)
            if budgetExhausted() {
                incomplete = true
            }
        }

        let rawRoleForPolicy = values.flatMap { string(from: $0["AXRole"]) }
        let shouldReadActions = values == nil || actionPolicy.shouldReadActions(rawRole: rawRoleForPolicy)
        let actions: [String]
        if !shouldReadActions {
            actions = []
        } else if budgetExhausted() {
            actions = []
            incomplete = true
        } else {
            actions = actionNames(element)
            if budgetExhausted() {
                incomplete = true
            }
        }

        if let values {
            let batchedChildren = values["AXChildren"] as? [AXUIElement]
            if let batchedChildren {
                for child in batchedChildren {
                    _ = AXUIElementSetMessagingTimeout(child, messagingTimeout)
                }
            }
            return AccessibilityDraftRead(
                draft: draft(from: values, id: id, parent: parent, depth: depth, actions: actions),
                incomplete: incomplete,
                batchedChildren: batchedChildren
            )
        }

        let fallback = AccessibilityDraftElement(
            id: id,
            parent: parent,
            depth: depth,
            rawRole: string(element, "AXRole") ?? "AXUnknown",
            subrole: string(element, "AXSubrole"),
            title: string(element, "AXTitle"),
            label: string(element, "AXDescription"),
            value: stringValue(element, "AXValue"),
            placeholder: stringValue(element, "AXPlaceholderValue"),
            help: string(element, "AXHelp"),
            frame: frame(of: element),
            isEnabled: bool(element, "AXEnabled", default: true),
            isFocused: bool(element, "AXFocused", default: false),
            isSelected: bool(element, "AXSelected", default: false),
            actions: actions
        )
        if budgetExhausted() {
            incomplete = true
        }
        return AccessibilityDraftRead(draft: fallback, incomplete: incomplete, batchedChildren: nil)
    }
}
