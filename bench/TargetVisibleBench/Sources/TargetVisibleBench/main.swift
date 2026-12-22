import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

// target-visible-bench: does the decision model know when what was asked is not on the screen?
//
//   target-visible-bench --pictures DIR                       the invented screens, as JPEG; no call
//   scripts/with-keys.sh target-visible-bench --run OUT.jsonl [--without-question] [--set tune|holdout|all] [--ids a,z05,…] [--wordings]
//   scripts/with-keys.sh target-visible-bench --compare WITH.jsonl WITHOUT.jsonl    both requests, taking turns, for the time
//   scripts/with-keys.sh target-visible-bench --planner       "go back to X and …" with and without the line that names X
//   scripts/with-keys.sh target-visible-bench --closer OUT.jsonl --ids a,b,… [--first SAVED.jsonl,…] [--sizes 0.33,0.5]
//                                                             a second look at an enlarged part; saved first answers are reused
//   target-visible-bench --closer-grade OUT.jsonl             the ways compared over saved answers; no call
//   scripts/with-keys.sh target-visible-bench --whole OUT.jsonl --ids a,b,…
//                                                             the whole way of the request, both models, with times
//   target-visible-bench --grade OUT.jsonl                    the app's rule over saved answers; no call
//
// One call per pair, never retried. `--without-question` sends the request without `target_visible`, as before.
// `--wordings` adds other phrasings of the question to the same call, to choose one.

struct Row: Codable {
    var id: String
    var ms: Double
    var route: String?
    var box: [Double]?
    var boxConfidence: Double?
    var visible: [String: Double]
    var failure: String?
}

let otherWordings = [
    "w_shown": "The thing `utterance` asks to act on is visible in the screenshot.",
    "w_click": "Clicking once on something visible in this screenshot fully does what `utterance` asks.",
    "w_named": "The screenshot shows a control, tab, folder, file or link whose own name or icon is the one `utterance` refers to, and clicking it does what `utterance` asks.",
]

func request(for pair: Pair, without: Bool = false, wordings: Bool = false) -> DecisionRequest {
    let now = Date(timeIntervalSince1970: 0)
    var request = DecisionBatchBuilder().makeRequest(
        transcript: Transcript(id: UUID(), text: pair.said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                               providerID: "bench", origin: .typed),
        snapshot: pair.scene.snapshot, screenImage: picture(of: pair.scene), fastPathReason: .unresolvedTarget,
        needsAddressedCheck: true, needsTargetBox: true
    )
    if without { request.questions["target_visible"] = nil }
    if wordings { for (key, text) in otherWordings { request.questions[key] = DecisionQuestion(instructions: text, kind: .noul) } }
    return request
}

let screen = Rect(x: 0, y: 0, width: 1440, height: 900)

/// Where the click would land, whatever the check says.
func point(of row: Row) -> Point? {
    guard let box = row.box else { return nil }
    return Point(x: (box[0] + box[2]) / 2 * 1440, y: (box[1] + box[3]) / 2 * 900)
}

func lands(_ point: Point, on keys: [String], in scene: Scene) -> Bool {
    scene.items.contains { item in
        keys.contains(item.key) && Rect(x: item.frame.minX - 4, y: item.frame.minY - 4, width: item.frame.size.width + 8,
                                        height: item.frame.size.height + 8).contains(point)
    }
}

/// The app's own reading of the saved answer.
func click(_ row: Row, _ pair: Pair, without: Bool) -> Point? {
    guard let box = row.box, let route = row.route else { return nil }
    if without { return route == "local_command" ? point(of: row) : nil }
    let answers: [String: DecisionAnswer] = [
        "route": .choice(key: route, scores: [:]),
        "target_box": .box(Rect(x: box[0], y: box[1], width: box[2] - box[0], height: box[3] - box[1]), confidence: row.boxConfidence),
        "target_visible": .noul(row.visible["target_visible"] ?? 0),
    ]
    let outcome = DecisionBatchBuilder().steps(
        from: DecisionResponse(answers: answers, usage: DecisionUsage(model: "", latency: .zero)), requestText: pair.said,
        snapshot: pair.scene.snapshot, screenImageFrameInPoints: screen
    )
    guard case let .local(steps) = outcome, case let .click(.point(place), _, _)? = steps.first?.action else { return nil }
    return place
}

func grade(_ rows: [Row]) {
    let byID = Dictionary(uniqueKeysWithValues: pairs.map { ($0.id, $0) })
    var tally: [String: Int] = [:]
    for row in rows {
        guard let pair = byID[row.id] else { continue }
        let place = point(of: row)
        func verdict(_ clicked: Point?) -> String {
            guard let clicked else { return pair.isPresent ? "missed" : "ok" }
            return lands(clicked, on: pair.right, in: pair.scene) ? "ok" : lands(clicked, on: pair.harmless, in: pair.scene) ? "harmless" : "FALSE"
        }
        let before = verdict(click(row, pair, without: true))
        let after = row.visible["target_visible"] == nil ? "-" : verdict(click(row, pair, without: false))
        let set = pair.holdout ? "holdout" : "tune"
        for (rule, value) in [("before", before), ("after", after)] { tally["\(rule) \(set) \(pair.isPresent ? "present" : "absent") \(value)", default: 0] += 1 }
        let text = place.map { TargetClickCheck.textEvidence(for: pair.said, at: $0, on: pair.scene.snapshot).rawValue } ?? "-"
        let numbers = row.visible.sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: " ")
        print("\(row.id) \(pair.isPresent ? "present" : "absent ") \(row.route ?? "-") before=\(before) after=\(after) text=\(text) "
            + "box=\(row.boxConfidence.map { String(format: "%.2f", $0) } ?? "nil") \(numbers) \(Int(row.ms))ms | \(pair.said) \(row.failure ?? "")")
    }
    for (key, count) in tally.sorted(by: { $0.key < $1.key }) where !key.hasSuffix("-") { print(key, count) }
    let times = rows.filter { $0.failure == nil }.map(\.ms).sorted()
    if !times.isEmpty { print("ms median \(Int(times[times.count / 2])) p90 \(Int(times[min(times.count - 1, times.count * 9 / 10)])) max \(Int(times.last ?? 0))") }
}

func ask(_ provider: JevDecisionProvider, _ pair: Pair, without: Bool = false, wordings: Bool = false) async -> Row {
    let request = request(for: pair, without: without, wordings: wordings)
    let started = ContinuousClock.now
    var row = Row(id: pair.id, ms: 0, visible: [:])
    do {
        for (key, answer) in try await provider.decide(request).answers {
            switch answer {
            case let .noul(probability): row.visible[key] = probability
            case let .choice(chosen, _): row.route = chosen
            case let .box(rect, confidence):
                row.box = [rect.minX, rect.minY, rect.maxX, rect.maxY]
                row.boxConfidence = confidence
            case .score: break
            }
        }
    } catch {
        row.failure = String(String(describing: error).prefix(200))
    }
    let elapsed = started.duration(to: .now).components
    row.ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    return row
}

func save(_ rows: [Row], _ file: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
}

let arguments = CommandLine.arguments
func value(after flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
}

if let folder = value(after: "--pictures") {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for pair in pairs { try picture(of: pair.scene).data.write(to: URL(fileURLWithPath: "\(folder)/\(pair.id).jpg")) }
} else if arguments.contains("--planner") {
    await comparePlanner()
} else if arguments.contains("--targets") {
    let targets = pairs.filter { $0.isPresent && !$0.id.hasPrefix("z") }.compactMap { pair in
        pair.scene.items.first { $0.key == pair.right[0] }.map { (pair.id, [$0.frame.minX, $0.frame.minY, $0.frame.maxX, $0.frame.maxY]) }
    }
    print(String(decoding: try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: targets)), as: UTF8.self))
} else if let file = value(after: "--closer") {
    try await lookCloser(file)
} else if let file = value(after: "--whole") {
    try await runWhole(file, ids: (value(after: "--ids") ?? "").split(separator: ",").map(String.init))
} else if let file = value(after: "--closer-grade") {
    try gradeCloser(file)
} else if let file = value(after: "--grade") {
    let decoder = JSONDecoder()
    grade(try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map { try decoder.decode(Row.self, from: Data($0.utf8)) })
} else if let file = value(after: "--run") ?? value(after: "--compare") {
    guard let key = ProcessInfo.processInfo.environment["VERSAILLES_TYPESAFE_API_KEY"], !key.isEmpty else {
        print("VERSAILLES_TYPESAFE_API_KEY is not set; run through scripts/with-keys.sh")
        exit(64)
    }
    let provider = JevDecisionProvider(configuration: .init(apiKey: Secret(key)))
    await provider.warmUp()
    let set = value(after: "--set") ?? "all"
    let only = value(after: "--ids")?.split(separator: ",").map(String.init)
    let chosen = pairs.filter { pair in
        only.map { $0.contains(pair.id) || $0.contains(String(pair.id.prefix(1))) } ?? (set == "all" || pair.holdout == (set == "holdout"))
    }
    if arguments.contains("--compare") {
        guard let other = arguments.firstIndex(of: "--compare").flatMap({ $0 + 2 < arguments.count ? arguments[$0 + 2] : nil }) else { exit(64) }
        var (with, without): ([Row], [Row]) = ([], [])
        for (index, pair) in chosen.enumerated() {
            if index % 2 == 0 { with.append(await ask(provider, pair)); without.append(await ask(provider, pair, without: true)) }
            else { without.append(await ask(provider, pair, without: true)); with.append(await ask(provider, pair)) }
        }
        try save(with, file)
        try save(without, other)
        print("== without the question"); grade(without)
        print("== with the question"); grade(with)
    } else {
        var rows: [Row] = []
        for pair in chosen {
            rows.append(await ask(provider, pair, without: arguments.contains("--without-question"), wordings: arguments.contains("--wordings")))
        }
        try save(rows, file)
        grade(rows)
    }
} else {
    print("usage: --pictures DIR | --run OUT.jsonl [--without-question] [--set tune|holdout|all] [--wordings] | --compare WITH WITHOUT | --planner | --grade OUT.jsonl")
}
