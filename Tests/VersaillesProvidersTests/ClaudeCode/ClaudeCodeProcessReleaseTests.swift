// POSIX children and signals; `ClaudeCodeWindowsProcessTests` covers Windows.
#if !os(Windows)
import Foundation
import Testing
@testable import VersaillesProviders

// Real `/bin/sh` children. No outcome here depends on a short clock: a child that must be stopped lasts longer than
// the suite's limit, a child that must answer has a minute to do it, and everything else waits for a condition.

private let shell = URL(fileURLWithPath: "/bin/sh")
private let environment = ["PATH": "/usr/bin:/bin"]

private func launch(_ arguments: [String], with executable: URL = shell) throws -> any ClaudeCodeProcessHandle {
    try FoundationClaudeCodeLauncher().launch(ClaudeCodeLaunch(
        executable: executable, arguments: arguments,
        environment: environment, workingDirectory: FileManager.default.temporaryDirectory
    ))
}

/// Many children that end by themselves. On Linux the end of each one used to race with libdispatch's event loop (see
/// `PipeReader`). Nothing here sends a signal, so it also runs, and measures that crash, on code without the fix.
@Suite("Claude Code many processes", .timeLimit(.minutes(1)))
struct ClaudeCodeManyProcessesTests {
    @Test("many processes at once that end by themselves: every byte and every line arrives")
    func manyProcessesEndAtOnce() async throws {
        let payload = String(repeating: "x", count: 20_000)
        for _ in 0..<6 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<12 {
                    group.addTask {
                        let answered = await FoundationClaudeCodeLauncher().run(
                            executable: shell, arguments: ["-c", "printf %s \"$1\"; exit 7", "sh", payload],
                            environment: environment, timeout: .seconds(60)
                        )
                        #expect(answered?.status == 7)
                        #expect(answered?.output.count == payload.utf8.count)
                    }
                    group.addTask {
                        let handle = try launch(["-c", "read -r line; echo \"$line\"; echo last"])
                        try handle.send("request \(index)")
                        var lines: [String] = []
                        for await line in handle.lines { lines.append(line) }
                        handle.terminate() // It already ended: this only keeps the handle until here.
                        #expect(lines == ["request \(index)", "last"])
                    }
                }
                try await group.waitForAll()
            }
        }
    }
}

/// Children that must be stopped. Without the fix these wait for the children to end by themselves.
@Suite("Claude Code stopping processes", .timeLimit(.minutes(1)))
struct ClaudeCodeStopTests {
    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        for _ in 0..<1_000 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Signal 0 only asks whether the process exists; it stops existing once it ended and was reaped.
    private func isGone(_ pid: Int32) async throws -> Bool { try await eventually { kill(pid, 0) != 0 } }

    @Test("many processes at once, out of time or stopped halfway")
    func manyProcessesStoppedAtOnce() async throws {
        for _ in 0..<3 {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<8 {
                    group.addTask {
                        let late = await FoundationClaudeCodeLauncher().run(
                            executable: shell, arguments: ["-c", "echo x; exec sleep 120"],
                            environment: environment, timeout: .milliseconds(20 + index * 5)
                        )
                        #expect(late == nil)
                    }
                    group.addTask {
                        let handle = try launch(["-c", "echo first; exec sleep 120"])
                        var lines: [String] = []
                        for await line in handle.lines {
                            lines.append(line)
                            handle.terminate()
                        }
                        #expect(lines == ["first"])
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    @Test("a long process that ignores the request to stop is ended anyway")
    func terminateEndsAStubbornProcess() async throws {
        let handle = try launch(["-c", """
        trap '' TERM
        echo ready
        n=0
        while [ $n -lt 2400 ]; do n=$((n + 1)); sleep 0.05; done
        """])
        for await line in handle.lines where line == "ready" { handle.terminate() }
        #expect(try await isGone(handle.processIdentifier))
    }

    @Test("a command out of time that ignores the request to stop is ended anyway, and its pipe is let go")
    func timeoutReleasesAStubbornChild() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-code-release-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
        }
        // The child ignores SIGTERM. The loop it starts outlives it and still holds the writing end of the pipe: its
        // writes fail only once nobody holds the reading end, and then it leaves the file `released`.
        let script = #"""
        trap '' TERM PIPE
        (
          n=0
          while [ $n -lt 400 ]; do
            echo x 2>/dev/null || { : > "$1/released"; exit 0; }
            n=$((n + 1)); sleep 0.05
          done
        ) &
        echo $$ > "$1/pid.new" && mv "$1/pid.new" "$1/pid"
        n=0
        while [ $n -lt 400 ]; do n=$((n + 1)); sleep 0.05; done
        """#
        // A loaded machine may reach the limit before the shell gets as far as `pid`, so the limit doubles until it does.
        var limit = Duration.milliseconds(250)
        repeat {
            let result = await FoundationClaudeCodeLauncher().run(
                executable: shell, arguments: ["-c", script, "sh", folder.path], environment: environment, timeout: limit
            )
            try #require(result == nil)
            limit *= 2
        } while !exists("pid")
        let text = try String(contentsOf: folder.appendingPathComponent("pid"), encoding: .utf8)
        let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(try await isGone(pid))
        #expect(try await eventually { exists("released") })
    }

#if os(Linux)
    @Test("a child starts with no signal blocked, whatever the thread that starts it blocks")
    func childrenStartWithACleanMask() async throws {
        func blocked(_ status: String) -> String? {
            status.split(separator: "\n").first { $0.hasPrefix("SigBlk:") }?.split(separator: "\t").last.map(String.init)
        }
        let cat = URL(fileURLWithPath: "/bin/cat")
        let command = await FoundationClaudeCodeLauncher().run(
            executable: cat, arguments: ["/proc/self/status"], environment: environment, timeout: .seconds(60)
        )
        #expect(command.flatMap { blocked(String(decoding: $0.output, as: UTF8.self)) } == "0000000000000000")
        let handle = try launch(["/proc/self/status"], with: cat)
        var lines: [String] = []
        for await line in handle.lines { lines.append(line) }
        handle.terminate() // Also keeps the handle, and so the child, until every line was read.
        #expect(blocked(lines.joined(separator: "\n")) == "0000000000000000")
    }
#endif

    @Test("a program that is there but does not start is not reported as missing")
    func startFailureIsNotAMissingProgram() async {
        let launcher = FakeClaudeLauncher()
        launcher.failsToLaunch = true
        let pool = ClaudeCodeProcessPool(launcher: launcher)
        func checkout(_ path: String) async throws {
            _ = try await pool.checkout(ClaudeCodeLaunch(
                executable: URL(fileURLWithPath: path), arguments: [], environment: [:],
                workingDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await #expect(throws: ClaudeCodeError.temporarilyUnavailable) { try await checkout("/bin/sh") }
        await #expect(throws: ClaudeCodeError.notInstalled) { try await checkout("/nowhere/claude") }
    }
}
#endif
