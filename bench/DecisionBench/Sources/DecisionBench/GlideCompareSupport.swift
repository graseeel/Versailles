import Foundation

let glideProviderOrder = ["gemini", "jev", "glide"]
let glideGlobalCallLimit = 3000
let glideMaxRetries = 2
let glideWarmupsPerProvider = 3
let glideGroupingCaseCount = 24
let glideGroupingWarmupCalls = 18
let glideRetryAfterCapSeconds = 30.0

struct GlideCallPlan: Equatable {
    let primaryMeasured: Int
    let primaryWarmups: Int
    let groupingMeasured: Int
    let groupingWarmups: Int

    var nominal: Int { primaryMeasured + primaryWarmups + groupingMeasured + groupingWarmups }
    var maximumWithTwoRetries: Int { nominal * (glideMaxRetries + 1) }

    static let `default` = GlideCallPlan(primaryMeasured: (70 + 50 + 72 + 15) * 3,
                                         primaryWarmups: 4 * glideWarmupsPerProvider * 3,
                                         groupingMeasured: glideGroupingCaseCount * 3 * 4,
                                         groupingWarmups: glideGroupingWarmupCalls)
}

func glideRunID(_ date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
    return "\(formatter.string(from: date))-\(UUID().uuidString.prefix(8))"
}

struct GlideCallBudget {
    private(set) var used = 0
    private(set) var blocked = false
    let limit: Int

    init(limit: Int = glideGlobalCallLimit) {
        self.limit = limit
    }

    var remaining: Int { max(0, limit - used) }

    mutating func reserve() -> Bool {
        guard used < limit else { blocked = true; return false }
        used += 1
        return true
    }
}

actor GlideCallBudgetActor {
    private var budget: GlideCallBudget
    private var blocked = false

    init(limit: Int = glideGlobalCallLimit) {
        budget = GlideCallBudget(limit: limit)
    }

    func reserve() -> Bool {
        let reserved = budget.reserve()
        if !reserved { blocked = true }
        return reserved
    }

    func snapshot() -> (used: Int, limit: Int, remaining: Int, blocked: Bool) {
        (budget.used, budget.limit, budget.remaining, blocked)
    }
}

func glideNearestRank(_ values: [Double], percentile: Double) -> Double? {
    guard !values.isEmpty, percentile > 0, percentile <= 100 else { return nil }
    let rank = Int(ceil(percentile / 100.0 * Double(values.count)))
    return values.sorted()[max(0, min(values.count - 1, rank - 1))]
}

func glideShouldRetry(_ result: BenchResult, attempt: Int, maxRetries: Int = glideMaxRetries) -> Bool {
    guard attempt < maxRetries, !result.ok else { return false }
    if result.failureKind == "transport" { return true }
    guard result.failureKind == "api" else { return false }
    return [408, 425, 429].contains(result.httpStatus) || (500...599).contains(result.httpStatus)
}

func glideParseRetryAfter(_ value: String?) -> (seconds: Double?, date: Date?) {
    guard let value else { return (nil, nil) }
    if let seconds = Double(value), seconds.isFinite { return (max(0, seconds), nil) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return (nil, formatter.date(from: value))
}

func glideRetryDelay(retryAfter: Double?, retryAfterDate: Date? = nil, retryIndex: Int,
                     now: Date = Date(), capSeconds: Double = 30) -> Duration {
    let seconds: Double
    if let retryAfter, retryAfter.isFinite {
        seconds = max(0, retryAfter)
    } else if let retryAfterDate {
        seconds = max(0, retryAfterDate.timeIntervalSince(now))
    } else {
        seconds = pow(2.0, Double(max(0, retryIndex - 1)))
    }
    return .milliseconds(Int(min(capSeconds, seconds) * 1000))
}

func glideMilliseconds(from start: ContinuousClock.Instant) -> Double {
    let elapsed = ContinuousClock.now - start
    return Double(elapsed.components.seconds) * 1000.0
        + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
}

func glideRedactedError(_ text: String) -> String {
    var output = text
    let patterns = [
        #"(?i)(api[-_ ]?key|authorization|bearer|token|secret|password)\s*[:=]\s*[^\s,;]+"#,
        #"(?i)bearer\s+[A-Za-z0-9._~+/-]+"#,
        #"(?:sk|pk|key|token|secret)-[A-Za-z0-9._~+/-]{6,}"#,
        #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#,
        #"https?://[^\s]+"#
    ]
    for pattern in patterns {
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: "[redacted]")
        }
    }
    return String(output.prefix(300))
}

struct GlideMetricAccumulator {
    private(set) var cases = 0
    private(set) var correct = 0
    private(set) var validAnswers = 0
    private(set) var terminalAPICases = 0
    private(set) var transportErrorCases = 0
    private(set) var terminalResponseCases = 0
    private(set) var localErrorCases = 0
    private(set) var budgetBlockedCases = 0
    private(set) var successfulLatencies: [Double] = []
    private(set) var inputTokens = 0
    private(set) var outputTokens = 0

    mutating func addCase(correct: Bool, result: BenchResult, localError: Bool = false, budgetBlocked: Bool = false) {
        cases += 1
        if result.ok {
            validAnswers += 1
            if correct { self.correct += 1 }
            if result.latencyMs.isFinite, result.latencyMs >= 0 { successfulLatencies.append(result.latencyMs) }
        } else {
            if localError || result.failureKind == "local" { localErrorCases += 1 }
            if budgetBlocked || result.failureKind == "budget" { budgetBlockedCases += 1 }
            switch result.failureKind {
            case "transport": transportErrorCases += 1
            case "api":
                terminalAPICases += 1
            case "response": terminalResponseCases += 1
            default: break
            }
        }
    }

    mutating func addUsage(input: Int, output: Int) {
        inputTokens += input
        outputTokens += output
    }

    func summary(inputPricePerMillion: Double, outputPricePerMillion: Double = 0) -> [String: Any] {
        let p50 = glideNearestRank(successfulLatencies, percentile: 50)
        let p95 = glideNearestRank(successfulLatencies, percentile: 95)
        return [
            "cases": cases,
            "correct": correct,
            "valid_answers": validAnswers,
            "accuracy": validAnswers > 0 ? Double(correct) / Double(validAnswers) : 0,
            "operational_success_rate": cases > 0 ? Double(correct) / Double(cases) : 0,
            "accuracy_denominator": "correct / valid_answers (result.ok)",
            "operational_denominator": "correct / all cases",
            "terminal_api_error_cases": terminalAPICases + transportErrorCases,
            "terminal_http_api_error_cases": terminalAPICases,
            "transport_error_cases": transportErrorCases,
            "terminal_response_error_cases": terminalResponseCases,
            "http_api_error_cases": terminalAPICases,
            "api_error_rate": cases > 0 ? Double(terminalAPICases + transportErrorCases) / Double(cases) : 0,
            "http_api_error_rate": cases > 0 ? Double(terminalAPICases) / Double(cases) : 0,
            "transport_error_rate": cases > 0 ? Double(transportErrorCases) / Double(cases) : 0,
            "response_error_rate": cases > 0 ? Double(terminalResponseCases) / Double(cases) : 0,
            "local_error_cases": localErrorCases,
            "budget_blocked_cases": budgetBlockedCases,
            "latency_sample_count": successfulLatencies.count,
            "latency_percentile": "nearest-rank; complete valid responses only",
            "latency_p50_ms": p50 ?? NSNull(),
            "latency_p95_ms": p95 ?? NSNull(),
            "input_tokens": inputTokens,
            "output_tokens": outputTokens,
            "estimated_cost_usd": (Double(inputTokens) * inputPricePerMillion
                                    + Double(outputTokens) * outputPricePerMillion) / 1_000_000.0
        ]
    }
}

struct GlideAttempt: Encodable {
    var sequence: Int
    let timestamp: String
    let task: String
    let caseID: String
    let provider: String
    let model: String
    let phase: String
    let attempt: Int
    let ok: Bool
    let httpStatus: Int
    let failureKind: String
    let error: String
    let retryAfter: Double?
    let latencyMs: Double
    let inputTokens: Int
    let outputTokens: Int
    let runID: String
    let requestedModel: String
    let condition: String
    let questionKey: String?
    let countedCall: Bool
    let budgetBlocked: Bool
    let usageValid: Bool

    init(sequence: Int, timestamp: String, task: String, caseID: String, provider: String, model: String,
         phase: String, attempt: Int, ok: Bool, httpStatus: Int, failureKind: String, error: String,
         retryAfter: Double?, latencyMs: Double, inputTokens: Int, outputTokens: Int,
         runID: String = "", requestedModel: String = "", condition: String = "main",
         questionKey: String? = nil, countedCall: Bool = true, budgetBlocked: Bool = false,
         usageValid: Bool = false) {
        self.sequence = sequence; self.timestamp = timestamp; self.task = task; self.caseID = caseID
        self.provider = provider; self.model = model; self.phase = phase; self.attempt = attempt
        self.ok = ok; self.httpStatus = httpStatus; self.failureKind = failureKind; self.error = error
        self.retryAfter = retryAfter; self.latencyMs = latencyMs
        self.inputTokens = inputTokens; self.outputTokens = outputTokens
        self.runID = runID; self.requestedModel = requestedModel; self.condition = condition
        self.questionKey = questionKey; self.countedCall = countedCall
        self.budgetBlocked = budgetBlocked; self.usageValid = usageValid
    }
}

struct GlideCaseResult: Encodable {
    let task: String
    let caseID: String
    let provider: String
    let model: String
    let ok: Bool
    let correct: Bool?
    let addressedCorrect: Bool?
    let stopCorrect: Bool?
    let routeCorrect: Bool?
    let gold: String?
    let prediction: String?
    let confidence: Double?
    let httpStatus: Int
    let failureKind: String
    let error: String
    let retryAfter: Double?
    let latencyMs: Double
    let attempts: Int
    let measuredInputTokens: Int
    let measuredOutputTokens: Int
    let localError: Bool
    let budgetBlocked: Bool
    let warmupAborted: Bool
    let metadata: [String: String]
    let nouls: [String: Double]
    let choices: [String: GlideChoiceResult]
    let runID: String
    let requestedModel: String

    init(task: String, caseID: String, provider: String, model: String, ok: Bool, correct: Bool?,
         addressedCorrect: Bool?, stopCorrect: Bool?, routeCorrect: Bool?, gold: String?, prediction: String?,
         confidence: Double?, httpStatus: Int, failureKind: String, error: String, retryAfter: Double?,
         latencyMs: Double, attempts: Int, measuredInputTokens: Int, measuredOutputTokens: Int,
         localError: Bool, budgetBlocked: Bool, warmupAborted: Bool, metadata: [String: String],
         nouls: [String: Double], choices: [String: GlideChoiceResult], runID: String,
         requestedModel: String) {
        self.task = task; self.caseID = caseID; self.provider = provider; self.model = model
        self.ok = ok; self.correct = correct; self.addressedCorrect = addressedCorrect
        self.stopCorrect = stopCorrect; self.routeCorrect = routeCorrect; self.gold = gold
        self.prediction = prediction; self.confidence = confidence; self.httpStatus = httpStatus
        self.failureKind = failureKind; self.error = error; self.retryAfter = retryAfter
        self.latencyMs = latencyMs; self.attempts = attempts
        self.measuredInputTokens = measuredInputTokens; self.measuredOutputTokens = measuredOutputTokens
        self.localError = localError; self.budgetBlocked = budgetBlocked; self.warmupAborted = warmupAborted
        self.metadata = metadata; self.nouls = nouls; self.choices = choices
        self.runID = runID; self.requestedModel = requestedModel
    }
}

struct GlideChoiceResult: Encodable {
    let choice: String
    let confidence: Double
}

enum GlideOutputError: Error {
    case alreadyExists(String)
    case invalidJSONObject(String)
}

enum GlideAtomicWriter {
    static func write(data: Data, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !FileManager.default.fileExists(atPath: path) else {
            throw GlideOutputError.alreadyExists(path)
        }
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            guard !FileManager.default.fileExists(atPath: path) else {
                try? FileManager.default.removeItem(at: temporary)
                throw GlideOutputError.alreadyExists(path)
            }
            try FileManager.default.moveItem(at: temporary, to: url)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    static func writeJSON(_ value: Any, to path: String) throws {
        guard JSONSerialization.isValidJSONObject(value) else {
            throw GlideOutputError.invalidJSONObject(path)
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted])
        try write(data: data + Data("\n".utf8), to: path)
    }

    static func writeEncodableLines<Element: Encodable>(_ values: [Element], to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for value in values {
            data.append(try encoder.encode(value))
            data.append(0x0A)
        }
        try write(data: data, to: path)
    }
}

func glideISO8601(_ date: Date = Date()) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}
