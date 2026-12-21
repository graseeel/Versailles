import Foundation
import VersaillesCore

/// The environment the `claude` child process gets: a short allowlist, never the app's whole environment.
///
/// Kept: `PATH`, `HOME`, `LANG`, plus `USER`/`LOGNAME` (Claude Code finds its own login in the system keychain under
/// the user's account name: without `USER` it reports "not logged in", measured with `claude auth status`), `TMPDIR`
/// and `CLAUDE_CONFIG_DIR` (where that Claude Code keeps its configuration, when the person moved it). Everything
/// else is dropped, so `VERSAILLES_*` values and `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` and
/// `ANTHROPIC_BASE_URL` can never reach the child: no key leaks and no API usage is billed by mistake.
public enum ClaudeCodeEnvironment {
    /// Names copied from the parent environment when present.
    public static let allowedNames: [String] = ["PATH", "HOME", "LANG", "USER", "LOGNAME", "TMPDIR", "CLAUDE_CONFIG_DIR"]

    /// Names that must never reach the child, whatever the allowlist says (checked by the tests).
    public static let forbiddenNames: Set<String> = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL"]

    /// The child's environment built from `parent`. `PATH` also gets the folder of `executable`, so a `claude`
    /// installed as a script finds its own interpreter next to it; `LANG` defaults to `en_US.UTF-8`.
    public static func child(from parent: [String: String], executable: URL? = nil) -> [String: String] {
        var environment: [String: String] = [:]
        for name in allowedNames {
            guard let value = parent[name], !value.isEmpty else { continue }
            environment[name] = value
        }
        var path = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":").map(String.init)
        if let folder = executable?.deletingLastPathComponent().path, !folder.isEmpty, !path.contains(folder) {
            path.insert(folder, at: 0)
        }
        environment["PATH"] = path.joined(separator: ":")
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        return environment.filter { name, _ in
            !name.hasPrefix("VERSAILLES_") && !forbiddenNames.contains(name)
        }
    }
}

/// Where the person's Claude Code stands, as far as this app can tell without reading any credential.
public enum ClaudeCodeInstallState: Hashable, Sendable {
    /// No `claude` program was found.
    case notInstalled
    /// `claude` exists but `claude auth status` says it is not signed in (or could not tell).
    case notSignedIn(executable: URL)
    /// Signed in and ready to answer.
    case ready(executable: URL)

    public var executable: URL? {
        switch self {
        case .notInstalled: return nil
        case let .notSignedIn(executable), let .ready(executable): return executable
        }
    }
}

/// Finds the `claude` program and asks it whether it is signed in.
///
/// The search looks in the usual install folders first, then in the PATH of the person's login shell (a GUI app
/// does not inherit the Terminal's PATH). The sign-in check is the program's own `claude auth status --json`, of
/// which only the `loggedIn` field is read; Claude Code's files and the keychain are never opened.
public struct ClaudeCodeDiscovery: Sendable {
    /// How long the login shell and `auth status` may take.
    public static let commandTimeout: Duration = .seconds(5)

    private let environment: [String: String]
    private let runner: any ClaudeCodeCommandRunner
    private let isExecutable: @Sendable (String) -> Bool

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        runner: any ClaudeCodeCommandRunner = FoundationClaudeCodeLauncher(),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.environment = environment
        self.runner = runner
        self.isExecutable = isExecutable
    }

    /// The usual install folders, in search order.
    public static func commonLocations(home: String) -> [String] {
        [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.claude/local/claude",
        ]
    }

    /// The first `claude` found, or nil.
    public func locate() async -> URL? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        if let found = Self.commonLocations(home: home).first(where: isExecutable) {
            return URL(fileURLWithPath: found)
        }
        return await loginShellLocation()
    }

    /// Installed, signed in, or neither.
    public func state() async -> ClaudeCodeInstallState {
        guard let executable = await locate() else { return .notInstalled }
        return await isSignedIn(executable) ? .ready(executable: executable) : .notSignedIn(executable: executable)
    }

    /// `claude auth status --json`, run with the same clean environment as the generator; true only when it
    /// answers `"loggedIn": true`.
    public func isSignedIn(_ executable: URL) async -> Bool {
        guard let result = await runner.run(
            executable: executable,
            arguments: ["auth", "status", "--json"],
            environment: ClaudeCodeEnvironment.child(from: environment, executable: executable),
            timeout: Self.commandTimeout
        ) else { return false }
        return Self.parseLoggedIn(result.output) ?? false
    }

    /// The `loggedIn` field of `auth status --json`; nil when the output is not that JSON. No other field is read.
    static func parseLoggedIn(_ output: Data) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any] else { return nil }
        return object["loggedIn"] as? Bool
    }

    private func loginShellLocation() async -> URL? {
        let shell = environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        guard isExecutable(shell), let result = await runner.run(
            executable: URL(fileURLWithPath: shell),
            arguments: ["-l", "-c", "command -v claude"],
            environment: ClaudeCodeEnvironment.child(from: environment),
            timeout: Self.commandTimeout
        ), result.status == 0 else { return nil }
        let path = String(decoding: result.output, as: UTF8.self)
            .split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard path.hasPrefix("/"), isExecutable(path) else { return nil }
        return URL(fileURLWithPath: path)
    }
}
