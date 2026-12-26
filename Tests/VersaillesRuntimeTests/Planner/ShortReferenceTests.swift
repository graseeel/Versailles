import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// Answers Gemini 3.5 Flash Lite gave on Windows on 23/12/2026 and the plan parser could not read.
@Suite struct ShortReferenceTests {
    private typealias Fixtures = PlannerTestFixtures

    private let editor = "42,1181170,-2147483611,4,11"
    private var windows: AccessibilitySnapshot {
        Fixtures.snapshot(elements: [
            Fixtures.element("42,1181170,4,3", title: "Fechar"),
            Fixtures.element(editor, role: .textField, title: "Digite uma mensagem", actions: [], focused: true),
        ])
    }

    private func actions(_ text: String, on snapshot: AccessibilitySnapshot, isWindows: Bool = false) async throws -> [Action?] {
        let steps = try await Fixtures.collect(StreamingPlanParser(configuration: StreamingPlanParserConfiguration(isWindows: isWindows, isLinux: false)).parse(
            Fixtures.throwingGenerationStream([.textDelta(text)]), snapshot: snapshot
        ))
        #expect(Fixtures.lineErrors(from: steps).isEmpty)
        return Fixtures.actions(from: steps).map(\.action)
    }

    @Test func theModelReadsShortReferencesForWindowsIDs() {
        let request = PlannerPromptBuilder().makeRequest(transcript: Fixtures.transcript(), snapshot: windows)
        let prompt = request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
        #expect(prompt.contains("@e1 button \"Fechar\""))
        #expect(prompt.contains("@e2 textField \"Digite uma mensagem\""))
        #expect(!prompt.contains("1181170"))
    }

    @Test func aShortReferenceActsOnTheRealElement() async throws {
        let id = ElementID(rawValue: editor)
        let read = try await actions("type \"oi\" @e2\nclick @e2 x2\nset-value @e2 \"a\"\nscroll @e2 0,-9\nelement-action @e2 \"AXFocus\"\ndone", on: windows)
        #expect(read == [
            .typeText(text: "oi", into: .element(id)), .click(target: .element(id), button: .left, count: 2),
            .setValue(id, value: "a"), .scroll(target: .element(id), dx: 0, dy: -9), .performElementAction(id, name: "AXFocus"),
        ])
    }

    @Test func aReferenceThatIsNotListedIsStillUnreadable() async throws {
        let steps = try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta("click @e3\nclick @eN\n")]), snapshot: windows
        ))
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 2)
    }

    @Test func macReferencesStayAsTheyAre() {
        #expect(Fixtures.snapshot().shortReferences.isEmpty)
    }

    @Test(arguments: [
        ("press enter", "press return"), ("press backspace", "press delete"), ("press Esc", "press escape"),
        ("press ctrl+shift+enter", "press ctrl+shift+return"), ("press pagedown", "press page-down"),
    ])
    func keysByTheirPCNames(_ written: String, _ canonical: String) async throws {
        #expect(try await actions(written + "\ndone", on: windows) == [Action(line: canonical)])
        // There Ctrl is the Mac's Command.
        #expect(try await actions(written + "\ndone", on: windows, isWindows: true) == [Action(line: canonical.replacingOccurrences(of: "ctrl+", with: "cmd+"))])
    }

    @Test(arguments: ["press win+enter", "press +enter", "press enter now", "press"])
    func otherKeysStayUnreadable(_ line: String) async throws {
        let steps = try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta(line + "\n")]), snapshot: windows
        ))
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }
}
