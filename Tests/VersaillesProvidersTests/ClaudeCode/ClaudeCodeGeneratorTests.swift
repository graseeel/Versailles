import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders

@Suite("Claude Code subscription generator", .timeLimit(.minutes(5)))
struct ClaudeCodeGeneratorTests {
    static let executable = URL(fileURLWithPath: "/opt/fake/bin/claude")
    static let folder = URL(fileURLWithPath: "/tmp/versailles-claude-code-tests", isDirectory: true)

    static let dirtyEnvironment: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": "/Users/tester",
        "LANG": "pt_BR.UTF-8",
        "USER": "tester",
        "VERSAILLES_JEV_KEY": "jev-should-not-leak",
        "VERSAILLES_ANYTHING": "x",
        "ANTHROPIC_API_KEY": "sk-ant-should-not-leak",
        "ANTHROPIC_AUTH_TOKEN": "token-should-not-leak",
        "ANTHROPIC_BASE_URL": "https://example.invalid",
        "OPENAI_API_KEY": "sk-should-not-leak",
        "CLAUDECODE": "1",
    ]

    static let request = GenerationRequest(messages: [
        ChatMessage(role: .system, content: [.text("You are the planner.")]),
        ChatMessage(role: .user, content: [.text("abre o Notas")]),
    ])

    private func generator(
        _ launcher: FakeClaudeLauncher,
        accepted: Bool = true,
        timeout: Duration? = nil,
        pool: ClaudeCodeProcessPool? = nil
    ) -> (ClaudeCodeGenerator, ClaudeCodeProcessPool) {
        let pool = pool ?? ClaudeCodeProcessPool(launcher: launcher, sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
        let generator = ClaudeCodeGenerator(
            configuration: .init(timeout: timeout, executable: Self.executable),
            isRiskAccepted: { accepted },
            pool: pool,
            environment: Self.dirtyEnvironment,
            workingDirectory: Self.folder
        )
        return (generator, pool)
    }

    private func run(
        _ generator: ClaudeCodeGenerator, _ request: GenerationRequest = request
    ) async throws -> (text: String, usage: GenerationUsage?) {
        var text = ""
        var usage: GenerationUsage?
        for try await event in generator.generate(request) {
            switch event {
            case let .textDelta(delta): text += delta
            case let .finished(value): usage = value
            }
        }
        return (text, usage)
    }

    private func error(of generator: ClaudeCodeGenerator) async -> Error? {
        do {
            _ = try await run(generator)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Clean environment

    @Test("the child environment keeps only the allowlist: no VERSAILLES_* and no Anthropic key, token or address")
    func cleanEnvironment() {
        let child = ClaudeCodeEnvironment.child(from: Self.dirtyEnvironment, executable: Self.executable)
#if !os(Windows)
        #expect(Set(child.keys) == ["PATH", "HOME", "LANG", "USER"])
        #expect(child["PATH"] == "/opt/fake/bin:/usr/bin:/bin")
#endif
        #expect(child["HOME"] == "/Users/tester")
        #expect(child["LANG"] == "pt_BR.UTF-8")
        #expect(!child.values.contains { $0.contains("should-not-leak") })
    }

    @Test("the forbidden names never pass, even if the allowlist ever grew to include them")
    func forbiddenNamesNeverPass() {
        let parent = ["ANTHROPIC_API_KEY": "k", "VERSAILLES_X": "y", "CLAUDE_CONFIG_DIR": "/Users/tester/.cfg"]
        let child = ClaudeCodeEnvironment.child(from: parent)
        #expect(child["ANTHROPIC_API_KEY"] == nil && child["VERSAILLES_X"] == nil)
        #expect(child["CLAUDE_CONFIG_DIR"] == "/Users/tester/.cfg")
        #expect(child["LANG"] == "en_US.UTF-8")
        #expect(child["PATH"] != nil)
    }

    @Test("the process is launched with the clean environment, the empty folder and the isolation flags")
    func launchIsIsolated() async throws {
        let launcher = FakeClaudeLauncher([.respond(ClaudeLines.hello())])
        let (generator, _) = generator(launcher)
        _ = try await run(generator)
        let launch = try #require(launcher.processes.first?.launch)
        #expect(launch.executable == Self.executable)
        #expect(launch.workingDirectory == Self.folder)
        #expect(launch.environment == ClaudeCodeEnvironment.child(from: Self.dirtyEnvironment, executable: Self.executable))
        let arguments = launch.arguments
        for flag in ["-p", "--strict-mcp-config", "--safe-mode", "--disable-slash-commands", "--no-session-persistence",
                     "--include-partial-messages", "--verbose"] {
            #expect(arguments.contains(flag), "missing \(flag)")
        }
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        #expect(value("--tools") == "")
        #expect(value("--setting-sources") == "")
        #expect(value("--input-format") == "stream-json")
        #expect(value("--output-format") == "stream-json")
        #expect(value("--model") == "claude-haiku-5-5")
        #expect(value("--system-prompt") == "You are the planner.")
        #expect(!arguments.contains("--mcp-config"))
        #expect(!arguments.contains { $0.contains("dangerously") })
    }

    // MARK: - Risk acceptance

    @Test("without the risk accepted nothing is launched and the request fails with riskNotAccepted")
    func refusesWithoutConsent() async {
        let launcher = FakeClaudeLauncher([.respond(ClaudeLines.hello())])
        let (generator, pool) = generator(launcher, accepted: false)
        let failure = await error(of: generator)
        #expect(failure as? ClaudeCodeError == .riskNotAccepted)
        await generator.warmUp()
        #expect(launcher.processes.isEmpty)
        #expect(await pool.spareProcessIdentifier == nil)
    }

    // MARK: - Streaming

    @Test("text streams as it arrives; the request goes in as one stream-json user line")
    func streamsFirstText() async throws {
        let launcher = FakeClaudeLauncher([.respond(ClaudeLines.hello())])
        let (generator, _) = generator(launcher)
        let result = try await run(generator)
        #expect(result.text == "Olá, mundo")
        let usage = try #require(result.usage)
        #expect(usage.model == "claude-haiku-5-5")
        #expect(usage.inputTokens == 12 && usage.outputTokens == 3 && usage.cachedInputTokens == 5)
        #expect(usage.timeToFirstToken != nil)

        let sent = try #require(launcher.processes.first?.sent.first)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        #expect(object["type"] as? String == "user")
        let message = try #require(object["message"] as? [String: Any])
        #expect(message["role"] as? String == "user")
        let content = try #require(message["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content.first?["text"] as? String == "abre o Notas")
    }

    @Test("the first delta reaches the consumer before the answer ends")
    func firstDeltaBeforeEnd() async throws {
        let launcher = FakeClaudeLauncher([.respond([ClaudeLines.start, ClaudeLines.delta("Oi")])])
        let (generator, _) = generator(launcher)
        var iterator = generator.generate(Self.request).makeAsyncIterator()
        let first = try await iterator.next()
        #expect(first == .textDelta("Oi"))
        // The process hangs after the first delta: closing it ends the stream with an error.
        launcher.processes.first?.die()
        await #expect(throws: ClaudeCodeError.processEnded) { _ = try await iterator.next() }
    }

    @Test("images go as base64 image blocks")
    func imagesAreSent() throws {
        let image = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 1, pixelHeight: 1)
        let request = GenerationRequest(messages: [
            ChatMessage(role: .user, content: [.text("veja"), .image(image)]),
        ])
        let line = try ClaudeCodeGenerator.userMessageLine(for: request)
        #expect(line.contains(#""type":"image""#))
        #expect(line.contains(#""media_type":"image/png""#))
        #expect(line.contains(Data([1, 2, 3]).base64EncodedString()))
    }

    // MARK: - Failures

    @Test("a process that dies before the result fails with processEnded")
    func processDies() async {
        let launcher = FakeClaudeLauncher([.respondThenDie([ClaudeLines.start, ClaudeLines.delta("me")])])
        let (generator, _) = generator(launcher)
        #expect(await error(of: generator) as? ClaudeCodeError == .processEnded)
    }

    @Test("a process already dead when the request is written fails with processEnded")
    func processDeadOnWrite() async {
        let launcher = FakeClaudeLauncher()
        let pool = ClaudeCodeProcessPool(launcher: DeadOnWriteLauncher(base: launcher))
        let (generator, _) = generator(launcher, pool: pool)
        #expect(await error(of: generator) as? ClaudeCodeError == .processEnded)
    }

    @Test("the plan's usage limit becomes usageLimitReached, from the error code or the rate-limit event")
    func usageLimit() async {
        let byCode = FakeClaudeLauncher([.respond([ClaudeLines.assistantError("rate_limit"), ClaudeLines.errorResult])])
        #expect(await error(of: generator(byCode).0) as? ClaudeCodeError == .usageLimitReached)

        let byEvent = FakeClaudeLauncher([.respond([ClaudeLines.limitRejected, ClaudeLines.errorResult])])
        #expect(await error(of: generator(byEvent).0) as? ClaudeCodeError == .usageLimitReached)
    }

    @Test("an expired login becomes signInRequired")
    func expiredLogin() async {
        let launcher = FakeClaudeLauncher([.respond([ClaudeLines.assistantError("authentication_failed"), ClaudeLines.errorResult])])
        #expect(await error(of: generator(launcher).0) as? ClaudeCodeError == .signInRequired)
    }

    @Test("error words map to cases")
    func errorMapping() {
        #expect(ClaudeCodeGenerator.mapError(code: "server_error", status: nil, limitRejected: false) == .temporarilyUnavailable)
        #expect(ClaudeCodeGenerator.mapError(code: "invalid_request", status: nil, limitRejected: false) == .requestRejected)
        #expect(ClaudeCodeGenerator.mapError(code: nil, status: 401, limitRejected: false) == .signInRequired)
        #expect(ClaudeCodeGenerator.mapError(code: nil, status: 429, limitRejected: false) == .usageLimitReached)
        #expect(ClaudeCodeGenerator.mapError(code: nil, status: 404, limitRejected: false) == .requestRejected)
        #expect(ClaudeCodeGenerator.mapError(code: nil, status: nil, limitRejected: false) == .temporarilyUnavailable)
    }

    @Test("the whole-request limit stops the process and reports a timeout")
    func timeoutStopsProcess() async {
        let launcher = FakeClaudeLauncher([.hang])
        let (generator, _) = generator(launcher, timeout: .milliseconds(50))
        let failure = await error(of: generator)
        #expect(failure as? VersaillesError == .timeout)
        #expect(launcher.processes.first?.isRunning == false)
    }

    @Test("cancelling the consumer stops the process")
    func cancellationStopsProcess() async throws {
        let launcher = FakeClaudeLauncher([.hang])
        let (generator, _) = generator(launcher)
        let task = Task { try await run(generator) }
        while launcher.processes.first?.sent.isEmpty ?? true { await Task.yield() }
        task.cancel()
        _ = try? await task.value
        #expect(launcher.processes.first?.isRunning == false)
    }

    @Test("a model name that reads as a flag is refused before any launch")
    func modelNameIsChecked() async {
        #expect(ClaudeCodeGenerator.isValidModel("claude-haiku-5-5"))
        #expect(ClaudeCodeGenerator.isValidModel("opus[1m]"))
        #expect(!ClaudeCodeGenerator.isValidModel("--dangerously-skip-permissions"))
        #expect(!ClaudeCodeGenerator.isValidModel("sonnet --tools default"))
        #expect(!ClaudeCodeGenerator.isValidModel(""))
        let launcher = FakeClaudeLauncher([.respond(ClaudeLines.hello())])
        var request = Self.request
        request.modelOverride = "--tools=default"
        let (generator, _) = generator(launcher)
        await #expect(throws: ClaudeCodeError.requestRejected) { _ = try await run(generator, request) }
        #expect(launcher.processes.isEmpty)
    }

    @Test("without a fixed program and none found, the request fails with notInstalled")
    func notInstalled() async {
        let generator = ClaudeCodeGenerator(
            configuration: .init(),
            isRiskAccepted: { true },
            pool: ClaudeCodeProcessPool(launcher: FakeClaudeLauncher()),
            discovery: ClaudeCodeDiscovery(
                environment: ["HOME": "/Users/tester", "SHELL": "/bin/zsh"],
                runner: FakeCommandRunner(results: [:]),
                isExecutable: { _ in false }
            ),
            environment: Self.dirtyEnvironment,
            workingDirectory: Self.folder
        )
        #expect(await error(of: generator) as? ClaudeCodeError == .notInstalled)
    }
}

/// Launches fake processes that are already dead when written to.
private struct DeadOnWriteLauncher: ClaudeCodeLauncher {
    let base: FakeClaudeLauncher
    func launch(_ launch: ClaudeCodeLaunch) throws -> any ClaudeCodeProcessHandle {
        let process = try base.launch(launch)
        (process as? FakeClaudeProcess)?.refusesInput = true
        return process
    }
}
