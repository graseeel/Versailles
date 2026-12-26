import Testing
@testable import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

/// The model writes Windows shortcuts; the safety gate and the rest of the app know the Mac's names for them.
@Suite struct WindowsShortcutTests {
    private typealias Fixtures = PlannerTestFixtures

    private func pressed(_ line: String, isWindows: Bool, isLinux: Bool = false, on screen: AccessibilitySnapshot = Fixtures.snapshot()) async throws -> [Action?] {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(isWindows: isWindows, isLinux: isLinux))
        let steps = try await Fixtures.collect(parser.parse(
            Fixtures.throwingGenerationStream([.textDelta(line + "\ndone")]), snapshot: screen
        ))
        return Fixtures.actions(from: steps).map(\.action)
    }

    @Test(arguments: [
        ("press ctrl+v", "press cmd+v"), ("press ctrl+w", "press cmd+w"), ("press ctrl+enter", "press cmd+return"),
        ("press ctrl+shift+delete", "press cmd+shift+delete"), ("press alt+f4", "press cmd+q"), ("press ctrl+f4", "press cmd+w"),
        ("press shift+forward-delete", "press cmd+opt+delete"), ("press ctrl+tab", "press ctrl+tab"), ("press ctrl+up", "press ctrl+up"),
        ("press ctrl+end", "press cmd+end"), ("press ctrl+home", "press cmd+home"), ("press ctrl+shift+end", "press cmd+shift+end"),
        ("press ctrl+alt+s", "press ctrl+opt+s"), ("press f2", "press f2"), ("press cmd+s", "press cmd+s"),
    ])
    func aWindowsShortcutIsReadByItsMacName(_ written: String, _ read: String) async throws {
        #expect(try await pressed(written, isWindows: true) == [Action(line: read)])
    }

    /// Names only there: on another system the line is no action at all.
    @Test(arguments: WindowsCommand.allCases)
    func whatTheWindowsKeyDoesIsReadAsWritten(_ command: WindowsCommand) async throws {
        for name in [command.rawValue, command.rawValue.replacingOccurrences(of: "-", with: "_"), command.rawValue.replacingOccurrences(of: "-", with: " ")] {
            #expect(try await pressed("press \(name)", isWindows: true) == [.press(KeyCombo(command))], "\(name)")
        }
        #expect(try await pressed("press \(command.rawValue)", isWindows: false).isEmpty)
        #expect(Action(line: "press \(command.rawValue)", on: .mac) == nil)
    }

    /// ⌘ and fn are on no keyboard of a PC: a model that writes them still thinks of a Mac, and means what they do there.
    @Test(arguments: [
        ("press cmd+h", ["press hide-app"]), ("press cmd+m", ["press minimize-window"]), ("press ctrl+cmd+q", ["press lock-screen"]), ("press cmd+space", ["press search-windows"]),
        ("press cmd+shift+4", ["press capture-area"]), ("press ctrl+fn+left", ["press window-left"]), ("press cmd+tab", ["press opt+tab"]),
        ("press cmd+left", ["press home"]), ("press cmd+shift+z", ["press cmd+y"]), ("press cmd+f", ["press cmd+f"]),
        // Written with the keys of a PC, each is that key.
        ("press ctrl+h", ["press cmd+h"]), ("press ctrl+m", ["press cmd+m"]), ("press ctrl+left", ["press cmd+left"]), ("press ctrl+d", ["press cmd+d"]),
    ] as [(String, [String])])
    func aChordOfAMacBecomesWhatItMeans(_ written: String, _ read: [String]) async throws {
        #expect(try await pressed(written, isWindows: true) == read.map { Action(line: $0, on: .windows) })
        #expect(try await pressed(written, isWindows: false) == [Action(line: written, on: .mac)])
    }

    /// Return opens the file there, and Ctrl+D throws it away.
    @Test(arguments: [("press cmd+d", ["press cmd+c", "press cmd+v"]), ("press cmd+down", ["press return"]), ("press cmd+up", ["press opt+up"]), ("press cmd+i", ["press opt+return"]),
                      ("press cmd+y", ["press opt+p"]), ("press cmd+delete", ["press cmd+delete"]), ("press cmd+o", ["press cmd+o"])] as [(String, [String])])
    func inTheExplorerTheyAreOnesOfTheFinder(_ written: String, _ read: [String]) async throws {
        var screen = Fixtures.snapshot()
        screen.app = AppRef(bundleID: #"c:\windows\explorer.exe"#, name: "explorer", pid: 9)
        #expect(try await pressed(written, isWindows: true, on: screen) == read.map { Action(line: $0, on: .windows) })
    }

    /// The keyboard of a PC there too. The names of what only Windows has are no step, but these three keys are on it.
    @Test(arguments: WindowsCommand.allCases)
    func onLinuxOnlyTheKeysThatAreThere(_ command: WindowsCommand) async throws {
        let isThere = [.printScreen, .showDesktop, .startMenu].contains(command)
        #expect(try await pressed("press \(command.rawValue)", isWindows: false, isLinux: true) == (isThere ? [.press(KeyCombo(command))] : []))
    }

    /// ⌘M and ⌘H minimize there: Ctrl+M and Ctrl+H, which do something else, are never turned into them.
    @Test(arguments: [("press ctrl+v", "press cmd+v"), ("press alt+f4", "press cmd+q"), ("press ctrl+m", "press ctrl+m"), ("press ctrl+h", "press ctrl+h")])
    func onLinuxAShortcutIsReadByItsMacNameToo(_ written: String, _ read: String) async throws {
        #expect(try await pressed(written, isWindows: false, isLinux: true) == [Action(line: read)])
    }

    /// Win+R runs a command and Win+L locks the person out: no way of writing them is a step.
    @Test(arguments: ["press win+r", "press win+l", "press win", "press ctrl+start-menu", "press shift+print-screen"])
    func nothingElseOfTheWindowsKeyIsAStep(_ written: String) async throws {
        #expect(try await pressed(written, isWindows: true).isEmpty)
    }

    @Test func onTheMacControlStaysControl() async throws {
        #expect(try await pressed("press ctrl+v", isWindows: false) == [Action(line: "press ctrl+v")])
    }

    private func prompt(_ request: String = "Envie a mensagem", isWindows: Bool = false, isLinux: Bool = false) -> String {
        PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: isWindows, isLinux: isLinux))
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

    /// There is no Reminders app there.
    @Test(arguments: [("me lembra de ligar pra Ana amanhã às 9", "Reminders app")])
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
        // Every name that only Windows has is told, and no other: one that does not exist would be no step.
        for command in WindowsCommand.allCases { #expect(prompt(isWindows: true).contains(command.rawValue), "\(command)") }
        #expect(!prompt(isWindows: true).contains("cmd+"))
        #expect(!prompt(isWindows: false).contains("Windows"))
        #expect(prompt(isWindows: false).contains("press cmd+l"))
        let linux = prompt(isLinux: true)
        #expect(linux.contains("runs Linux") && linux.contains("press ctrl+l"))
        #expect(!linux.contains("Windows") && !linux.contains("cmd+"))
        #expect(!prompt(isWindows: true).contains("Linux") && !prompt().contains("Linux"))
    }
}
