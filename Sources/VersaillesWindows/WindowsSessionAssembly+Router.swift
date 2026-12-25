import CWinNative
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

extension WindowsSessionAssembly {
    /// The router of one session: the grammar, the models that answer (`+Providers`) and what only the screen knows (`+Screen`).
    func makeRouter(registry: ProviderRegistry) async -> any TurnRouter {
        await makeRouterWithFastPath(registry: registry, keepFastPath: true).router
    }

    func makeRouterWithFastPath(registry: ProviderRegistry, keepFastPath: Bool) async -> (router: any TurnRouter, fastPath: FastPathEngine) {
        let applications = namedApplications()
        let fastPath = makeFastPath(over: applications)
        if keepFastPath { stateLock.withLock { self.fastPath = fastPath } }
        let models = await models(in: registry)
        // Internal switch, off by default: with no text model the Jev steps
        // the request over options built from the screen.
        let jevOnly = models.decision.flatMap { provider -> JevOnlyPlanner? in
            guard JevOnlySettings.isEnabled() else { return nil }
            return JevOnlyPlanner(decision: provider, fastPath: fastPath, onMetrics: { metrics in
                let ms = { (d: Duration?) in d.map { Int(Double($0.components.seconds) * 1000 + Double($0.components.attoseconds) / 1e15) } ?? -1 }
                let outcome = metrics.kind == .failed ? "error" : "ok"
                let imageFields = metrics.decisionDuration == nil ? "" : " hasImage=false imageBytes=0 outcome=\(outcome)"
                WindowsTrace.log("jevonly: kind=\(metrics.kind.rawValue) clause=\(metrics.clauseIndex + 1)/\(metrics.clauseCount) "
                    + "options=\(metrics.optionCount) build_ms=\(ms(metrics.buildDuration)) "
                    + "decision_ms=\(ms(metrics.decisionDuration)) total_ms=\(ms(metrics.totalDuration))\(imageFields)")
            })
        }
        WindowsTrace.log("router: decision=\(models.decision?.id.rawValue ?? "none") "
            + "planner=[\(models.generators.map(\.id.rawValue).joined(separator: ", "))] jevonly=\(jevOnly != nil)")
        var engine = TurnRouterEngine(
            fastPath: fastPath,
            decisionProvider: models.decision,
            generator: GeneratorFallback.make(models.generators),
            plannerPromptBuilder: PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: true)),
            planParser: StreamingPlanParser(configuration: StreamingPlanParserConfiguration(isWindows: true)),
            jevOnly: jevOnly
        )
        engine.missingDecision = models.missingDecision
        engine.shortTimeFormat = { nativeString(versailles_win_short_time_format()) }
        connectScreen(to: &engine, over: applications)
        engine.onPlannerCall = { report in WindowsTrace.log(report.logLine) }
        engine.onDecisionCall = { report in WindowsTrace.log(report.logLine) }
        engine.onSpeculation = { event in WindowsTrace.log(event.logLine) }
        engine.onScreenIntent = { report in WindowsTrace.log(report.logLine) }
        engine.onOrdinalGiveUp = { report in WindowsTrace.log(report.logLine) }
        engine.onStageText = { stage, text in ShortcutTrace.transcripts.record(stage, text) }
        // The session, and its router with it, goes from one request to the next.
        return (InvokedRouter(engine: engine, agent: agentIdentity(), isOfOnePress: false, log: { WindowsTrace.log($0) }), fastPath)
    }
}
