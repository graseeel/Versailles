import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// LoopLatency — end-to-end latency bench for the agent cycle (ciclo.md §5).
//
// Measures two layers without modifying the corpus:
// 1. Coordinator arms (`fake-spec`, `fake-nospec`, `live-spec`, `live-nospec`):
//    drives the REAL SessionCoordinator + TurnRouterEngine through the loop's
//    `TurnRouter` port, with swappable fakes for observer/gate/executor/voice.
// 2. Direct router arms (`direct-fake-spec`, `direct-fake-nospec`,
//    `direct-live-spec`, `direct-live-nospec`): calls TurnRouterEngine's full
//    API with `sessionOpen: true` and passes `PreparedRoute` back on the final
//    turn, quantifying RT3 (speculation reuse) and RT4 (`sessionOpen` gap).
//
// Usage:
//   swift run --package-path bench/LoopLatency --scratch-path ~/.versailles-build/loop-latency-bench loop-latency [fake|live] [--spec|--nospec]
// Env:
//   VERSAILLES_LIVE=1   enable live arm (reads VERSAILLES_TYPESAFE_API_KEY; never printed)
//   LAT_REPS            repetitions per case per arm (default 3)
//   LAT_DECISION_MS     fake decision latency ms (default 120)
//   LAT_GENERATOR_MS    fake per-line generation latency ms (default 80)
//   LAT_EXECUTOR_MS     fake per-step execution latency ms (default 5)
//   BENCH_DATA          output dir (default ~/versailles-data/loop-latency)
//   LOOP_LATENCY_ONLY   comma list of arm names

let args = CommandLine.arguments
let env = ProcessInfo.processInfo.environment
let mode: String
if args.count > 1 && args[1] == "live" {
    mode = "live"
} else if args.count > 1 && args[1] == "fake" {
    mode = "fake"
} else if env["VERSAILLES_LIVE"] == "1" {
    mode = "live"
} else {
    mode = "fake"
}
let onlySpec: Bool? = args.contains("--spec") ? true : (args.contains("--nospec") ? false : nil)
func envInt(_ key: String, _ def: Int) -> Int {
    env[key].flatMap(Int.init) ?? def
}
let reps = max(1, envInt("LAT_REPS", 3))
let decisionMs = envInt("LAT_DECISION_MS", 120)
let generatorMs = envInt("LAT_GENERATOR_MS", 80)
let executorMs = envInt("LAT_EXECUTOR_MS", 5)
let dataRoot = env["BENCH_DATA"] ?? (NSHomeDirectory() + "/versailles-data/loop-latency")
let onlyList = (env["LOOP_LATENCY_ONLY"] ?? "").split(separator: ",").map(String.init)

struct Arm: Hashable {
    var name: String
    var layer: String     // coordinator | direct
    var provider: String  // fake | live
    var speculate: Bool
}

func arms() -> [Arm] {
    var all = [
        Arm(name: "fake-spec", layer: "coordinator", provider: "fake", speculate: true),
        Arm(name: "fake-nospec", layer: "coordinator", provider: "fake", speculate: false),
        Arm(name: "direct-fake-spec", layer: "direct", provider: "fake", speculate: true),
        Arm(name: "direct-fake-nospec", layer: "direct", provider: "fake", speculate: false),
        Arm(name: "live-spec", layer: "coordinator", provider: "live", speculate: true),
        Arm(name: "live-nospec", layer: "coordinator", provider: "live", speculate: false),
        Arm(name: "direct-live-spec", layer: "direct", provider: "live", speculate: true),
        Arm(name: "direct-live-nospec", layer: "direct", provider: "live", speculate: false),
    ]
    all.removeAll { arm in
        if mode == "fake", arm.provider == "live" { return true }
        if mode == "live", arm.provider == "fake" { return true }
        if let onlySpec, arm.speculate != onlySpec { return true }
        if !onlyList.isEmpty, !onlyList.contains(arm.name) { return true }
        return false
    }
    return all
}

func pct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted()
    let idx = min(s.count - 1, max(0, Int((p / 100.0) * Double(s.count - 1))))
    return s[idx]
}
func mean(_ xs: [Double]) -> Double { xs.isEmpty ? 0 : xs.reduce(0, +) / Double(xs.count) }
func ms(_ d: Duration?) -> Double {
    guard let d else { return -1 }
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

func writeJSONL(_ dir: String, _ name: String, _ rows: [[String: Any]]) {
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let path = dir + "/" + name
    var lines = ""
    for r in rows {
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) { lines += s + "\n" }
    }
    try? lines.write(toFile: path, atomically: true, encoding: .utf8)
    print("Wrote \(rows.count) rows -> \(path)")
}

// MARK: - Timing collector

actor TimingCollector {
    private(set) var events: [LoopTimingEvent] = []
    private var task: Task<Void, Never>?

    init(coordinator: SessionCoordinator) async {
        let stream = await coordinator.subscribeTiming()
        task = Task { [weak self] in
            for await event in stream {
                if Task.isCancelled { break }
                await self?.append(event)
            }
        }
    }

    func stop() { task?.cancel(); task = nil }
    func reset() { events = [] }
    func snapshot() -> [LoopTimingEvent] { events }
    private func append(_ event: LoopTimingEvent) { events.append(event) }
}

func stageMs(_ events: [LoopTimingEvent], _ stage: LoopTimingStage) -> Double {
    guard let e = events.first(where: { $0.stage == stage }) else { return -1 }
    if let sinceEnd = e.elapsedSinceSpeechEnded { return ms(sinceEnd) }
    return ms(e.elapsedSinceTurnStart)
}

// MARK: - Provider builder (swap fakes for real Voice/Observer here later)

func makeDecisionProvider(arm: Arm) -> any DecisionProvider {
    if arm.provider == "live" {
        let key = env["VERSAILLES_TYPESAFE_API_KEY"] ?? ""
        guard !key.isEmpty else {
            FileHandle.standardError.write("Missing VERSAILLES_TYPESAFE_API_KEY for live arm\n".data(using: .utf8)!)
            exit(2)
        }
        return JevDecisionProvider(configuration: .init(
            model: "jev-1.16.0",
            apiKey: Secret(key)
        ))
    }
    return BenchDecisionProvider(delay: .milliseconds(decisionMs))
}

// MARK: - Coordinator arm

struct Harness {
    let coordinator: SessionCoordinator
    let router: CountingRouter
    let collector: TimingCollector
    let executor: BenchExecutor
    let observer: BenchObserver
}

func makeHarness(arm: Arm) async -> Harness {
    let decisionProvider = makeDecisionProvider(arm: arm)
    let generator = BenchGenerator(delay: .milliseconds(generatorMs))
    let engine = TurnRouterEngine(decisionProvider: decisionProvider, generator: generator)
    let router = CountingRouter(inner: engine)
    let executor = BenchExecutor(stepDelay: .milliseconds(executorMs))
    let observer = BenchObserver()
    let coordinator = SessionCoordinator(dependencies: .init(
        router: router,
        gate: BenchGate(),
        executor: executor,
        observer: observer,
        voice: BenchVoice(),
        overlay: BenchOverlay(),
        journal: ActionJournal(),
        eventBus: EventBus()
    ))
    let collector = await TimingCollector(coordinator: coordinator)
    return Harness(coordinator: coordinator, router: router, collector: collector, executor: executor, observer: observer)
}

func waitForTurnEnd(_ collector: TimingCollector, timeout: Duration = .seconds(10)) async -> [LoopTimingEvent] {
    let deadline = ContinuousClock().now.advanced(by: timeout)
    while ContinuousClock().now < deadline {
        let evts = await collector.snapshot()
        if evts.contains(where: { $0.stage == .turnFinished }) { return evts }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await collector.snapshot()
}

func runCoordinatorArm(_ arm: Arm, cases: [BenchCase]) async -> [[String: Any]] {
    var rows: [[String: Any]] = []
    let harness = await makeHarness(arm: arm)
    await harness.coordinator.beginListening()
    if arm.provider == "live" {
        await harness.router.inner.decisionProvider?.warmUp()
    }
    for c in cases {
        for rep in 0..<reps {
            await harness.collector.reset()
            let before = await harness.executor.executed
            if arm.speculate {
                for partial in c.partialTranscripts {
                    await harness.coordinator.handleTranscript(partial)
                }
            }
            await harness.coordinator.runTurn(transcript: c.finalTranscript)
            let events = await waitForTurnEnd(harness.collector)
            let routeDetail = events.first(where: { $0.stage == .routeDecided })?.detail ?? "none"
            let executed = await harness.executor.executed - before
            rows.append([
                "arm": arm.name,
                "layer": arm.layer,
                "provider": arm.provider,
                "speculate": arm.speculate,
                "id": c.id,
                "route_gold": c.route,
                "route_detail": routeDetail,
                "rep": rep,
                "steps_executed": executed,
                "speech_end_to_route_ms": stageMs(events, .routeDecided),
                "speech_end_to_gate_ms": stageMs(events, .gateEvaluated),
                "speech_end_to_action_ms": stageMs(events, .actionStarted),
                "speech_end_to_first_planner_ms": stageMs(events, .firstPlannerLine),
                "turn_total_ms": ms(events.last?.elapsedSinceTurnStart),
                "reused_speculation": false,
            ])
        }
    }
    await harness.coordinator.stop()
    await harness.collector.stop()
    return rows
}

// MARK: - Direct router arm (sessionOpen: true + PreparedRoute reuse)

func runDirectArm(_ arm: Arm, cases: [BenchCase]) async -> [[String: Any]] {
    var rows: [[String: Any]] = []
    let decisionProvider = makeDecisionProvider(arm: arm)
    let generator = BenchGenerator(delay: .milliseconds(generatorMs))
    let router = TurnRouterEngine(decisionProvider: decisionProvider, generator: generator)
    let snapshot = BenchFixtures.snapshot
    let ctx = RouterSessionContext(sessionOpen: true)
    if arm.provider == "live" {
        await decisionProvider.warmUp()
    }
    let clock = ContinuousClock()

    for c in cases {
        for rep in 0..<reps {
            var prepared: PreparedRoute? = nil
            var specMs: Double = 0
            if arm.speculate, let partials = c.partialTranscripts.last {
                let s0 = clock.now
                let spec = router.speculate(
                    partial: partials,
                    snapshot: snapshot,
                    screenImage: nil,
                    context: ctx,
                    utteranceFraction: 0.75
                )
                specMs = ms(s0.duration(to: clock.now))
                if case let .probableRoute(p) = spec { prepared = p }
            }
            let t0 = clock.now
            var firstPlannerMs: Double = -1
            var routeActual = "error"
            var reused = false
            var fastMs: Double = -1
            var decMs: Double = -1
            var promptMs: Double = -1
            do {
                let decision = try await router.route(
                    transcript: c.finalTranscript,
                    snapshot: snapshot,
                    screenImage: nil,
                    context: ctx,
                    speculated: prepared
                )
                routeActual = decision.turnRoute.rawValue
                reused = decision.metrics.reusedSpeculation
                fastMs = ms(decision.metrics.fastPathDuration)
                decMs = ms(decision.metrics.decisionDuration)
                promptMs = ms(decision.metrics.plannerPromptDuration)
                if case let .planned(stream, _) = decision {
                    for try await _ in stream {
                        firstPlannerMs = ms(t0.duration(to: clock.now))
                        break
                    }
                }
            } catch {
                routeActual = "error:\(type(of: error))"
            }
            let totalMs = ms(t0.duration(to: clock.now))
            let actionReadyMs = (firstPlannerMs >= 0) ? firstPlannerMs : totalMs
            rows.append([
                "arm": arm.name,
                "layer": arm.layer,
                "provider": arm.provider,
                "speculate": arm.speculate,
                "id": c.id,
                "route_gold": c.route,
                "route_detail": routeActual,
                "rep": rep,
                "spec_ms": specMs,
                "fastpath_ms": fastMs,
                "decision_ms": decMs,
                "prompt_ms": promptMs,
                "speech_end_to_route_ms": totalMs,
                "speech_end_to_first_planner_ms": firstPlannerMs,
                "speech_end_to_action_ms": actionReadyMs,
                "reused_speculation": reused,
            ])
        }
    }
    return rows
}

func summarize(_ rows: [[String: Any]]) -> [String: Any] {
    var byArm: [String: [[String: Any]]] = [:]
    for r in rows { byArm[r["arm"] as? String ?? "?", default: []].append(r) }
    var summary: [String: Any] = ["mode": mode, "reps": reps, "total_rows": rows.count]
    for (armName, armRows) in byArm.sorted(by: { $0.key < $1.key }) {
        func vals(_ key: String) -> [Double] {
            armRows.compactMap { ($0[key] as? Double).flatMap { $0 >= 0 ? $0 : nil } }
        }
        var byRoute: [String: [String: Double]] = [:]
        var routeCounts: [String: [String: Int]] = [:]
        for route in ["local", "decision", "planner", "ignore"] {
            let subset = armRows.filter { ($0["route_gold"] as? String) == route }
            let actionVals = subset.compactMap { ($0["speech_end_to_action_ms"] as? Double).flatMap { $0 >= 0 ? $0 : nil } }
            let routeVals = subset.compactMap { ($0["speech_end_to_route_ms"] as? Double).flatMap { $0 >= 0 ? $0 : nil } }
            let plannerVals = subset.compactMap { ($0["speech_end_to_first_planner_ms"] as? Double).flatMap { $0 >= 0 ? $0 : nil } }
            byRoute[route] = [
                "n": Double(subset.count),
                "action_p50": pct(actionVals, 50),
                "action_p95": pct(actionVals, 95),
                "route_p50": pct(routeVals, 50),
                "route_p95": pct(routeVals, 95),
                "first_planner_p50": pct(plannerVals, 50),
            ]
            var counts: [String: Int] = [:]
            for r in subset {
                counts[r["route_detail"] as? String ?? "?", default: 0] += 1
            }
            routeCounts[route] = counts
        }
        let reusedCount = armRows.filter { ($0["reused_speculation"] as? Bool) == true }.count
        summary[armName] = [
            "n": armRows.count,
            "reused_speculation": reusedCount,
            "speech_end_to_route_ms": ["p50": pct(vals("speech_end_to_route_ms"), 50), "p95": pct(vals("speech_end_to_route_ms"), 95)],
            "speech_end_to_gate_ms": ["p50": pct(vals("speech_end_to_gate_ms"), 50), "p95": pct(vals("speech_end_to_gate_ms"), 95)],
            "speech_end_to_action_ms": ["p50": pct(vals("speech_end_to_action_ms"), 50), "p95": pct(vals("speech_end_to_action_ms"), 95)],
            "speech_end_to_first_planner_ms": ["p50": pct(vals("speech_end_to_first_planner_ms"), 50), "p95": pct(vals("speech_end_to_first_planner_ms"), 95)],
            "by_route": byRoute,
            "route_outcomes": routeCounts,
        ]
    }
    return summary
}

// MARK: - Main

let cases = loadBenchCases()
print("LoopLatency mode=\(mode) cases=\(cases.count) reps=\(reps) decisionMs=\(decisionMs) generatorMs=\(generatorMs) executorMs=\(executorMs)")
var allRows: [[String: Any]] = []
for arm in arms() {
    print("== arm \(arm.name) (\(arm.layer)) ==")
    let rows = arm.layer == "coordinator"
        ? await runCoordinatorArm(arm, cases: cases)
        : await runDirectArm(arm, cases: cases)
    allRows.append(contentsOf: rows)
    writeJSONL(dataRoot, "loop-latency-\(arm.name).jsonl", rows)
}
let summary = summarize(allRows)
if let d = try? JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys, .prettyPrinted]),
   let s = String(data: d, encoding: .utf8) {
    print(s)
    try? FileManager.default.createDirectory(atPath: dataRoot, withIntermediateDirectories: true)
    try? s.write(toFile: dataRoot + "/loop-latency-summary-\(mode).json", atomically: true, encoding: .utf8)
}
