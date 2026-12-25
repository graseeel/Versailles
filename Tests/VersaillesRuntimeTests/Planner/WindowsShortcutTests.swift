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
        ("press ctrl+alt+s", "press ctrl+opt+s"), ("press f2", "press f2"), ("press cmd+s", "press cmd+s"),
    ])
    func aWindowsShortcutIsReadByItsMacName(_ written: String, _ read: String) async throws {
        #expect(try await pressed(written, isWindows: true) == [Action(line: read)])
    }

    #if os(Windows)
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

    private func prompt(_ request: String = "Envie a mensagem", isWindows: Bool) -> String {
        PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: isWindows))
            .makeRequest(transcript: Fixtures.transcript(request), snapshot: Fixtures.snapshot())
            .messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    /// The notes that go with some requests name keys too.
    @Test(arguments: [("copia o título", "press cmd+c", "press ctrl+c"), ("escreve oi no começo do texto", "press cmd+up", "press ctrl+home")])
    func theNotesNameTheKeysOfThisComputer(_ request: String, _ onTheMac: String, _ onWindows: String) {
        #expect(prompt(request, isWindows: false).contains(onTheMac))
        #expect(prompt(request, isWindows: true).contains(onWindows))
        #expect(!prompt(request, isWindows: true).contains("cmd+"))
    }

    /// There Return opens a file, and there is no Reminders app.
    @Test(arguments: [("renomeia esse arquivo para contas", "press return, type only the new name"), ("me lembra de ligar pra Ana amanhã às 9", "Reminders app")])
    func whatIsSoOnlyOnAMacIsNotTold(_ request: String, _ told: String) {
        #expect(prompt(request, isWindows: false).contains(told))
        #expect(!prompt(request, isWindows: true).contains(told))
    }

    /// On Windows renaming is told with F2 instead: Return there opens the file.
    @Test func renamingOnWindowsIsToldWithF2() {
        #expect(prompt("renomeia esse arquivo para contas", isWindows: true).contains("press f2, type only the new name"))
        #expect(prompt("renomeia esse arquivo para contas", isWindows: false).contains("press return, type only the new name"))
    }

    @Test func theModelIsToldWhichComputerItIs() {
        #expect(prompt(isWindows: true).contains("runs Windows"))
        #expect(!prompt(isWindows: true).contains("cmd+"))
        #expect(!prompt(isWindows: false).contains("Windows"))
        #expect(prompt(isWindows: false).contains("press cmd+l"))
    }
}
