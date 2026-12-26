import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The whole way of a typed request (`TurnRouterEngine`), with the real models: who acts, where the click lands, and the
/// time until the first step is known. One request at a time, so that the times are the ones a person would wait.
struct WholeRow: Codable {
    var id: String
    var verdict: String
    var by: String
    var firstMs: Double
    var endMs: Double
    var jevCalls: Int
    var jevMs: Double
    var plannerCalls: Int
    var steps: [String]
}

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var values = (jev: 0, jevMs: 0.0, planner: 0)
    func jev(_ ms: Double) { lock.withLock { values.jev += 1; values.jevMs += ms } }
    func planner() { lock.withLock { values.planner += 1 } }
    func take() -> (jev: Int, jevMs: Double, planner: Int) { lock.withLock { defer { values = (0, 0, 0) }; return values } }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

func runWhole(_ file: String, ids: [String]) async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let jevKey = environment["VERSAILLES_TYPESAFE_API_KEY"], !jevKey.isEmpty,
          let textKey = environment["VERSAILLES_ANTHROPIC_API_KEY"], !textKey.isEmpty else {
        print("a key is not set; run through scripts/with-keys.sh")
        return
    }
    let jev = JevDecisionProvider(configuration: .init(apiKey: Secret(jevKey)))
    let generator = AnthropicGenerator(configuration: .init(model: "claude-haiku-5-5", apiKey: Secret(textKey)))
    await jev.warmUp()
    await generator.warmUp()
    let tally = Tally()
    var engine = TurnRouterEngine(decisionProvider: jev, generator: generator, plannerSpeculationEnabled: false)
    engine.onDecisionCall = { tally.jev(milliseconds($0.duration)) }
    engine.onPlannerCall = { _ in tally.planner() }
    var rows: [WholeRow] = []
    for pair in pairs where ids.contains(where: { pair.id == $0 || String(pair.id.prefix(1)) == $0 }) {
        let row = try await whole(pair, engine, tally)
        rows.append(row)
        print("\(row.id) \(pair.isPresent ? "present" : "absent ") \(row.verdict) by=\(row.by) first=\(Int(row.firstMs)) end=\(Int(row.endMs)) "
            + "jev=\(row.jevCalls)(\(Int(row.jevMs))) planner=\(row.plannerCalls) | \(pair.said) | \(row.steps.joined(separator: " / "))")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try rows.map { String(decoding: try encoder.encode($0), as: UTF8.self) }.joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
    let times = rows.map(\.firstMs).sorted()
    print("calls: jev \(rows.map(\.jevCalls).reduce(0, +)), planner \(rows.map(\.plannerCalls).reduce(0, +)); first step median \(Int(times[times.count / 2])) ms")
}

private func whole(_ pair: Pair, _ engine: TurnRouterEngine, _ tally: Tally) async throws -> WholeRow {
    let now = Date()
    let started = ContinuousClock.now
    let decision = try await engine.route(
        transcript: Transcript(id: UUID(), text: pair.said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                               providerID: "bench", origin: .typed),
        snapshot: pair.scene.snapshot, screenImage: picture(of: pair.scene), screenImageFrameInPoints: screen,
        context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1), speculated: nil
    )
    var (actions, lines): ([Action], [String]) = ([], [])
    var (verdict, by, first): (String?, String, Double?) = (nil, "planner", nil)
    switch decision {
    case let .steps(steps, _, route):
        by = route == .decision ? "jev" : "local"
        actions = steps.map(\.action)
    case let .planned(stream, _):
        do {
            for try await step in stream {
                switch step {
                case let .action(step): actions.append(step.action)
                case let .control(.ask(question)): verdict = "asked"; lines.append("ask \(question)")
                case let .control(.cannot(reason)): verdict = "cannot"; lines.append("cannot \(reason)")
                case let .control(.answer(answer)): verdict = "answered"; lines.append("answer \(answer.text)")
                case .answering: break
                case .control(.done): lines.append("done")
                case .lineError: lines.append("(bad line)")
                case let .named(step): lines.append("\(step.verb) by name")
                }
                if first == nil, !actions.isEmpty || verdict != nil { first = milliseconds(started.duration(to: .now)) }
            }
        } catch { lines.append("failed: \(TextModelCallReport.kind(of: error))") }
    default: by = "none"
    }
    let end = milliseconds(started.duration(to: .now))
    if !actions.isEmpty {
        // Every click must land on what was asked; steps of another kind are judged by eye.
        let clicks = actions.compactMap { action -> Point? in
            guard case let .click(target, _, _) = action else { return nil }
            switch target {
            case let .point(point): return point
            case let .element(id): return pair.scene.snapshot.elements.first { $0.id == id }?.frame?.center ?? Point(x: -1, y: -1)
            default: return Point(x: -1, y: -1)
            }
        }
        verdict = clicks.isEmpty ? "other" : clicks.allSatisfy { lands($0, on: pair.right, in: pair.scene) } ? "ok"
            : clicks.allSatisfy { lands($0, on: pair.harmless, in: pair.scene) } ? "harmless" : "WRONG"
    }
    let calls = tally.take()
    return WholeRow(id: pair.id, verdict: verdict ?? "nothing", by: by, firstMs: first ?? end, endMs: end, jevCalls: calls.jev,
                    jevMs: calls.jevMs, plannerCalls: calls.planner,
                    steps: actions.map { (try? $0.line) ?? "?" } + lines)
}
