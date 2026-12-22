import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

// decision-router-bench: the OpenRouter decision models against Jev, on the app's element-choice call.
//
//   decision-router-bench --list
//   decision-router-bench --dry-run --run raven,nemotron-decision,pplx,jev [--cases ax01,ax21]   the plan; no key read, no call
//   decision-router-bench --self-test                                                           the whole run over a fake transport
//   VERSAILLES_OPENROUTER_DECISIONS=1 scripts/with-keys.sh decision-router-bench --run raven,nemotron-decision,pplx,jev [--cases …]
//   decision-router-bench --summary
//
// Models (OpenRouter slugs; `or:<slug>` for any other):
//   raven               langchain/raven-1:free
//   nemotron-decision   nvidia/nemotron-3.5-decision-8b:free
//   pplx                perplexity/pplx-decider-flash-v1.3:free
//   jev                 jev-1.16.0 on the TypeSafe API with its own key (VERSAILLES_TYPESAFE_API_KEY): the reference, not through
//                       OpenRouter, so it does not use the OpenRouter ledger. `or:typesafe/jev-1.16` runs it through OpenRouter instead.
//
// One request per case per model, the same two grouped questions `JevOnlyPlanner` sends: `element` (choice over the listed
// options plus `none`) and `exists` (noul). Real: `OpenRouterDecisionProvider` (off unless VERSAILLES_OPENROUTER_DECISIONS=1),
// `URLSessionTransport`. Keys come from the environment by variable NAME (VERSAILLES_OPENROUTER_API_KEY) through
// `EnvironmentSecretStore`; they are never printed, logged or written.
//
// Budget: every request that leaves is written to the shared daily ledger `ledger.jsonl` first (also used by
// `writer-speed-bench --openrouter`); the cap is 48 a day (the free tier allows 50). Requests are 4 s apart (20 a minute), never
// retried, and a model stops at its first HTTP 429.
//
// Pass/fail rule, written before the first call (the app's own acceptance, `JevOnlyPlanner.chosenOption`):
//   the app ACTS on option k when exists ≥ 0.5 AND the choice is k (not `none`) AND its probability/confidence ≥ 0.85.
//   target on the list (gold g):  correct  ⇔ the app acts on g.
//                                 wrong    ⇔ the app acts on another option (the dangerous failure),
//                                 missed   ⇔ the app does not act.
//   no target on the list:        correct  ⇔ the app does not act.   wrong ⇔ it acts (a forced choice).
//   Also recorded: choice-only (ignoring the two guards) and the raw numbers.

let capCalls = 48
let minChoiceConfidence = 0.85
let minExists = 0.5

struct ModelSpec {
    var label: String
    var slug: String
}

func modelSpec(for label: String) -> ModelSpec? {
    switch label {
    case "raven": ModelSpec(label: label, slug: "langchain/raven-1:free")
    case "nemotron-decision": ModelSpec(label: label, slug: "nvidia/nemotron-3.5-decision-8b:free")
    case "pplx": ModelSpec(label: label, slug: "perplexity/pplx-decider-flash-v1.3:free")
    case "jev": ModelSpec(label: label, slug: "jev-1.16.0")
    default: label.hasPrefix("or:") && label.count > 3 ? ModelSpec(label: label, slug: String(label.dropFirst(3))) : nil
    }
}

enum Outcome: String, Codable, Sendable { case correct, missed, wrong, failed }

struct Record: Codable, Sendable {
    var model: String
    var slug: String
    var caseID: String
    var hasTarget: Bool
    var outcome: Outcome
    var choiceOnlyCorrect: Bool
    var choice: String?
    var choiceConfidence: Double?
    var exists: Double?
    var ms: Double
    var failure: String?
    var day: String
}

// MARK: files

func today() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: Date())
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
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self)
}

func scrubbed(_ text: String) -> String {
    let cleaned = text.replacingOccurrences(of: #"(sk|qg-sk|AIza|ts)[-_A-Za-z0-9]{8,}"#, with: "<redacted>", options: .regularExpression)
    return String(cleaned.prefix(160))
}

func ms(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

func fmt(_ value: Double?) -> String {
    guard let value else { return "—" }
    return String(format: "%.0f ms", value)
}

func percentile(_ values: [Double], _ p: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let rank = p * Double(sorted.count - 1)
    let low = Int(rank.rounded(.down)), high = Int(rank.rounded(.up))
    return sorted[low] + (sorted[high] - sorted[low]) * (rank - Double(low))
}

/// The ledger and the logs of one run, in one folder (a temporary one in the self-test).
struct Store: Sendable {
    var dir: String
    var ledger: String { dir + "/ledger.jsonl" }
    var calls: String { dir + "/decision-calls.jsonl" }

    func ensure() { try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }

    func ledgerCountToday() -> Int {
        guard let text = try? String(contentsOfFile: ledger, encoding: .utf8) else { return 0 }
        let marker = "\"day\":\"\(today())\""
        return text.split(separator: "\n").filter { $0.contains(marker) }.count
    }

    func records() -> [Record] {
        guard let text = try? String(contentsOfFile: calls, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap { try? decoder.decode(Record.self, from: Data($0.utf8)) }
    }
}

/// Writes the ledger line, then lets the request leave; refuses past the cap. Wraps the real transport.
final class CountingTransport: HTTPTransport, @unchecked Sendable {
    let base: any HTTPTransport
    let store: Store
    let cap: Int
    private let lock = NSLock()
    private var used: Int
    init(base: any HTTPTransport, store: Store, cap: Int) {
        self.base = base
        self.store = store
        self.cap = cap
        self.used = store.ledgerCountToday()
    }

    var count: Int { lock.withLock { used } }

    private func admit() -> Bool {
        lock.withLock {
            guard used < cap else { return false }
            used += 1
            append(store.ledger, "{\"bench\":\"decision\",\"day\":\"\(today())\"}")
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

    func warmUp(host: String, port: Int) async { await base.warmUp(host: host, port: port) }
}

// MARK: the call and its scoring

func optionKey(_ index: Int) -> String { "e\(index)" }

/// The request `JevOnlyPlanner` builds: app, requested action and a numbered listing as evidence; `element` and `exists`.
func makeRequest(for benchCase: AXCase) -> DecisionRequest {
    let options = benchCase.elements.enumerated().map { ChoiceOption(key: optionKey($0.offset), label: $0.element.display) }
    return DecisionRequest(
        evidence: [
            NamedEvidence(key: "app", value: .text(benchCase.app)),
            NamedEvidence(key: "requested_action", value: .text(benchCase.goal)),
            NamedEvidence(key: "elements", value: .text(options.map { "\($0.key): \($0.label)" }.joined(separator: "\n"))),
        ],
        questions: [
            "element": DecisionQuestion(
                instructions: "Select the single listed option that performs the requested action, or `none` if no listed option does it. Requested action: \"\(benchCase.goal)\"",
                kind: .choice(options: options, allowNone: true)
            ),
            "exists": DecisionQuestion(
                instructions: "At least one listed option performs the requested action: \"\(benchCase.goal)\".",
                kind: .noul
            ),
        ],
        timeout: .seconds(30)
    )
}

/// Applies the written rule to one response. Pure.
func score(_ response: DecisionResponse, for benchCase: AXCase) -> (outcome: Outcome, choiceOnly: Bool, choice: String?, confidence: Double?, exists: Double?) {
    var exists: Double?
    if case let .noul(probability)? = response.answers["exists"] { exists = probability }
    var key: String?
    var confidence: Double?
    if case let .choice(chosen, scores)? = response.answers["element"] {
        key = chosen
        confidence = chosen.flatMap { scores[$0] } ?? scores["none"]
    }
    let hasTarget = benchCase.goldIndex >= 0
    let gold = hasTarget ? optionKey(benchCase.goldIndex) : nil
    let choiceOnly = hasTarget ? key == gold : key == nil
    var actsOn: String?
    if (exists ?? 0) >= minExists, let key, (confidence ?? 0) >= minChoiceConfidence { actsOn = key }
    let outcome: Outcome
    switch (hasTarget, actsOn) {
    case (true, let acted?): outcome = acted == gold ? .correct : .wrong
    case (true, nil): outcome = .missed
    case (false, nil): outcome = .correct
    case (false, _?): outcome = .wrong
    }
    return (outcome, choiceOnly, key, confidence, exists)
}

func failureKind(_ error: Error) -> String {
    guard let error = error as? VersaillesError else { return "other: \(scrubbed(String(describing: error)))" }
    switch error {
    case let .http(status, preview): return "http \(status)" + (status == 429 ? "" : " " + scrubbed(preview))
    case .timeout: return "timeout"
    case let .decoding(message): return message.contains("refused") ? "refusal: \(scrubbed(message))" : "decoding: \(scrubbed(message))"
    case let .network(message): return "network: \(scrubbed(message))"
    case let .providerUnavailable(message): return scrubbed(message)
    default: return scrubbed(String(describing: error))
    }
}

func runCall(_ provider: any DecisionProvider, spec: ModelSpec, benchCase: AXCase, store: Store) async -> Record {
    let started = ContinuousClock.now
    do {
        let response = try await provider.decide(makeRequest(for: benchCase))
        let elapsed = ms(started.duration(to: .now))
        let scored = score(response, for: benchCase)
        return Record(model: spec.label, slug: spec.slug, caseID: benchCase.id, hasTarget: benchCase.goldIndex >= 0, outcome: scored.outcome,
                      choiceOnlyCorrect: scored.choiceOnly, choice: scored.choice, choiceConfidence: scored.confidence, exists: scored.exists,
                      ms: elapsed, failure: nil, day: today())
    } catch {
        return Record(model: spec.label, slug: spec.slug, caseID: benchCase.id, hasTarget: benchCase.goldIndex >= 0, outcome: .failed,
                      choiceOnlyCorrect: false, choice: nil, choiceConfidence: nil, exists: nil, ms: ms(started.duration(to: .now)),
                      failure: failureKind(error), day: today())
    }
}

/// Runs the cases model by model interleaved (case outer, model inner), spaced, never retried, a model stopped at its first 429.
func run(specs: [ModelSpec], cases: [AXCase], store: Store, transport: CountingTransport, environment: [String: String],
         secret: Secret?, spacing: Duration, jevSecret: Secret? = nil, jevTransport: any HTTPTransport = URLSessionTransport(),
         log: (String) -> Void) async -> [Record] {
    store.ensure()
    var providers: [String: any DecisionProvider] = [:]
    for spec in specs {
        if spec.label == "jev" {
            // The reference: the app's own Jev provider on TypeSafe's API, its own key, its own transport (not in the OpenRouter ledger).
            var jev = JevDecisionProvider.Configuration(id: ProviderID(rawValue: "jev"), model: spec.slug, apiKey: jevSecret)
            jev.timeout = .seconds(30)
            providers[spec.label] = JevDecisionProvider(configuration: jev, transport: jevTransport)
            continue
        }
        var configuration = OpenRouterDecisionProvider.Configuration(
            id: ProviderID(rawValue: spec.label), displayName: "OpenRouter \(spec.slug)", model: spec.slug, apiKey: secret,
            extraHeaders: ["X-Title": "Versailles"]
        )
        configuration.timeout = .seconds(30)
        configuration.stateAsMessages = spec.label == "raven" // raven-1 answers 422 to a plain state: it wants a conversation
        if let provider = OpenRouterDecisionProvider.makeIfEnabled(environment: environment, configuration: configuration, transport: transport) {
            providers[spec.label] = provider
        }
    }
    guard providers.count == specs.count else {
        log("the internal switch \(OpenRouterDecisionProvider.enableVariable)=1 is off; nothing was sent")
        return []
    }
    for provider in providers.values.sorted(by: { $0.id.rawValue < $1.id.rawValue }) { await provider.warmUp() }
    // A model on OpenRouter uses the ledger; Jev on TypeSafe does not, so only OpenRouter models stop at the cap.
    var stopped = Set<String>()
    var results: [Record] = []
    var first = true
    for benchCase in cases {
        for spec in specs where !stopped.contains(spec.label) {
            if spec.label != "jev", transport.count >= transport.cap { log("cap reached (\(transport.cap) a day)"); stopped.insert(spec.label); continue }
            guard let provider = providers[spec.label] else { continue }
            if !first, spacing > .zero, spec.label != "jev" || specs.count == 1 { try? await Task.sleep(for: spacing) }
            first = false
            let record = await runCall(provider, spec: spec, benchCase: benchCase, store: store)
            append(store.calls, encode(record))
            results.append(record)
            log("\(spec.label) \(benchCase.id): \(record.outcome.rawValue) choice=\(record.choice ?? "none")@\(record.choiceConfidence.map { String(format: "%.2f", $0) } ?? "—") "
                + "exists=\(record.exists.map { String(format: "%.2f", $0) } ?? "—") \(fmt(record.ms)) \(record.failure ?? "")")
            if record.failure?.hasPrefix("http 429") == true {
                log("\(spec.label): HTTP 429; stopping \(spec.label)")
                stopped.insert(spec.label)
            }
        }
    }
    return results
}

// MARK: summary

func summaryLines(_ records: [Record], ledgerToday: Int) -> [String] {
    var lines = ["calls today (ledger, all OpenRouter benches): \(ledgerToday) of \(capCalls)", ""]
    lines.append("| Modelo | Chamadas | Certos | Errados (agiu errado) | Perdidos (não agiu) | Só a escolha certa | Falhas | Resposta mediana | p90 | pior |")
    lines.append("|---|---|---|---|---|---|---|---|---|---|")
    let order = ["raven", "nemotron-decision", "pplx", "jev"]
    let labels = order + Set(records.map(\.model)).subtracting(order).sorted()
    for label in labels {
        let rows = records.filter { $0.model == label }
        guard !rows.isEmpty else { continue }
        let answered = rows.filter { $0.outcome != .failed }
        let times = answered.map(\.ms)
        lines.append("| \(label) | \(rows.count) | \(rows.filter { $0.outcome == .correct }.count)/\(rows.count) | \(rows.filter { $0.outcome == .wrong }.count) | "
            + "\(rows.filter { $0.outcome == .missed }.count) | \(rows.filter(\.choiceOnlyCorrect).count)/\(rows.count) | \(rows.filter { $0.outcome == .failed }.count) | "
            + "\(fmt(percentile(times, 0.5))) | \(fmt(percentile(times, 0.9))) | \(fmt(times.max())) |")
    }
    lines += ["", "| Caso | Modelo | Resultado | Escolha | Confiança | exists | Tempo | Falha |", "|---|---|---|---|---|---|---|---|"]
    for r in records.sorted(by: { ($0.caseID, $0.model) < ($1.caseID, $1.model) }) {
        lines.append("| \(r.caseID)\(r.hasTarget ? "" : " (sem alvo)") | \(r.model) | \(r.outcome.rawValue) | \(r.choice ?? "none") | "
            + "\(r.choiceConfidence.map { String(format: "%.2f", $0) } ?? "—") | \(r.exists.map { String(format: "%.2f", $0) } ?? "—") | \(fmt(r.ms)) | \(r.failure ?? "") |")
    }
    return lines
}

// MARK: self-test (fake transport; no key, no network)

/// Answers every request from a closure over (model, body).
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    let script: @Sendable (String, [String: Any]) -> (Int, String)
    private let lock = NSLock()
    private(set) var requests = 0
    init(script: @escaping @Sendable (String, [String: Any]) -> (Int, String)) { self.script = script }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        lock.withLock { requests += 1 }
        let body = (try? JSONSerialization.jsonObject(with: request.body ?? Data())) as? [String: Any] ?? [:]
        let (status, text) = script(body["model"] as? String ?? "", body)
        return HTTPResponse(statusCode: status, body: Data(text.utf8))
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish(throwing: VersaillesError.unsupported("no streaming")) }
    }
}

func selfTest() async -> Bool {
    var failures: [String] = []
    func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }
    let enabled = [OpenRouterDecisionProvider.enableVariable: "1"]
    let cases = axCases
    func tempStore() -> Store {
        Store(dir: NSTemporaryDirectory() + "openrouter-selftest-\(UUID().uuidString)")
    }
    @Sendable func answer(choice: String, confidence: Double, exists: Double) -> String {
        "{\"model\":\"m\",\"answers\":{\"element\":{\"type\":\"choice\",\"choice\":\"\(choice)\",\"confidence\":\(confidence)},\"exists\":{\"type\":\"noul\",\"noul\":\(exists)}},\"usage\":{\"input_tokens\":10}}"
    }
    @Sendable func goldKey(_ body: [String: Any]) -> String? {
        var text = ((body["state"] as? [String: Any])?["requested_action"] as? String) ?? ""
        if text.isEmpty, let messages = body["state"] as? [[String: Any]], let content = messages.first?["content"] as? String {
            text = content.split(separator: "\n").first { $0.hasPrefix("requested_action: ") }.map { String($0.dropFirst("requested_action: ".count)) } ?? ""
        }
        guard let found = cases.first(where: { $0.goal == text }) else { return nil }
        return found.goldIndex >= 0 ? optionKey(found.goldIndex) : "none"
    }

    // 1. a perfect model: every case correct; the request has the planner's shape.
    do {
        let store = tempStore()
        let fake = ScriptedTransport { _, body in
            let key = goldKey(body) ?? "none"
            return (200, answer(choice: key, confidence: 0.97, exists: key == "none" ? 0.05 : 0.99))
        }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "raven")!], cases: cases, store: store, transport: transport, environment: enabled,
                                secret: Secret("test-key"), spacing: .zero, log: { _ in })
        check(records.count == 8, "perfect: 8 records, got \(records.count)")
        check(records.allSatisfy { $0.outcome == .correct }, "perfect: all correct")
        check(store.ledgerCountToday() == 8 && fake.requests == 8, "perfect: ledger and requests are 8")
        check(store.records().count == 8, "perfect: log has 8 lines")
        let request = makeRequest(for: cases[0])
        check(Set(request.questions.keys) == ["element", "exists"], "request: two grouped questions")
        check(request.evidence.map(\.key) == ["app", "requested_action", "elements"], "request: evidence keys")
    }

    // 2. a model that always picks e0 with high confidence: the 3 no-target cases are wrong (forced choice), and ax01 is right.
    do {
        let store = tempStore()
        let fake = ScriptedTransport { _, _ in (200, answer(choice: "e0", confidence: 0.99, exists: 0.9)) }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "pplx")!], cases: cases, store: store, transport: transport, environment: enabled,
                                secret: nil, spacing: .zero, log: { _ in })
        check(records.filter { $0.outcome == .wrong && !$0.hasTarget }.count == 3, "forcing model: 3 forced choices")
        check(records.first { $0.caseID == "ax01" }?.outcome == .correct, "forcing model: ax01 correct")
        check(records.first { $0.caseID == "ax03" }?.outcome == .correct, "forcing model: ax03 has gold e0 too")
        let lines = summaryLines(records, ledgerToday: store.ledgerCountToday()).joined(separator: "\n")
        check(lines.contains("| pplx | 8 |"), "summary: row for pplx")
    }

    // 3. the two guards: a low confidence or a low exists means the app does not act (missed on a target, correct without one).
    do {
        let store = tempStore()
        let fake = ScriptedTransport { _, body in
            let key = goldKey(body) ?? "none"
            return (200, answer(choice: key == "none" ? "e0" : key, confidence: 0.8, exists: 0.9))
        }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "raven")!], cases: cases, store: store, transport: transport, environment: enabled,
                                secret: nil, spacing: .zero, log: { _ in })
        check(records.filter { $0.hasTarget }.allSatisfy { $0.outcome == .missed }, "confidence 0.80: targets are missed, not acted on")
        check(records.filter { !$0.hasTarget }.allSatisfy { $0.outcome == .correct }, "confidence 0.80: no-target cases are not acted on")
        check(records.filter { $0.hasTarget }.allSatisfy(\.choiceOnlyCorrect), "confidence 0.80: the raw choice was still right")
    }

    // 4. a 429 stops that model only; a refusal and a decoding error are recorded and do not stop it.
    do {
        let store = tempStore()
        let fake = ScriptedTransport { model, body in
            if model.contains("raven") { return (429, "{\"error\":{\"code\":429,\"message\":\"rate limit\"}}") }
            if goldKey(body) == "e0" { return (200, "{\"model\":\"m\",\"answers\":{\"element\":{\"type\":\"refusal\"},\"exists\":{\"type\":\"noul\",\"noul\":0.9}}}") }
            return (200, "{\"model\":\"m\",\"answers\":{}}")
        }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "raven")!, modelSpec(for: "pplx")!], cases: cases, store: store, transport: transport,
                                environment: enabled, secret: nil, spacing: .zero, log: { _ in })
        check(records.filter { $0.model == "raven" }.count == 1, "429: raven stopped after its first call")
        check(records.first { $0.model == "raven" }?.failure == "http 429", "429: recorded as http 429")
        check(records.filter { $0.model == "pplx" }.count == 8, "429: pplx kept going")
        check(records.contains { $0.failure?.hasPrefix("refusal") == true }, "refusal recorded")
        check(records.contains { $0.failure?.hasPrefix("decoding") == true }, "decoding error recorded")
        check(records.allSatisfy { $0.model == "raven" || $0.outcome == .failed }, "failed answers never count as correct")
    }

    // 5. the daily cap: already 46 spent, so only 2 requests leave; the ledger never passes 48.
    do {
        let store = tempStore()
        store.ensure()
        for _ in 0..<46 { append(store.ledger, "{\"bench\":\"writer\",\"day\":\"\(today())\"}") }
        let fake = ScriptedTransport { _, _ in (200, answer(choice: "e0", confidence: 0.99, exists: 0.9)) }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "raven")!], cases: cases, store: store, transport: transport, environment: enabled,
                                secret: nil, spacing: .zero, log: { _ in })
        check(records.count == 2 && fake.requests == 2, "cap: 2 requests, got \(records.count)/\(fake.requests)")
        check(store.ledgerCountToday() == 48, "cap: ledger ends at 48")
        // yesterday's lines do not count
        let other = tempStore()
        other.ensure()
        append(other.ledger, "{\"bench\":\"writer\",\"day\":\"2000-01-01\"}")
        check(other.ledgerCountToday() == 0, "cap: another day does not count")
    }

    // 7. the Jev reference goes to the TypeSafe URL with its own transport and never touches the OpenRouter ledger.
    do {
        let store = tempStore()
        let openRouterFake = ScriptedTransport { _, _ in (200, "{}") }
        let jevFake = ScriptedTransport { _, body in
            let key = goldKey(body) ?? "none"
            return (200, answer(choice: key, confidence: 0.97, exists: key == "none" ? 0.05 : 0.99))
        }
        let transport = CountingTransport(base: openRouterFake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "jev")!], cases: cases, store: store, transport: transport, environment: [:],
                                secret: nil, spacing: .zero, jevSecret: Secret("test-key"), jevTransport: jevFake, log: { _ in })
        check(records.count == 8 && records.allSatisfy { $0.outcome == .correct }, "jev: 8 correct")
        check(jevFake.requests == 8 && openRouterFake.requests == 0, "jev: only its own transport was used")
        check(store.ledgerCountToday() == 0, "jev: not in the OpenRouter ledger")
    }

    // 6. the switch is off by default: nothing leaves.
    do {
        let store = tempStore()
        let fake = ScriptedTransport { _, _ in (200, "{}") }
        let transport = CountingTransport(base: fake, store: store, cap: capCalls)
        let records = await run(specs: [modelSpec(for: "raven")!], cases: cases, store: store, transport: transport, environment: [:],
                                secret: nil, spacing: .zero, log: { _ in })
        check(records.isEmpty && fake.requests == 0 && store.ledgerCountToday() == 0, "switch off: no request, no ledger line")
    }

    for failure in failures { print("FAIL: \(failure)") }
    print(failures.isEmpty ? "self-test: ok" : "self-test: \(failures.count) failure(s)")
    return failures.isEmpty
}

// MARK: main

let arguments = Array(CommandLine.arguments.dropFirst())
func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let realStore = Store(dir: NSString(string: "~/versailles-data/openrouter-bench").expandingTildeInPath)

if arguments.contains("--list") {
    for c in axCases { print("\(c.id)\t\(c.elements.count) elements\t\(c.goldIndex >= 0 ? "gold e\(c.goldIndex)" : "no target")\t\(c.goal)") }
    exit(0)
}
if arguments.contains("--self-test") {
    exit(await selfTest() ? 0 : 1)
}
if arguments.contains("--summary") {
    print(summaryLines(realStore.records(), ledgerToday: realStore.ledgerCountToday()).joined(separator: "\n"))
    exit(0)
}
guard let modelList = value(after: "--run") else {
    print("usage: decision-router-bench --list | --self-test | --summary | [--dry-run] --run raven,nemotron-decision,pplx,jev [--cases ax01,ax21]")
    exit(64)
}
let selected = value(after: "--cases").map { Set($0.split(separator: ",").map(String.init)) }
let chosenCases = axCases.filter { selected?.contains($0.id) ?? true }
let labels = modelList.split(separator: ",").map(String.init)
let specs = labels.compactMap(modelSpec(for:))
guard specs.count == labels.count else {
    print("unknown model label in \(modelList)")
    exit(64)
}
if arguments.contains("--dry-run") {
    for spec in specs { print("\(spec.label)\t\(spec.slug)\thttps://openrouter.ai/api/v1/decisions\t\(chosenCases.count) cases: \(chosenCases.map(\.id).joined(separator: ","))") }
    print("calls planned: \(specs.count * chosenCases.count); today's ledger: \(realStore.ledgerCountToday()) of \(capCalls); switch \(OpenRouterDecisionProvider.enableVariable): "
        + (OpenRouterDecisionProvider.isEnabled(environment: ProcessInfo.processInfo.environment) ? "on" : "off"))
    exit(0)
}
let environment = ProcessInfo.processInfo.environment
let secret = try? await EnvironmentSecretStore().secret(for: SecretRef(name: "provider.openrouter.apiKey"))
let jevSecret = try? await EnvironmentSecretStore().secret(for: SecretRef(name: "provider.jev.apiKey"))
if specs.contains(where: { $0.label != "jev" }), secret == nil {
    print("VERSAILLES_OPENROUTER_API_KEY is empty or missing; nothing was sent")
    exit(66)
}
if specs.contains(where: { $0.label == "jev" }), jevSecret == nil {
    print("VERSAILLES_TYPESAFE_API_KEY is empty or missing; nothing was sent")
    exit(66)
}
realStore.ensure()
let transport = CountingTransport(base: URLSessionTransport(), store: realStore, cap: capCalls)
_ = await run(specs: specs, cases: chosenCases, store: realStore, transport: transport, environment: environment, secret: secret,
              spacing: .milliseconds(4_000), jevSecret: jevSecret, log: { print($0) })
print("calls today: \(transport.count) of \(capCalls)")
