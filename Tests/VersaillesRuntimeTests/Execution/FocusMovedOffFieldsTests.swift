import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// An app whose focus is now on `named`, which is or is not in the window of the approved element.
private final class MovedFocusReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    let named: ScreenElement
    let sameWindow: Bool

    init(base: FakeAccessibilityReader, named: ScreenElement, sameWindow: Bool) {
        self.base = base
        self.named = named
        self.sameWindow = sameWindow
    }

    func focusedElementNow(in app: AppRef) async throws -> ScreenElement? { named }
    func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? { sameWindow ? named : nil }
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

@Suite("A key still goes when the focus only moved between parts of the window that take no text")
struct FocusMovedOffFieldsTests {
    private static let app = AppRef(bundleID: "com.example.calc", name: "Calc", pid: 7)
    private static let other = AppRef(bundleID: "com.example.other", name: "Other", pid: 8)

    private static func element(_ id: String, _ rawRole: String, y: Double, subrole: String? = nil) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: rawRole == "AXTextField" ? .textField : .group, rawRole: rawRole,
            subrole: subrole, frame: Rect(x: 100, y: y, width: 300, height: 40), isFocused: true, app: app
        )
    }

    private func sends(
        approved: ScreenElement = element("e5", "AXGroup", y: 100),
        now: ScreenElement = element("focused", "AXScrollArea", y: 160),
        sameWindow: Bool = true, front: AppRef = app, key: String = "escape", text: String? = nil
    ) async -> Bool {
        let snapshot = AccessibilitySnapshot(
            app: Self.app, windowTitle: "Calc", elements: [approved], capturedAt: Date(), focusedElement: approved.id
        )
        let input = FakeInputDriver()
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(),
            accessibility: MovedFocusReader(
                base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: front), named: now,
                sameWindow: sameWindow)
        )
        let action: Action = text.map { .typeText(text: $0, into: .focused) } ?? .press(try! KeyCombo(key: key))
        _ = await executor.executeStep(LoopTestFixtures.step(action), approvedTarget: approved)
        return !input.recordedPrimitives().isEmpty
    }

    @Test func groupToScrollAreaInTheSameWindow() async {
        #expect(await sends())
    }

    /// "Cancel" was judged; the focus is on "Send" now.
    @Test func aKeyThatPressesWhatHasTheFocusNeedsTheSameControl() async {
        let cancel = Self.element("e5", "AXButton", y: 100), send = Self.element("focused", "AXButton", y: 160)
        for key in ["return", "space", "delete", "forward-delete"] {
            #expect(await !sends(approved: cancel, now: send, key: key), "\(key)")
        }
        #expect(await !sends(approved: cancel, now: send, text: " "))
        #expect(await sends(approved: cancel, now: send))
        #expect(await sends(approved: cancel, now: send, text: "90*52="))
    }

    @Test func aFieldAPasswordAnotherWindowOrAnotherAppStillRefuse() async {
        #expect(await !sends(now: Self.element("focused", "AXTextField", y: 160)))
        #expect(await !sends(now: Self.element("focused", "AXTextField", y: 160, subrole: "AXSecureTextField")))
        #expect(await !sends(sameWindow: false))
        #expect(await !sends(front: Self.other))
        #expect(await !sends(approved: Self.element("e5", "AXTextField", y: 100)))
    }
}
