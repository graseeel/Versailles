import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

// MARK: - Cost model

/// What each part of the world costs. `controlled` parts are Versailles'; the rest depends on the app in front.
struct Profile: Sendable {
    var name: String
    /// Accessibility read of the window (Versailles; `ax-bench` measured 4–14 ms for small windows, 58–69 ms
    /// for ~80 elements, and the reader caps one read at 150 ms).
    var axRead: Duration
    /// Ceiling of the observer's settle wait (`ScreenObserver.Configuration.settleTimeout`, 450 ms) and the
    /// quiet window it adds once the screen stops changing (30 ms).
    var settleCeiling: Duration = .milliseconds(450)
    var settleQuiet: Duration = .milliseconds(30)
    /// Time the app takes to carry out each action (app-dependent).
    var execOpenApp: Duration
    var execOpenURL: Duration
    var execClick: Duration
    var execType: Duration
    var execKey: Duration
    /// Scales every `ready` time of a page (how slow the target app and the network are).
    var readyScale: Double

    static let ideal = Profile(
        name: "ideal", axRead: .zero, settleCeiling: .zero, settleQuiet: .zero,
        execOpenApp: .zero, execOpenURL: .zero, execClick: .zero, execType: .zero, execKey: .zero, readyScale: 0
    )
    /// A window of about 100 elements, an app already running, a page that takes about a second to load.
    static let realistic = Profile(
        name: "realistic", axRead: .milliseconds(60),
        execOpenApp: .milliseconds(120), execOpenURL: .milliseconds(60), execClick: .milliseconds(80),
        execType: .milliseconds(60), execKey: .milliseconds(10), readyScale: 1
    )
    /// A heavy page: the reader runs to its 150 ms ceiling, and pages take 1.5× longer.
    static let heavy = Profile(
        name: "heavy", axRead: .milliseconds(150),
        execOpenApp: .milliseconds(250), execOpenURL: .milliseconds(100), execClick: .milliseconds(120),
        execType: .milliseconds(100), execKey: .milliseconds(10), readyScale: 1.5
    )
    static func named(_ name: String) -> Profile? {
        switch name {
        case "ideal": return .ideal
        case "realistic": return .realistic
        case "heavy": return .heavy
        default: return nil
        }
    }
}

// MARK: - The simulated world

struct Page: Sendable {
    var name: String
    var snapshot: AccessibilitySnapshot
    /// What Accessibility shows until the page is ready (nil: the page is ready at once).
    var loading: AccessibilitySnapshot?
    /// Time after the action until the page is ready (before `Profile.readyScale`).
    var ready: Duration
}

typealias Transition = @Sendable (Action, Page) -> Page?

actor SimWorld {
    private(set) var page: Page
    private let transition: Transition
    private let profile: Profile
    private let clock = ContinuousClock()
    private var changedAt: ContinuousClock.Instant
    private var readyAt: ContinuousClock.Instant
    private(set) var generation: UInt64 = 0
    /// Action kinds and counts only; never the content of what was typed or clicked.
    private(set) var applied: [String] = []
    private(set) var typedCharacters = 0

    init(start: Page, transition: @escaping Transition, profile: Profile) {
        page = start
        self.transition = transition
        self.profile = profile
        let now = ContinuousClock().now
        changedAt = now
        readyAt = now
    }

    var pageName: String { page.name }

    /// The element exists in the page the person would be clicking on.
    func contains(_ id: ElementID) -> Bool {
        page.snapshot.elements.contains { $0.id == id }
    }

    func apply(_ action: Action) {
        applied.append(Self.kind(of: action))
        if case let .typeText(text, _) = action { typedCharacters += text.count }
        guard let next = transition(action, page) else { return }
        page = next
        changedAt = clock.now
        readyAt = changedAt.advanced(by: Duration.milliseconds(ms(next.ready) * profile.readyScale))
    }

    /// What the observer sees after waiting for the screen to settle, and what that cost.
    func observe(afterAction: Bool) async -> (snapshot: AccessibilitySnapshot, settle: Duration, ax: Duration, ready: Bool) {
        let started = clock.now
        var settle = Duration.zero
        if afterAction {
            // Wait for the screen to be ready, but never longer than the observer's ceiling.
            let untilReady = max(.zero, started.duration(to: readyAt))
            let waited = min(untilReady, profile.settleCeiling)
            if waited > .zero { try? await Task.sleep(for: waited) }
            if untilReady <= profile.settleCeiling { try? await Task.sleep(for: profile.settleQuiet) }
            settle = started.duration(to: clock.now)
        }
        let axStarted = clock.now
        if profile.axRead > .zero { try? await Task.sleep(for: profile.axRead) }
        let ax = axStarted.duration(to: clock.now)
        let isReady = clock.now >= readyAt
        generation += 1
        let source = (isReady || page.loading == nil) ? page.snapshot : page.loading!
        var snapshot = source
        snapshot.capturedAt = Date()
        return (snapshot, settle, ax, isReady)
    }

    static func kind(of action: Action) -> String {
        switch action {
        case .openApplication: return "open-app"
        case .openURL: return "open-url"
        case .click: return "click"
        case .typeText: return "type"
        case .press: return "key"
        case .wait: return "wait"
        default: return "other"
        }
    }
}

actor SimObserver: Observer {
    private let world: SimWorld
    private(set) var reads: [(settle: Duration, ax: Duration, ready: Bool, afterAction: Bool)] = []

    init(world: SimWorld) { self.world = world }

    func currentObservation() async throws -> ObservationUpdate {
        let seen = await world.observe(afterAction: false)
        reads.append((seen.settle, seen.ax, seen.ready, false))
        return ObservationUpdate(
            snapshot: seen.snapshot, generation: await world.generation,
            metadata: ObservationMetadata(focusedApp: seen.snapshot.app)
        )
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        let seen = await world.observe(afterAction: true)
        reads.append((seen.settle, seen.ax, seen.ready, true))
        return ObservationUpdate(
            snapshot: seen.snapshot, elementsInvalidated: true, generation: await world.generation,
            metadata: ObservationMetadata(focusedApp: seen.snapshot.app)
        )
    }

    func resetReads() { reads = [] }
}

actor SimExecutor: StepExecutor {
    private let world: SimWorld
    private let profile: Profile
    private(set) var refusals = 0

    init(world: SimWorld, profile: Profile) {
        self.world = world
        self.profile = profile
    }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        let clock = ContinuousClock()
        let started = clock.now
        let delay: Duration
        switch step.action {
        case .openApplication: delay = profile.execOpenApp
        case .openURL: delay = profile.execOpenURL
        case .click: delay = profile.execClick
        case .typeText: delay = profile.execType
        case .press: delay = profile.execKey
        case let .wait(milliseconds): delay = .milliseconds(milliseconds)
        default: delay = .zero
        }
        if delay > .zero { try? await Task.sleep(for: delay) }
        // Like the real executor: an element that is not in the page any more is refused, nothing is sent.
        if case let .click(target, _, _) = step.action, case let .element(id) = target, await !world.contains(id) {
            refusals += 1
            return ActionExecutionResult(
                step: step, outcome: .failed(reason: "element gone"), duration: started.duration(to: clock.now),
                effectApplied: false, targetChanged: true
            )
        }
        await world.apply(step.action)
        return ActionExecutionResult(
            step: step, outcome: .success, duration: started.duration(to: clock.now), effectApplied: true
        )
    }

    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

actor SimOverlay: Overlay {
    private(set) var confirmations = 0
    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        confirmations += 1
        return true
    }
    func hide() async {}
}

actor SimVoice: VoiceIO {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation
    private(set) var spoken = 0

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: VoiceEvent.self, bufferingPolicy: .bufferingNewest(64))
        events = stream
        self.continuation = continuation
    }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws { spoken += 1 }
    func stopSpeaking() async {}
}
