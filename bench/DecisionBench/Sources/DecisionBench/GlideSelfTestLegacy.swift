import Foundation

func runGlideSelfTestLegacy() -> [String] {
    var failures: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
    check(glideNearestRank([40, 10, 30, 20], percentile: 50) == 20, "nearest-rank p50")
    check(glideNearestRank([40, 10, 30, 20], percentile: 95) == 40, "nearest-rank p95")
    check(glideNearestRank([5], percentile: 50) == 5, "nearest-rank singleton")
    check(glideNearestRank([], percentile: 50) == nil, "nearest-rank empty")
    check(glideNearestRank([1, 2, 3], percentile: 0) == nil, "nearest-rank invalid percentile")
    let secret = "synthetic-secret-123456"
    let redacted = glideRedactedError("Authorization: Bearer \(secret) api_key=\(secret) https://example.com/\(secret) person@example.com")
    check(!redacted.contains(secret), "redaction removes credentials and URL fragments")
    check(!redacted.contains("person@example.com"), "redaction removes email addresses")
    check(!redacted.contains("https://"), "redaction removes URLs")
    check(glideRedactedError(String(repeating: "x", count: 500)).count <= 300, "redaction bounds error length")
    check(BenchErrorSanitizer.transport(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                                                userInfo: [NSLocalizedDescriptionKey: secret])) == "transport_timeout",
          "transport errors exclude localized sensitive details")
    var legacy = BenchResult(latencyMs: 12, error: "legacy")
    legacy.nouls["addressed"] = 0.75
    check(legacy.httpStatus == 0 && legacy.model.isEmpty && legacy.failureKind.isEmpty && legacy.retryAfter == nil,
          "BenchResult defaults remain compatible")
    check(legacy.nouls["addressed"] == 0.75, "BenchResult existing answers remain compatible")
    return failures
}
