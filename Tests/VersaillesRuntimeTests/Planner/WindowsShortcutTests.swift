import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// The model writes Windows shortcuts; the safety gate and the rest of the app know the Mac's names for them.
@Suite struct WindowsShortcutTests {
    private typealias Fixtures = PlannerTestFixtures

    private func pressed(_ line: String, isWindows: Bool) async throws -> [Action?] {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(isWindows: isWindows))
        let steps = try await Fixtures.collect(parser.parse(
            Fixtures.throwingGenerationStream([.textDelta(line + "\ndone")]), snapshot: Fixtures.snapshot()
        ))
        return Fixtures.actions(from: steps).map(\.action)
    }

    @Test(arguments: [
        ("press ctrl+v", "press cmd+v"), ("press ctrl+w", "press cmd+w"), ("press ctrl+enter", "press cmd+return"),
        ("press ctrl+shift+delete", "press cmd+shift+delete"), ("press alt+f4", "press cmd+q"), ("press ctrl+f4", "press cmd+w"),
        ("press shift+forward-delete", "press cmd+opt+delete"), ("press ctrl+tab", "press ctrl+tab"), ("press ctrl+up", "press ctrl+up"),
        ("press ctrl+end", "press cmd+down"), ("press ctrl+home", "press cmd+up"), ("press ctrl+shift+end", "press cmd+shift+end"),
        ("press ctrl+alt+s", "press ctrl+opt+s"), ("press f2", "press f2"), ("press ctrl+h", "press ctrl+h"), ("press ctrl+m", "press ctrl+m"), ("press cmd+s", "press cmd+s"),
    ])
    func aWindowsShortcutIsReadByItsMacName(_ written: String, _ read: String) async throws {
        #expect(try await pressed(written, isWindows: true) == [Action(line: read)])
    }

    #if os(Windows) || os(Linux)
    /// Keys only here (`KeyName`): on another system the line is no action at all.
    @Test(arguments: ["press print-screen", "press show-desktop", "press start-menu"])
    func whatTheWindowsKeyDoesIsReadAsWritten(_ line: String) async throws {
        #expect(try await pressed(line, isWindows: true) == [try #require(Action(line: line))])
    }
    #endif

    /// Win+R runs a command and Win+L locks the person out: no way of writing them is a step.
    @Test(arguments: ["press win+r", "press win+l", "press win", "press ctrl+start-menu", "press shift+print-screen"])
    func nothingElseOfTheWindowsKeyIsAStep(_ written: String) async throws {
        #expect(try await pressed(written, isWindows: true).isEmpty)
    }

    @Test func onTheMacControlStaysControl() async throws {
        #expect(try await pressed("press ctrl+v", isWindows: false) == [Action(line: "press ctrl+v")])
    }

    @Test func theModelIsToldWhichComputerItIs() {
        func prompt(isWindows: Bool = false, isLinux: Bool = false) -> String {
            PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: isWindows, isLinux: isLinux))
                .makeRequest(transcript: Fixtures.transcript(), snapshot: Fixtures.snapshot())
                .messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
        }
        #expect(prompt(isWindows: true).contains("runs Windows"))
        #expect(!prompt(isWindows: true).contains("cmd+"))
        #expect(!prompt(isWindows: false).contains("Windows"))
        #expect(prompt(isWindows: false).contains("press cmd+l"))
        let linux = prompt(isLinux: true)
        #expect(linux.contains("runs Linux") && linux.contains("press ctrl+l"))
        #expect(!linux.contains("Windows") && !linux.contains("cmd+"))
        #expect(!prompt(isWindows: true).contains("Linux") && !prompt().contains("Linux"))
    }
}
