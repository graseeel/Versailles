#if os(Windows)
import Foundation
import Testing
@testable import VersaillesProviders

private let powershell = URL(fileURLWithPath: #"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#)
private let environment = ClaudeCodeEnvironment.child(from: ProcessInfo.processInfo.environment)

@Suite("Claude Code processes on Windows", .timeLimit(.minutes(2)))
struct ClaudeCodeWindowsProcessTests {
    @Test("a line written comes back, and the output ends with the process")
    func roundTrip() async throws {
        let handle = try FoundationClaudeCodeLauncher().launch(ClaudeCodeLaunch(
            executable: powershell,
            arguments: ["-NoProfile", "-Command", "[Console]::Out.WriteLine([Console]::In.ReadLine()); 'last'"],
            environment: environment, workingDirectory: FileManager.default.temporaryDirectory
        ))
        try handle.send("request")
        var lines: [String] = []
        for await line in handle.lines { lines.append(line.trimmingCharacters(in: .whitespacesAndNewlines)) }
        handle.terminate()
        #expect(lines == ["request", "last"])
    }

    @Test("a command out of time is ended, and one in time gives its status and output")
    func timeoutAndStatus() async {
        let launcher = FoundationClaudeCodeLauncher()
        let late = await launcher.run(executable: powershell, arguments: ["-NoProfile", "-Command", "Start-Sleep 100"],
                                      environment: environment, timeout: .milliseconds(200))
        #expect(late == nil)
        let answered = await launcher.run(executable: powershell, arguments: ["-NoProfile", "-Command", "'x'; exit 7"],
                                          environment: environment, timeout: .seconds(60))
        #expect(answered?.status == 7)
        #expect(answered.map { String(decoding: $0.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } == "x")
    }

    @Test("claude.exe is found in the profile first, then in a PATH whose name is written Path")
    func discovery() async {
        let parent = ["USERPROFILE": #"C:\Users\ana"#, "Path": #"C:\Windows;"D:\tools\""#, "ANTHROPIC_API_KEY": "x"]
        let home = #"C:\Users\ana\.local\bin\claude.exe"#
        let tools = #"D:\tools\claude.exe"#
        #expect(await ClaudeCodeDiscovery(environment: parent, isExecutable: { $0 == home || $0 == tools }).locate()
            == URL(fileURLWithPath: home))
        #expect(await ClaudeCodeDiscovery(environment: parent, isExecutable: { $0 == tools }).locate()
            == URL(fileURLWithPath: tools))
        #expect(await ClaudeCodeDiscovery(environment: parent, isExecutable: { _ in false }).locate() == nil)
        let child = ClaudeCodeEnvironment.child(from: parent, executable: URL(fileURLWithPath: tools))
        #expect(child["ANTHROPIC_API_KEY"] == nil)
        #expect(child["USERPROFILE"] == parent["USERPROFILE"])
        #expect(child["PATH"]?.hasPrefix(#"D:\tools;"#) == true)
    }
}
#endif
