import Foundation
import VersaillesCore

/// Text generator billed to the person's own Claude plan (Pro/Max), through the Claude Code they installed.
///
/// The app does not sign in to claude.ai, does not pose as Claude Code and never reads, stores or copies its login:
/// it runs the person's own `claude` program in non-interactive mode, one process per request, with streaming JSON
/// in and out (`claude -p --input-format stream-json --output-format stream-json`, flags as `claude --help` lists
/// them in version 2.1). Isolation of the child:
/// - no tools (`--tools ""`) and no MCP server (`--strict-mcp-config` with no `--mcp-config`);
/// - no settings files (`--setting-sources ""`) and no customizations (`--safe-mode`: CLAUDE.md, skills, plugins,
///   hooks), no slash commands, no saved transcript (`--no-session-persistence`);
/// - the system prompt is the Versailles one (`--system-prompt`), replacing Claude Code's own;
/// - a clean environment (``ClaudeCodeEnvironment``) and an empty working folder.
///
/// It only runs after the person accepted the risk notice (`isRiskAccepted`). Unsupported by the CLI, and so not
/// sent: `temperature`, `maxOutputTokens`, `stopSequences` and `reasoningEffort`.
///
/// A design note for later: Claude Code also speaks the Agent Client Protocol through a separate adapter (Node and
/// one more package). The process is behind ``ClaudeCodeLauncher``; a future ACP transport can sit behind the same
/// generator, but it is not built.
public struct ClaudeCodeGenerator: GeneratorProvider, Sendable {
    public struct Configuration: Sendable {
        public static let defaultID = ProviderID(rawValue: "claude-code")
        public static let defaultDisplayName = localizedText("Claude (sua assinatura)", "Claude (your subscription)")
        public static let defaultModel = "claude-haiku-5-5"
        /// The models offered in the settings: the default and the two larger ones, by Claude Code alias.
        public static let suggestedModels = ["claude-haiku-5-5", "sonnet", "opus"]

        public var id: ProviderID
        public var displayName: String
        public var model: String
        /// Whole-request limit; nil leaves the limit to the caller.
        public var timeout: Duration?
        public var capabilities: Set<Capability>
        /// A fixed `claude` program; nil finds it with ``ClaudeCodeDiscovery`` on each request.
        public var executable: URL?

        public init(
            id: ProviderID = defaultID,
            displayName: String = defaultDisplayName,
            model: String = defaultModel,
            timeout: Duration? = nil,
            capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput],
            executable: URL? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.model = model
            self.timeout = timeout
            self.capabilities = capabilities
            self.executable = executable
        }
    }

    public var id: ProviderID { configuration.id }
    public let kind = ProviderKind.generator
    public var displayName: String { configuration.displayName }
    public var capabilities: Set<Capability> { configuration.capabilities }

    public let configuration: Configuration
    private let pool: ClaudeCodeProcessPool
    private let discovery: ClaudeCodeDiscovery
    private let environment: [String: String]
    private let workingDirectory: URL
    private let isRiskAccepted: @Sendable () -> Bool

    /// `isRiskAccepted` is asked before every request and warm-up: without the person's acceptance nothing runs.
    public init(
        configuration: Configuration,
        isRiskAccepted: @escaping @Sendable () -> Bool,
        pool: ClaudeCodeProcessPool = .shared,
        discovery: ClaudeCodeDiscovery = ClaudeCodeDiscovery(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        workingDirectory: URL = ClaudeCodeGenerator.defaultWorkingDirectory
    ) {
        self.configuration = configuration
        self.isRiskAccepted = isRiskAccepted
        self.pool = pool
        self.discovery = discovery
        self.environment = environment
        self.workingDirectory = workingDirectory
    }

    /// An empty folder of the app's own, so no project file around the app is ever in reach of the child.
    public static var defaultWorkingDirectory: URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-claude-code", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Opens the process for the next request (the shortcut was pressed). Needs the risk accepted and a request
    /// before it, whose system prompt the process is started with.
    public func warmUp() async {
        guard isRiskAccepted() else { return }
        let model = configuration.model
        let executable = configuration.executable
        await pool.prepareLast { launch in
            Self.model(of: launch) == model && (executable == nil || launch.executable == executable)
        }
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let configuration = configuration
        let pool = pool
        let discovery = discovery
        let environment = environment
        let workingDirectory = workingDirectory
        let isRiskAccepted = isRiskAccepted
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard isRiskAccepted() else { throw ClaudeCodeError.riskNotAccepted }
                    let model = request.modelOverride ?? configuration.model
                    guard Self.isValidModel(model) else { throw ClaudeCodeError.requestRejected }
                    let message = try Self.userMessageLine(for: request)
                    var executable = configuration.executable
                    if executable == nil { executable = await discovery.locate() }
                    guard let executable else { throw ClaudeCodeError.notInstalled }
                    let launch = ClaudeCodeLaunch(
                        executable: executable,
                        arguments: Self.arguments(model: model, systemPrompt: GeneratorSupport.systemText(from: request.messages)),
                        environment: ClaudeCodeEnvironment.child(from: environment, executable: executable),
                        workingDirectory: workingDirectory
                    )
                    try Task.checkCancellation()
                    let (handle, _) = try await pool.checkout(launch)
                    var reopen = true
                    do {
                        try await Self.run(
                            handle: handle, message: message, model: model,
                            timeout: configuration.timeout, continuation: continuation
                        )
                    } catch {
                        // A login or limit problem would only repeat on a fresh process.
                        if let error = error as? ClaudeCodeError, error == .signInRequired || error == .usageLimitReached {
                            reopen = false
                        }
                        await pool.finished(handle, launch: launch, reopen: reopen && !Task.isCancelled)
                        throw error
                    }
                    await pool.finished(handle, launch: launch)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: VersaillesError.cancelled)
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? VersaillesError.cancelled : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Launch

    /// The `claude` arguments for one request. Every flag was checked against `claude --help` (2.1.353).
    static func arguments(model: String, systemPrompt: String?) -> [String] {
        var arguments = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--include-partial-messages",
            "--tools", "",
            "--strict-mcp-config",
            "--setting-sources", "",
            "--safe-mode",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--permission-prompts", "none",
            "--model", model,
        ]
        arguments += ["--system-prompt", systemPrompt ?? ""]
        return arguments
    }

    /// The model a launch was made for.
    static func model(of launch: ClaudeCodeLaunch) -> String? {
        guard let index = launch.arguments.firstIndex(of: "--model"), index + 1 < launch.arguments.count else { return nil }
        return launch.arguments[index + 1]
    }

    /// A model name is a short token (`claude-haiku-5-5`, `sonnet`, `opus[1m]`); never something that reads as a flag.
    public static func isValidModel(_ model: String) -> Bool {
        guard let first = model.unicodeScalars.first, CharacterSet.alphanumerics.contains(first),
              model.count <= 64 else { return false }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_[]:@"))
        return model.unicodeScalars.allSatisfy { allowed.contains($0) && $0.isASCII }
    }

    // MARK: - Request

    /// One `user` line of the stream-json input. The planner sends one system and one user message; any other
    /// turn is folded into that one message, labelled, because each line sent is a new turn for Claude Code.
    static func userMessageLine(for request: GenerationRequest) throws -> String {
        let turns = request.messages.filter { $0.role != .system }
        guard !turns.isEmpty else {
            throw VersaillesError.invalidInput("Claude Code requests need at least one user message")
        }
        var blocks: [[String: Any]] = []
        let labelled = turns.count > 1
        for turn in turns {
            if labelled { blocks.append(["type": "text", "text": "<\(turn.role.rawValue)>"]) }
            for part in turn.content {
                switch part {
                case let .text(text):
                    blocks.append(["type": "text", "text": text])
                case let .image(image):
                    blocks.append([
                        "type": "image",
                        "source": ["type": "base64", "media_type": image.mimeType, "data": image.data.base64EncodedString()],
                    ])
                }
            }
            if labelled { blocks.append(["type": "text", "text": "</\(turn.role.rawValue)>"]) }
        }
        let payload: [String: Any] = ["type": "user", "message": ["role": "user", "content": blocks]]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Stream

    /// What one request has seen on the output so far.
    struct StreamState {
        var model: String
        let startedAt = ContinuousClock.now
        var firstText: Duration?
        var inputTokens: Int?
        var outputTokens: Int?
        var cachedInputTokens: Int?
        var stopReason: String?
        var errorCode: String?
        var limitRejected = false

        func usage() -> GenerationUsage {
            GenerationUsage(
                model: model, inputTokens: inputTokens, outputTokens: outputTokens,
                timeToFirstToken: firstText, total: startedAt.duration(to: .now),
                cachedInputTokens: cachedInputTokens, wasCut: GeneratorSupport.wasCut(stoppedBy: stopReason)
            )
        }
    }

    /// What to do with one output line.
    enum LineOutcome: Equatable {
        case none
        case text(String)
        case finished
        case failed(ClaudeCodeError)
    }

    private static func run(
        handle: any ClaudeCodeProcessHandle,
        message: String,
        model: String,
        timeout: Duration?,
        continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation
    ) async throws {
        let watchdog = Watchdog()
        let timer: Task<Void, Never>? = timeout.map { limit in
            Task {
                do { try await Task.sleep(for: limit) } catch { return }
                await watchdog.fire()
                handle.terminate()
            }
        }
        defer { timer?.cancel() }
        try await withTaskCancellationHandler {
            try handle.send(message)
            var state = StreamState(model: model)
            for await line in handle.lines {
                try Task.checkCancellation()
                switch process(line, state: &state) {
                case .none:
                    continue
                case let .text(text):
                    continuation.yield(.textDelta(text))
                case .finished:
                    continuation.yield(.finished(state.usage()))
                    return
                case let .failed(error):
                    throw error
                }
            }
            try Task.checkCancellation()
            if await watchdog.fired { throw VersaillesError.timeout }
            throw ClaudeCodeError.processEnded
        } onCancel: {
            handle.terminate()
        }
    }

    /// Reads one line of `--output-format stream-json`. Unknown lines and types are ignored.
    static func process(_ line: String, state: inout StreamState) -> LineOutcome {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return .none
        }
        switch object["type"] as? String {
        case "stream_event":
            guard let event = object["event"] as? [String: Any] else { return .none }
            switch event["type"] as? String {
            case "message_start":
                let message = event["message"] as? [String: Any]
                if let model = message?["model"] as? String, !model.isEmpty, !model.hasPrefix("<") { state.model = model }
                return .none
            case "content_block_delta":
                let delta = event["delta"] as? [String: Any]
                guard delta?["type"] as? String == "text_delta", let text = delta?["text"] as? String, !text.isEmpty else {
                    return .none
                }
                if state.firstText == nil { state.firstText = state.startedAt.duration(to: .now) }
                return .text(text)
            case "message_delta":
                if let reason = (event["delta"] as? [String: Any])?["stop_reason"] as? String { state.stopReason = reason }
                return .none
            default:
                return .none
            }
        case "assistant":
            if let code = object["error"] as? String, !code.isEmpty { state.errorCode = code }
            return .none
        case "rate_limit_event":
            let info = object["rate_limit_info"] as? [String: Any]
            if info?["status"] as? String == "rejected" { state.limitRejected = true }
            return .none
        case "result":
            let usage = object["usage"] as? [String: Any]
            state.inputTokens = GeneratorSupport.intValue(usage?["input_tokens"])
            state.outputTokens = GeneratorSupport.intValue(usage?["output_tokens"])
            state.cachedInputTokens = GeneratorSupport.intValue(usage?["cache_read_input_tokens"])
            guard object["is_error"] as? Bool == true else { return .finished }
            return .failed(mapError(
                code: state.errorCode,
                status: GeneratorSupport.intValue(object["api_error_status"]),
                limitRejected: state.limitRejected
            ))
        default:
            return .none
        }
    }

    /// Turns Claude Code's own error words into a case: the `error` of its assistant message
    /// (`authentication_failed`, `rate_limit`, ...), the HTTP status it reports, or a rejected rate-limit event.
    static func mapError(code: String?, status: Int?, limitRejected: Bool) -> ClaudeCodeError {
        switch code {
        case "authentication_failed", "oauth_org_not_allowed": return .signInRequired
        case "rate_limit", "billing_error": return .usageLimitReached
        case "invalid_request", "model_not_found": return .requestRejected
        case "server_error", "overloaded", "api_error": return .temporarilyUnavailable
        default: break
        }
        if limitRejected { return .usageLimitReached }
        switch status {
        case 401?, 403?: return .signInRequired
        case 429?: return .usageLimitReached
        case let status? where (400..<500).contains(status): return .requestRejected
        default: return .temporarilyUnavailable
        }
    }
}

/// Whether the whole-request limit stopped the process.
private actor Watchdog {
    private(set) var fired = false
    func fire() { fired = true }
}
