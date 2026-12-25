import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

@Suite("AgentTestScript")
struct AgentTestScriptTests {
    private func script(_ json: String) throws -> AgentTestScript {
        try AgentTestScript.decode(Data(json.utf8))
    }

    private func request(_ keys: [String: DecisionQuestion.Kind]) -> DecisionRequest {
        DecisionRequest(evidence: [NamedEvidence(key: "utterance", value: .text("x"))],
                        questions: keys.mapValues { DecisionQuestion(instructions: "q", kind: $0) })
    }

    private let routeQuestion = DecisionQuestion.Kind.choice(options: [
        ChoiceOption(key: "local_command", label: "a"), ChoiceOption(key: "agent_task", label: "b"),
        ChoiceOption(key: "not_for_me", label: "c"),
    ], allowNone: false)

    private func text(of stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> (String, Bool) {
        var text = ""
        var finished = false
        for try await event in stream {
            switch event {
            case let .textDelta(delta): text += delta
            case .finished: finished = true
            }
        }
        return (text, finished)
    }

    @Test func decodesDecisionsAndPlans() throws {
        let parsed = try script("""
        {"version": 1,
         "decisions": [{"route": {"choice": "agent_task"}, "addressed": {"noul": 0.9}}],
         "plans": [["open \\"Calculator\\"", "press cmd+q", "done"]]}
        """)
        #expect(parsed.decisions.count == 1)
        #expect(parsed.plans == [["open \"Calculator\"", "press cmd+q", "done"]])
        #expect(parsed.hears.isEmpty)
        #expect(try script(#"{"version": 1, "hears": ["que horas são", "obrigado"]}"#).hears == ["que horas são", "obrigado"])
    }

    @Test func rejectsUnknownVersion() {
        #expect(throws: VersaillesError.self) { try script(#"{"version": 2, "plans": []}"#) }
    }

    @Test func rejectsInvalidPlanLineAtLoad() {
        #expect(throws: VersaillesError.self) { try script(#"{"version": 1, "plans": [["fly to the moon"]]}"#) }
    }

    @Test func acceptsControlLines() throws {
        let parsed = try script(#"{"version": 1, "plans": [["ask \"Qual arquivo?\""], ["done"]]}"#)
        #expect(parsed.plans.count == 2)
    }

    @Test func rejectsAnswerWithTwoKinds() {
        #expect(throws: VersaillesError.self) {
            try script(#"{"version": 1, "decisions": [{"route": {"choice": "agent_task", "noul": 1}}]}"#)
        }
    }

    @Test func rejectsOutOfRangeProbability() {
        #expect(throws: VersaillesError.self) {
            try script(#"{"version": 1, "decisions": [{"addressed": {"noul": 1.5}}]}"#)
        }
    }

    @Test func rejectsUnknownKeys() {
        #expect(throws: (any Error).self) { try script(#"{"version": 1, "plan": [["done"]]}"#) }
    }

    @Test func decisionProviderAnswersOnlyTheQuestionsAskedInOrder() async throws {
        let parsed = try script("""
        {"version": 1, "decisions": [
          {"route": {"choice": "local_command"}, "addressed": {"noul": 0.2}, "extra": {"score": 3}},
          {"route": {"choice": "not_for_me"}}
        ]}
        """)
        let provider = ScriptedDecisionProvider(script: parsed)
        let first = try await provider.decide(request(["route": routeQuestion, "addressed": .noul]))
        #expect(Set(first.answers.keys) == ["route", "addressed"])
        guard case let .choice(key, _) = first.answers["route"] else { Issue.record("route"); return }
        #expect(key == "local_command")
        #expect(first.answers["addressed"] == .noul(0.2))
        #expect(first.usage.estimatedCostUSD == 0)
        let second = try await provider.decide(request(["route": routeQuestion]))
        guard case let .choice(secondKey, _) = second.answers["route"] else { Issue.record("route"); return }
        #expect(secondKey == "not_for_me")
    }

    @Test func exhaustedDecisionsDefaultToAgentTaskAndAddressed() async throws {
        let provider = ScriptedDecisionProvider(script: try script(#"{"version": 1}"#))
        let response = try await provider.decide(request(["route": routeQuestion, "addressed": .noul]))
        guard case let .choice(key, _) = response.answers["route"] else { Issue.record("route"); return }
        #expect(key == "agent_task")
        #expect(response.answers["addressed"] == .noul(1))
    }

    @Test func choiceOutsideTheOfferedOptionsFails() async throws {
        let provider = ScriptedDecisionProvider(script: try script(
            #"{"version": 1, "decisions": [{"route": {"choice": "teleport"}}]}"#))
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(request(["route": routeQuestion]))
        }
    }

    @Test func scriptedBoxIsReturnedOnlyWhenAsked() async throws {
        let provider = ScriptedDecisionProvider(script: try script("""
        {"version": 1, "decisions": [{"target_box": {"box": {"x": 0.1, "y": 0.2, "width": 0.3, "height": 0.4}, "confidence": 0.8}}]}
        """))
        let response = try await provider.decide(request(["target_box": .box(imageEvidenceKey: "screen_img")]))
        #expect(response.answers["target_box"] == .box(Rect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), confidence: 0.8))
    }

    @Test func plannerStreamsEachPlanThenDone() async throws {
        let provider = ScriptedPlannerProvider(script: try script(
            #"{"version": 1, "plans": [["open \"Calculator\"", "done"], ["wait 100", "done"]]}"#))
        let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("x")])])
        let first = try await text(of: provider.generate(request))
        #expect(first.0 == "open \"Calculator\"\ndone\n")
        #expect(first.1)
        #expect(try await text(of: provider.generate(request)).0 == "wait 100\ndone\n")
        #expect(try await text(of: provider.generate(request)).0 == "done\n")
    }

    @Test func providersAdvertiseNoImageInputAndAreNamedScripted() throws {
        let parsed = try script(#"{"version": 1}"#)
        let decision = ScriptedDecisionProvider(script: parsed)
        let planner = ScriptedPlannerProvider(script: parsed)
        #expect(!decision.capabilities.contains(.imageInput))
        #expect(!planner.capabilities.contains(.imageInput))
        #expect(decision.capabilities.isSuperset(of: [.decisionChoice, .decisionNoul]))
        #expect(planner.capabilities.isSuperset(of: [.textGeneration, .streamingOutput]))
        #expect(decision.id.rawValue.hasPrefix("agent-test-scripted"))
    }

    @Test func registryRoutesToTheScriptedProviders() async throws {
        let registry = await AgentTestScript.registry(for: try script(#"{"version": 1}"#))
        #expect(await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]) is ScriptedDecisionProvider)
        #expect(await registry.generatorProvider(requiring: [.textGeneration, .streamingOutput]) is ScriptedPlannerProvider)
    }
}
