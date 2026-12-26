import Foundation
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// An application on a stage: what is in front, its window and its focus change when the test says, and every question
/// takes on the test's clock about what it took on a real Mac.
final class StagedReader: AccessibilityReader, @unchecked Sendable {
    struct Scene: Sendable {
        var front: AppRef?
        var title: String?
        var identity: UInt64?
        /// Nil: the application has no window yet.
        var window: Rect?
        var focus: ScreenElement?
        var page: ElementSigns?
        var target: ElementSigns?
        var value = "0"
        var isPage = true
        /// What the page adds to the time of a whole reading.
        var pageCost = Duration.zero
        /// What else the window shows.
        var others: [ScreenElement] = []
        /// Whether the window has something in it yet.
        var isFilled = true
        /// The reading ran out of time before the end of the window.
        var isCutShort = false
        var pageFingerprint: UInt64?
        /// The whole window cannot be read, as while it gives its place to another.
        var isUnreadable = false
        var announces = true
    }

    static let questionCost = Duration.milliseconds(2)
    static let treeCost = Duration.milliseconds(55)

    private let clock: any ObservationClock
    private let lock = NSLock()
    private var scene: Scene
    private var listeners: [UUID: (app: AppRef?, AsyncStream<AccessibilityChange>.Continuation)] = [:]
    private var questions = 0
    private var trees = 0

    init(_ scene: Scene, clock: any ObservationClock) { (self.scene, self.clock) = (scene, clock) }

    var now: Scene { lock.withLock { scene } }
    /// How many applications are listened to, and how many questions were asked so far.
    var listenerCount: Int { lock.withLock { listeners.count } }
    var questionCount: Int { lock.withLock { questions } }
    /// How many times the whole window was read.
    var treeCount: Int { lock.withLock { trees } }
    func change(_ body: @Sendable (inout Scene) -> Void) { lock.withLock { body(&scene) } }
    func announce(_ kind: AccessibilityChange.Kind, from other: AppRef? = nil) {
        let (all, app) = lock.withLock { (Array(listeners.values), other ?? scene.front) }
        for (wanted, continuation) in all where wanted == nil || wanted?.pid == app?.pid {
            continuation.yield(AccessibilityChange(kind: kind, app: app, at: Date()))
        }
    }

    private func ask(_ cost: Duration = questionCost) async throws -> Scene {
        lock.withLock { questions += 1 }
        let asked = now
        try await clock.sleep(for: cost)
        return asked
    }

    func frontmostApplication() async throws -> AppRef? { now.front }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        let stops = query.stopsAtPage && now.isPage
        let scene = try await ask(query.maxDepth == 0 || stops ? Self.questionCost : Self.treeCost + now.pageCost)
        guard let front = scene.front else { throw VersaillesError.unsupported("nobody in front") }
        if query.maxDepth > 0 {
            if scene.isUnreadable { throw VersaillesError.unsupported("no window to read") }
            if !stops { lock.withLock { trees += 1 } }
        }
        var elements: [ScreenElement] = []
        if let window = scene.window {
            elements.append(ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", title: scene.title,
                                          frame: window, app: front))
            if query.maxDepth > 0, scene.isFilled {
                elements.append(ScreenElement(id: ElementID(rawValue: "page"), role: .group, rawRole: scene.isPage ? "AXWebArea" : "AXGroup",
                                              frame: window, app: front))
            }
            if query.maxDepth > 0, scene.isFilled, !stops {
                elements.append(ScreenElement(id: ElementID(rawValue: "link"), role: .link, rawRole: "AXLink", title: "Vídeo",
                                              frame: Rect(x: 40, y: 80, width: 200, height: 30), actions: ["AXPress"], app: front))
                elements.append(ScreenElement(id: ElementID(rawValue: "text"), role: .staticText, rawRole: "AXStaticText",
                                              value: scene.value, frame: Rect(x: 40, y: 200, width: 200, height: 30), app: front))
            }
        }
        if let focus = scene.focus { elements.append(focus) }
        if query.maxDepth > 0 { elements += scene.others }
        var snapshot = AccessibilitySnapshot(app: front, windowTitle: scene.window == nil ? nil : scene.title, elements: elements,
                                             capturedAt: Date(), focusedElement: scene.focus?.id)
        snapshot.windowIdentity = scene.identity
        (snapshot.truncated, snapshot.pageFingerprint) = (scene.isCutShort || stops, scene.pageFingerprint)
        return snapshot
    }
    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        let scene = try await ask()
        return scene.front?.pid == app.pid ? scene.focus : nil
    }
    func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? {
        { [self] in
            guard let scene = try? await ask() else { return [nil, nil] }
            return [scene.page, scene.target]
        }
    }
    func observesChanges(of app: AppRef) -> Bool? { now.announces }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        AsyncStream { continuation in
            let id = UUID()
            lock.withLock { listeners[id] = (app, continuation) }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.listeners[id] = nil } }
        }
    }
    func element(at point: Point) async throws -> ScreenElement? { nil }
    func perform(_ actionName: String, on element: ElementID) async throws {}
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws {}
}
