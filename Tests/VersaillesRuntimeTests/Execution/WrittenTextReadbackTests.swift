import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// N3 (21/12/2026), from retest 7c, 2.4: on a page whose "Apelido" field loses the focus in
// 20 ms and clears what it gets, `[set-value, done]` and `[click, type, done]` were both taken as done and the pill
// said "Pronto" over an empty field. The executor now reads the field once more through the same reader, after a
// short pause, and the step fails when the text is not there. Secure and masked fields are never read.

private let page = AppRef(bundleID: "com.example.browser", name: "Ardia", pid: 77)
private let nickname = ElementID(rawValue: "e1")

private func field(
    rawRole: String = "AXTextField", role: ElementRole = .textField, subrole: String? = nil, value: String? = ""
) -> ScreenElement {
    ScreenElement(
        id: nickname, role: role, rawRole: rawRole, subrole: subrole, title: "Apelido", label: "Apelido", value: value,
        frame: Rect(x: 40, y: 80, width: 240, height: 24), isEnabled: true, isFocused: true,
        actions: ["AXConfirm"], app: page
    )
}

/// The scripted reader, plus `readWrittenField` answered from a list, one answer per reading.
private final class ReadBackReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    private let lock = NSLock()
    private var answers: [WrittenFieldReading]
    private var asked: [ElementID] = []

    init(snapshot: AccessibilitySnapshot, answers: [WrittenFieldReading]) {
        base = FakeAccessibilityReader(snapshots: [snapshot], frontmost: page)
        self.answers = answers
    }

    var readings: [ElementID] { lock.withLock { asked } }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement { try await base.pin(approved) }

    var readsWrittenFields: Bool { true }

    func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        lock.withLock {
            asked.append(element.id)
            return answers.isEmpty ? .notRead : answers.removeFirst()
        }
    }
}

private struct ReadBackHarness {
    let input = FakeInputDriver()
    let reader: ReadBackReader
    let clock = RecordingClock()
    let executor: ActionExecutor
    let target: ScreenElement

    init(target: ScreenElement = field(), answers: [WrittenFieldReading], on system: HostSystem = .current) {
        self.target = target
        reader = ReadBackReader(
            snapshot: AccessibilitySnapshot(
                app: page, windowTitle: "Marina: página que foge", elements: [target], capturedAt: Date(),
                focusedElement: target.id
            ),
            answers: answers
        )
        executor = ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [page]),
            accessibility: reader,
            clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) },
            system: system
        )
    }

    func run(_ action: Action, rationale: String? = nil) async -> ActionExecutionResult {
        let step = ActionStep(id: UUID(), action: action, rationale: rationale, origin: .planner)
        return await executor.executeStep(step, approvedTarget: target)
    }

    func setValue(_ value: String) async -> ActionExecutionResult {
        await run(.setValue(nickname, value: value))
    }

    func type(_ text: String) async -> ActionExecutionResult {
        await run(.typeText(text: text, into: .focused))
    }
}

private func failureReason(_ result: ActionExecutionResult) -> String? {
    if case let .failed(reason) = result.outcome { return reason }
    return nil
}

@Suite("Reading the text back after writing (N3)")
struct WrittenTextReadbackTests {
    @Test("Case 1 of 2.4: set-value into a field that cleared itself fails, with a simple reason")
    func setValueIntoAFieldThatClearedItselfFails() async {
        let harness = ReadBackHarness(answers: [.read(value: "", isFocused: false)])
        let result = await harness.setValue("Marina")
        let reason = failureReason(result)
        #expect(reason.map(ActionExecutor.isTextNotKept) == true)
        #expect(reason?.hasSuffix(nickname.rawValue) == true)
        #expect(result.effectApplied)
        #expect(harness.reader.readings.count == 1)
        // One short pause, within 150 ms.
        #expect(harness.clock.totalSlept <= .milliseconds(150))
        print("WRITING-TRACE \(#function) reason=\(reason ?? "-") slept=\(harness.clock.totalSlept)")
    }

    @Test("Case 4 of 2.4: type into a field that lost the focus and cleared itself fails at once")
    func typeIntoAFieldThatLostTheFocusFails() async {
        let harness = ReadBackHarness(answers: [.read(value: "", isFocused: false), .read(value: "Marina", isFocused: true)])
        let result = await harness.type("Marina")
        #expect(failureReason(result).map(ActionExecutor.isTextNotKept) == true)
        // The focus left: final at the first reading.
        #expect(harness.reader.readings.count == 1)
        #expect(harness.clock.totalSlept <= .milliseconds(150))
        print("WRITING-TRACE \(#function) readings=\(harness.reader.readings.count)")
    }

    @Test("type: keys still on their way get one more short reading while the field keeps the focus")
    func lateKeysGetASecondReading() async {
        let late = ReadBackHarness(answers: [.read(value: "", isFocused: true), .read(value: "Marina", isFocused: true)])
        #expect(await late.type("Marina").outcome == .success)
        #expect(late.reader.readings.count == 2)
        #expect(late.clock.totalSlept <= .milliseconds(150))

        let gone = ReadBackHarness(answers: [.read(value: "", isFocused: true), .read(value: "", isFocused: true)])
        #expect(failureReason(await gone.type("Marina")).map(ActionExecutor.isTextNotKept) == true)
        #expect(gone.clock.totalSlept <= .milliseconds(150))
    }

    @Test("The text kept, formatted or corrected by the app, is success", arguments: [
        ("Marina", WrittenFieldReading.read(value: "Marina", isFocused: true)),
        ("11999998888", .read(value: "(11) 99999-8888", isFocused: false)),
        ("teh cat", .read(value: "the cat", isFocused: true)),
        ("São Paulo", .read(value: "SAO PAULO", isFocused: true)),
    ])
    func keptTextIsSuccess(_ text: String, _ reading: WrittenFieldReading) async {
        let harness = ReadBackHarness(answers: [reading])
        #expect(await harness.setValue(text).outcome == .success, "\(text)")
    }

    @Test("A field that gives no value: type fails only when the focus left")
    func noValueFallsBackOnTheFocus() async {
        let focused = ReadBackHarness(answers: [.read(value: nil, isFocused: true)])
        #expect(await focused.type("Marina").outcome == .success)
        let left = ReadBackHarness(answers: [.read(value: nil, isFocused: false)])
        #expect(failureReason(await left.type("Marina")).map(ActionExecutor.isTextNotKept) == true)
        // set-value has no focus to lose.
        let set = ReadBackHarness(answers: [.read(value: nil, isFocused: false)])
        #expect(await set.setValue("Marina").outcome == .success)
    }

    @Test("A field of no size is where an editor takes the keys, not where its text is: empty says nothing")
    func aFieldOfNoSizeTellsNothing() async {
        var hidden = field()
        hidden.frame = Rect(x: 40, y: 80, width: 0, height: 19)
        let empty = WrittenFieldReading.read(value: "", isFocused: true)
        #expect(await ReadBackHarness(target: hidden, answers: [empty, empty]).type("Marina").outcome == .success)
        // The focus left, or nothing was typed: still what it was.
        let left = ReadBackHarness(target: hidden, answers: [.read(value: "", isFocused: false)])
        #expect(failureReason(await left.type("Marina")).map(ActionExecutor.isTextNotKept) == true)
        let set = ReadBackHarness(target: hidden, answers: [empty])
        #expect(failureReason(await set.setValue("Marina")).map(ActionExecutor.isTextNotKept) == true)
    }

    @Test("On Linux a sum typed with its = is not looked for: the result takes its place, and may be the one already there")
    func aSumLeavesItsResult() async {
        let again = ReadBackHarness(target: field(value: "144"), answers: [.read(value: "144", isFocused: true)], on: .linux)
        #expect(await again.type("12*12=").outcome == .success)
        #expect(again.reader.readings.isEmpty)
        let words = ReadBackHarness(answers: [.read(value: "", isFocused: false)], on: .linux)
        #expect(failureReason(await words.type("total=")).map(ActionExecutor.isTextNotKept) == true, "words are looked for")
    }

    @Test("Secure and masked fields are never read; neither is text with a Return, nor a direct-write piece")
    func fieldsThatAreNeverRead() async {
        let secure = ReadBackHarness(
            target: field(rawRole: "AXSecureTextField", subrole: "AXSecureTextField"),
            answers: [.read(value: "", isFocused: false)]
        )
        _ = await secure.setValue("segredo")
        #expect(secure.reader.readings.isEmpty)

        let masked = ReadBackHarness(target: field(value: "••••"), answers: [.read(value: "", isFocused: false)])
        _ = await masked.setValue("1234")
        #expect(masked.reader.readings.isEmpty)

        let returnKey = ReadBackHarness(answers: [.read(value: "", isFocused: false)])
        #expect(await returnKey.type("Marina\n").outcome == .success)
        #expect(returnKey.reader.readings.isEmpty)

        let piece = ReadBackHarness(answers: [.read(value: "", isFocused: false)])
        let pieceResult = await piece.run(.typeText(text: "Marina", into: .focused), rationale: ActionStep.directWriteRationale)
        #expect(pieceResult.outcome == .success)
        #expect(piece.reader.readings.isEmpty)

        let button = ReadBackHarness(
            target: field(rawRole: "AXWebArea", role: .other), answers: [.read(value: "", isFocused: false)]
        )
        _ = await button.type("Marina")
        #expect(button.reader.readings.isEmpty)
    }

    @Test("A reader that cannot read again (the default) leaves the step as it was")
    func defaultReaderChangesNothing() async throws {
        let harness = ReadBackHarness(answers: [.notRead])
        #expect(await harness.setValue("Marina").outcome == .success)
        #expect(await harness.type("Marina").outcome == .success)
        #expect(try await FakeAccessibilityReader().readWrittenField(field()) == .notRead)
        #expect(FakeAccessibilityReader().readsWrittenFields == false)
        // A reader that cannot read again makes nothing wait.
        let plain = ActionExecutor(
            input: FakeInputDriver(), applications: FakeApplicationController(runningApplications: [page]),
            accessibility: harness.reader.base, clock: harness.clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }
        )
        let before = harness.clock.sleeps.count
        let step = ActionStep(id: UUID(), action: .setValue(nickname, value: "Ana"), origin: .planner)
        #expect(await plain.executeStep(step, approvedTarget: harness.target).outcome == .success)
        #expect(harness.clock.sleeps.count == before)
    }

    @Test("WrittenTextCheck: lost only when empty or unchanged")
    func lostRule() {
        #expect(WrittenTextCheck.isLost(written: "Marina", before: "", now: ""))
        #expect(WrittenTextCheck.isLost(written: "Marina", before: "Ana", now: "Ana"))
        #expect(!WrittenTextCheck.isLost(written: "Marina", before: "", now: "Marna"))
        #expect(!WrittenTextCheck.isLost(written: "Marina", before: "Ana", now: "AnaMarina"))
        #expect(!WrittenTextCheck.isLost(written: "!!!", before: "", now: ""))
    }
}
