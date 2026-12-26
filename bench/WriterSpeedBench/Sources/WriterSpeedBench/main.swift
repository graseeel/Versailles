import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// writer-speed-bench: the planner's text model, measured fairly.
//
//   writer-speed-bench --list
//   writer-speed-bench --run quebragalho,gemini,jev [--cases 1-doc-paragrafo,...]   one call per case per provider
//   writer-speed-bench --summary                                                     table from the log
//
// OpenRouter mode (`--openrouter`): the same ten requests and criteria, for the OpenRouter free
// models, `intellect` (prime-intellect/intellect-4:free), `liquid` (liquid/lfm-3-1.7b:free), `nemotron` (nvidia/nemotron-3.5-lightning:free) or `or:<model id>`:
//
//   scripts/with-keys.sh writer-speed-bench --openrouter --run liquid,nemotron --cases 1-doc-paragrafo,...
//   writer-speed-bench --openrouter --dry-run --run liquid,nemotron       what would be sent; no key read, no call
//   writer-speed-bench --openrouter --summary
//
// OpenRouter mode keeps its data in ~/versailles-data/openrouter-bench, spends no paid call, spaces the requests 4 s apart (the free tier
// allows 20 a minute), never retries, stops a model at its first HTTP 429, and shares one daily ledger of calls
// (`ledger.jsonl`, also used by decision-router-bench) capped at 48 a day (the free tier allows 50).
//
// Real: PlannerPromptBuilder (default configuration), ProviderFactory, OpenAICompatibleGenerator / GeminiGenerator /
// JevDecisionProvider + JevOnlyPlanner, URLSessionTransport, StreamingPlanParser. Synthetic: the screens and the
// requests (Cases.swift). Keys come from the environment by variable NAME through EnvironmentSecretStore (run it
// through scripts/with-keys.sh); they are never printed, logged or written. At most 45 paid calls in total,
// counted in a persistent log before every call. Generated text goes only to ~/versailles-data/writer-speed-bench.

let isOpenRouter = CommandLine.arguments.contains("--openrouter")
// Paid mode: 45 paid calls. OpenRouter mode: 48 OpenRouter calls a day (the free tier allows 50; failures count).
let capCalls = isOpenRouter ? 48 : 45
let dataDir = NSString(string: isOpenRouter ? "~/versailles-data/openrouter-bench" : "~/versailles-data/writer-speed-bench").expandingTildeInPath
let ledgerPath = dataDir + "/ledger.jsonl"
let logPath = dataDir + "/writer-calls.jsonl"
let answersPath = dataDir + "/writer-answers.jsonl"

struct CallRecord: Codable, Sendable {
    var provider: String
    var model: String
    var caseID: String
    var attempt: Int
    var ok: Bool
    /// Time to the first non-blank piece of text (Jev: time to its answer).
    var firstTextMs: Double?
    var firstStepMs: Double?
    var totalMs: Double
    var characters: Int
    var steps: Int
    var lineErrors: Int
    var terminal: String?
    var valid: Bool
    var makesSense: Bool
    var error: String?
    var startedAt: Date
    /// Paid HTTP calls this record used (Jev-only: 0 when the local grammar answered).
    var paidCalls: Int
}

func loadRecords() -> [CallRecord] {
    guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return text.split(separator: "\n").compactMap { try? decoder.decode(CallRecord.self, from: Data($0.utf8)) }
}

func append(_ path: String, _ line: String) {
    let data = Data((line + "\n").utf8)
    if let handle = FileHandle(forWritingAtPath: path) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        FileManager.default.createFile(atPath: path, contents: data)
    }
}

func encode<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
}

/// Removes anything that looks like a key from an error text before it is shown or logged.
func scrubbed(_ text: String) -> String {
    let pattern = #"(sk|qg-sk|AIza|ts)[-_A-Za-z0-9]{8,}"#
    let cleaned = text.replacingOccurrences(of: pattern, with: "<redacted>", options: .regularExpression)
    return String(cleaned.prefix(160))
}

/// Today's local day, `yyyy-MM-dd` (the free tier's daily quota is per day).
func today() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
}

/// Calls already spent today by any OpenRouter bench (one ledger line per request that left).
func ledgerCountToday() -> Int {
    guard let text = try? String(contentsOfFile: ledgerPath, encoding: .utf8) else { return 0 }
    let marker = "\"day\":\"\(today())\""
    return text.split(separator: "\n").filter { $0.contains(marker) }.count
}

/// Counts every paid request before it leaves; refuses past the cap. Wraps the app's own transport.
/// In OpenRouter mode each admitted request is also written to the shared daily ledger first.
final class CountingTransport: HTTPTransport, @unchecked Sendable {
    let base: URLSessionTransport
    private let lock = NSLock()
    private var used: Int
    private(set) var refused = false
    init(base: URLSessionTransport, alreadyUsed: Int) {
        self.base = base
        self.used = alreadyUsed
    }

    var count: Int { lock.withLock { used } }

    private func admit() -> Bool {
        lock.withLock {
            guard used < capCalls else { refused = true; return false }
            used += 1
            if isOpenRouter { append(ledgerPath, "{\"bench\":\"writer\",\"day\":\"\(today())\"}") }
            return true
        }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard admit() else { throw VersaillesError.providerUnavailable("bench call cap reached") }
        return try await base.send(request)
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        guard admit() else {
            return AsyncThrowingStream { $0.finish(throwing: VersaillesError.providerUnavailable("bench call cap reached")) }
        }
        return base.stream(request)
    }

    func warmUp(host: String, port: Int) async {
        await base.warmUp(host: host, port: port)
    }
}

func canonical(_ step: PlannedStep) -> String {
    switch step {
    case let .action(action): (try? action.action.line) ?? "?"
    case .control(.done): "done"
    case let .control(.ask(question)): "ask \"\(question)\""
    case let .control(.cannot(reason)): "cannot \"\(reason)\""
    case let .control(.answer(answer)), let .answering(answer): "answer \"\(answer.text)\""
    case let .lineError(error): "!error \(error.reason)"
    case let .named(step): "\(step.verb) by name"
    }
}

func ms(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

// MARK: providers (the app's own presets, rebuilt with the public initializer)

func configuration(for label: String) -> ConfiguredProvider? {
    switch label {
    case "quebragalho":
        ConfiguredProvider(
            id: ProviderID(rawValue: "quebragalho"), type: .openAICompatible, displayName: "QuebraGalho",
            capabilities: [.textInput, .textGeneration, .streamingOutput], priority: 85,
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!, model: "gpt-6-luna",
            secretRef: SecretRef(name: "provider.quebragalho.apiKey"), limits: ProviderLimits(timeoutSeconds: 60)
        )
    case "gemini":
        ProvidersConfiguration.defaults.providers.first { $0.id.rawValue == "gemini" }
    case "jev":
        ProvidersConfiguration.defaults.providers.first { $0.id.rawValue == "jev" }
    case "intellect":
        openRouterEntry(label: label, model: "prime-intellect/intellect-4:free")
    case "liquid":
        openRouterEntry(label: label, model: "liquid/lfm-3-1.7b:free")
    case "nemotron":
        openRouterEntry(label: label, model: "nvidia/nemotron-3.5-lightning:free")
    default:
        label.hasPrefix("or:") && label.count > 3 ? openRouterEntry(label: label, model: String(label.dropFirst(3))) : nil
    }
}

/// An OpenRouter model through the app's own OpenAI-compatible generator (key: VERSAILLES_OPENROUTER_API_KEY).
///
/// `--reasoning none|minimal|low|medium|high` sends `reasoning_effort` (the app's generator falls back to the next rung if
/// the endpoint refuses it). OpenRouter runs use `none`: the time spent thinking is not an answer, and `firstTextMs` is the first
/// VISIBLE text (reasoning deltas are not text).
func openRouterEntry(label: String, model: String) -> ConfiguredProvider {
    ConfiguredProvider(
        id: ProviderID(rawValue: label), type: .openAICompatible, displayName: "OpenRouter \(model)",
        capabilities: [.textInput, .textGeneration, .streamingOutput], priority: 50,
        baseURL: OpenAICompatibleGenerator.Configuration.defaultOpenRouterBaseURL, model: model,
        secretRef: SecretRef(name: "provider.openrouter.apiKey"), limits: ProviderLimits(timeoutSeconds: 60),
        options: ["xTitle": "Versailles"]
    )
}

/// Providers whose free tier asks for 20 requests a minute and 50 a day: paced, no retry, stopped at the first 429.
func isOpenRouterLabel(_ label: String) -> Bool {
    configuration(for: label)?.baseURL?.host == "openrouter.ai"
}

let jevFactory = PlatformProviderFactories(makeJev: { entry, key, transport in
    var config = JevDecisionProvider.Configuration(id: entry.id, model: entry.model, apiKey: key)
    config.displayName = entry.displayName ?? config.displayName
    config.baseURL = entry.baseURL ?? config.baseURL
    config.timeout = entry.limits?.timeoutDuration ?? config.timeout
    config.limits.maxQuestions = entry.limits?.maxQuestions ?? config.limits.maxQuestions
    config.limits.contextTokens = entry.limits?.contextTokens ?? config.limits.contextTokens
    config.capabilities.formIntersection(entry.capabilities)
    return JevDecisionProvider(configuration: config, transport: transport)
})

// MARK: one call

func transcript(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "bench")
}

actor FirstText {
    var at: ContinuousClock.Instant?
    var characters = 0
    var text = ""
    var model: String?
    func record(_ event: GenerationEvent) {
        switch event {
        case let .textDelta(piece):
            if at == nil, !piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { at = .now }
            characters += piece.count
            text += piece
        case let .finished(usage):
            model = usage.model
        }
    }
}

func runGenerator(_ generator: any GeneratorProvider, label: String, model: String, benchCase: BenchCase, attempt: Int,
                  transport: CountingTransport) async -> CallRecord {
    let builder = PlannerPromptBuilder()
    let request = builder.makeRequest(transcript: transcript(benchCase.request), snapshot: benchCase.snapshot)
    let before = transport.count
    let first = FirstText()
    let startedAt = Date()
    let started = ContinuousClock.now
    let upstream = generator.generate(request)
    let tapped = AsyncThrowingStream<GenerationEvent, Error> { continuation in
        let task = Task {
            do {
                for try await event in upstream {
                    await first.record(event)
                    continuation.yield(event)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
    var steps: [String] = []
    var firstStep: Duration?
    var errorText: String?
    do {
        for try await step in StreamingPlanParser().parse(tapped, snapshot: benchCase.snapshot) {
            if firstStep == nil { firstStep = started.duration(to: .now) }
            steps.append(canonical(step))
        }
    } catch {
        errorText = scrubbed(String(describing: error))
    }
    let total = started.duration(to: .now)
    let firstAt = await first.at
    let lineErrors = steps.filter { $0.hasPrefix("!error") }.count
    let clean = steps.filter { !$0.hasPrefix("!error") }
    let terminal = clean.last.flatMap { line -> String? in
        ["done", "ask", "cannot"].first { line.hasPrefix($0) }
    }
    let valid = errorText == nil && lineErrors == 0 && !clean.isEmpty
    append(answersPath, encode(["provider": label, "case": benchCase.id, "attempt": String(attempt),
                                "text": await first.text, "steps": clean.joined(separator: "\n")]))
    return CallRecord(
        provider: label, model: await first.model ?? model, caseID: benchCase.id, attempt: attempt, ok: errorText == nil,
        firstTextMs: firstAt.map { ms(started.duration(to: $0)) }, firstStepMs: firstStep.map(ms), totalMs: ms(total),
        characters: await first.characters, steps: clean.count, lineErrors: lineErrors, terminal: terminal, valid: valid,
        makesSense: valid && benchCase.makesSense(clean), error: errorText, startedAt: startedAt,
        paidCalls: transport.count - before
    )
}

func runJev(_ planner: JevOnlyPlanner, benchCase: BenchCase, attempt: Int, transport: CountingTransport) async -> CallRecord {
    let before = transport.count
    let startedAt = Date()
    let started = ContinuousClock.now
    let planned = await planner.nextSteps(
        transcript: transcript(benchCase.request), snapshot: benchCase.snapshot, metadata: nil, generation: 1,
        replanReason: nil, startsTurn: true, preferredLanguages: ["pt-BR"]
    )
    let total = started.duration(to: .now)
    let steps = planned.map(canonical)
    let lineErrors = steps.filter { $0.hasPrefix("!error") }.count
    let clean = steps.filter { !$0.hasPrefix("!error") }
    let terminal = clean.last.flatMap { line -> String? in ["done", "ask", "cannot"].first { line.hasPrefix($0) } }
    let valid = lineErrors == 0 && !clean.isEmpty
    append(answersPath, encode(["provider": "jev", "case": benchCase.id, "attempt": String(attempt),
                                "text": "", "steps": clean.joined(separator: "\n")]))
    return CallRecord(
        provider: "jev", model: "jev-1.16.0", caseID: benchCase.id, attempt: attempt, ok: true,
        firstTextMs: ms(total), firstStepMs: ms(total), totalMs: ms(total), characters: 0, steps: clean.count,
        lineErrors: lineErrors, terminal: terminal, valid: valid, makesSense: valid && benchCase.makesSense(clean),
        error: nil, startedAt: startedAt, paidCalls: transport.count - before
    )
}

// MARK: summary

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let rank = p * Double(sorted.count - 1)
    let low = Int(rank.rounded(.down)), high = Int(rank.rounded(.up))
    return sorted[low] + (sorted[high] - sorted[low]) * (rank - Double(low))
}

func fmt(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.2f s", value / 1_000).replacingOccurrences(of: ".", with: ",")
}

func summary() {
    let records = loadRecords()
    if isOpenRouter {
        print("calls today (ledger, all OpenRouter benches): \(ledgerCountToday()) of \(capCalls)")
    } else {
        print("paid calls logged: \(records.reduce(0) { $0 + $1.paidCalls }) of \(capCalls)")
    }
    print("| Provedor | Chamadas | 1ª letra mediana | p90 | pior | Total mediano | Estouros (>15 s ou erro) | Planos válidos | Fazem sentido |")
    print("|---|---|---|---|---|---|---|---|---|")
    let known = ["quebragalho", "gemini", "jev", "intellect", "liquid", "nemotron"]
    let labels = known + Set(records.map(\.provider)).subtracting(known).sorted()
    for provider in labels {
        let rows = records.filter { $0.provider == provider }
        guard !rows.isEmpty else { continue }
        let firsts = rows.compactMap(\.firstTextMs)
        let overflow = rows.filter { ($0.firstTextMs ?? .infinity) > 15_000 }.count
        print("| \(provider) | \(rows.count) | \(fmt(percentile(firsts, 0.5))) | \(fmt(percentile(firsts, 0.9))) | \(fmt(firsts.max())) | "
            + "\(fmt(percentile(rows.map(\.totalMs), 0.5))) | \(overflow) | \(rows.filter(\.valid).count)/\(rows.count) | "
            + "\(rows.filter(\.makesSense).count)/\(rows.count) |")
    }
    print("")
    print("| Pedido | Provedor | Tentativa | 1ª letra | 1º passo | Total | Caracteres | Passos | Final | Válido | Sentido | Erro |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in records.sorted(by: { ($0.caseID, $0.provider, $0.attempt) < ($1.caseID, $1.provider, $1.attempt) }) {
        print("| \(r.caseID) | \(r.provider) | \(r.attempt) | \(fmt(r.firstTextMs)) | \(fmt(r.firstStepMs)) | \(fmt(r.totalMs)) | "
            + "\(r.characters) | \(r.steps) | \(r.terminal ?? "—") | \(r.valid ? "sim" : "não") | \(r.makesSense ? "sim" : "não") | \(r.error ?? "") |")
    }
}

// MARK: main

try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
let arguments = Array(CommandLine.arguments.dropFirst())
func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

if arguments.contains("--list") {
    for c in Cases.all { print("\(c.id)\t\(c.snapshot.elements.count) elements\t\(c.request)") }
    exit(0)
}
if arguments.contains("--summary") {
    summary()
    exit(0)
}
guard let providerList = value(after: "--run") else {
    print("usage: writer-speed-bench [--openrouter] --list | --summary | --run quebragalho,gemini,jev|liquid,nemotron [--cases a,b] [--attempt N] [--dry-run]")
    exit(64)
}
let selected = value(after: "--cases").map { Set($0.split(separator: ",").map(String.init)) }
let attempt = Int(value(after: "--attempt") ?? "1") ?? 1
let cases = Cases.all.filter { selected?.contains($0.id) ?? true }
let existing = loadRecords()
let transport = CountingTransport(
    base: URLSessionTransport(),
    alreadyUsed: isOpenRouter ? ledgerCountToday() : existing.reduce(0) { $0 + $1.paidCalls }
)
let providers = providerList.split(separator: ",").map(String.init)
if isOpenRouter, providers.contains(where: { !isOpenRouterLabel($0) }) {
    print("--openrouter runs only OpenRouter models (liquid, nemotron, or:<id>); paid providers run without --openrouter")
    exit(64)
}
if arguments.contains("--dry-run") {
    // No key is read and nothing is sent: the plan only.
    for label in providers {
        let entry = configuration(for: label)
        print("\(label)\t\(entry?.model ?? "?")\t\(entry?.baseURL?.absoluteString ?? "?")\t\(cases.count) cases: \(cases.map(\.id).joined(separator: ","))")
    }
    print("calls planned: \(providers.count * cases.count); today's ledger: \(isOpenRouter ? ledgerCountToday() : 0) of \(capCalls)")
    exit(0)
}
let entries = providers.compactMap(configuration(for:))
let built = await ProviderFactory(secretStore: EnvironmentSecretStore(), transport: transport, platformFactories: jevFactory)
    .build(configuration: ProvidersConfiguration(providers: entries))
for issue in built.issues {
    print("provider issue: \(issue.providerID.rawValue) \(issue.kind.rawValue)")
}
let generators = await built.registry.generatorProviders(requiring: [.textGeneration, .streamingOutput])

for label in providers {
    let model = configuration(for: label)?.model ?? "?"
    if label == "jev" {
        guard let decision = await built.registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]) else {
            print("jev: not available"); continue
        }
        await decision.warmUp()
        let planner = JevOnlyPlanner(decision: decision, fastPath: FastPathEngine(config: .default))
        await planner.prewarm()
        for benchCase in cases {
            guard transport.count < capCalls else { print("cap reached"); break }
            let record = await runJev(planner, benchCase: benchCase, attempt: attempt, transport: transport)
            append(logPath, encode(record))
            print("\(label) \(benchCase.id): total=\(fmt(record.totalMs)) steps=\(record.steps) paid=\(record.paidCalls) valid=\(record.valid) sense=\(record.makesSense)")
        }
        continue
    }
    var found = generators.first(where: { $0.id.rawValue == label })
    if isOpenRouterLabel(label) {
        // Built directly so the reasoning effort can be set (the factory sends none to OpenRouter). Default for OpenRouter runs: `none`.
        let key = try? await EnvironmentSecretStore().secret(for: SecretRef(name: "provider.openrouter.apiKey"))
        let effort = value(after: "--reasoning").flatMap { $0 == "default" ? nil : $0 } ?? (value(after: "--reasoning") == nil ? "none" : nil)
        var config = OpenAICompatibleGenerator.Configuration(
            id: ProviderID(rawValue: label), displayName: "OpenRouter \(model)", baseURL: OpenAICompatibleGenerator.Configuration.defaultOpenRouterBaseURL,
            model: model, apiKey: key, extraHeaders: ["X-Title": "Versailles"], timeout: .seconds(60),
            capabilities: [.textInput, .textGeneration, .streamingOutput], reasoningEffort: effort
        )
        config.displayName = "OpenRouter \(model)"
        found = key == nil ? nil : OpenAICompatibleGenerator(configuration: config, transport: transport)
        print("\(label): reasoning effort \(effort ?? "default (nothing sent)")")
    }
    guard let generator = found else {
        print("\(label): not available"); continue
    }
    await generator.warmUp()
    let paced = isOpenRouterLabel(label)
    for (index, benchCase) in cases.enumerated() {
        guard transport.count < capCalls else { print("cap reached"); break }
        if paced, index > 0 { try? await Task.sleep(for: .milliseconds(4_000)) }
        let record = await runGenerator(generator, label: label, model: model, benchCase: benchCase, attempt: attempt, transport: transport)
        append(logPath, encode(record))
        print("\(label) \(benchCase.id): first=\(fmt(record.firstTextMs)) total=\(fmt(record.totalMs)) chars=\(record.characters) "
            + "valid=\(record.valid) sense=\(record.makesSense) \(record.error ?? "")")
        if label == "gemini" || paced, let error = record.error, error.contains("429") {
            print("\(label): quota limit (429); stopping \(label) as the brief says")
            break
        }
    }
}
print("paid calls so far: \(transport.count) of \(capCalls)")
