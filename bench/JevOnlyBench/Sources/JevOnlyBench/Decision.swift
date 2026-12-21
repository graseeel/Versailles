import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

// MARK: - Paid-call accounting

/// A counter that survives processes, so the 40-call budget holds across runs. It never stores content.
final class PaidCounter: @unchecked Sendable {
    let path: String
    let cap: Int
    private let lock = NSLock()

    init(cap: Int) {
        self.cap = cap
        path = NSString(string: "~/versailles-data/jev-only-bench/jev-calls.count").expandingTildeInPath
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
    }

    var used: Int {
        lock.lock(); defer { lock.unlock() }
        return read()
    }

    /// Reserves one call before it is made (a failed call still counts: it was sent). Nil when the cap is reached.
    func reserve() -> Int? {
        lock.lock(); defer { lock.unlock() }
        let current = read()
        guard current < cap else { return nil }
        try? String(current + 1).write(toFile: path, atomically: true, encoding: .utf8)
        return current + 1
    }

    private func read() -> Int {
        (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
    }
}

struct CallRecord: Sendable {
    var number: Int
    var latency: Duration
    var questions: Int
    var options: Int
    var ok: Bool
}

/// Wraps the real Jev: counts every paid call before sending it and refuses past the cap. Warm-up is sent once.
actor CountingDecision: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "jev-counted")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Jev (counted)"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox, .textInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000)

    private let inner: any DecisionProvider
    private let counter: PaidCounter
    private(set) var records: [CallRecord] = []
    private var warmed = false
    private let logPath = NSString(string: "~/versailles-data/jev-only-bench/jev-calls.jsonl").expandingTildeInPath
    var label = ""

    init(inner: any DecisionProvider, counter: PaidCounter) {
        self.inner = inner
        self.counter = counter
    }

    func setLabel(_ value: String) { label = value }

    func warmUp() async {
        guard !warmed else { return }
        warmed = true
        guard let number = counter.reserve() else { return }
        let started = ContinuousClock().now
        await inner.warmUp()
        append(CallRecord(number: number, latency: started.duration(to: ContinuousClock().now), questions: 1, options: 0, ok: true), kind: "warmup")
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        guard let number = counter.reserve() else {
            throw VersaillesError.unsupported("paid-call cap reached (\(counter.cap)); no call was sent")
        }
        let started = ContinuousClock().now
        let options: Int = {
            if case let .choice(options, _)? = request.questions["element"]?.kind { return options.count }
            return 0
        }()
        do {
            let response = try await inner.decide(request)
            append(CallRecord(number: number, latency: started.duration(to: ContinuousClock().now), questions: request.questions.count, options: options, ok: true), kind: "decide")
            return response
        } catch {
            append(CallRecord(number: number, latency: started.duration(to: ContinuousClock().now), questions: request.questions.count, options: options, ok: false), kind: "decide")
            throw error
        }
    }

    private func append(_ record: CallRecord, kind: String) {
        records.append(record)
        let line = "{\"n\":\(record.number),\"kind\":\"\(kind)\",\"label\":\"\(label)\",\"ms\":\(String(format: "%.1f", ms(record.latency))),\"questions\":\(record.questions),\"options\":\(record.options),\"ok\":\(record.ok)}\n"
        if let data = line.data(using: .utf8) {
            if let handle = FileHandle(forWritingAtPath: logPath) {
                handle.seekToEndOfFile(); handle.write(data); try? handle.close()
            } else {
                try? data.write(to: URL(fileURLWithPath: logPath))
            }
        }
    }
}

// MARK: - Offline stand-in (no network, no cost)

/// Answers like a Jev that is always right about the synthetic pages, after a fixed delay. It checks the
/// logic of the loop and the cost of everything that is not the network; it says nothing about accuracy.
actor OracleDecision: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "oracle")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Oracle (offline)"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox, .textInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000)

    private let delay: Duration
    private(set) var calls = 0

    init(delay: Duration) { self.delay = delay }

    func warmUp() async {}

    private static func needle(for requested: String) -> String? {
        let text = requested.lowercased()
        if text.contains("primeiro v") { return "lofi hip hop radio" }
        if text.contains("nova nota") { return "Nova nota" }
        if text.contains("primeiro resultado") { return "Climatempo" }
        if text.contains("entrar") { return "Entrar" }
        return nil
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        calls += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        var requested = ""
        for evidence in request.evidence where evidence.key == "requested_action" {
            if case let .text(text) = evidence.value { requested = text }
        }
        let needle = Self.needle(for: requested)
        var answers: [String: DecisionAnswer] = [:]
        var found = false
        if case let .choice(options, _)? = request.questions["element"]?.kind {
            let key = needle.flatMap { needle in options.first(where: { $0.label.contains(needle) })?.key }
            found = key != nil
            answers["element"] = .choice(key: key ?? "none", scores: [key ?? "none": 0.97])
        }
        if case let .choice(options, _)? = request.questions["shortcut"]?.kind {
            let text = requested.lowercased()
            let label: String? = text.contains("fecha") && text.contains("aba") ? "close the current tab" : nil
            let key = label.flatMap { label in options.first(where: { $0.label.contains(label) })?.key }
            answers["shortcut"] = .choice(key: key ?? "none", scores: [key ?? "none": 0.97])
        }
        if request.questions["exists"] != nil { answers["exists"] = .noul(found ? 0.99 : 0.05) }
        if request.questions["compose"] != nil {
            let composes = requested.lowercased().contains("lista de compras") || requested.lowercased().contains("resume")
            answers["compose"] = .noul(composes ? 0.95 : 0.03)
        }
        return DecisionResponse(answers: answers, usage: DecisionUsage(model: "oracle", inputTokens: 0, latency: delay, estimatedCostUSD: 0))
    }
}
