import AppKit
import Foundation
import VersaillesCore
import VersaillesMac
import VersaillesPlatform
import VersaillesRuntime

// ax-bench — read-only cost of the REAL accessibility read, plus what the "Jev only" option builder does
// with it. Output is numbers only: no labels, no titles, no window names. Apps are reported by name only
// when they are well-known Apple apps; everything else is "other-N".
//
//   ax-bench [--samples N] [--out path.jsonl]
//
// It never clicks, types, focuses or activates anything: it only calls `AXUIElementCopyAttributeValue`
// through the production `AXAccessibilityReader`.

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
let samples = Int(option("--samples") ?? "") ?? 12
let outPath = option("--out") ?? NSString(string: "~/versailles-data/jev-only-bench/ax-bench.jsonl").expandingTildeInPath

let allowlist: [String: String] = [
    "com.apple.Notes": "Notes", "com.apple.finder": "Finder", "com.apple.Safari": "Safari",
    "com.apple.mail": "Mail", "com.apple.iCal": "Calendar", "com.apple.TextEdit": "TextEdit",
    "com.apple.Terminal": "Terminal", "com.apple.dt.Xcode": "Xcode", "com.apple.systempreferences": "SystemSettings",
    "com.apple.Preview": "Preview", "com.apple.Music": "Music", "com.apple.reminders": "Reminders",
    "com.apple.MobileSMS": "Messages", "com.apple.Maps": "Maps", "com.apple.AppStore": "AppStore",
]

guard AXIsProcessTrusted() else {
    print("ax-bench: this process is not trusted for Accessibility; nothing measured")
    exit(2)
}

struct Row: Codable {
    var app: String
    var sample: Int
    var totalMs: Double
    var elements: Int
    var interactive: Int
    var truncated: Bool
    var options: Int
    /// Option build when the builder classifies hidden-value fields by itself (no metadata: tests and this bench).
    var buildMs: Double
    /// Option build with the observer's metadata at hand (production): scoring + redaction of the kept options only.
    var buildWithMetadataMs: Double
    var requestBytes: Int
}

func ms(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

let reader = AXAccessibilityReader()
let clock = ContinuousClock()
let builder = JevOnlyOptionBuilder()
let query = AccessibilityQuery(maxElements: 500, maxDepth: 32, interactiveOnly: false, includeOffscreen: false)

var running: [NSRunningApplication] = NSWorkspace.shared.runningApplications.filter {
    $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
}
running.sort { $0.processIdentifier < $1.processIdentifier }

var rows: [Row] = []
var otherIndex = 0
var perApp: [(name: String, rows: [Row])] = []

for application in running {
    let bundle = application.bundleIdentifier ?? ""
    let name: String
    if let known = allowlist[bundle] { name = known } else { otherIndex += 1; name = "other-\(otherIndex)" }
    let ref = AppRef(bundleID: bundle, name: name, pid: application.processIdentifier)
    var appRows: [Row] = []
    for sample in 0..<samples {
        let start = clock.now
        guard let snapshot = try? await reader.snapshot(AccessibilityQuery(
            app: ref, maxElements: query.maxElements, maxDepth: query.maxDepth,
            interactiveOnly: query.interactiveOnly, includeOffscreen: query.includeOffscreen
        )) else { break }
        let total = ms(start.duration(to: clock.now))
        let buildStart = clock.now
        let options = builder.build(
            clause: "clica no primeiro item", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false
        )
        let build = ms(buildStart.duration(to: clock.now))
        // The observer already computes the secure/hidden classification once per observation and hands it over,
        // so the builder does not repeat it. Empty sets here: the cost of looking them up is the same.
        let metadataStart = clock.now
        _ = builder.build(
            clause: "clica no primeiro item", snapshot: snapshot, metadata: ObservationMetadata(focusedApp: ref),
            typedText: nil, fieldsOnly: false
        )
        let buildWithMetadata = ms(metadataStart.duration(to: clock.now))
        let bytes = options.reduce(0) { $0 + $1.label.utf8.count + 12 }
        let interactive = snapshot.elements.filter { $0.isEnabled && !$0.actions.isEmpty }.count
        appRows.append(Row(
            app: name, sample: sample, totalMs: total, elements: snapshot.elements.count, interactive: interactive,
            truncated: snapshot.truncated, options: options.count, buildMs: build,
            buildWithMetadataMs: buildWithMetadata, requestBytes: bytes
        ))
        try? await Task.sleep(for: .milliseconds(30))
    }
    if !appRows.isEmpty { perApp.append((name, appRows)); rows.append(contentsOf: appRows) }
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let index = min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))
    return sorted[index]
}

print("ax-bench: \(perApp.count) apps, \(rows.count) samples (production query: max 500 elements, depth 32)")
print(String(format: "%-14@ %6@ %9@ %9@ %9@ %7@", "app" as NSString, "n" as NSString, "p50 ms" as NSString, "p95 ms" as NSString, "elements" as NSString, "options" as NSString))
for (name, appRows) in perApp {
    let totals = appRows.map(\.totalMs)
    print(String(format: "%-14@ %6d %9.1f %9.1f %9d %7d", name as NSString, appRows.count,
                 percentile(totals, 0.5), percentile(totals, 0.95), appRows.last?.elements ?? 0, appRows.last?.options ?? 0))
}
let all = rows.map(\.totalMs)
let nonEmpty = rows.filter { $0.elements >= 20 }
print(String(format: "ALL apps: p50 %.1f ms, p95 %.1f ms, max %.1f ms", percentile(all, 0.5), percentile(all, 0.95), all.max() ?? 0))
print(String(format: "apps with >=20 elements: p50 %.1f ms, p95 %.1f ms (n=%d)",
             percentile(nonEmpty.map(\.totalMs), 0.5), percentile(nonEmpty.map(\.totalMs), 0.95), nonEmpty.count))
print(String(format: "option build, no metadata: p50 %.2f ms, p95 %.2f ms, max %.2f ms",
             percentile(rows.map(\.buildMs), 0.5), percentile(rows.map(\.buildMs), 0.95), rows.map(\.buildMs).max() ?? 0))
print(String(format: "option build, with the observer's metadata (production): p50 %.2f ms, p95 %.2f ms, max %.2f ms",
             percentile(rows.map(\.buildWithMetadataMs), 0.5), percentile(rows.map(\.buildWithMetadataMs), 0.95),
             rows.map(\.buildWithMetadataMs).max() ?? 0))
let bigRows = rows.filter { $0.elements >= 20 }
print(String(format: "  only windows with >=20 elements (n=%d): no metadata p50 %.2f / p95 %.2f ms; with metadata p50 %.2f / p95 %.2f ms",
             bigRows.count, percentile(bigRows.map(\.buildMs), 0.5), percentile(bigRows.map(\.buildMs), 0.95),
             percentile(bigRows.map(\.buildWithMetadataMs), 0.5), percentile(bigRows.map(\.buildWithMetadataMs), 0.95)))

try? FileManager.default.createDirectory(
    atPath: (outPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true
)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
let lines = rows.compactMap { try? encoder.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }
try? (lines.joined(separator: "\n") + "\n").write(toFile: outPath, atomically: true, encoding: .utf8)
print("wrote \(lines.count) rows to \(outPath)")
