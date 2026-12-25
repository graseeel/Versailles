import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

@Suite("Claude Code warm process", .timeLimit(.minutes(5)))
struct ClaudeCodeProcessPoolTests {
    private func launch(model: String = "claude-haiku-5-5", system: String = "S") -> ClaudeCodeLaunch {
        ClaudeCodeLaunch(
            executable: URL(fileURLWithPath: "/opt/fake/bin/claude"),
            arguments: ClaudeCodeGenerator.arguments(model: model, systemPrompt: system),
            environment: ["PATH": "/usr/bin"],
            workingDirectory: URL(fileURLWithPath: "/tmp")
        )
    }

    /// Lets the pool's idle task reach its sleep.
    private func settle(_ sleeper: ManualSleeper, pending: Int = 1) async {
        await yield { sleeper.pendingCount >= pending }
    }

    /// Yields until `condition` holds. A deadline, not a count of turns: on a loaded machine a thousand yields
    /// can pass before the pool's task has run once.
    private func yield(until condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !condition(), ContinuousClock.now < deadline { await Task.yield() }
    }

    @Test("prepare opens one process; the request takes it warm; a fresh one waits for the next request")
    func warmReuse() async throws {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        await pool.prepare(launch())
        #expect(launcher.processes.count == 1)
        await pool.prepare(launch())
        #expect(launcher.processes.count == 1, "a second prepare reuses the waiting process")

        let (handle, warm) = try await pool.checkout(launch())
        #expect(warm)
        #expect(handle === launcher.processes[0])
        #expect(await pool.spareProcessIdentifier == nil, "no second process while one is busy")

        await pool.finished(handle, launch: launch())
        #expect(!launcher.processes[0].isRunning, "a process answers one request only")
        #expect(launcher.running.count == 1)
        #expect(await pool.spareProcessIdentifier == launcher.processes[1].processIdentifier)
    }

    @Test("a different launch (model or system prompt) closes the waiting process and starts cold")
    func mismatchStartsCold() async throws {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        await pool.prepare(launch(model: "sonnet"))
        let (_, warm) = try await pool.checkout(launch(model: "claude-haiku-5-5"))
        #expect(!warm)
        #expect(launcher.running.count == 1, "never two processes at once")
    }

    @Test("a waiting process that died is replaced at checkout")
    func deadSpareIsReplaced() async throws {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        await pool.prepare(launch())
        launcher.processes[0].die()
        let (handle, warm) = try await pool.checkout(launch())
        #expect(!warm)
        #expect(handle === launcher.processes[1])
    }

    @Test("after 60 s without use the waiting process is closed: at rest there is none")
    func closesAfterIdle() async throws {
        let launcher = FakeClaudeLauncher()
        let sleeper = ManualSleeper()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: sleeper.sleep)
        await pool.prepare(launch())
        await settle(sleeper)
        #expect(sleeper.requested.last == .seconds(60))
        #expect(launcher.running.count == 1)
        sleeper.elapse()
        await yield { launcher.running.isEmpty }
        #expect(launcher.running.isEmpty)
        #expect(await pool.spareProcessIdentifier == nil)
    }

    @Test("use restarts the countdown: an old countdown does not close the new process")
    func useRestartsCountdown() async throws {
        let launcher = FakeClaudeLauncher()
        let sleeper = ManualSleeper()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: sleeper.sleep)
        await pool.prepare(launch())
        await settle(sleeper)
        let (handle, _) = try await pool.checkout(launch())
        // The first countdown ends while the request runs: nothing is closed.
        sleeper.elapse()
        for _ in 0..<200 { await Task.yield() }
        #expect(handle.isRunning)
        await pool.finished(handle, launch: launch())
        await settle(sleeper)
        #expect(launcher.running.count == 1, "the fresh process waits")
        sleeper.elapse()
        await yield { launcher.running.isEmpty }
        #expect(launcher.running.isEmpty, "the countdown after the last use closes it")
    }

    @Test("the shortcut warms up the last request's launch, only for the same model")
    func prepareLast() async throws {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        #expect(await pool.prepareLast { _ in true } == false, "nothing is known before the first request")
        let (handle, _) = try await pool.checkout(launch())
        await pool.finished(handle, launch: launch(), reopen: false)
        #expect(launcher.running.isEmpty)
        #expect(await pool.prepareLast { ClaudeCodeGenerator.model(of: $0) == "sonnet" } == false)
        #expect(await pool.prepareLast { ClaudeCodeGenerator.model(of: $0) == "claude-haiku-5-5" })
        #expect(launcher.running.count == 1)
    }

    @Test("a pool that keeps nothing warm leaves no process after a request")
    func keepsNothingWarm() async throws {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher, keepsWarm: false)
        let (handle, _) = try await pool.checkout(launch())
        await pool.finished(handle, launch: launch())
        #expect(launcher.running.isEmpty)
    }

    @Test("closeAll stops the waiting process")
    func closeAll() async {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: launcher)
        await pool.prepare(launch())
        await pool.closeAll()
        #expect(launcher.running.isEmpty)
    }
}

// POSIX paths, login shell and `/bin/sh` children; `ClaudeCodeWindowsProcessTests` covers Windows.
#if !os(Windows)
@Suite("Claude Code discovery", .timeLimit(.minutes(5)))
struct ClaudeCodeDiscoveryTests {
    static let home = "/Users/tester"
    static let environment = ["HOME": home, "SHELL": "/bin/zsh", "USER": "tester", "ANTHROPIC_API_KEY": "nope"]

    @Test("not installed: no usual location and the login shell finds nothing")
    func notInstalled() async {
        let discovery = ClaudeCodeDiscovery(
            environment: Self.environment,
            runner: FakeCommandRunner(results: ["/bin/zsh": (1, "")]),
            isExecutable: { $0 == "/bin/zsh" }
        )
        #expect(await discovery.state() == .notInstalled)
    }

    @Test("found in a usual location, signed out: notSignedIn")
    func notSignedIn() async {
        let path = "\(Self.home)/.local/bin/claude"
        let runner = FakeCommandRunner(results: [path: (1, #"{"loggedIn":false,"authMethod":"none"}"#)])
        let discovery = ClaudeCodeDiscovery(environment: Self.environment, runner: runner, isExecutable: { $0 == path })
        #expect(await discovery.state() == .notSignedIn(executable: URL(fileURLWithPath: path)))
        let call = runner.calls.all.first
        #expect(call?.arguments == ["auth", "status", "--json"])
        #expect(call?.environment["ANTHROPIC_API_KEY"] == nil, "auth status runs with the clean environment too")
    }

    @Test("signed in: ready; the usual locations are searched in order")
    func ready() async {
        let brew = "/opt/homebrew/bin/claude"
        let runner = FakeCommandRunner(results: [brew: (0, #"{"loggedIn":true,"authMethod":"claude.ai","email":"x"}"#)])
        let discovery = ClaudeCodeDiscovery(
            environment: Self.environment, runner: runner,
            isExecutable: { $0 == brew || $0 == "/usr/local/bin/claude" }
        )
        #expect(await discovery.state() == .ready(executable: URL(fileURLWithPath: brew)))
    }

    @Test("found through the login shell's PATH when not in a usual location")
    func loginShell() async {
        let custom = "/Users/tester/tools/claude"
        let runner = FakeCommandRunner(results: [
            "/bin/zsh": (0, "some motd line\n\(custom)\n"),
            custom: (0, #"{"loggedIn":true}"#),
        ])
        let discovery = ClaudeCodeDiscovery(
            environment: Self.environment, runner: runner,
            isExecutable: { $0 == custom || $0 == "/bin/zsh" }
        )
        #expect(await discovery.state() == .ready(executable: URL(fileURLWithPath: custom)))
        #expect(runner.calls.all.first?.arguments == ["-l", "-c", "command -v claude"])
    }

    @Test("an unreadable or missing status means not signed in")
    func unreadableStatus() async {
        let path = "/usr/local/bin/claude"
        let garbage = ClaudeCodeDiscovery(
            environment: Self.environment, runner: FakeCommandRunner(results: [path: (0, "Logged in")]),
            isExecutable: { $0 == path }
        )
        #expect(await garbage.state() == .notSignedIn(executable: URL(fileURLWithPath: path)))
        #expect(ClaudeCodeDiscovery.parseLoggedIn(Data(#"{"loggedIn":true}"#.utf8)) == true)
        #expect(ClaudeCodeDiscovery.parseLoggedIn(Data("[]".utf8)) == nil)
    }
}

/// The Foundation launcher against a small shell script that plays `claude`: no Claude Code needed (CI has none).
@Suite("Claude Code with a test executable", .timeLimit(.minutes(5)))
struct ClaudeCodeTestExecutableTests {
    /// Reads one request line, then prints a stream-json answer whose text says which variables it saw.
    static let script = #"""
    #!/bin/sh
    read -r line
    leaked=no
    [ -n "$ANTHROPIC_API_KEY$ANTHROPIC_AUTH_TOKEN$ANTHROPIC_BASE_URL$VERSAILLES_TEST_SECRET" ] && leaked=yes
    printf '%s\n' '{"type":"system","subtype":"init"}'
    printf '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"leaked=%s "}}}\n' "$leaked"
    printf '{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"cwd=%s"}}}\n' "$(basename "$PWD")"
    case "$1" in --die) exit 3 ;; esac
    printf '%s\n' '{"type":"result","is_error":false,"usage":{"input_tokens":1,"output_tokens":2}}'
    read -r next
    """#

    /// The script is written by a child, never by this process: a file this process has open for writing leaks for a
    /// moment into any child another test starts just then, and Linux refuses to run a file open for writing
    /// ("text file busy").
    private func makeExecutable(dieEarly: Bool = false) async throws -> (URL, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-code-fake-\(UUID().uuidString)", isDirectory: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        let work = root.appendingPathComponent("work", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let body = dieEarly ? Self.script.replacingOccurrences(of: "case \"$1\" in", with: "case \"--die\" in") : Self.script
        let executable = bin.appendingPathComponent("claude")
        let written = await FoundationClaudeCodeLauncher().run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", #"printf '%s\n' "$2" > "$1" && chmod 755 "$1""#, "sh", executable.path, body],
            environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(60)
        )
        try #require(written?.status == 0)
        return (executable, work)
    }

    private func generator(_ executable: URL, work: URL) -> ClaudeCodeGenerator {
        ClaudeCodeGenerator(
            configuration: .init(timeout: .seconds(20), executable: executable),
            isRiskAccepted: { true },
            pool: ClaudeCodeProcessPool(keepsWarm: false),
            environment: [
                "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
                "ANTHROPIC_API_KEY": "sk-ant-test", "VERSAILLES_TEST_SECRET": "s",
            ],
            workingDirectory: work
        )
    }

    @Test("a real process gets the clean environment and the empty folder, and its text streams")
    func realProcess() async throws {
        let (executable, work) = try await makeExecutable()
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent().deletingLastPathComponent()) }
        var text = ""
        var finished = false
        for try await event in generator(executable, work: work).generate(ClaudeCodeGeneratorTests.request) {
            switch event {
            case let .textDelta(delta): text += delta
            case .finished: finished = true
            }
        }
        #expect(text == "leaked=no cwd=work")
        #expect(finished)
    }

    @Test("a real process that exits before the result fails with processEnded, and the app survives")
    func realProcessDies() async throws {
        let (executable, work) = try await makeExecutable(dieEarly: true)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent().deletingLastPathComponent()) }
        await #expect(throws: ClaudeCodeError.processEnded) {
            for try await _ in generator(executable, work: work).generate(ClaudeCodeGeneratorTests.request) {}
        }
    }

    @Test("writing to a process that already exited throws instead of ending the app with SIGPIPE")
    func writeToExitedProcess() async throws {
        let launcher = FoundationClaudeCodeLauncher()
        let handle = try launcher.launch(ClaudeCodeLaunch(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 0"],
            environment: ["PATH": "/usr/bin:/bin"], workingDirectory: FileManager.default.temporaryDirectory
        ))
        for await _ in handle.lines {}
        // Ends as soon as the process is gone; the minute is only a ceiling for a machine that is busy.
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while handle.isRunning, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(throws: ClaudeCodeError.processEnded) {
            for _ in 0..<20 { try handle.send(String(repeating: "x", count: 70_000)) }
        }
    }

    @Test("the command runner returns status and output, and gives up after its timeout")
    func commandRunner() async {
        let runner = FoundationClaudeCodeLauncher()
        let ok = await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf '{\"loggedIn\":true}'"],
            environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(60)
        )
        #expect(ok?.status == 0)
        #expect(ok.flatMap { ClaudeCodeDiscovery.parseLoggedIn($0.output) } == true)
        let slow = await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec sleep 600"],
            environment: ["PATH": "/usr/bin:/bin"], timeout: .milliseconds(100)
        )
        #expect(slow == nil)
    }
}
#endif
