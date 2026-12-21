import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// textgen-bench: time to the FIRST WORD and cost of short-text generation, measured from this machine.
//
//   textgen-bench --list
//   textgen-bench --screen [--only a,b]          3 calls per candidate (1 cold connection + 2 warm)
//   textgen-bench --run a,b [--calls 20]         top each label up to N calls in total (counting the logged ones)
//   textgen-bench --summary                      table from the log
//
// Rules this tool enforces on itself (orchestrator, 20/12/2026): synthetic prompts only; at most 150 calls and
// US$ 0.15 in total (persistent log, checked before every call); keys are read from the environment by variable
// NAME (run it through scripts/with-keys.sh) and are never printed, logged or written anywhere. Output is numbers
// plus a short error text (with any key scrubbed); the generated text goes only to the data folder, never to the repo.
//
// "First word" = the first streamed chunk that carries a non-blank piece of the answer (reasoning/thinking text
// does not count). Timing starts right before the request leaves and uses the arrival time of each network chunk
// (URLSession data delegate), not an async line iterator, so no buffering hides or adds delay.

enum Family: String, Codable, Sendable { case openAI, gemini }

struct Candidate: Sendable {
    var label: String
    var family: Family
    var baseURL: String
    var model: String
    var keyEnv: String
    /// JSON object merged into the request body (deep merge for `generationConfig`).
    var extraBodyJSON: String = "{}"
    /// USD per million tokens. `list` = provider's list price; `proxy` = another provider's price for the same model.
    var priceIn: Double
    var priceOut: Double
    var priceNote: String
    var maxTokens: Int = 220
    /// OpenRouter returns the exact billed cost in `usage.cost`.
    var reportsCost = false
}

let openRouter = "https://openrouter.ai/api/v1"
let quebraGalho = "https://api.quebragalho.dev/v1"
let geminiBase = "https://generativelanguage.googleapis.com/v1beta"

func route(_ provider: String) -> String {
    "{\"provider\":{\"order\":[\"\(provider)\"],\"allow_fallbacks\":false},\"usage\":{\"include\":true},\"reasoning\":{\"effort\":\"low\"}}"
}
func routeNoReasoning(_ provider: String) -> String {
    "{\"provider\":{\"order\":[\"\(provider)\"],\"allow_fallbacks\":false},\"usage\":{\"include\":true}}"
}

let candidates: [Candidate] = [
    // Google Gemini API, direct (the app already supports it).
    Candidate(label: "gemini-3.5-flash-lite", family: .gemini, baseURL: geminiBase, model: "gemini-3.5-flash-lite",
              keyEnv: "VERSAILLES_GEMINI_API_KEY", priceIn: 0.30, priceOut: 2.50, priceNote: "list (AI Studio standard)"),
    Candidate(label: "gemini-3.1-flash-lite", family: .gemini, baseURL: geminiBase, model: "gemini-3.1-flash-lite",
              keyEnv: "VERSAILLES_GEMINI_API_KEY", priceIn: 0.25, priceOut: 1.50, priceNote: "list (AI Studio standard)"),
    Candidate(label: "gemini-2.5-flash-lite", family: .gemini, baseURL: geminiBase, model: "gemini-2.5-flash-lite",
              keyEnv: "VERSAILLES_GEMINI_API_KEY",
              extraBodyJSON: "{\"generationConfig\":{\"thinkingConfig\":{\"thinkingBudget\":0}}}",
              priceIn: 0.10, priceOut: 0.40, priceNote: "list (AI Studio standard)"),
    Candidate(label: "gemini-4-hydrogen", family: .gemini, baseURL: geminiBase, model: "gemini-4-hydrogen",
              keyEnv: "VERSAILLES_GEMINI_API_KEY", priceIn: 0.30, priceOut: 2.50, priceNote: "unknown price (guard: the highest Gemini lite price)"),
    Candidate(label: "gemini-4-helium", family: .gemini, baseURL: geminiBase, model: "gemini-4-helium",
              keyEnv: "VERSAILLES_GEMINI_API_KEY", priceIn: 0.30, priceOut: 2.50, priceNote: "unknown price (guard: the highest Gemini lite price)"),
    Candidate(label: "gemma-4-26b-a4b (Gemini API)", family: .gemini, baseURL: geminiBase, model: "gemma-4-26b-a4b-it",
              keyEnv: "VERSAILLES_GEMINI_API_KEY", priceIn: 0.15, priceOut: 0.60, priceNote: "proxy (Vertex price on OpenRouter)"),
    // QuebraGalho (OpenAI-compatible; the app already supports it). Prices are proxies from OpenRouter.
    Candidate(label: "qg muse-ember-1.1 (reasoning low)", family: .openAI, baseURL: quebraGalho, model: "muse-ember-1.1",
              keyEnv: "VERSAILLES_QUEBRAGALHO_API_KEY", extraBodyJSON: "{\"reasoning_effort\":\"low\"}",
              priceIn: 0.07, priceOut: 0.35, priceNote: "proxy (OpenRouter, Meta)", maxTokens: 400),
    Candidate(label: "qg mistral-5-nano", family: .openAI, baseURL: quebraGalho, model: "mistral-5-nano",
              keyEnv: "VERSAILLES_QUEBRAGALHO_API_KEY", priceIn: 0.052, priceOut: 0.15, priceNote: "proxy (OpenRouter, Mistral)"),
    Candidate(label: "qg gpt-6-luna", family: .openAI, baseURL: quebraGalho, model: "gpt-6-luna",
              keyEnv: "VERSAILLES_QUEBRAGALHO_API_KEY", priceIn: 0.10, priceOut: 0.50, priceNote: "proxy (OpenRouter, OpenAI)", maxTokens: 400),
    Candidate(label: "qg qwen4-35b-a3b", family: .openAI, baseURL: quebraGalho, model: "qwen4-35b-a3b",
              keyEnv: "VERSAILLES_QUEBRAGALHO_API_KEY", priceIn: 0.06, priceOut: 0.36, priceNote: "proxy (OpenRouter)", maxTokens: 400),
    Candidate(label: "qg claude-haiku-5.5", family: .openAI, baseURL: quebraGalho, model: "claude-haiku-5.5",
              keyEnv: "VERSAILLES_QUEBRAGALHO_API_KEY", priceIn: 0.10, priceOut: 0.50, priceNote: "proxy (OpenRouter, Anthropic)"),
    // OpenRouter, forced onto low-latency providers (no fallback, so a number is that provider's).
    Candidate(label: "or groq gpt-oss-20b (low)", family: .openAI, baseURL: openRouter, model: "openai/gpt-oss-20b",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: route("Groq"),
              priceIn: 0.17, priceOut: 0.36, priceNote: "list (OpenRouter, Groq)", maxTokens: 400, reportsCost: true),
    Candidate(label: "or cerebras gpt-oss-120b (low)", family: .openAI, baseURL: openRouter, model: "openai/gpt-oss-120b",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: route("Cerebras"),
              priceIn: 0.35, priceOut: 0.75, priceNote: "list (OpenRouter, Cerebras)", maxTokens: 400, reportsCost: true),
    Candidate(label: "or sambanova gpt-oss-120b (low)", family: .openAI, baseURL: openRouter, model: "openai/gpt-oss-120b",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: route("SambaNova"),
              priceIn: 0.14, priceOut: 0.95, priceNote: "list (OpenRouter, SambaNova)", maxTokens: 400, reportsCost: true),
    Candidate(label: "or groq llama-3.1-8b", family: .openAI, baseURL: openRouter, model: "meta-llama/llama-3.1-8b-instruct",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: routeNoReasoning("Groq"),
              priceIn: 0.05, priceOut: 0.08, priceNote: "list (OpenRouter, Groq)", reportsCost: true),
    Candidate(label: "or fireworks nemotron-3.5-lightning", family: .openAI, baseURL: openRouter, model: "nvidia/nemotron-3.5-lightning",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: routeNoReasoning("Fireworks"),
              priceIn: 0.05, priceOut: 0.20, priceNote: "list (OpenRouter, Fireworks)", maxTokens: 400, reportsCost: true),
    Candidate(label: "or cloudflare gemma-4-26b-a4b", family: .openAI, baseURL: openRouter, model: "google/gemma-4-26b-a4b-it",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: routeNoReasoning("Cloudflare"),
              priceIn: 0.10, priceOut: 0.30, priceNote: "list (OpenRouter, Cloudflare)", reportsCost: true),
    Candidate(label: "or mistral ministral-3b", family: .openAI, baseURL: openRouter, model: "mistralai/ministral-3b-2512",
              keyEnv: "VERSAILLES_OPENROUTER_API_KEY", extraBodyJSON: routeNoReasoning("Mistral"),
              priceIn: 0.10, priceOut: 0.10, priceNote: "list (OpenRouter, Mistral)", reportsCost: true),
]

let systemText = "Você escreve texto curto que será digitado na tela da pessoa. Responda só com o texto pedido, sem introdução, sem comentários e sem markdown."
let userText = "Escreva uma lista de compras de supermercado com 10 itens, um item por linha, sem numeração."

let capCalls = 150
let capUSD = 0.15
let dataDir = NSString(string: "~/versailles-data/jev-only-bench").expandingTildeInPath
let logPath = dataDir + "/textgen-calls.jsonl"
let samplesPath = dataDir + "/textgen-samples.txt"

struct CallRecord: Codable, Sendable {
    var textgen = true
    var label: String
    var call: Int
    var cold: Bool
    var status: Int
    var ttfbMs: Double?
    var ttfwMs: Double?
    var totalMs: Double?
    var inTokens: Int?
    var outTokens: Int?
    var reasoningTokens: Int?
    var chars: Int
    var proto: String?
    var reused: Bool?
    var connectMs: Double?
    var costUSD: Double
    var costSource: String
    var error: String?

    enum CodingKeys: String, CodingKey {
        case textgen, label, call, cold, status
        case ttfbMs = "ttfb_ms", ttfwMs = "ttfw_ms", totalMs = "total_ms"
        case inTokens = "in_tokens", outTokens = "out_tokens", reasoningTokens = "reasoning_tokens"
        case chars, proto = "protocol", reused, connectMs = "connect_ms"
        case costUSD = "cost_usd", costSource = "cost_source", error
    }
}

// MARK: log + budget

func readLog() -> [CallRecord] {
    guard let text = try? String(contentsOfFile: logPath, encoding: .utf8) else { return [] }
    let decoder = JSONDecoder()
    return text.split(separator: "\n").compactMap { try? decoder.decode(CallRecord.self, from: Data($0.utf8)) }
}

func appendLog(_ record: CallRecord) {
    try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(record), var line = String(data: data, encoding: .utf8) else { return }
    line += "\n"
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

func spent() -> (calls: Int, usd: Double) {
    let rows = readLog()
    return (rows.count, rows.reduce(0) { $0 + $1.costUSD })
}

// MARK: one streamed call

final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let clock = ContinuousClock()
    let family: Family
    private var continuation: CheckedContinuation<Void, Never>?
    private var started = ContinuousClock.now
    private(set) var headersAt: ContinuousClock.Instant?
    private(set) var firstContentAt: ContinuousClock.Instant?
    private(set) var endedAt: ContinuousClock.Instant?
    private(set) var status = 0
    private(set) var text = ""
    private(set) var inTokens: Int?
    private(set) var outTokens: Int?
    private(set) var reasoningTokens: Int?
    private(set) var reportedCost: Double?
    private(set) var streamError: String?
    private(set) var errorBody = Data()
    private(set) var transportError: String?
    private(set) var metrics: URLSessionTaskMetrics?
    private var buffer = Data()

    init(family: Family) { self.family = family }

    var startedAt: ContinuousClock.Instant { lock.lock(); defer { lock.unlock() }; return started }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        headersAt = nil; firstContentAt = nil; endedAt = nil; status = 0; text = ""
        inTokens = nil; outTokens = nil; reasoningTokens = nil; reportedCost = nil; streamError = nil
        errorBody = Data(); transportError = nil; metrics = nil; buffer = Data()
    }

    func run(_ task: URLSessionDataTask) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            self.continuation = continuation
            started = clock.now
            lock.unlock()
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let now = clock.now
        lock.lock()
        headersAt = now
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let now = clock.now
        lock.lock(); defer { lock.unlock() }
        if status != 200 {
            if errorBody.count < 600 { errorBody.append(data.prefix(600 - errorBody.count)) }
            return
        }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  line.hasPrefix("data:") else { continue }
            handle(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces), at: now)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        lock.lock(); self.metrics = metrics; lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let now = clock.now
        lock.lock()
        endedAt = now
        if let error { transportError = (error as NSError).localizedDescription }
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }

    // Called with the lock held.
    private func handle(_ payload: String, at now: ContinuousClock.Instant) {
        guard payload != "[DONE]", let object = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any] else { return }
        if let error = object["error"] as? [String: Any] {
            streamError = (error["message"] as? String) ?? "stream error"
            return
        }
        func piece(_ value: String) {
            guard !value.isEmpty else { return }
            text += value
            if firstContentAt == nil, value.contains(where: { !$0.isWhitespace }) { firstContentAt = now }
        }
        switch family {
        case .openAI:
            if let choices = object["choices"] as? [[String: Any]], let delta = choices.first?["delta"] as? [String: Any],
               let content = delta["content"] as? String { piece(content) }
            if let usage = object["usage"] as? [String: Any] {
                inTokens = usage["prompt_tokens"] as? Int
                outTokens = usage["completion_tokens"] as? Int
                reasoningTokens = (usage["completion_tokens_details"] as? [String: Any])?["reasoning_tokens"] as? Int
                reportedCost = usage["cost"] as? Double
            }
        case .gemini:
            if let candidates = object["candidates"] as? [[String: Any]],
               let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] {
                for part in parts where (part["thought"] as? Bool) != true {
                    if let value = part["text"] as? String { piece(value) }
                }
            }
            if let usage = object["usageMetadata"] as? [String: Any] {
                inTokens = usage["promptTokenCount"] as? Int
                outTokens = usage["candidatesTokenCount"] as? Int
                reasoningTokens = usage["thoughtsTokenCount"] as? Int
            }
        }
    }
}

func deepMerge(_ base: inout [String: Any], _ extra: [String: Any]) {
    for (key, value) in extra {
        if let inner = value as? [String: Any], var existing = base[key] as? [String: Any] {
            deepMerge(&existing, inner)
            base[key] = existing
        } else {
            base[key] = value
        }
    }
}

func makeRequest(_ c: Candidate, key: String) -> URLRequest? {
    var body: [String: Any]
    var request: URLRequest
    switch c.family {
    case .openAI:
        guard let url = URL(string: c.baseURL + "/chat/completions") else { return nil }
        request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        body = [
            "model": c.model,
            "messages": [["role": "system", "content": systemText], ["role": "user", "content": userText]],
            "stream": true, "stream_options": ["include_usage": true],
            "max_tokens": c.maxTokens, "temperature": 0.3,
        ]
    case .gemini:
        guard let url = URL(string: "\(c.baseURL)/models/\(c.model):streamGenerateContent?alt=sse") else { return nil }
        request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        body = [
            "systemInstruction": ["parts": [["text": systemText]]],
            "contents": [["role": "user", "parts": [["text": userText]]]],
            "generationConfig": ["maxOutputTokens": c.maxTokens, "temperature": 0.3],
        ]
    }
    if let extra = (try? JSONSerialization.jsonObject(with: Data(c.extraBodyJSON.utf8))) as? [String: Any] { deepMerge(&body, extra) }
    guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
    request.httpMethod = "POST"
    request.httpBody = data
    request.timeoutInterval = 40
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    return request
}

func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }

func scrub(_ text: String, key: String) -> String {
    var out = key.isEmpty ? text : text.replacingOccurrences(of: key, with: "***")
    out = out.replacingOccurrences(of: "\n", with: " ")
    return String(out.prefix(160))
}

func perform(_ c: Candidate, session: URLSession, collector: Collector, key: String, index: Int, cold: Bool) async -> CallRecord {
    var record = CallRecord(label: c.label, call: index, cold: cold, status: 0, chars: 0, costUSD: 0, costSource: "none")
    guard let request = makeRequest(c, key: key) else { record.error = "could not build request"; return record }
    collector.reset()
    let task = session.dataTask(with: request)
    await collector.run(task)
    let start = collector.startedAt
    record.status = collector.status
    record.ttfbMs = collector.headersAt.map { ms(start.duration(to: $0)) }
    record.ttfwMs = collector.firstContentAt.map { ms(start.duration(to: $0)) }
    record.totalMs = collector.endedAt.map { ms(start.duration(to: $0)) }
    record.inTokens = collector.inTokens
    record.outTokens = collector.outTokens
    record.reasoningTokens = collector.reasoningTokens
    record.chars = collector.text.count
    if let transaction = collector.metrics?.transactionMetrics.last {
        record.proto = transaction.networkProtocolName
        record.reused = transaction.isReusedConnection
        if !transaction.isReusedConnection, let begin = transaction.fetchStartDate,
           let end = transaction.secureConnectionEndDate ?? transaction.connectEndDate {
            record.connectMs = end.timeIntervalSince(begin) * 1000
        }
    }
    if collector.status != 200 {
        let body = String(data: collector.errorBody, encoding: .utf8) ?? ""
        record.error = "http \(collector.status): " + scrub(body, key: key)
    } else if let streamError = collector.streamError {
        record.error = "stream: " + scrub(streamError, key: key)
    } else if let transportError = collector.transportError {
        record.error = "transport: " + scrub(transportError, key: key)
    } else if collector.firstContentAt == nil {
        record.error = "no text in the answer"
    }
    // Cost: exact when the provider reports it; otherwise tokens x price (a guard value when usage is missing).
    let tokensIn = Double(collector.inTokens ?? 120)
    var tokensOut = Double(collector.outTokens ?? c.maxTokens)
    if c.family == .gemini { tokensOut += Double(collector.reasoningTokens ?? 0) }
    if collector.status != 200 {
        record.costUSD = 0; record.costSource = "not billed (failed request)"
    } else if let exact = collector.reportedCost {
        record.costUSD = exact; record.costSource = "reported"
    } else {
        record.costUSD = (tokensIn * c.priceIn + tokensOut * c.priceOut) / 1e6
        record.costSource = collector.inTokens == nil ? "guard" : "tokens x price (\(c.priceNote))"
    }
    if record.error == nil, !collector.text.isEmpty {
        let existing = (try? String(contentsOfFile: samplesPath, encoding: .utf8)) ?? ""
        if !existing.contains("## \(c.label)\n") {
            let entry = "## \(c.label)\n\(collector.text)\n\n"
            try? (existing + entry).write(toFile: samplesPath, atomically: true, encoding: .utf8)
        }
    }
    return record
}

// MARK: commands

func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
}
func num(_ value: Double, _ digits: Int = 0) -> String { value.isNaN ? "-" : String(format: "%.\(digits)f", value) }

func printSummary() {
    let rows = readLog()
    var order: [String] = []
    for row in rows where !order.contains(row.label) { order.append(row.label) }
    struct Line { var text: String; var key: Double }
    var lines: [Line] = []
    var markdown: [String] = [
        "| Candidato | Chamadas (ok) | 1ª palavra, conexão fria | 1ª palavra quente p50 / p95 (mín–máx) | Lista completa p50 | Tokens de saída | US$ por chamada | US$ por 1.000 chamadas | Protocolo |",
        "|---|---|---|---|---|---|---|---|---|",
    ]
    var markdownRows: [(Double, String)] = []
    for label in order {
        let mine = rows.filter { $0.label == label }
        let ok = mine.filter { $0.error == nil && $0.ttfwMs != nil }
        let warm = ok.filter { !$0.cold }.compactMap(\.ttfwMs)
        let cold = ok.filter(\.cold).compactMap(\.ttfwMs)
        let totals = ok.filter { !$0.cold }.compactMap(\.totalMs)
        let outs = ok.compactMap { $0.outTokens.map(Double.init) }
        let cost = ok.isEmpty ? Double.nan : ok.reduce(0) { $0 + $1.costUSD } / Double(ok.count)
        let proto = Set(mine.compactMap(\.proto)).sorted().joined(separator: "/")
        let failures = mine.count - ok.count
        let p50 = percentile(warm, 0.5), p95 = percentile(warm, 0.95)
        let text = String(format: "%-38@ n=%2d ok=%2d | cold %5@ | warm p50 %5@ p95 %5@ min %5@ max %5@ | total p50 %5@ | out tok %4@ | $/call %@ | %@",
                          label as NSString, mine.count, ok.count, num(percentile(cold, 0.5)) as NSString, num(p50) as NSString, num(p95) as NSString,
                          num(warm.min() ?? .nan) as NSString, num(warm.max() ?? .nan) as NSString, num(percentile(totals, 0.5)) as NSString,
                          num(percentile(outs, 0.5)) as NSString, (cost.isNaN ? "-" : String(format: "%.6f", cost)) as NSString, proto as NSString)
        lines.append(Line(text: text + (failures > 0 ? "  [\(failures) failed]" : ""), key: p50.isNaN ? .infinity : p50))
        let md = "| \(label) | \(mine.count) (\(ok.count)) | \(num(percentile(cold, 0.5))) ms | **\(num(p50)) / \(num(p95)) ms** (\(num(warm.min() ?? .nan))–\(num(warm.max() ?? .nan))) | \(num(percentile(totals, 0.5))) ms | \(num(percentile(outs, 0.5))) | \(cost.isNaN ? "-" : String(format: "%.6f", cost)) | \(cost.isNaN ? "-" : String(format: "%.3f", cost * 1000)) | \(proto) |"
        markdownRows.append((p50.isNaN ? .infinity : p50, md))
    }
    for line in lines.sorted(by: { $0.key < $1.key }) { print(line.text) }
    markdown += markdownRows.sorted { $0.0 < $1.0 }.map(\.1)
    try? (markdown.joined(separator: "\n") + "\n").write(toFile: dataDir + "/textgen-summary.md", atomically: true, encoding: .utf8)
    let total = spent()
    print(String(format: "\nlog: %d calls, US$ %.5f spent (caps: %d calls, US$ %.2f). Table written to ~/versailles-data/jev-only-bench/textgen-summary.md", total.calls, total.usd, capCalls, capUSD))
}

func runCalls(_ c: Candidate, count: Int, gapMs: Int, stopOnFirstError: Bool) async {
    guard let key = ProcessInfo.processInfo.environment[c.keyEnv], !key.isEmpty else {
        print("skip \(c.label): no \(c.keyEnv) in the environment (run through scripts/with-keys.sh)")
        return
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = 40
    let collector = Collector(family: c.family)
    let session = URLSession(configuration: configuration, delegate: collector, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let already = readLog().filter { $0.label == c.label }.count
    for offset in 0..<count {
        let total = spent()
        if total.calls >= capCalls { print("STOP: call cap \(capCalls) reached"); return }
        if total.usd >= capUSD { print("STOP: cost cap US$ \(capUSD) reached"); return }
        let record = await perform(c, session: session, collector: collector, key: key, index: already + offset, cold: offset == 0)
        appendLog(record)
        let status = record.error == nil ? "ok " : "ERR"
        print(String(format: "%@ %-38@ #%2d %@ http %3d | 1st word %5@ ms | total %5@ ms | tok %@/%@ (reasoning %@) | $%.6f%@",
                     status as NSString, c.label as NSString, record.call, (record.cold ? "cold" : "warm") as NSString, record.status,
                     num(record.ttfwMs ?? .nan) as NSString, num(record.totalMs ?? .nan) as NSString,
                     (record.inTokens.map(String.init) ?? "?") as NSString, (record.outTokens.map(String.init) ?? "?") as NSString,
                     (record.reasoningTokens.map(String.init) ?? "-") as NSString, record.costUSD,
                     (record.error.map { "  <- " + $0 } ?? "") as NSString))
        if record.error != nil, stopOnFirstError { print("  (stopping this candidate to save the budget)"); return }
        try? await Task.sleep(for: .milliseconds(gapMs))
    }
}

@main
enum TextGenBench {
    static func main() async {
        let arguments = CommandLine.arguments
        func option(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        let only = option("--only").map { Set($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) }
        let gap = Int(option("--gap-ms") ?? "") ?? 600
        if arguments.contains("--list") {
            for c in candidates { print("\(c.label)  [\(c.family.rawValue)] \(c.model)  key:\(c.keyEnv)  price in/out \(c.priceIn)/\(c.priceOut) \(c.priceNote)") }
            return
        }
        if arguments.contains("--summary") { printSummary(); return }
        if arguments.contains("--screen") {
            let selected = candidates.filter { only == nil || only!.contains($0.label) }
            for c in selected { await runCalls(c, count: 3, gapMs: gap, stopOnFirstError: true) }
            printSummary()
            return
        }
        if let list = option("--run") {
            let total = Int(option("--calls") ?? "") ?? 20
            let labels = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            for label in labels {
                guard let c = candidates.first(where: { $0.label == label }) else { print("unknown label: \(label)"); continue }
                let have = readLog().filter { $0.label == label }.count
                let need = max(0, total - have)
                print("\(label): \(have) logged, \(need) to run")
                if need > 0 { await runCalls(c, count: need, gapMs: gap, stopOnFirstError: false) }
            }
            printSummary()
            return
        }
        print("usage: textgen-bench --list | --screen [--only a,b] | --run a,b [--calls 20] | --summary")
    }
}
