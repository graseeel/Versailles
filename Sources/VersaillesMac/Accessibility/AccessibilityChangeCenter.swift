import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Observer tokens of one notification center, removed together. `NSWorkspace`'s center and its
/// tokens are only touched through `removeObserver`, which is thread safe.
private struct NotificationTokens: @unchecked Sendable {
    let center: NotificationCenter
    let tokens: [any NSObjectProtocol]

    func removeAll() {
        for token in tokens { center.removeObserver(token) }
    }
}

/// A run loop dedicated to accessibility observer sources.
///
/// AX observers only deliver notifications through a CoreFoundation run loop. A dedicated thread keeps
/// that requirement out of the async consumer and works both in the app and in command-line tests.
final class AccessibilityObserverRunLoop: @unchecked Sendable {
    private let runLoopReference = MacLockedState<CFRunLoop?>(nil)
    private let stopRequested = MacLockedState(false)
    private let ready = DispatchSemaphore(value: 0)
    private let finished = DispatchSemaphore(value: 0)
    private let thread: Thread

    init() {
        let runLoopReference = self.runLoopReference
        let ready = self.ready
        let finished = self.finished
        self.thread = Thread {
            let runLoop = CFRunLoopGetCurrent()
            runLoopReference.withValue { $0 = runLoop }
            let timer = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault,
                CFAbsoluteTimeGetCurrent() + 3_600,
                3_600,
                0,
                0
            ) { _ in }
            if let timer {
                CFRunLoopAddTimer(runLoop, timer, .defaultMode)
            }
            ready.signal()
            CFRunLoopRun()
            finished.signal()
        }
        self.thread.name = "Versailles AX Observer RunLoop"
        self.thread.qualityOfService = .utility
        self.thread.start()
        ready.wait()
    }

    deinit {
        stop()
    }

    func perform(_ block: @escaping @Sendable () -> Void) {
        guard let runLoop = runLoopReference.read({ $0 }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    func stop() {
        stop(after: {})
    }

    func stop(after block: @escaping @Sendable () -> Void) {
        let shouldStop = stopRequested.withValue { value -> Bool in
            guard !value else { return false }
            value = true
            return true
        }
        guard shouldStop else { return }
        perform {
            block()
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    func waitForStop(timeout: DispatchTime) -> Bool {
        finished.wait(timeout: timeout) == .success
    }
}

/// Context passed by pointer to each AX observer callback.
final class AccessibilityObserverContext: @unchecked Sendable {
    weak var center: AccessibilityChangeCenter?
    let app: AppRef

    init(center: AccessibilityChangeCenter, app: AppRef) {
        self.center = center
        self.app = app
    }

    func receive(element: AXUIElement, notification: String) {
        guard let center else { return }
        let kind = AccessibilityChangeCenter.kind(
            forNotification: notification,
            element: element
        )
        center.emit(AccessibilityChange(kind: kind, app: app, element: nil, at: Date()))
    }
}

/// An AX observer for one application process, as the change center drives it. The live one is
/// `AccessibilityObservedApplication`; tests substitute recorders.
protocol AccessibilityApplicationObserving: AnyObject, Sendable {
    var isInstalled: Bool { get }
    /// Installs the observer. Runs on the observer run-loop thread.
    func install()
    /// Invalidates the observer. Runs on the observer run-loop thread.
    func invalidate()
}

/// One installed AX observer for one application process.
final class AccessibilityObservedApplication: AccessibilityApplicationObserving, @unchecked Sendable {
    private static let notifications = [
        "AXApplicationActivated",
        "AXApplicationDeactivated",
        "AXFocusedUIElementChanged",
        "AXFocusedWindowChanged",
        "AXMainWindowChanged",
        "AXValueChanged",
        "AXSelectedTextChanged",
        "AXSelectedRowsChanged",
        "AXSelectedCellsChanged",
        "AXWindowCreated",
        "AXDrawerCreated",
        "AXSheetCreated",
        "AXUIElementDestroyed",
        "AXCreated",
        "AXLayoutChanged",
        "AXRowCountChanged",
        "AXRowExpanded",
        "AXRowCollapsed",
        "AXWindowMoved",
        "AXWindowResized",
        "AXMoved",
        "AXResized",
        "AXTitleChanged",
    ]

    private let pid: pid_t
    private let app: AppRef
    private weak var center: AccessibilityChangeCenter?
    private var observer: AXObserver?
    private var refcon: UnsafeMutableRawPointer?

    init(pid: pid_t, app: AppRef, center: AccessibilityChangeCenter) {
        self.pid = pid
        self.app = app
        self.center = center
    }

    var isInstalled: Bool { observer != nil }

    /// Installs the observer. This method must run on the observer run-loop thread.
    ///
    /// Observing the own process would make AppKit answer AX requests on this run-loop thread, off
    /// the main thread, so the own pid is refused before `AXObserverCreate`.
    func install() {
        guard observer == nil, let center else { return }
        guard pid != OwnProcessAccessibility.processID else {
            OwnProcessAccessibility.reportRefusal("Accessibility observer requested for Versailles' own process")
            return
        }
        var createdObserver: AXObserver?
        guard AXObserverCreate(pid, accessibilityObserverCallback, &createdObserver) == .success,
              let createdObserver else {
            return
        }

        let applicationElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(applicationElement, 0.1)
        let context = AccessibilityObserverContext(center: center, app: app)
        let contextPointer = Unmanaged.passRetained(context).toOpaque()
        var registeredAny = false

        for notification in Self.notifications {
            let error = AXObserverAddNotification(
                createdObserver,
                applicationElement,
                notification as CFString,
                contextPointer
            )
            if error == .success || error == .notificationAlreadyRegistered {
                registeredAny = true
            }
        }

        guard registeredAny else {
            Unmanaged<AccessibilityObserverContext>.fromOpaque(contextPointer).release()
            return
        }

        CFRunLoopAddSource(
            CFRunLoopGetCurrent(),
            AXObserverGetRunLoopSource(createdObserver),
            .defaultMode
        )
        self.observer = createdObserver
        self.refcon = contextPointer
    }

    /// Invalidates the observer. This method must run on the observer run-loop thread.
    func invalidate() {
        if let observer {
            CFRunLoopRemoveSource(
                CFRunLoopGetCurrent(),
                AXObserverGetRunLoopSource(observer),
                .defaultMode
            )
        }
        observer = nil
        if let refcon {
            Unmanaged<AccessibilityObserverContext>.fromOpaque(refcon).release()
            self.refcon = nil
        }
    }
}

/// Fan-out center for best-effort AX change notifications.
final class AccessibilityChangeCenter: @unchecked Sendable {
    private struct Subscriber {
        var app: AppRef?
        var continuation: AsyncStream<AccessibilityChange>.Continuation
    }

    private struct State {
        var subscribers: [UUID: Subscriber] = [:]
        var observers: [pid_t: any AccessibilityApplicationObserving] = [:]
        var installTimes: [pid_t: Int] = [:]
        var allApplicationsSubscriberCount = 0
        var refreshTask: Task<Void, Never>?
        var stopped = false
    }

    private struct RemovalResult {
        var removedAllSubscribers: Bool
        var refreshTaskToCancel: Task<Void, Never>?
    }

    private struct StopResult {
        var observers: [any AccessibilityApplicationObserving]
        var continuations: [AsyncStream<AccessibilityChange>.Continuation]
        var refreshTask: Task<Void, Never>?
        var shouldStop: Bool
    }

    private let state = MacLockedState(State())
    private let runLoop = AccessibilityObserverRunLoop()
    private let logSink: any LogSink
    private let excludedProcessID: pid_t
    private let runningApplications: @Sendable () async -> [AppRef]
    private let applicationLifecycleEvents: @Sendable () -> AsyncStream<ApplicationLifecycleEvent>
    private let makeObserver: @Sendable (AppRef, AccessibilityChangeCenter) -> any AccessibilityApplicationObserving

    /// Why the all-applications observer set is re-examined.
    enum ApplicationLifecycleEvent: Sendable {
        case launched
        case terminated
        /// A rare backstop for an application that started or exited without a notification.
        case safetyRescan
    }

    /// How long to wait after a launch before looking once more: a freshly launched application
    /// can refuse an `AXObserver` until it finishes starting.
    static let launchFollowUpDelay: Duration = .milliseconds(1_500)
    /// Interval of the safety rescan. Rare on purpose; notifications do the real work.
    static let safetyRescanInterval: Duration = .seconds(60)

    /// - Parameters:
    ///   - excludedProcessID: a process that is never observed; Versailles' own pid.
    ///   - runningApplications: the applications an all-applications stream observes.
    ///   - applicationLifecycleEvents: signals that the set of running applications may have changed.
    ///   - makeObserver: builds the observer for one application; the live one installs an `AXObserver`.
    init(
        logSink: any LogSink = StderrLogSink(),
        excludedProcessID: pid_t = OwnProcessAccessibility.processID,
        runningApplications: @escaping @Sendable () async -> [AppRef] = AccessibilityChangeCenter.liveRunningApplications,
        applicationLifecycleEvents: @escaping @Sendable () -> AsyncStream<ApplicationLifecycleEvent> = {
            AccessibilityChangeCenter.liveApplicationLifecycleEvents()
        },
        makeObserver: @escaping @Sendable (AppRef, AccessibilityChangeCenter) -> any AccessibilityApplicationObserving = {
            AccessibilityObservedApplication(pid: $0.pid, app: $0, center: $1)
        }
    ) {
        self.logSink = logSink
        self.excludedProcessID = excludedProcessID
        self.runningApplications = runningApplications
        self.applicationLifecycleEvents = applicationLifecycleEvents
        self.makeObserver = makeObserver
    }

    /// The applications that may receive an AX observer: never the excluded (own) process.
    static func observableApplications(_ applications: [AppRef], excluding excludedProcessID: pid_t) -> [AppRef] {
        applications.filter { $0.pid != excludedProcessID }
    }

    func stop() {
        let result = state.withValue { value in
            guard !value.stopped else {
                return StopResult(observers: [], continuations: [], refreshTask: nil, shouldStop: false)
            }
            value.stopped = true
            let observers = Array(value.observers.values)
            value.observers.removeAll()
            let continuations = value.subscribers.values.map(\.continuation)
            value.subscribers.removeAll()
            let refreshTask = value.refreshTask
            value.refreshTask = nil
            return StopResult(
                observers: observers,
                continuations: continuations,
                refreshTask: refreshTask,
                shouldStop: true
            )
        }
        result.refreshTask?.cancel()
        guard result.shouldStop else { return }
        for continuation in result.continuations {
            continuation.finish()
        }
        let observers = result.observers
        runLoop.stop {
            for observer in observers {
                observer.invalidate()
            }
        }
    }

    /// Whether the observer of this process is installed.
    func isObserving(_ pid: pid_t) -> Bool {
        state.read { $0.observers[pid] != nil }
    }

    func installMilliseconds(_ pid: pid_t) -> Int? {
        state.read { $0.installTimes[pid] }
    }

    func makeStream(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        guard !state.read({ $0.stopped }) else {
            return AsyncStream { continuation in
                continuation.finish()
            }
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            let id = UUID()
            let installTask = Task {
                await self.addSubscriber(id: id, app: app, continuation: continuation)
            }
            continuation.onTermination = { _ in
                installTask.cancel()
                self.removeSubscriber(id)
            }
        }
    }

    func emit(_ change: AccessibilityChange) {
        let subscribers = state.read { Array($0.subscribers.values) }
        for subscriber in subscribers {
            guard subscriber.app == nil || subscriber.app?.pid == change.app?.pid else { continue }
            subscriber.continuation.yield(change)
        }
    }

    /// Registers a subscriber and installs its observers. Internal so tests can await the subscription.
    func addSubscriber(
        id: UUID,
        app: AppRef?,
        continuation: AsyncStream<AccessibilityChange>.Continuation
    ) async {
        let accepted = state.withValue { value -> Bool in
            guard !value.stopped else { return false }
            value.subscribers[id] = Subscriber(app: app, continuation: continuation)
            if app == nil {
                value.allApplicationsSubscriberCount += 1
            }
            return true
        }
        guard accepted else {
            continuation.finish()
            return
        }
        let applications: [AppRef]
        if let app {
            applications = [app]
        } else {
            applications = await runningApplications()
        }
        guard !Task.isCancelled else {
            removeSubscriber(id)
            return
        }
        installObservers(for: Self.observableApplications(applications, excluding: excludedProcessID))
        if app == nil {
            startApplicationRefreshIfNeeded()
        }
    }

    private func removeSubscriber(_ id: UUID) {
        let result = state.withValue { value -> RemovalResult in
            guard let removed = value.subscribers.removeValue(forKey: id) else {
                return RemovalResult(removedAllSubscribers: false, refreshTaskToCancel: nil)
            }
            if removed.app == nil {
                value.allApplicationsSubscriberCount = max(0, value.allApplicationsSubscriberCount - 1)
            }
            var taskToCancel: Task<Void, Never>?
            if value.allApplicationsSubscriberCount == 0 {
                taskToCancel = value.refreshTask
                value.refreshTask = nil
            }
            return RemovalResult(
                removedAllSubscribers: value.subscribers.isEmpty,
                refreshTaskToCancel: taskToCancel
            )
        }
        result.refreshTaskToCancel?.cancel()
        guard result.removedAllSubscribers else { return }
        let observers = state.withValue { value -> [any AccessibilityApplicationObserving] in
            let all = Array(value.observers.values)
            value.observers.removeAll()
            return all
        }
        runLoop.perform {
            for observer in observers {
                observer.invalidate()
            }
        }
    }

    private func startApplicationRefreshIfNeeded() {
        let needsRefresh = state.read { value in
            value.allApplicationsSubscriberCount > 0 && value.refreshTask == nil
        }
        guard needsRefresh else { return }

        // Subscribe before the first refresh so a launch in between is not missed.
        let events = applicationLifecycleEvents()
        let task = Task { [weak self] in
            await self?.refreshObservedApplications()
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                await self.refreshObservedApplications()
                guard event == .launched else { continue }
                // One follow-up for a launch whose accessibility was not ready the first time.
                do {
                    try await Task.sleep(for: Self.launchFollowUpDelay)
                } catch {
                    return
                }
                await self.refreshObservedApplications()
            }
        }

        var cancelTask = false
        state.withValue { value in
            if value.allApplicationsSubscriberCount > 0 && value.refreshTask == nil {
                value.refreshTask = task
            } else {
                cancelTask = true
            }
        }
        if cancelTask {
            task.cancel()
        }
    }

    private func refreshObservedApplications() async {
        let applications = Self.observableApplications(
            await runningApplications(),
            excluding: excludedProcessID
        )
        guard !Task.isCancelled else { return }
        removeObserversForProcesses(notIn: Set(applications.map(\.pid)))
        installObservers(for: applications)
    }

    private func removeObserversForProcesses(notIn activePIDs: Set<pid_t>) {
        let staleObservers = state.withValue { value -> [any AccessibilityApplicationObserving] in
            let stalePIDs = value.observers.keys.filter { !activePIDs.contains($0) }
            return stalePIDs.compactMap { value.observers.removeValue(forKey: $0) }
        }
        guard !staleObservers.isEmpty else { return }
        runLoop.perform {
            for observer in staleObservers {
                observer.invalidate()
            }
        }
    }

    private func installObservers(for applications: [AppRef]) {
        runLoop.perform {
            for app in applications {
                let pid = app.pid
                let alreadyInstalled = self.state.read { $0.observers[pid] != nil }
                guard !alreadyInstalled else { continue }
                let observer = self.makeObserver(app, self)
                let started = DispatchTime.now().uptimeNanoseconds
                observer.install()
                let spent = Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                self.state.withValue { $0.installTimes[pid] = spent }
                if observer.isInstalled {
                    let keepInstalled = self.state.withValue { value -> Bool in
                        guard !value.stopped else { return false }
                        value.observers[pid] = observer
                        return true
                    }
                    if !keepInstalled {
                        observer.invalidate()
                    }
                } else {
                    self.logSink.log(
                        .warning,
                        category: "Accessibility",
                        "Unable to install an accessibility observer for \(app.name) (pid \(pid)); the application may have exited"
                    )
                }
            }
        }
    }

    /// Waits until every block already queued on the observer run loop has run. Tests only.
    func testingDrainObserverRunLoop() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            runLoop.perform { continuation.resume() }
        }
    }

    /// Launch and terminate notifications from `NSWorkspace`, plus a slow safety rescan. Nothing
    /// runs between events, so an idle app takes no wakeups for this.
    @Sendable static func liveApplicationLifecycleEvents() -> AsyncStream<ApplicationLifecycleEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let launch = center.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil
            ) { _ in continuation.yield(.launched) }
            let terminate = center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil
            ) { _ in continuation.yield(.terminated) }
            let safety = Task {
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: safetyRescanInterval)
                    } catch {
                        return
                    }
                    continuation.yield(.safetyRescan)
                }
            }
            let tokens = NotificationTokens(center: center, tokens: [launch, terminate])
            continuation.onTermination = { _ in
                tokens.removeAll()
                safety.cancel()
            }
        }
    }

    @Sendable static func liveRunningApplications() async -> [AppRef] {
        await MainActor.run {
            NSWorkspace.shared.runningApplications.compactMap { application in
                guard application.activationPolicy == .regular || application.activationPolicy == .accessory else {
                    return nil
                }
                return AppRef(runningApplication: application)
            }
        }
    }

    static func kind(forNotification notification: String, element: AXUIElement) -> AccessibilityChange.Kind {
        switch notification {
        case "AXApplicationActivated":
            return .applicationActivated
        case "AXApplicationDeactivated":
            return .applicationDeactivated
        case "AXFocusedUIElementChanged", "AXFocusedWindowChanged", "AXMainWindowChanged":
            return .focusChanged
        case "AXValueChanged", "AXSelectedTextChanged", "AXSelectedRowsChanged", "AXSelectedCellsChanged":
            return .valueChanged
        case "AXWindowCreated", "AXDrawerCreated", "AXSheetCreated":
            return .windowCreated
        case "AXUIElementDestroyed":
            return role(of: element) == "AXWindow" ? .windowClosed : .treeChanged
        default:
            return .treeChanged
        }
    }

    static func role(of element: AXUIElement) -> String? {
        guard OwnProcessAccessibility.permitsRequest(to: element, operation: "read AXRole of a destroyed element") else {
            return nil
        }
        _ = AXUIElementSetMessagingTimeout(element, 0.05)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXRole" as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }
}

/// C entry point required by the AXObserver API.
private func accessibilityObserverCallback(
    observer: AXObserver,
    element: AXUIElement,
    notification: CFString,
    refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let context = Unmanaged<AccessibilityObserverContext>.fromOpaque(refcon).takeUnretainedValue()
    context.receive(element: element, notification: notification as String)
}
