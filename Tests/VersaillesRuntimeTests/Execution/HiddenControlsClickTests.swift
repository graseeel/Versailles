import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// A player whose controls hide until the pointer is over it: the progress bar is in the tree, but the hit test
/// reaches the video above it (`covered`) until the mouse has moved there.
private final class HiddenControlsReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    let input: FakeInputDriver
    /// Never revealed: the hover does not help (another window really covers it).
    let staysHidden: Bool
    private let lock = NSLock()
    private var hitTests = 0

    init(base: FakeAccessibilityReader, input: FakeInputDriver, staysHidden: Bool = false) {
        self.base = base
        self.input = input
        self.staysHidden = staysHidden
    }

    var hitTestCount: Int { lock.withLock { hitTests } }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        lock.withLock { hitTests += 1 }
        let hovered = input.recordedPrimitives().contains { if case .moveMouse = $0 { true } else { false } }
        guard hovered, !staysHidden else { throw ApprovedElementError.covered(approved.id) }
        return try await base.pin(approved)
    }
}

@Suite("Clicking a control that shows only under the pointer (voice test 15h25)")
struct HiddenControlsClickTests {
    private let app = AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 612)

    private var slider: ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e21"), role: .slider, rawRole: "AXSlider", label: "Barra de progresso",
                      frame: Rect(x: 20, y: 600, width: 900, height: 6), isEnabled: true, actions: [], app: app)
    }

    /// The video the controls are drawn over: what the hit test reaches while they are hidden.
    private var video: ScreenElement {
        var video = ScreenElement(id: ElementID(rawValue: "e20"), role: .group, rawRole: "AXGroup",
                                  frame: Rect(x: 0, y: 80, width: 960, height: 540), isEnabled: true,
                                  actions: ["AXPress"], app: app)
        video.depth = 9
        return video
    }

    /// A dialog button opened in front of the player: really covered.
    private var dialogButton: ScreenElement {
        var button = ScreenElement(id: ElementID(rawValue: "e900"), role: .button, rawRole: "AXButton", title: "Apagar tudo",
                                   frame: Rect(x: 0, y: 0, width: 1000, height: 700), isEnabled: true,
                                   actions: ["AXPress"], app: app)
        button.depth = 12
        return button
    }

    private func setUp(staysHidden: Bool = false, coveredBy cover: ScreenElement? = nil)
        -> (ActionExecutor, FakeInputDriver, HiddenControlsReader, RecordingClock) {
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "YouTube",
                                             elements: [slider, cover ?? video],
                                             capturedAt: Date(timeIntervalSince1970: 1_000))
        let input = FakeInputDriver()
        let reader = HiddenControlsReader(base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: app),
                                          input: input, staysHidden: staysHidden)
        let clock = RecordingClock()
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }
        )
        return (executor, input, reader, clock)
    }

    private var seek: ActionStep {
        let point = Point(x: 470, y: 603)
        return ActionStep(id: UUID(), action: .click(target: .point(point), button: .left, count: 1), origin: .fastPath)
    }

    @Test("the pointer goes over the control first, then the click lands: one click, no drag, no retry of the step")
    func hoverRevealsTheControl() async {
        let (executor, input, reader, clock) = setUp()
        let result = await executor.executeStep(seek, approvedTarget: slider, approvedDropTarget: nil,
                                                approvedApplication: app)
        #expect(result.outcome == .success, "\(result.outcome)")
        let point = Point(x: 470, y: 603)
        #expect(input.recordedPrimitives() == [.moveMouse(to: point), .click(button: .left, at: point, count: 1)])
        #expect(reader.hitTestCount == 2)
        #expect(clock.sleeps.contains(ActionExecutor.hoverRevealDelay))
    }

    @Test("still covered after the hover: nothing is clicked and the step fails as covered")
    func stillCoveredClicksNothing() async {
        let (executor, input, reader, _) = setUp(staysHidden: true)
        let result = await executor.executeStep(seek, approvedTarget: slider, approvedDropTarget: nil,
                                                approvedApplication: app)
        guard case let .failed(reason) = result.outcome else { Issue.record("\(result.outcome)"); return }
        #expect(reason.contains("covered"))
        #expect(!input.recordedPrimitives().contains { if case .click = $0 { true } else { false } })
        #expect(!input.recordedPrimitives().contains { if case .mouseDown = $0 { true } else { false } })
        #expect(reader.hitTestCount == 2)
    }

    @Test("a button or a dialog in front is really covering: the pointer does not even move")
    func aRealCoverGetsNoHover() async {
        let (executor, input, reader, _) = setUp(coveredBy: dialogButton)
        let result = await executor.executeStep(seek, approvedTarget: slider, approvedDropTarget: nil,
                                                approvedApplication: app)
        guard case .failed = result.outcome else { Issue.record("\(result.outcome)"); return }
        #expect(input.recordedPrimitives().isEmpty)
        #expect(reader.hitTestCount == 1)
        #expect(!ActionExecutor.mayHideControls(dialogButton, over: slider))
        #expect(ActionExecutor.mayHideControls(video, over: slider))
        var otherApp = video
        otherApp.app = AppRef(bundleID: "dev.test.other", name: "Other", pid: 999)
        #expect(!ActionExecutor.mayHideControls(otherApp, over: slider))
    }

    @Test("only a click hovers first; a drag never moves the pointer before its own checks")
    func onlyClicksHover() {
        #expect(ActionExecutor.revealsByHovering(.click(button: .left, at: Point(x: 1, y: 1), count: 1)))
        #expect(!ActionExecutor.revealsByHovering(.mouseDown(button: .left, at: Point(x: 1, y: 1))))
        #expect(!ActionExecutor.revealsByHovering(.scroll(at: Point(x: 1, y: 1), dx: 0, dy: 10)))
    }
}
