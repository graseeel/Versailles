import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// Items B, N7 and C:
// text with no known application, a direct insertion that lands on another element, and an accessibility
// failure that never reached the app being reported as "may have worked".

private typealias Node = LiveTreeAccessibilityReader.Node

private let subject = ElementID(rawValue: "e3")
private let archive = ElementID(rawValue: "e1")
private let pasteKey = try! KeyCombo(key: "v", modifiers: [.command])

private func node(_ key: String, _ role: ElementRole, y: Double, actions: [String] = []) -> Node {
    Node(key: key, element: ScreenElement(
        id: ElementID(rawValue: "template"),
        role: role,
        rawRole: role == .button ? "AXButton" : "AXTextField",
        title: key,
        frame: Rect(x: 100, y: y, width: 120, height: 24),
        actions: actions
    ))
}

private func liveReader() -> LiveTreeAccessibilityReader {
    LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [
        node("Arquivar", .button, y: 140, actions: ["AXPress"]),
        node("Senha", .textField, y: 180),
        node("Assunto", .textField, y: 220),
    ], focusedKey: "Assunto")
}

/// A reader whose elements never say which application owns them.
private final class AppLessReader: AccessibilityReader, @unchecked Sendable {
    let base: LiveTreeAccessibilityReader
    init(_ base: LiveTreeAccessibilityReader) { self.base = base }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? {
        try await base.element(at: point).map(stripped)
    }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        var withApp = approved
        withApp.app = base.app
        return stripped(try await base.pin(withApp))
    }

    private func stripped(_ element: ScreenElement) -> ScreenElement {
        var copy = element
        copy.app = nil
        return copy
    }
}

private func makeExecutor(
    _ reader: any AccessibilityReader,
    input: any InputDriver,
    typing: TypingMode = .fastTyping,
    inserter: (any TextInserter)? = nil
) -> ActionExecutor {
    ActionExecutor(
        input: input,
        applications: FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp]),
        accessibility: reader,
        textInserter: inserter,
        clock: RecordingClock(),
        style: { ActionStyle(typingMode: typing, visibility: .foreground) }
    )
}

private extension AccessibilitySnapshot {
    func named(_ name: String) -> ScreenElement? { elements.first { $0.title == name } }
}

private extension ActionExecutionResult {
    var failureReason: String? {
        guard case let .failed(reason) = outcome else { return nil }
        return reason
    }
}

@Suite("Typing safety, B: text with no application known")
struct TextWithoutApplicationTests {
    private func approvedWithoutApplication(_ base: LiveTreeAccessibilityReader) -> ScreenElement {
        var field = base.capture().named("Assunto")!
        field.app = nil
        return field
    }

    /// Without an application nothing can be said to be in front, so keystrokes could reach anything.
    @Test(arguments: [ActionTarget.element(ElementID(rawValue: "e3")), .focused])
    func keystrokesAreNotSentWhenTheApprovedFieldHasNoApplication(_ target: ActionTarget) async {
        let base = liveReader()
        let approved = approvedWithoutApplication(base)
        let input = FakeInputDriver()

        let result = await makeExecutor(AppLessReader(base), input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi", into: target)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
        #expect(!result.effectApplied)
    }

    /// The direct insertion would go to "the application in front" when none is known: refused too.
    @Test func theDirectInsertionIsNotUsedWhenTheApprovedFieldHasNoApplication() async {
        let base = liveReader()
        let approved = approvedWithoutApplication(base)
        let input = FakeInputDriver()
        let inserter = FakeTextInserter()

        let result = await makeExecutor(AppLessReader(base), input: input, typing: .paste, inserter: inserter)
            .executeStep(
                LoopTestFixtures.step(.typeText(text: "oi", into: .element(subject))),
                approvedTarget: approved
            )

        #expect(inserter.recordedInsertions().isEmpty)
        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
        #expect(!result.effectApplied)
    }

    @Test func aPasteIsNotSentWhenTheApprovedFieldHasNoApplication() async {
        let base = liveReader()
        let approved = approvedWithoutApplication(base)
        let input = FakeInputDriver()

        let result = await makeExecutor(AppLessReader(base), input: input).executeStep(
            LoopTestFixtures.step(.press(pasteKey)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
    }

    /// The person is told why, in Portuguese, before anyone is asked to confirm.
    @Test func theStepIsRefusedBeforeAnyoneIsAskedWithAShortMessage() throws {
        let field = approvedWithoutApplication(liveReader())
        for action in [
            Action.typeText(text: "oi", into: .element(subject)),
            .typeText(text: "oi", into: .focused),
            .press(pasteKey),
        ] {
            let refusal = try #require(StepRefusal.check(action, target: field, application: LoopTestFixtures.sampleApp))
            #expect(refusal.reason == "No application known for the approved field")
            #expect(refusal.userMessage.contains("app"))
            #expect(refusal.userMessage.hasPrefix(appText("Não sei", "I don't know")))
        }
    }

    @Test func theNormalCaseIsNotRefused() {
        let field = liveReader().capture().named("Assunto")!
        #expect(StepRefusal.check(
            .typeText(text: "oi", into: .element(subject)), target: field, application: LoopTestFixtures.sampleApp
        ) == nil)
    }

    @Test func typingWithTheApplicationInFrontStillWorks() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
    }
}

@Suite("Typing safety, N7: direct insertion compares the focus")
struct DirectInsertionFocusTests {
    /// The inserter is told which element was approved, so it can compare it with what it finds focused.
    @Test func theInserterReceivesTheApprovedField() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()
        let inserter = FakeTextInserter()

        let result = await makeExecutor(reader, input: input, typing: .paste, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(inserter.recordedInsertions() == ["oi"])
        #expect(inserter.recordedFields().map(\.title) == ["Assunto"])
    }

    /// Focus on another element: nothing is inserted and, unlike "not applied", keystrokes are no way out.
    @Test func whenTheFocusMovedNothingIsInsertedAndNothingIsTypedInstead() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.focusChanged))

        let result = await makeExecutor(reader, input: input, typing: .paste, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "segredo", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason != nil)
        #expect(!result.effectApplied)
        #expect(result.targetChanged)
    }
}

@Suite("Typing safety, C: failures that never reached the app")
struct NotSentFailureTests {
    /// The request was never sent: this is a plain failure, not "may have worked".
    @Test func aPressThatWasNeverSentIsAFailureNotAnUnconfirmedPress() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performFailure = AccessibilityActionError.notSent(archive, action: "AXPress") }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(result.failureReason?.contains("may have worked") == false)
        #expect(result.failureReason != nil)
        #expect(!result.effectApplied)
        // Nothing was sent, but the app is not answering either: no real click instead.
        #expect(input.recordedPrimitives().isEmpty)
    }

    @Test func anotherActionThatWasNeverSentIsAFailureToo() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performFailure = AccessibilityActionError.notSent(archive, action: "AXShowMenu") }

        let result = await makeExecutor(reader, input: FakeInputDriver()).executeStep(
            LoopTestFixtures.step(.performElementAction(archive, name: "AXShowMenu")),
            approvedTarget: approved
        )

        #expect(result.failureReason?.contains("may have worked") == false)
        #expect(!result.effectApplied)
    }

    /// The doubt that is real stays on the safe side.
    @Test func aPressThatTimedOutAfterBeingSentStillMayHaveWorked() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = .timeout }

        let result = await makeExecutor(reader, input: FakeInputDriver()).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(result.failureReason?.contains("may have worked") == true)
        #expect(result.effectApplied)
    }
}
