import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// An application that names its focused element while that element does not say it has the focus.
private final class NamedFocusReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    /// What the application answers when asked for its focused element.
    let named: ScreenElement?

    init(base: FakeAccessibilityReader, named: ScreenElement?) {
        self.base = base
        self.named = named
    }

    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        guard var named else { return nil }
        // Read on its own: the id names nothing.
        named.id = ElementID(rawValue: "focused")
        return named
    }

    /// The element's own word: not focused (`AXFocused` false or absent).
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        var live = try await base.pin(approved)
        live.isFocused = false
        return live
    }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws {
        try await base.perform(actionName, on: element)
    }
    func setValue(_ value: String, on element: ElementID) async throws {
        try await base.setValue(value, on: element)
    }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

@Suite("The focus the application names counts, and only that element's")
struct FocusNamedByApplicationTests {
    private static let app = AppRef(bundleID: "com.example.calc", name: "Calc", pid: 7)
    private static let other = AppRef(bundleID: "com.example.other", name: "Other", pid: 8)

    private static func element(_ id: String, _ rawRole: String, y: Double, subrole: String? = nil) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: rawRole == "AXTextField" ? .textField : .group, rawRole: rawRole,
            subrole: subrole, frame: Rect(x: 100, y: y, width: 300, height: 40), isFocused: true, app: app
        )
    }

    private static let display = element("e7", "AXGroup", y: 100)

    private func run(
        _ action: Action, named: ScreenElement?, front: AppRef = app, approved: ScreenElement = display
    ) async -> (ActionOutcome, [InputPrimitive]) {
        let snapshot = AccessibilitySnapshot(
            app: Self.app, windowTitle: "Calc", elements: [approved], capturedAt: Date(), focusedElement: approved.id
        )
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(),
            accessibility: NamedFocusReader(
                base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: front), named: named
            ),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }
        )
        let step = ActionStep(id: UUID(), action: action, origin: .planner)
        let result = await executor.executeStep(
            step, approvedTarget: approved, approvedDropTarget: nil, approvedApplication: Self.app
        )
        executor.stopMonitoring()
        return (result.outcome, input.recordedPrimitives())
    }

    private static func typed(_ primitives: [InputPrimitive]) -> String {
        primitives.compactMap { if case let .typeText(text) = $0 { text } else { nil } }.joined()
    }

    @Test("the application says the focus is e7: typed, though e7 does not say so")
    func typesWhereTheApplicationSays() async {
        let (outcome, sent) = await run(.typeText(text: "47*12=", into: .focused), named: Self.display)
        #expect(outcome == .success, "\(outcome)")
        #expect(Self.typed(sent) == "47*12=")
    }

    @Test("a shortcut goes too")
    func pressesWhereTheApplicationSays() async throws {
        let combo = try KeyCombo(key: "return")
        let (outcome, sent) = await run(.press(combo), named: Self.display)
        #expect(outcome == .success, "\(outcome)")
        #expect(sent == [.press(combo)])
    }

    @Test("the focus on another element, a password field, unknown or another app in front: nothing is typed")
    func otherwiseNothingIsTyped() async {
        let secure = Self.element("e9", "AXTextField", y: 100, subrole: "AXSecureTextField")
        let cases: [(String, ScreenElement?, AppRef)] = [
            ("another element", Self.element("e8", "AXGroup", y: 400), Self.app),
            ("another role", Self.element("e8", "AXTextField", y: 100), Self.app),
            ("password field", secure, Self.app),
            ("unknown", nil, Self.app),
            ("another app", Self.display, Self.other),
        ]
        for (name, named, front) in cases {
            let (outcome, sent) = await run(.typeText(text: "47", into: .focused), named: named, front: front)
            #expect(outcome != .success, "\(name)")
            #expect(Self.typed(sent).isEmpty, "\(name): \(sent)")
        }
        let (outcome, sent) = await run(
            .typeText(text: "47", into: .focused), named: secure, approved: secure
        )
        #expect(outcome != .success)
        #expect(Self.typed(sent).isEmpty)
    }
}
