import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Requests with several steps ("abre o Ardia, entra no YouTube e coloca…") are never dropped.
///
/// Before this change the router sent the whole request to the planner and, with only the decision model
/// connected (the onboarding default), answered "Não consegui decidir como agir; nenhum gerador
/// disponível." with nothing done. `jevOnlyOpensTheBrowserAndSaysWhatTheRestNeeds` reproduces that turn.
@Suite("MultiStepRequest")
struct MultiStepRequestTests {
    private static let request = "Abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy"

    private func catalog() -> InstalledAppsCatalog {
        InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
        ])
    }

    private func typed(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR",
            startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID
        )
    }

    private func browserSnapshot() -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 42),
            elements: [
                ScreenElement(
                    id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField",
                    title: nil, label: "Endereço", value: nil, placeholder: "Pesquisar ou digitar endereço",
                    frame: Rect(x: 0, y: 0, width: 400, height: 30), isEnabled: true, isFocused: true,
                    actions: []
                ),
            ],
            capturedAt: Date(),
            focusedElement: ElementID(rawValue: "e1")
        )
    }

    /// The decision model the onboarding sets up by default; it classifies, it does not plan.
    private func jev() -> FakeDecisionProvider {
        FakeDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "agent_task", scores: ["agent_task": 0.9]),
        ])
    }

    private func collect(_ decision: RouteDecision) async throws -> [PlannedStep] {
        guard case let .planned(stream, _) = decision else {
            Issue.record("expected a planned stream, got \(decision.turnRoute.rawValue): \(decision)")
            return []
        }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        return steps
    }

    private func mentionsTextModel(_ message: String) -> Bool {
        message.contains("modelo de texto") || message.contains("text model")
    }

    // MARK: Only the decision model connected

    @Test func jevOnlyOpensTheBrowserAndSaysWhatTheRestNeeds() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog()), decisionProvider: jev())
        let decision = try await router.route(
            transcript: typed(Self.request), snapshot: RoutingFixtures.snapshot(named: "notes-editor"),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        let steps = try await collect(decision)
        // The opening and the YouTube search page, both local, then what the rest needs.
        #expect(steps.count == 3)
        guard case let .action(open)? = steps.first else {
            Issue.record("the first step must be the local opening, got \(steps)")
            return
        }
        #expect(open.action == .openApplication(name: "Ardia"))
        #expect(open.origin == .fastPath)
        guard case let .control(.cannot(reason))? = steps.last else {
            Issue.record("the rest must be explained, got \(steps)")
            return
        }
        #expect(reason.contains("Ardia"))
        #expect(reason.contains("coloca Clair de Lune do Debussy"))
        #expect(mentionsTextModel(reason))
    }

    @Test func jevOnlyStillSearchesTheWebLocally() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog()), decisionProvider: jev())
        let decision = try await router.route(
            transcript: typed("pesquisa no Google o clima de amanhã"), snapshot: browserSnapshot(),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, .local) = decision, let first = steps.first else {
            Issue.record("expected one local step, got \(decision)")
            return
        }
        guard case let .openURL(url) = first.action else {
            Issue.record("expected open-url, got \(first.action)")
            return
        }
        #expect(url.host == "www.google.com")
    }

    @Test func jevOnlyTaskWithoutALocalFirstStepSaysATextModelIsMissing() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog()), decisionProvider: jev())
        let decision = try await router.route(
            transcript: typed("organiza minhas fotos de ontem"), snapshot: browserSnapshot(),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .unableToDecide(message, _) = decision else {
            Issue.record("expected an explanation, got \(decision)")
            return
        }
        #expect(mentionsTextModel(message))
        #expect(!message.contains("reformular"))
    }

    @Test func withoutATextModelTheContinuationExplainsInsteadOfStoppingSilently() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog()), decisionProvider: jev())
        let context = RoutingContext(snapshot: browserSnapshot(), iteration: 1, sessionOpen: true)
        let stream = try #require(try await router.continuePlanner(transcript: typed(Self.request), context: context))
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        guard case let .control(.cannot(reason))? = steps.first, steps.count == 1 else {
            Issue.record("expected one cannot control, got \(steps)")
            return
        }
        #expect(mentionsTextModel(reason))

        // After a failed step nothing claims the app opened: the coordinator says what failed.
        var failed = context
        failed.replanReason = "open failed"
        #expect(try await router.continuePlanner(transcript: typed(Self.request), context: failed) == nil)
    }

    // MARK: A text model connected

    @Test func theOpeningRunsFirstAndThePlannerSeesTheNewScreen() async throws {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("press cmd+l\ntype \"youtube.com\" focused\npress return\n"),
            .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)),
        ])
        let router = TurnRouterEngine(
            fastPath: FastPathEngine(appResolver: catalog()), decisionProvider: jev(), generator: generator
        )
        let decision = try await router.route(
            transcript: typed(Self.request), snapshot: RoutingFixtures.snapshot(named: "notes-editor"),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        let first = try await collect(decision)
        // Only the local steps (the opening and the YouTube search page, direct writing), and no terminal control:
        // the coordinator observes again and continues.
        #expect(first.count == 2)
        if case let .action(open)? = first.first {
            #expect(open.action == .openApplication(name: "Ardia"))
        } else {
            Issue.record("expected the opening, got \(first)")
        }
        // Nothing was planned from the stale screen.
        #expect(generator.recordedRequests().isEmpty)

        let context = RoutingContext(snapshot: browserSnapshot(), iteration: 1, sessionOpen: true)
        let stream = try #require(try await router.continuePlanner(transcript: typed(Self.request), context: context))
        var next: [PlannedStep] = []
        for try await step in stream { next.append(step) }
        let actions = next.compactMap { step -> Action? in
            if case let .action(action) = step { return action.action }
            return nil
        }
        #expect(actions.count == 3)
        let prompt = try #require(generator.recordedRequests().first).messages
            .flatMap(\.content)
            .compactMap { part -> String? in
                if case let .text(text) = part { return text }
                return nil
            }
            .joined(separator: "\n")
        // The whole request and the new screen go to the planner.
        #expect(prompt.contains("Clair de Lune do Debussy"))
        #expect(prompt.contains("Endereço"))
    }

    // MARK: The planner prompt

    @Test func thePlannerIsToldItCanDoAnyTaskAndHowToEndWithAReason() {
        let builder = PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: false, isLinux: false))
        let request = builder.makeRequest(transcript: typed(Self.request), snapshot: browserSnapshot())
        guard case let .text(system)? = request.messages.first?.content.first else {
            Issue.record("expected a system text")
            return
        }
        #expect(system.contains("can do any multi-step task"))
        #expect(system.contains("cannot \"REASON\""))
        #expect(system.contains("search_query="))
        #expect(system.contains("cmd+l"))
        #expect(system.contains("stop without done"))
        let onWindows = PlannerPromptBuilder(configuration: PlannerPromptConfiguration(isWindows: true, isLinux: false)).makeRequest(transcript: typed(Self.request), snapshot: browserSnapshot())
        if case let .text(theirs)? = onWindows.messages.first?.content.first {
            #expect(theirs.contains("can do any multi-step task") && theirs.contains("ctrl+l") && !theirs.contains("cmd+l"))
        }
        // Measured the prompt cost: the hints and the rule for questions add under 1,650 bytes to the default prompt…
        let tight = PlannerPromptBuilder(configuration: PlannerPromptConfiguration(promptTokenBudget: 1_500, isWindows: false, isLinux: false))
            .makeRequest(transcript: typed(Self.request), snapshot: browserSnapshot())
        guard case let .text(tightSystem)? = tight.messages.first?.content.first else {
            Issue.record("expected a system text")
            return
        }
        // The search pages are generated from `SearchSites.standard`, so
        // they grow with the table: the hints' own text and the rule for questions stay under 1,650 bytes, and each site costs a bounded line.
        let pages = builder.searchPages
        #expect(system.utf8.count - tightSystem.utf8.count - pages.utf8.count < 1_650)
        #expect(pages.utf8.count <= 20 + 80 * SearchSites.standard.count)
        // …and a tight budget keeps the prompt exactly as it was, without them.
        #expect(!tightSystem.contains("multi-step"))
        #expect(!tightSystem.contains("cannot"))
    }

    @Test func theSearchPagesComeFromTheSitesTableWithNoSiteWrittenInThePrompt() {
        // Every row of the table it is told about is in the prompt, as its own search page, and no other row.
        let system = systemText(PlannerPromptBuilder())
        for site in SearchSites.standard {
            #expect(system.contains(PlannerPromptBuilder.searchTemplate(site) ?? "missing") == site.isTold)
        }
        #expect(system.contains("https://www.youtube.com/results?search_query=TERMS"))
        #expect(system.contains("https://lista.mercadolivre.com.br/TERMS-WITH-HYPHENS"))
        // Another table: its site is there, and no site of the standard table is named anywhere.
        let own = SearchSite(names: ["Exemplo"], home: "https://busca.example.org",
                             page: .queryItem(base: "https://busca.example.org/r", name: "w"))
        let other = systemText(PlannerPromptBuilder(configuration: PlannerPromptConfiguration(searchSites: [own])))
        #expect(other.contains("https://busca.example.org/r?w=TERMS"))
        for name in ["youtube", "google", "wikipedia", "mercadolivre", "amazon", "github"] {
            #expect(!other.lowercased().contains(name))
        }
        // An empty table leaves the line out instead of an empty list.
        let none = systemText(PlannerPromptBuilder(configuration: PlannerPromptConfiguration(searchSites: [])))
        #expect(!none.contains("Search pages:"))
        #expect(none.contains("Web search:"))
    }

    @Test func theFixedPartOfThePlannerPromptIsTheSameBytesForEveryRequest() {
        // Prefix caching (OpenAI, Anthropic, Gemini) needs the start of the prompt byte-identical across calls:
        // the system message never carries the request, the screen or the history.
        let builder = PlannerPromptBuilder()
        let first = builder.makeRequest(transcript: typed(Self.request), snapshot: browserSnapshot())
        let second = builder.makeRequest(transcript: typed("pesquisa receita de bolo"), snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 7), windowTitle: "Notas", elements: [], capturedAt: Date()))
        #expect(first.messages.first == second.messages.first)
        #expect(first.messages.first?.role == .system)
        #expect(first.messages.dropFirst().allSatisfy { $0.role != .system })
    }

    private func systemText(_ builder: PlannerPromptBuilder) -> String {
        let request = builder.makeRequest(transcript: typed(Self.request), snapshot: browserSnapshot())
        guard case let .text(system)? = request.messages.first?.content.first else { return "" }
        return system
    }

    @Test func theParserReadsCannotAsATerminalControl() async throws {
        let parser = StreamingPlanParser()
        let text = "cannot \"O app Spotify não está instalado.\"\ncannot sem aspas\n"
        let source = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            continuation.yield(.textDelta(text))
            continuation.yield(.finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)))
            continuation.finish()
        }
        var steps: [PlannedStep] = []
        for try await step in parser.parse(source, snapshot: browserSnapshot(), snapshotGeneration: 1) {
            steps.append(step)
        }
        #expect(steps.first == .control(.cannot("O app Spotify não está instalado.")))
    }
}
