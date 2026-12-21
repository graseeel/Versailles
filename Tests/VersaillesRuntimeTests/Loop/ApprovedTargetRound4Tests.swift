import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// Findings R1 to R4: control characters, Tab, and AXPress
// answers that do not prove the press did not happen.

private typealias Node = LiveTreeAccessibilityReader.Node

private let tabKey = try! KeyCombo(key: "tab")
private let subject = ElementID(rawValue: "e3")
private let archive = ElementID(rawValue: "e1")

private func node(_ key: String, _ role: ElementRole, rawRole: String, y: Double, actions: [String] = []) -> Node {
    Node(key: key, element: ScreenElement(
        id: ElementID(rawValue: "template"),
        role: role,
        rawRole: rawRole,
        title: key,
        frame: Rect(x: 100, y: y, width: 120, height: 24),
        actions: actions
    ))
}

/// A button, a password field, and the field typed into: one line, or a note body.
private func liveReader(multiline: Bool = false) -> LiveTreeAccessibilityReader {
    LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [
        node("Arquivar", .button, rawRole: "AXButton", y: 140, actions: ["AXPress"]),
        node("Senha", .textField, rawRole: "AXTextField", y: 180),
        multiline
            ? node("Nota", .textArea, rawRole: "AXTextArea", y: 220)
            : node("Assunto", .textField, rawRole: "AXTextField", y: 220),
    ], focusedKey: multiline ? "Nota" : "Assunto")
}

/// Runs `afterPrimitive` with each primitive just sent, like an app reacting to input.
private final class ReactiveInput: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    private let afterPrimitive: @Sendable (InputPrimitive) -> Void

    init(afterPrimitive: @escaping @Sendable (InputPrimitive) -> Void) { self.afterPrimitive = afterPrimitive }

    var userActivity: AsyncStream<UserInputEvent> { base.userActivity }

    func execute(_ primitive: InputPrimitive) async throws {
        try await base.execute(primitive)
        afterPrimitive(primitive)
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
        style: { ActionStyle(typingMode: typing, visibility: .background) }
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

private func typed(_ input: FakeInputDriver) -> String {
    input.recordedPrimitives().compactMap { primitive -> String? in
        if case let .typeText(text) = primitive { text } else { nil }
    }.joined()
}

@Suite("Approved target, round 4: control characters (R1)")
struct ControlCharacterRound4Tests {
    @Test(arguments: [TypingMode.fastTyping, .paste])
    func nothingIsTypedWhenTheTextHasAControlCharacter(_ mode: TypingMode) async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()
        let inserter = FakeTextInserter()

        let result = await makeExecutor(reader, input: input, typing: mode, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi\u{3}", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(inserter.recordedInsertions().isEmpty)
        #expect(result.failureReason?.contains("control character") == true)
        #expect(!result.effectApplied)
    }

    @Test func theStepIsRefusedBeforeAnyoneIsAskedWithAMessageInPortuguese() throws {
        let field = liveReader().capture().named("Assunto")
        let refusal = try #require(StepRefusal.check(
            .typeText(text: "oi\u{3}", into: .element(subject)), target: field, application: LoopTestFixtures.sampleApp
        ))
        #expect(refusal.userMessage == ControlCharacterPolicy.refusal)
        #expect(StepRefusal.check(
            .typeText(text: "oi\u{F728}", into: .element(subject)), target: field, application: LoopTestFixtures.sampleApp
        )?.userMessage == ControlCharacterPolicy.refusal)
        #expect(StepRefusal.check(
            .typeText(text: "oi\ttchau\n", into: .element(subject)), target: field, application: LoopTestFixtures.sampleApp
        ) == nil)
    }
}

@Suite("Approved target, round 4: Tab (R2)")
struct TabRound4Tests {
    @Test func tabIsAGroupOfItsOwnLikeALineBreak() throws {
        guard case let .groups(groups, _) = TypingPlan.make("a\tsegredo\nb") else {
            Issue.record("expected groups")
            return
        }
        #expect(groups.contains("\t"))
        #expect(groups.allSatisfy { $0 == "\t" || !$0.contains("\t") })
        #expect(groups.joined() == "a\tsegredo\nb")
        #expect(TypingPlan.splittingLineBreaks("a\tsegredo") == ["a", "\t", "segredo"])
        #expect(TypingPlan.splittingLineBreaks("\t\tb\n") == ["\t", "\t", "b", "\n"])
    }

    /// The burst ("Só colar" into a field that refuses it) stops at the Tab that moved the focus.
    @Test func burstStopsWhenTheTabMovedTheFocus() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { primitive in
            if primitive == .press(tabKey) { reader.withState { $0.focusedKey = "Senha" } }
        }
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.notApplied("not settable")))

        let result = await makeExecutor(reader, input: input, typing: .paste, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "a\tsegredo", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.base.recordedPrimitives() == [.typeText("a"), .press(tabKey)])
        #expect(result.failureReason != nil)
        #expect(result.effectApplied)
    }

    /// Typed group by group, the Tab is checked like a Return: the next group waits for the focus check.
    @Test func groupsStopWhenTheTabMovedTheFocus() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { primitive in
            if primitive == .press(tabKey) { reader.withState { $0.focusedKey = "Senha" } }
        }

        _ = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "ab\tsegredo", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(!typed(input.base).contains("s"))
        #expect(input.base.recordedPrimitives().last == .press(tabKey))
    }

    /// A long text goes out in one burst; a Tab inside it is still a piece of its own.
    @Test func longTextBurstChecksTheFocusAfterATab() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { primitive in
            if primitive == .press(tabKey) { reader.withState { $0.focusedKey = "Senha" } }
        }
        let text = String(repeating: "x", count: 450) + "\t" + String(repeating: "y", count: 450)

        _ = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: text, into: .element(subject))),
            approvedTarget: approved
        )

        #expect(input.base.recordedPrimitives() == [.typeText(String(repeating: "x", count: 450)), .press(tabKey)])
    }

    /// In a note the Tab is text: the focus stays, so the typing goes on after it.
    @Test(arguments: [TypingMode.fastTyping, .paste])
    func inANoteTheTabStaysTextAndTypingGoesOn(_ mode: TypingMode) async {
        let reader = liveReader(multiline: true)
        let approved = reader.capture().named("Nota")
        let input = FakeInputDriver()
        let inserter = FakeTextInserter(behavior: .failing(TextInsertionError.notApplied("not settable")))

        let result = await makeExecutor(reader, input: input, typing: mode, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "a\tb", into: .element(subject))),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives() == [.typeText("a"), .press(tabKey), .typeText("b")])
    }
}

@Suite("Approved target, round 4: AXPress answers (R3, R4)")
struct PressAnswerRound4Tests {
    /// R3: a press asked for directly that timed out may have worked: reported as applied, never repeated.
    @Test func elementActionThatTimedOutCountsAsMaybeApplied() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = .timeout }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.performElementAction(archive, name: "AXPress")),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason == "Press did not answer in time and may have worked: e1")
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// R4: the press was sent and the app answered with an error that is not a refusal.
    @Test func clickWhosePressWasSentAndAnsweredWithAnErrorIsNotFollowedByARealClick() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState {
            $0.performFailure = AccessibilityActionError.unconfirmed(archive, action: "AXPress")
        }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason?.contains("may have worked") == true)
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// R4: the same for an element action asked for directly; the person never hears "nothing was done".
    @Test func elementActionAnsweredWithAnErrorAfterSendingIsNotReportedAsNothingDone() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState {
            $0.performFailure = AccessibilityActionError.unconfirmed(archive, action: "AXPress")
        }

        let result = await makeExecutor(reader, input: FakeInputDriver()).executeStep(
            LoopTestFixtures.step(.performElementAction(archive, name: "AXPress")),
            approvedTarget: approved
        )

        #expect(result.failureReason?.contains("may have worked") == true)
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// R4: a refusal ("action unsupported") is still followed by the real click.
    @Test func aRefusedPressStillFallsBackToTheRealClick() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = .unsupported("AX perform action AXPress is unsupported") }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(archive), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives().count == 1)
    }
}
