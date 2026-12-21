import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

// Orchestrator, round 2 (20/12/2026): at 50 ms a character, a list of about 80 characters took about
// 4 s to type. Text now goes out in blocks of at most 20 UTF-16 code units, one keyboard event each, with no wait;
// the focus and the application in front are still checked before every block, and every line break is a Return
// of its own. No letter, accent, line break or emoji may be lost or split.

private let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 42)
private let body = ElementID(rawValue: "e1")

/// About 80 characters, with accents, ç, an emoji and line breaks: the kind of list a person dictates.
private let list = "Teste Versailles\nArroz\nFeijão\nCafé\nMaçã\nPão de queijo\nAçúcar e açaí\nLeite 🥛\nOvos"

private func makeSnapshot() -> AccessibilitySnapshot {
    AccessibilitySnapshot(
        app: editor,
        windowTitle: "Document",
        elements: [
            ScreenElement(
                id: body, role: .textArea, rawRole: "AXTextArea", value: "",
                frame: Rect(x: 50, y: 60, width: 400, height: 300), isEnabled: true, isFocused: true,
                actions: [], app: editor
            ),
        ],
        capturedAt: Date(timeIntervalSince1970: 1_000),
        focusedElement: body
    )
}

/// Counts the focus checks; from read number `movesAfter + 1` on, the field no longer has the focus.
private final class CountingReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    private let lock = NSLock()
    private let movesAfter: Int?
    private var pins = 0

    init(base: FakeAccessibilityReader, movesAfter: Int?) {
        self.base = base
        self.movesAfter = movesAfter
    }

    var pinCount: Int { lock.withLock { pins } }

    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        let number = lock.withLock { () -> Int in
            pins += 1
            return pins
        }
        var live = try await base.pin(approved)
        if let movesAfter, number > movesAfter { live.isFocused = false }
        return live
    }
}

private struct Harness {
    let input = FakeInputDriver()
    let reader: CountingReader
    let clock = RecordingClock()
    let executor: ActionExecutor
    let snapshot = makeSnapshot()

    init(focusMovesAfter: Int? = nil) {
        reader = CountingReader(base: FakeAccessibilityReader(snapshots: [snapshot], frontmost: editor),
                                movesAfter: focusMovesAfter)
        executor = ActionExecutor(
            input: input,
            applications: FakeApplicationController(runningApplications: [editor]),
            accessibility: reader,
            clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .foreground) }
        )
    }

    func type(_ text: String) async -> ActionExecutionResult {
        let step = ActionStep(id: UUID(), action: .typeText(text: text, into: .focused), origin: .planner)
        return await executor.executeStep(step, approvedTarget: snapshot.elements.first)
    }

    /// What reached the keyboard, in order: Unicode text events as they are, Return as "\n".
    func keyboard() -> [String] {
        input.recordedPrimitives().compactMap { primitive -> String? in
            switch primitive {
            case let .typeText(text): text
            case let .press(combo) where combo.key == "return": "\n"
            default: nil
            }
        }
    }
}

@Suite("Typing in blocks (round 2)")
struct BlockTypingTests {
    private func groups(_ text: String) throws -> [String] {
        guard case let .groups(groups, interval) = TypingPlan.make(text) else {
            Issue.record("expected blocks")
            return []
        }
        #expect(interval == .zero, "no wait between blocks")
        return groups
    }

    @Test func aListOfAboutEightyCharactersIsOneBlockPerLineWithNoWait() throws {
        #expect((75...90).contains(list.count))
        let groups = try groups(list)
        let lines = list.split(separator: "\n", omittingEmptySubsequences: false)

        #expect(groups.joined() == list.precomposedStringWithCanonicalMapping)
        #expect(groups.filter { $0 == "\n" }.count == lines.count - 1, "each line break is a Return of its own")
        #expect(groups.filter { $0 != "\n" } == lines.map(String.init), "each line fits one keyboard event")
        #expect(groups.allSatisfy { $0.utf16.count <= 20 })
        #expect(TypingPlan.make(list).totalWait == .zero)
    }

    @Test func aBlockNeverCutsASurrogatePairAccentOrCedilla() throws {
        let prefix = "Açúcar, maçã e café"  // 19 UTF-16 code units: the next character crosses the 20-unit limit
        #expect(prefix.utf16.count == 19)
        // An emoji is a surrogate pair (2 units); with a skin tone it is two pairs; "q̃" has no composed form.
        for crossing in ["👍", "👍🏽", "q\u{0303}", "🇧🇷"] {
            let text = prefix + crossing + " ok, ação"
            let groups = try groups(text)
            #expect(groups.first == prefix, "the character that would cross the limit starts the next block: \(crossing)")
            #expect(groups.dropFirst().first?.hasPrefix(crossing) == true)
            #expect(groups.joined() == text.precomposedStringWithCanonicalMapping)
            #expect(groups.allSatisfy { $0.utf16.count <= 20 })
        }
        // A block that ends exactly on the limit keeps the whole pair.
        let exact = "Açúcar, maçã e caf" + "👍" + "é"  // 18 + 2 = 20 units, then the next block
        #expect(try groups(exact) == ["Açúcar, maçã e caf👍", "é"])
    }

    @Test func theExecutorSendsTheListWholeChecksBeforeEveryBlockAndNeverWaits() async throws {
        let harness = Harness()
        let groups = try groups(list)

        let result = await harness.type(list)

        #expect(result.outcome == .success)
        #expect(harness.keyboard() == groups, "one keyboard event per block, Return for each line break")
        #expect(harness.keyboard().joined() == list.precomposedStringWithCanonicalMapping)
        #expect(harness.clock.sleeps.isEmpty, "no wait: \(harness.clock.sleeps)")
        #expect(harness.reader.pinCount >= groups.count, "the focus is checked before every block")
    }

    @Test func aFocusThatMovesMidListStopsBeforeTheNextBlock() async throws {
        // The first reads find the field focused; from the 6th on, the focus is elsewhere.
        let harness = Harness(focusMovesAfter: 5)
        let groups = try groups(list)

        let result = await harness.type(list)

        guard case .failed = result.outcome else {
            Issue.record("expected the step to stop, got \(result.outcome)")
            return
        }
        let sent = harness.keyboard()
        #expect(!sent.isEmpty && sent.count < groups.count)
        #expect(sent == Array(groups.prefix(sent.count)), "whole blocks only, in order, and nothing after the move")
    }
}
