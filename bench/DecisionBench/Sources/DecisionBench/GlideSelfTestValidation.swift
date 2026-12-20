import Foundation

func runGlideSelfTestRetriesAndValidation() -> [String] {
    var failures: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
    for status in [408, 425, 429, 500, 503, 599] {
        let result = BenchResult(error: "http", httpStatus: status, failureKind: "api")
        check(glideShouldRetry(result, attempt: 0) && glideShouldRetry(result, attempt: 1), "retry status \(status)")
        check(!glideShouldRetry(result, attempt: 2), "retry cap status \(status)")
    }
    for status in [400, 401, 402, 403, 404, 422] {
        check(!glideShouldRetry(BenchResult(error: "http", httpStatus: status, failureKind: "api"), attempt: 0),
              "no retry HTTP \(status)")
    }
    check(glideShouldRetry(BenchResult(error: "transport_timeout", failureKind: "transport"), attempt: 0),
          "transport retries")
    check(!glideShouldRetry(BenchResult(error: "invalid", httpStatus: 200, failureKind: "response"), attempt: 0),
          "invalid response never retries")
    check(!glideShouldRetry(BenchResult(ok: true), attempt: 0), "success never retries")
    check(glideRetryDelay(retryAfter: 2, retryIndex: 1) == .milliseconds(2000), "numeric Retry-After")
    check(glideRetryDelay(retryAfter: 120, retryIndex: 1) == .milliseconds(30_000), "numeric Retry-After cap 30s")
    check(glideRetryDelay(retryAfter: nil, retryIndex: 1) == .milliseconds(1000), "initial backoff")
    check(glideRetryDelay(retryAfter: nil, retryIndex: 3) == .milliseconds(4000), "growing backoff")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let httpDate = Date(timeIntervalSince1970: 1_800_000_120)
    check(glideRetryDelay(retryAfter: nil, retryAfterDate: httpDate, retryIndex: 1, now: now) == .milliseconds(30_000),
          "HTTP-date Retry-After cap 30s")
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    check(glideParseRetryAfter(formatter.string(from: httpDate)).date == httpDate, "HTTP-date parser")

    let questions = voiceQuestions()
    func decode(_ root: [String: Any], status: Int = 200) -> BenchResult {
        let data = try! JSONSerialization.data(withJSONObject: root)
        return GlideResponseValidation.decode(data: data, status: status, latencyMs: 12, transportError: "",
                                              requestedModel: "requested-model", questions: questions,
                                              retryAfter: nil, inputTokenKeys: ["input_tokens"],
                                              outputTokenKeys: ["output_tokens"])
    }
    let validAnswers: [String: Any] = [
        "addressed": ["noul": 0.75], "stop": ["noul": 0.25],
        "route": ["choice": "local_command", "confidence": 0.9]
    ]
    let valid = decode(["model": "returned-model", "usage": ["input_tokens": 11, "output_tokens": 7],
                        "answers": validAnswers])
    check(valid.ok && valid.usageValid, "strict valid response")
    check(valid.model == "returned-model" && valid.requestedModel == "requested-model", "returned and requested models")
    check(valid.inputTokens == 11 && valid.outputTokens == 7, "strict usage values")
    let zeroOutput = decode(["usage": ["input_tokens": 11, "output_tokens": 0], "answers": validAnswers])
    check(zeroOutput.ok && zeroOutput.usageValid && zeroOutput.outputTokens == 0,
          "explicit zero output tokens is valid")
    let missingUsage = decode(["answers": validAnswers])
    check(!missingUsage.ok && missingUsage.failureKind == "response" && !missingUsage.usageValid
            && missingUsage.inputTokens == 0, "missing usage is response failure, not valid zero cost")
    let invalidUsage = decode(["usage": ["input_tokens": -1, "output_tokens": 2], "answers": validAnswers])
    check(!invalidUsage.ok && invalidUsage.failureKind == "response", "invalid usage response failure")
    for (name, answers) in [
        ("noul range", ["addressed": ["noul": 1.2], "stop": ["noul": 0.2],
                        "route": ["choice": "local_command", "confidence": 0.9]] as [String: Any]),
        ("confidence range", ["addressed": ["noul": 0.8], "stop": ["noul": 0.2],
                              "route": ["choice": "local_command", "confidence": -0.1]] as [String: Any]),
        ("choice criteria", ["addressed": ["noul": 0.8], "stop": ["noul": 0.2],
                             "route": ["choice": "other", "confidence": 0.9]] as [String: Any]),
        ("missing answer", ["addressed": ["noul": 0.8]] as [String: Any])
    ] {
        let result = decode(["usage": ["input_tokens": 1, "output_tokens": 1], "answers": answers])
        check(!result.ok && result.failureKind == "response", "strict validation \(name)")
    }
    let http400 = decode(["usage": ["input_tokens": 1, "output_tokens": 1], "answers": validAnswers], status: 400)
    check(!http400.ok && http400.failureKind == "api", "every non-2xx remains api")

    var budget = GlideCallBudget(limit: 3000)
    for _ in 0..<3000 { _ = budget.reserve() }
    check(budget.used == 3000, "budget reserves through 3000")
    check(!budget.reserve() && budget.blocked && budget.used == 3000 && budget.remaining == 0,
          "budget blocks effective call 3001")
    check(glidePricingSources == ["gemini": "https://aistudio.google.com/docs/pricing",
                                  "jev": "https://docs.typesafe.ai/models",
                                  "glide": "https://docs.fastino.ai/pricing"], "official pricing URLs")
    return failures
}
