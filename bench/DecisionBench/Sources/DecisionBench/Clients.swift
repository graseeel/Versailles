import Foundation

public struct BenchResult: Sendable {
    public var ok: Bool = false
    public var latencyMs: Double = 0
    public var inputTokens: Int = 0
    public var outputTokens: Int = 0
    public var error: String = ""
    public var httpStatus: Int = 0
    public var model: String = ""
    public var failureKind: String = ""
    public var retryAfter: Double?
    public var retryAfterDate: Date?
    public var requestedModel: String = ""
    public var usageValid: Bool = false
    // generic answers
    public var nouls: [String: Double] = [:]
    public var choices: [String: (choice: String, confidence: Double)] = [:]
    public var box: (left: Double, top: Double, right: Double, bottom: Double, confidence: Double)? = nil

    public init(ok: Bool = false, latencyMs: Double = 0, inputTokens: Int = 0, outputTokens: Int = 0,
                error: String = "", nouls: [String: Double] = [:],
                choices: [String: (choice: String, confidence: Double)] = [:],
                box: (left: Double, top: Double, right: Double, bottom: Double, confidence: Double)? = nil,
                httpStatus: Int = 0, model: String = "", failureKind: String = "",
                retryAfter: Double? = nil, requestedModel: String = "") {
        self.ok = ok
        self.latencyMs = latencyMs
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.error = error
        self.httpStatus = httpStatus
        self.model = model
        self.failureKind = failureKind
        self.retryAfter = retryAfter
        self.requestedModel = requestedModel.isEmpty ? model : requestedModel
        self.nouls = nouls
        self.choices = choices
        self.box = box
    }
}

public enum Keys {
    public static func load() -> (gemini: String, typesafe: String, fastino: String) {
        let g = ProcessInfo.processInfo.environment["VERSAILLES_GEMINI_API_KEY"] ?? ""
        let t = ProcessInfo.processInfo.environment["VERSAILLES_TYPESAFE_API_KEY"] ?? ""
        let f = ProcessInfo.processInfo.environment["VERSAILLES_FASTINO_API_KEY"] ?? ""
        return (g, t, f)
    }
}

public struct DecisionQuestion: Sendable {
    public let key: String
    public let type: String // noul | choice | score | box
    public let instructions: String
    public let criteria: [String: String]? // for choice
    public init(key: String, type: String, instructions: String, criteria: [String: String]? = nil) {
        self.key = key; self.type = type; self.instructions = instructions; self.criteria = criteria
    }
}

enum BenchErrorSanitizer {
    static func transport(_ error: Error) -> String {
        let nsError = error as NSError
        switch nsError.code {
        case NSURLErrorTimedOut: return "transport_timeout"
        case NSURLErrorNotConnectedToInternet: return "transport_offline"
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: return "transport_connection"
        case NSURLErrorCancelled: return "transport_cancelled"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot:
            return "transport_tls"
        default: return "transport_\(nsError.domain == NSURLErrorDomain ? "url_\(nsError.code)" : "unknown")"
        }
    }
}

public actor BenchClient {
    private let geminiKey: String
    private let typesafeKey: String
    private let fastinoKey: String
    private let session: URLSession

    public init(gemini: String, typesafe: String, fastino: String = "") {
        self.geminiKey = gemini; self.typesafeKey = typesafe; self.fastinoKey = fastino
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: cfg)
    }

    private struct TransportResult {
        let data: Data?
        let status: Int
        let latencyMs: Double
        let error: String
        let retryAfter: Double?
        let retryAfterDate: Date?
    }

    private static func parseRetryAfter(_ value: String?) -> (Double?, Date?) {
        guard let value else { return (nil, nil) }
        if let seconds = Double(value), seconds.isFinite { return (max(0, seconds), nil) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return (nil, formatter.date(from: value))
    }

    private func postJSON(session: URLSession, url: URL, headers: [String: String], body: [String: Any]) async -> TransportResult {
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes]) else {
            return TransportResult(data: nil, status: 0, latencyMs: 0, error: "encode_failed", retryAfter: nil, retryAfterDate: nil)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        let t0 = ContinuousClock.now
        do {
            let (d, resp) = try await session.data(for: req)
            let ms = Self.milliseconds(from: t0)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let retry = Self.parseRetryAfter(http?.value(forHTTPHeaderField: "Retry-After"))
            return TransportResult(data: d, status: code, latencyMs: ms, error: "", retryAfter: retry.0, retryAfterDate: retry.1)
        } catch {
            return TransportResult(data: nil, status: 0, latencyMs: Self.milliseconds(from: t0),
                                   error: BenchErrorSanitizer.transport(error), retryAfter: nil, retryAfterDate: nil)
        }
    }

    private static func milliseconds(from start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private func questionsJSON(_ questions: [DecisionQuestion]) -> [String: Any] {
        var qs: [String: Any] = [:]
        for q in questions {
            var d: [String: Any] = ["type": q.type, "instructions": q.instructions]
            if let c = q.criteria { d["criteria"] = c }
            qs[q.key] = d
        }
        return qs
    }

    private func decodeSystemOne(data: Data?, status: Int, latencyMs: Double, transportError: String,
                                 model: String, questions: [DecisionQuestion], retryAfter: Double?,
                                 inputTokenKeys: [String], outputTokenKeys: [String],
                                 requireAllAnswers: Bool = false, legacyConfidenceDefaults: Bool = false) -> BenchResult {
        if requireAllAnswers {
            return GlideResponseValidation.decode(data: data, status: status, latencyMs: latencyMs,
                                                  transportError: transportError, requestedModel: model,
                                                  questions: questions, retryAfter: retryAfter,
                                                  inputTokenKeys: inputTokenKeys, outputTokenKeys: outputTokenKeys)
        }
        return decodeLegacySystemOne(data: data, status: status, latencyMs: latencyMs, transportError: transportError,
                                     model: model, questions: questions, retryAfter: retryAfter,
                                     inputTokenKeys: inputTokenKeys, outputTokenKeys: outputTokenKeys,
                                     legacyConfidenceDefaults: legacyConfidenceDefaults)
    }

    private func decodeLegacySystemOne(data: Data?, status: Int, latencyMs: Double, transportError: String,
                                       model: String, questions: [DecisionQuestion], retryAfter: Double?,
                                       inputTokenKeys: [String], outputTokenKeys: [String],
                                       legacyConfidenceDefaults: Bool) -> BenchResult {
        var r = BenchResult(latencyMs: latencyMs, httpStatus: status, model: model,
                            retryAfter: retryAfter, requestedModel: model)
        guard transportError.isEmpty else {
            r.error = transportError
            r.failureKind = transportError.hasPrefix("transport_") ? "api" : "response"
            return r
        }
        guard let data, (200..<300).contains(status) else {
            r.error = status == 0 ? "http_no_response" : "http_error"
            r.failureKind = "api"
            return r
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            r.error = "invalid_json"; r.failureKind = "response"; return r
        }
        if let usage = root["usage"] as? [String: Any] {
            for key in inputTokenKeys {
                if let value = (usage[key] as? NSNumber)?.intValue { r.inputTokens = value; break }
            }
            for key in outputTokenKeys {
                if let value = (usage[key] as? NSNumber)?.intValue { r.outputTokens = value; break }
            }
        }
        guard let answers = root["answers"] as? [String: Any] else {
            r.error = "missing_answers"; r.failureKind = "response"; return r
        }
        for q in questions {
            guard let obj = answers[q.key] as? [String: Any] else { continue }
            switch q.type {
            case "noul":
                if let v = (obj["noul"] as? NSNumber)?.doubleValue { r.nouls[q.key] = v }
            case "choice":
                if let ch = obj["choice"] as? String, !ch.isEmpty {
                    let confidence = (obj["confidence"] as? NSNumber)?.doubleValue
                        ?? (legacyConfidenceDefaults && model.hasPrefix("jev-") ? 0.5 : 0)
                    r.choices[q.key] = (ch, confidence)
                }
            case "box":
                let coords = (obj["box"] as? [String: Any]) ?? obj
                if let l = (coords["left"] as? NSNumber)?.doubleValue,
                   let t = (coords["top"] as? NSNumber)?.doubleValue,
                   let ri = (coords["right"] as? NSNumber)?.doubleValue,
                   let bo = (coords["bottom"] as? NSNumber)?.doubleValue {
                    let confidence = (obj["confidence"] as? NSNumber)?.doubleValue
                        ?? (legacyConfidenceDefaults && model.hasPrefix("jev-") ? 0.75 : 0)
                    r.box = (l, t, ri, bo, confidence)
                }
            default: break
            }
        }
        r.ok = true
        return r
    }

    // MARK: Gemini Decision 2
    // input: text string OR blocks [[type,data]]
    public func gemini(inputText: String, questions: [DecisionQuestion]) async -> BenchResult {
        await gemini(input: inputText, questions: questions)
    }

    public func gemini(input: Any, questions: [DecisionQuestion]) async -> BenchResult {
        await gemini(input: input, questions: questions, requireAllAnswers: false)
    }

    public func gemini(input: Any, questions: [DecisionQuestion], requireAllAnswers: Bool) async -> BenchResult {
        let qs = questionsJSON(questions)
        let body: [String: Any] = ["model": "gemini-decision-2", "input": input, "questions": qs]
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
        let transport = await postJSON(session: session, url: url, headers: ["x-goog-api-key": geminiKey], body: body)
        var result = decodeSystemOne(data: transport.data, status: transport.status, latencyMs: transport.latencyMs,
                                     transportError: transport.error, model: "gemini-decision-2", questions: questions,
                                     retryAfter: transport.retryAfter,
                                     inputTokenKeys: ["total_input_tokens", "input_tokens"],
                                     outputTokenKeys: ["total_output_tokens", "output_tokens"],
                                     requireAllAnswers: requireAllAnswers, legacyConfidenceDefaults: !requireAllAnswers)
        result.retryAfterDate = transport.retryAfterDate
        return result
    }

    // MARK: Jev
    public func jev(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0", assets: [String: Any]? = nil) async -> BenchResult {
        await jevWith(session: session, state: state, questions: questions, model: model, assets: assets,
                      requireAllAnswers: false)
    }

    public func jev(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0",
                    assets: [String: Any]? = nil, requireAllAnswers: Bool) async -> BenchResult {
        await jevWith(session: session, state: state, questions: questions, model: model, assets: assets,
                      requireAllAnswers: requireAllAnswers)
    }

    /// One ephemeral session per call: forces a fresh TCP+TLS connection every time.
    public func jevFresh(
        state: Any,
        questions: [DecisionQuestion],
        model: String = "jev-1.16.0",
        assets: [String: Any]? = nil,
        requireAllAnswers: Bool = false
    ) async -> BenchResult {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = 300
        cfg.httpMaximumConnectionsPerHost = 1
        let s = URLSession(configuration: cfg)
        let r = await jevWith(
            session: s,
            state: state,
            questions: questions,
            model: model,
            assets: assets,
            requireAllAnswers: requireAllAnswers
        )
        s.invalidateAndCancel()
        return r
    }

    private func jevWith(session: URLSession, state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0",
                         assets: [String: Any]? = nil, requireAllAnswers: Bool) async -> BenchResult {
        let qs = questionsJSON(questions)
        var body: [String: Any] = ["model": model, "state": state, "questions": qs]
        if let assets { body["assets"] = assets }
        let url = URL(string: "https://api.typesafe.ai/v1/systemone")!
        var headers = ["Authorization": "Bearer \(typesafeKey)"]
        if assets != nil { headers["TypeSafe-Danger-Zone-Images"] = "true" }
        let transport = await postJSON(session: session, url: url, headers: headers, body: body)
        var result = decodeSystemOne(data: transport.data, status: transport.status, latencyMs: transport.latencyMs,
                                     transportError: transport.error, model: model, questions: questions,
                                     retryAfter: transport.retryAfter, inputTokenKeys: ["input_tokens"],
                                     outputTokenKeys: ["output_tokens"], requireAllAnswers: requireAllAnswers,
                                     legacyConfidenceDefaults: !requireAllAnswers)
        result.retryAfterDate = transport.retryAfterDate
        return result
    }

    // MARK: Fastino GLiDE
    public func glide(state: Any, questions: [DecisionQuestion]) async -> BenchResult {
        await glide(state: state, questions: questions, requireAllAnswers: false)
    }

    public func glide(state: Any, questions: [DecisionQuestion], requireAllAnswers: Bool) async -> BenchResult {
        let body: [String: Any] = [
            "model": "fastino/GLiDE",
            "state": state,
            "questions": questionsJSON(questions),
            "store": false
        ]
        let url = URL(string: "https://api.fastino.ai/v1/systemone")!
        let transport = await postJSON(session: session, url: url, headers: ["X-API-Key": fastinoKey], body: body)
        var result = decodeSystemOne(data: transport.data, status: transport.status, latencyMs: transport.latencyMs,
                                     transportError: transport.error, model: "fastino/GLiDE", questions: questions,
                                     retryAfter: transport.retryAfter, inputTokenKeys: ["input_tokens", "total_input_tokens"],
                                     outputTokenKeys: ["output_tokens", "total_output_tokens"],
                                     requireAllAnswers: requireAllAnswers)
        result.retryAfterDate = transport.retryAfterDate
        return result
    }

    /// Hedging: fire the same request twice, return the first ok answer.
    /// winnerWallMs = wall time from dispatch to first ok response.
    public func jevHedged(state: Any, questions: [DecisionQuestion], model: String = "jev-1.16.0") async -> (winner: BenchResult, winnerWallMs: Double, completedMs: [Double]) {
        let t0 = Date()
        var winner: BenchResult? = nil
        var winnerWallMs = 0.0
        var completed: [Double] = []
        await withTaskGroup(of: BenchResult.self) { group in
            for _ in 0..<2 {
                let st = state
                group.addTask { await self.jev(state: st, questions: questions, model: model) }
            }
            for await r in group {
                completed.append(r.latencyMs)
                if winner == nil && r.ok {
                    winner = r
                    winnerWallMs = Date().timeIntervalSince(t0) * 1000.0
                    break
                }
            }
        }
        if let w = winner { return (w, winnerWallMs, completed) }
        var err = BenchResult(); err.error = "hedge_no_winner"
        return (err, Date().timeIntervalSince(t0) * 1000.0, completed)
    }

    /// Run N independent Jev jobs concurrently; returns results in job order + total wall time.
    public func jevParallel(_ jobs: [(state: Any, questions: [DecisionQuestion])], model: String = "jev-1.16.0") async -> (results: [BenchResult], wallMs: Double) {
        let t0 = Date()
        var results = [BenchResult](repeating: BenchResult(), count: jobs.count)
        await withTaskGroup(of: (Int, BenchResult).self) { group in
            for (i, job) in jobs.enumerated() {
                let st = job.state; let qs = job.questions
                group.addTask { (i, await self.jev(state: st, questions: qs, model: model)) }
            }
            for await (i, r) in group { results[i] = r }
        }
        return (results, Date().timeIntervalSince(t0) * 1000.0)
    }
}
