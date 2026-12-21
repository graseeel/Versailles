import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// jev-only-bench — the "Jev only" step loop, measured end to end.
//
// Real: SessionCoordinator, TurnRouterEngine, JevOnlyPlanner, FastPath, SafetyStepGate, option building.
// Simulated: the world (pages, load times), the executor (nothing is clicked on this Mac) and the voice.
// Jev: the real one with `--live` (paid; run through scripts/with-keys.sh; at most 40 calls, counted across
// processes in ~/versailles-data/jev-only-bench/jev-calls.count), or an offline stand-in without `--live`.
//
//   jev-only-bench [--live] [--scenarios R1,R2,...] [--runs N] [--profile realistic,heavy,ideal]
//                  [--net-ms X] [--max-calls N] [--accuracy] [--export-cases] [--out path]
//
// Output is timings, counts and page names of synthetic pages. Never the key, never anything from the screen.

// MARK: arguments

struct Args {
    var live = false
    var scenarios = ["R1", "R2", "R2b", "R3", "R4"]
    var runs = 3
    var profiles = ["realistic"]
    var maxCalls = 40
    var accuracy = false
    var extra = false
    var shortcuts = false
    var warmup = true
    var exportCases = false
    var micro = false
    var grammar = false
    var netMs = 0.0
    var out = NSString(string: "~/versailles-data/jev-only-bench/jev-only-bench.jsonl").expandingTildeInPath
}

func parseArgs() -> Args {
    var args = Args()
    var iterator = CommandLine.arguments.dropFirst().makeIterator()
    while let flag = iterator.next() {
        switch flag {
        case "--live": args.live = true
        case "--accuracy": args.accuracy = true
        case "--accuracy-extra": args.accuracy = true; args.extra = true
        case "--accuracy-shortcuts": args.accuracy = true; args.shortcuts = true
        case "--no-warmup": args.warmup = false
        case "--export-cases": args.exportCases = true
        case "--micro": args.micro = true
        case "--grammar": args.grammar = true
        case "--scenarios": args.scenarios = (iterator.next() ?? "").split(separator: ",").map(String.init)
        case "--runs": args.runs = Int(iterator.next() ?? "") ?? args.runs
        case "--profile": args.profiles = (iterator.next() ?? "").split(separator: ",").map(String.init)
        case "--max-calls": args.maxCalls = min(40, Int(iterator.next() ?? "") ?? args.maxCalls)
        case "--net-ms": args.netMs = Double(iterator.next() ?? "") ?? 0
        case "--out": args.out = NSString(string: iterator.next() ?? args.out).expandingTildeInPath
        default: FileHandle.standardError.write("unknown flag \(flag)\n".data(using: .utf8)!); exit(64)
        }
    }
    return args
}

let args = parseArgs()

// MARK: output

try? FileManager.default.createDirectory(
    atPath: (args.out as NSString).deletingLastPathComponent, withIntermediateDirectories: true
)
final class Output: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func record(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        lock.lock(); lines.append(line); lock.unlock()
    }
    var count: Int { lock.lock(); defer { lock.unlock() }; return lines.count }
    func flush(to path: String) {
        lock.lock(); defer { lock.unlock() }
        try? (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
let output = Output()
func record(_ object: [String: Any]) { output.record(object) }

func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * p).rounded()))]
}
func f(_ value: Double) -> String { value.isNaN ? "   -  " : String(format: "%6.0f", value) }

// MARK: decision provider

let counter = PaidCounter(cap: args.maxCalls)
let counted: CountingDecision?
let decision: any DecisionProvider
if args.live {
    let key = ProcessInfo.processInfo.environment["VERSAILLES_TYPESAFE_API_KEY"] ?? ""
    guard !key.isEmpty else {
        print("jev-only-bench: --live needs VERSAILLES_TYPESAFE_API_KEY (run through scripts/with-keys.sh). Nothing was sent.")
        exit(2)
    }
    let real = JevDecisionProvider(configuration: .init(model: "jev-1.16.0", apiKey: Secret(key)))
    let wrapper = CountingDecision(inner: real, counter: counter)
    counted = wrapper
    decision = wrapper
    print("live Jev: \(counter.used) of \(counter.cap) paid calls already used")
} else {
    counted = nil
    decision = OracleDecision(delay: .milliseconds(args.netMs))
    print("offline stand-in for the Jev (network delay \(Int(args.netMs)) ms); no paid call")
}

// MARK: timing collection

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
    func snapshot() -> [LoopTimingEvent] { events }
    private func append(_ event: LoopTimingEvent) { events.append(event) }
}

final class MetricsLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [(at: ContinuousClock.Instant, metrics: JevOnlyStepMetrics)] = []
    func append(_ metrics: JevOnlyStepMetrics) {
        lock.lock(); storage.append((ContinuousClock().now, metrics)); lock.unlock()
    }
    var all: [(at: ContinuousClock.Instant, metrics: JevOnlyStepMetrics)] {
        lock.lock(); defer { lock.unlock() }
        return storage
    }
}

func waitForTurnEnd(_ collector: TimingCollector, timeout: Duration = .seconds(40)) async -> [LoopTimingEvent] {
    let deadline = ContinuousClock().now.advanced(by: timeout)
    while ContinuousClock().now < deadline {
        let events = await collector.snapshot()
        if events.contains(where: { $0.stage == .turnFinished }) { return events }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await collector.snapshot()
}

// MARK: one run

struct StepTiming {
    var kind = "?"
    var gate = ""
    var gateAt: ContinuousClock.Instant?
    var started: ContinuousClock.Instant?
    var finished: ContinuousClock.Instant?
    var observed: ContinuousClock.Instant?
    var outcome = ""
}

struct Gap {
    var gap = 0.0, settle = 0.0, exec = 0.0, pageWait = 0.0, ax = 0.0, plan = 0.0, jev = 0.0, build = 0.0, overhead = 0.0
}

struct RunResult {
    var scenario: String
    var profile: String
    var run: Int
    var totalMs: Double
    var firstActionMs: Double
    var endDetail: String
    var finalPage: String
    var kinds: [String]
    var ok: Bool
    var jevCalls: Int
    var confirmations: Int
    var steps: [[String: Double]]
    var lines: [String]
    var gaps: [(gap: Double, controlled: Double, first: Bool)]
}

func runOnce(_ scenario: Scenario, profile: Profile, run: Int, label: String) async -> RunResult {
    let world = SimWorld(start: scenario.start, transition: scenario.transition, profile: profile)
    let observer = SimObserver(world: world)
    let executor = SimExecutor(world: world, profile: profile)
    let overlay = SimOverlay()
    let voice = SimVoice()
    let log = MetricsLog()
    let fastPath = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: Scenarios.apps))
    let planner = JevOnlyPlanner(decision: decision, fastPath: fastPath, onMetrics: { log.append($0) })
    await planner.prewarm()   // the app does this when listening starts (InvokedRouter.warmUp)
    let router = TurnRouterEngine(fastPath: fastPath, decisionProvider: decision, generator: nil, jevOnly: planner)
    let gate = SafetyStepGate(taintTracker: TaintTracker(), ownProcessIdentity: AgentProcessIdentity(pids: [], bundleIDPrefixes: []))
    let coordinator = SessionCoordinator(dependencies: .init(
        router: router, gate: gate, executor: executor, observer: observer, voice: voice,
        overlay: overlay, journal: ActionJournal(), eventBus: EventBus()
    ))
    let collector = await TimingCollector(coordinator: coordinator)
    await counted?.setLabel("\(scenario.id)/\(label)")
    let callsBefore = await counted?.records.count ?? 0
    let oracleBefore = await (decision as? OracleDecision)?.calls ?? 0
    var visibleGaps: [(gap: Double, controlled: Double, first: Bool)] = []
    await coordinator.beginListening()
    await observer.resetReads()

    let now = Date()
    let transcript = Transcript(
        id: UUID(), text: scenario.request, isFinal: true, locale: "pt-BR",
        startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID
    )
    let clock = ContinuousClock()
    let started = clock.now
    await coordinator.runTurn(transcript: transcript)
    let events = await waitForTurnEnd(collector)
    let wall = started.duration(to: clock.now)
    await collector.stop()
    await coordinator.stop()

    // Fold the events into steps.
    var steps: [StepTiming] = []
    var pendingGate: (String, ContinuousClock.Instant)?
    var endDetail = "none"
    for event in events {
        switch event.stage {
        case .gateEvaluated: pendingGate = (event.detail ?? "", event.timestamp)
        case .actionStarted:
            var step = StepTiming(started: event.timestamp)
            if let pendingGate { step.gate = pendingGate.0; step.gateAt = pendingGate.1 }
            pendingGate = nil
            steps.append(step)
        case .actionFinished:
            if !steps.isEmpty { steps[steps.count - 1].finished = event.timestamp; steps[steps.count - 1].outcome = event.detail ?? "" }
        case .snapshotUpdated where event.detail == "reobserve":
            if !steps.isEmpty { steps[steps.count - 1].observed = event.timestamp }
        case .turnFinished: endDetail = event.detail ?? "?"
        default: break
        }
    }
    let turnStart = events.first.map { $0.timestamp.advanced(by: Duration.zero - $0.elapsedSinceTurnStart) } ?? started
    let endAt = events.last(where: { $0.stage == .turnFinished })?.timestamp
    let applied = await world.applied
    for index in steps.indices where index < applied.count { steps[index].kind = applied[index] }
    // Reads taken after an action, in order: [i] belongs to the observation that followed step i.
    if ProcessInfo.processInfo.environment["JEVONLY_DEBUG"] != nil {
        let all = await observer.reads
        print("   [debug] reads: \(all.map { ($0.afterAction ? "after" : "initial") + ":" + String(Int(ms($0.ax))) }.joined(separator: ","))")
    }
    let afterReads = await observer.reads.filter(\.afterAction)
    let initialReads = await observer.reads.filter { !$0.afterAction }
    let rounds = log.all

    // Per step: everything that happened between the previous effect and this one.
    var rows: [[String: Double]] = []
    var previousEffect = turnStart
    var previousVisibleEffect = turnStart
    var accumulator = Gap()
    var visibleIndex = 0
    var lines: [String] = []
    for (index, step) in steps.enumerated() {
        guard let startedAt = step.started, let finishedAt = step.finished else { continue }
        let exec = ms(startedAt.duration(to: finishedAt))
        var lead = ms(previousEffect.duration(to: startedAt))
        var settlePrev = 0.0, axPrev = 0.0, observePrev = 0.0, plan = 0.0, jev = 0.0, build = 0.0, roundTotal = 0.0
        if index > 0 {
            let prev = steps[index - 1]
            let read = index - 1 < afterReads.count ? afterReads[index - 1] : nil
            settlePrev = read.map { ms($0.settle) } ?? 0
            axPrev = read.map { ms($0.ax) } ?? 0
            observePrev = (prev.finished != nil && prev.observed != nil) ? ms(prev.finished!.duration(to: prev.observed!)) : 0
            let planStart = prev.observed ?? prev.finished ?? startedAt
            plan = ms(planStart.duration(to: startedAt))
            if let round = rounds.first(where: { $0.at >= planStart && $0.at <= startedAt }) {
                jev = round.metrics.decisionDuration.map(ms) ?? 0
                build = ms(round.metrics.buildDuration)
                roundTotal = ms(round.metrics.totalDuration)
            }
        } else {
            // First action: the initial observation (AX read) and the routing, before anything starts.
            axPrev = initialReads.last.map { ms($0.ax) } ?? 0   // the one the turn waited for (an earlier prefetch may have been cancelled)
            plan = max(0, lead - axPrev)
            if let round = rounds.first(where: { $0.at <= startedAt }) {
                jev = round.metrics.decisionDuration.map(ms) ?? 0
                build = ms(round.metrics.buildDuration)
                roundTotal = ms(round.metrics.totalDuration)
            }
        }
        lead = max(lead, 0)
        let isWait = step.kind == "wait"
        accumulator.settle += settlePrev
        accumulator.ax += axPrev
        accumulator.plan += plan
        accumulator.jev += jev
        accumulator.build += build
        if isWait { accumulator.pageWait += exec } else { accumulator.exec += exec }
        accumulator.overhead += max(0, observePrev - settlePrev - axPrev)
        let row: [String: Double] = [
            "step": Double(index), "visible": isWait ? 0 : 1, "lead_ms": lead, "exec_ms": exec, "settle_prev_ms": settlePrev,
            "ax_prev_ms": axPrev, "observe_prev_ms": observePrev, "plan_ms": plan, "round_ms": roundTotal,
            "jev_ms": jev, "build_ms": build, "effect_ms": ms(turnStart.duration(to: finishedAt)),
        ]
        rows.append(row)
        if !isWait {
            let gap = ms(previousVisibleEffect.duration(to: finishedAt))
            accumulator.gap = gap
            let controlled = accumulator.ax + accumulator.plan + accumulator.overhead
            lines.append(String(
                format: "    visible %d  %-8@ gap %5.0f ms = app: settle %4.0f + exec %3.0f | page-wait %4.0f | Versailles: AX %3.0f + plan %4.0f (build %2.0f, Jev %4.0f)  -> controlled %4.0f ms  gate:%@",
                visibleIndex + 1, step.kind as NSString, gap, accumulator.settle, accumulator.exec, accumulator.pageWait,
                accumulator.ax, accumulator.plan + accumulator.overhead, accumulator.build, accumulator.jev, controlled, step.gate as NSString
            ))
            visibleGaps.append((gap: gap, controlled: controlled, first: visibleIndex == 0))
            previousVisibleEffect = finishedAt
            accumulator = Gap()
            visibleIndex += 1
        }
        previousEffect = finishedAt
    }
    let kinds = steps.map(\.kind)
    let finalPage = await world.pageName
    let ok: Bool
    if scenario.expectsStop {
        ok = kinds == scenario.expectedKinds && endDetail == "cannot"
    } else {
        ok = kinds.filter { $0 != "wait" } == scenario.expectedKinds && finalPage == scenario.successPage && endDetail == "done"
    }
    let jevCalls: Int
    if let counted {
        jevCalls = await counted.records.count - callsBefore
    } else if let oracle = decision as? OracleDecision {
        jevCalls = await oracle.calls - oracleBefore
    } else {
        jevCalls = 0
    }
    let firstAction = steps.first?.finished.map { ms(turnStart.duration(to: $0)) } ?? .nan
    let result = RunResult(
        scenario: scenario.id, profile: profile.name, run: run, totalMs: ms(wall), firstActionMs: firstAction,
        endDetail: endDetail, finalPage: finalPage, kinds: kinds, ok: ok, jevCalls: jevCalls,
        confirmations: await overlay.confirmations, steps: rows, lines: lines, gaps: visibleGaps
    )
    for row in rows {
        var object: [String: Any] = ["scenario": scenario.id, "profile": profile.name, "run": run, "live": args.live]
        for (key, value) in row { object[key] = value }
        record(object)
    }
    record([
        "scenario": scenario.id, "profile": profile.name, "run": run, "live": args.live, "summary": true,
        "total_ms": result.totalMs, "first_action_ms": firstAction.isNaN ? -1 : firstAction, "end": endDetail,
        "final_page": finalPage, "kinds": kinds.joined(separator: ","), "ok": ok, "jev_calls": jevCalls,
        "confirmations": result.confirmations,
    ])
    return result
}

// MARK: scenarios

func runScenarios() async {
    await decision.warmUp()
    for profileName in args.profiles {
        guard let profile = Profile.named(profileName) else { print("unknown profile \(profileName)"); continue }
        print("\n== profile \(profile.name): AX read \(Int(ms(profile.axRead))) ms, settle ceiling \(Int(ms(profile.settleCeiling))) ms, pages x\(profile.readyScale)")
        var allGaps: [Double] = []
        var allControlled: [Double] = []
        var firsts: [Double] = []
        var laterGaps: [Double] = []
        var laterControlled: [Double] = []
        var failures = 0
        for id in args.scenarios {
            guard let scenario = Scenarios.all.first(where: { $0.id == id }) else { print("unknown scenario \(id)"); continue }
            print("-- \(scenario.id): \"\(scenario.request)\"")
            for run in 0..<args.runs {
                let result = await runOnce(scenario, profile: profile, run: run, label: profile.name)
                if run == 0 || !result.ok { result.lines.forEach { print($0) } }
                if !result.ok { failures += 1 }
                print(String(
                    format: "   run %d: %@  total %5.0f ms, ends '%@' on '%@', %d Jev call(s), %d confirmation(s)",
                    run + 1, result.ok ? "OK  " : "FAIL", result.totalMs, result.endDetail, result.finalPage,
                    result.jevCalls, result.confirmations
                ))
                for entry in result.gaps {
                    allGaps.append(entry.gap)
                    allControlled.append(entry.controlled)
                    if entry.first { firsts.append(entry.gap) } else { laterGaps.append(entry.gap); laterControlled.append(entry.controlled) }
                }
            }
        }
        if !allGaps.isEmpty {
            let under = allGaps.filter { $0 < 1000 }.count
            print(String(format: "\nprofile %@ — %d runs failed. Gap between consecutive VISIBLE actions (the first counts from the end of the request):",
                         profile.name as NSString, failures))
            print(String(format: "   all %d: p50 %.0f ms, p95 %.0f ms, max %.0f ms; %d under 1000 ms", allGaps.count,
                         percentile(allGaps, 0.5), percentile(allGaps, 0.95), allGaps.max() ?? 0, under))
            print(String(format: "   first action: p50 %.0f ms, p95 %.0f ms | later actions: p50 %.0f ms, p95 %.0f ms, max %.0f ms (n=%d)",
                         percentile(firsts, 0.5), percentile(firsts, 0.95), percentile(laterGaps, 0.5), percentile(laterGaps, 0.95), laterGaps.max() ?? 0, laterGaps.count))
            print(String(format: "   Versailles-controlled part of each gap (AX read + planning incl. Jev): p50 %.0f ms, p95 %.0f ms, max %.0f ms",
                         percentile(allControlled, 0.5), percentile(allControlled, 0.95), allControlled.max() ?? 0))
        }
    }
}

// MARK: accuracy (one Jev call per case, through the real planner)

func runAccuracy() async {
    if args.warmup { await decision.warmUp() }
    let skip: Set<String> = ["g-images-tab", "notes-folder", "mail-attach", "yt-filter-shorts"]
    let cases = args.shortcuts ? StepCases.shortcuts() : (args.extra ? StepCases.extra() : StepCases.all().filter { !skip.contains($0.name) })
    print("\n== accuracy: \(cases.count) cases through JevOnlyPlanner (guard + confidence as in production)")
    var correct = 0
    var times: [Double] = []
    var localCount = 0
    for c in cases {
        await counted?.setLabel("acc/\(c.name)")
        let log = MetricsLog()
        let fast = FastPathEngine()
        let planner = JevOnlyPlanner(decision: decision, fastPath: fast, onMetrics: { log.append($0) })
        let now = Date()
        let transcript = Transcript(
            id: UUID(), text: c.clause, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID
        )
        let started = ContinuousClock().now
        let planned = await planner.nextSteps(
            transcript: transcript, snapshot: c.screen, metadata: nil, generation: 1,
            replanReason: nil, startsTurn: true, done: []
        )
        let elapsed = ms(started.duration(to: ContinuousClock().now))
        let metrics = log.all.last?.metrics
        let kind = metrics?.kind.rawValue ?? "?"
        var chosen: String?
        var firstAction: Action?
        for step in planned {
            if case let .action(action) = step {
                if firstAction == nil { firstAction = action.action }
                if case let .click(.element(id), _, _) = action.action {
                    chosen = c.screen.elements.first { $0.id == id }?.label
                }
            }
        }
        let isShortcut: Bool = {
            switch firstAction {
            case .press?, .scroll?: return true
            default: return false
            }
        }()
        let outcome: String
        let isCorrect: Bool
        if let goldAction = c.goldAction {
            outcome = isShortcut ? "shortcut" : (chosen == nil ? kind : "chose-element")
            isCorrect = firstAction.map(goldAction) ?? false
        } else if isShortcut && c.goldNeedle == nil && c.composeExpected == nil {
            outcome = "shortcut-wrong"
            isCorrect = false
        } else if let expectCompose = c.composeExpected {
            outcome = kind
            isCorrect = expectCompose ? kind == "composeNeeded" : kind != "composeNeeded" && kind != "failed"
        } else if let needle = c.goldNeedle {
            outcome = chosen == nil ? kind : "chose"
            isCorrect = chosen?.contains(needle) == true
        } else {
            outcome = chosen == nil ? kind : "chose-wrong"
            isCorrect = chosen == nil && (kind == "noOption" || kind == "lookAgain")
        }
        if kind == "local" { localCount += 1 }
        if kind != "local" { times.append(elapsed) }
        if isCorrect { correct += 1 }
        print(String(format: "   %@ %-16@ %-12@ options %2d  round %5.0f ms (jev %5.0f)",
                     isCorrect ? "ok  " : "MISS", c.name as NSString, outcome as NSString, metrics?.optionCount ?? 0,
                     elapsed, ms(metrics?.decisionDuration ?? .zero)))
        record(["accuracy": true, "case": c.name, "kind": kind, "correct": isCorrect, "round_ms": elapsed,
                "jev_ms": ms(metrics?.decisionDuration ?? .zero), "options": metrics?.optionCount ?? 0, "live": args.live])
    }
    print(String(format: "accuracy: %d of %d correct (%d closed locally with no call); rounds with a Jev call: p50 %.0f ms, p95 %.0f ms",
                 correct, cases.count, localCount, percentile(times, 0.5), percentile(times, 0.95)))
}

// MARK: export cases for the on-device comparison

func exportCases() {
    let builder = JevOnlyOptionBuilder()
    var exported: [[String: Any]] = []
    for c in StepCases.all().filter({ $0.composeExpected == nil }) + StepCases.extra() {
        let options = builder.build(clause: c.clause, snapshot: c.screen, metadata: nil, typedText: nil, fieldsOnly: false)
        let gold = c.goldNeedle.flatMap { needle in options.first { $0.label.contains(needle) }?.key } ?? "none"
        exported.append([
            "name": c.name, "clause": c.clause, "app": c.screen.app.name,
            "options": options.map { ["key": $0.key, "label": $0.label] }, "gold": gold,
        ])
    }
    let path = NSString(string: "~/versailles-data/jev-only-bench/choice-cases.json").expandingTildeInPath
    if let data = try? JSONSerialization.data(withJSONObject: exported, options: [.prettyPrinted, .sortedKeys]) {
        try? data.write(to: URL(fileURLWithPath: path))
        print("exported \(exported.count) choice cases (synthetic pages) to \(path)")
    }
}

// MARK: micro (what the app does locally per step, on a page of about 100 elements)

func runMicro() {
    let snapshot = Screens.youtubeResults()
    let builder = JevOnlyOptionBuilder()
    let clock = ContinuousClock()
    var times: [Double] = []
    var optionCount = 0
    for _ in 0..<300 {
        let start = clock.now
        optionCount = builder.build(clause: "clica no primeiro vídeo", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false).count
        times.append(ms(start.duration(to: clock.now)))
    }
    print(String(format: "option build on %d elements -> %d options: first call %.2f ms, p50 %.2f ms, p95 %.2f ms, max %.2f ms",
                 snapshot.elements.count, optionCount, times[0], percentile(Array(times.dropFirst()), 0.5), percentile(Array(times.dropFirst()), 0.95), times.max() ?? 0))
    // With the observer's metadata (the production path) the classification is not repeated.
    let metadata = ObservationMetadata()
    var withMetadata: [Double] = []
    for _ in 0..<300 {
        let start = clock.now
        _ = builder.build(clause: "clica no primeiro vídeo", snapshot: snapshot, metadata: metadata, typedText: nil, fieldsOnly: false)
        withMetadata.append(ms(start.duration(to: clock.now)))
    }
    print(String(format: "option build with the observer's metadata (production path): p50 %.2f ms, p95 %.2f ms",
                 percentile(withMetadata, 0.5), percentile(withMetadata, 0.95)))
    // A fresh redactor each time: what a new planner pays on its first call.
    var fresh: [Double] = []
    for _ in 0..<20 {
        let start = clock.now
        _ = JevOnlyOptionBuilder().build(clause: "clica no primeiro vídeo", snapshot: snapshot, metadata: nil, typedText: nil, fieldsOnly: false)
        fresh.append(ms(start.duration(to: clock.now)))
    }
    print(String(format: "with a new builder each time: p50 %.2f ms, max %.2f ms", percentile(fresh, 0.5), fresh.max() ?? 0))
    // Where the build time goes.
    func timed(_ name: String, _ body: () -> Void) {
        var samples: [Double] = []
        for _ in 0..<100 {
            let start = clock.now
            body()
            samples.append(ms(start.duration(to: clock.now)))
        }
        print(String(format: "   %-44@ p50 %.3f ms", name as NSString, percentile(samples, 0.5)))
    }
    let redactor = PrivacyRedactor()
    let labels = snapshot.elements.compactMap(\.label).prefix(40)
    timed("SurfaceClassifier.isSecureTextField (all)") { for e in snapshot.elements { _ = SurfaceClassifier.isSecureTextField(e) } }
    timed("PrivacyRedactor.redactText (40 labels)") { for l in labels { _ = redactor.redactText(l) } }
    timed("TextNormalizer.normalize (all labels)") { for e in snapshot.elements { _ = TextNormalizer.normalize(e.label ?? "") } }
    let fast = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: Scenarios.apps))
    var local: [Double] = []
    for clause in ["pesquisa no YouTube lo-fi", "clica em nova nota", "clica no primeiro vídeo", "digita comprar leite", "abre as notas"] {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: clause, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        var samples: [Double] = []
        for _ in 0..<50 {
            let start = clock.now
            _ = fast.evaluate(transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
            samples.append(ms(start.duration(to: clock.now)))
        }
        local.append(percentile(samples, 0.5))
        print(String(format: "FastPath on a ~%d element screen: %-28@ p50 %.2f ms", snapshot.elements.count, "\"\(clause)\"" as NSString, percentile(samples, 0.5)))
    }
}

// MARK: grammar coverage (which common phrases the local grammar closes with no network)

func runGrammar() {
    let fast = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: Scenarios.apps))
    let snapshot = Screens.youtubeResults()
    let phrases = [
        "abre as notas", "abre o Ardia", "abre o site do GitHub", "pesquisa no Google clima de amanhã", "pesquisa lo-fi no YouTube",
        "clica em entrar", "clica em Nova nota", "clica no primeiro vídeo", "clica no botão de pesquisa por voz",
        "digita comprar leite", "escreve olá mundo", "escreve uma lista de compras", "rola pra baixo", "rola para cima",
        "volta a página", "avança a página", "fecha essa aba", "nova aba", "recarrega a página", "pausa a música",
        "toca a próxima música", "aumenta o volume", "copia", "cola", "desfaz", "seleciona tudo", "salva",
        "aperta enter", "vai para o início da página", "dá zoom", "tira um print", "muda para o Mail",
        "resume esse e-mail", "responde o e-mail dizendo que sim", "organiza minhas fotos de ontem",
    ]
    var local = 0, planner = 0, other = 0
    for phrase in phrases {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: phrase, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        let result = fast.evaluate(transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
        let kinds = result.actions.map { WorldKind.name($0) }.joined(separator: "+")
        switch result.route {
        case .local where !result.actions.isEmpty: local += 1
        case .planner: planner += 1
        default: other += 1
        }
        print(String(format: "   %-44@ route=%@ actions=%@", "\"\(phrase)\"" as NSString, "\(result.route)" as NSString, (kinds.isEmpty ? "-" : kinds) as NSString))
    }
    print("local with actions: \(local), to the planner: \(planner), other: \(other), of \(phrases.count)")
}

enum WorldKind {
    static func name(_ action: Action) -> String {
        switch action {
        case .openApplication: return "open-app"
        case .openURL: return "open-url"
        case .click: return "click"
        case .typeText: return "type"
        case .press: return "key"
        case .scroll: return "scroll"
        case .wait: return "wait"
        default: return "other"
        }
    }
}

// MARK: main

if args.grammar { runGrammar(); exit(0) }
if args.micro { runMicro(); exit(0) }
if args.exportCases { exportCases() }
if args.accuracy { await runAccuracy() } else if !args.exportCases { await runScenarios() }
if let counted {
    let records = await counted.records
    let latencies = records.map { ms($0.latency) }
    print(String(format: "\npaid calls this process: %d (total used %d of %d); client-side latency p50 %.0f ms, p95 %.0f ms",
                 records.count, counter.used, counter.cap, percentile(latencies, 0.5), percentile(latencies, 0.95)))
}
output.flush(to: args.out)
print("wrote \(output.count) rows to \(args.out)")
