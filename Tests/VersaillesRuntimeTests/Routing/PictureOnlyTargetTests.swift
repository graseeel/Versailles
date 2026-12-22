import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A target no known element is called by is only in the picture: the planner reads the picture and the decision model is
/// not waited for (its box was right 7 times in 32 there). A target in the tree still belongs to the decision model.
@Suite("PictureOnlyTarget")
struct PictureOnlyTargetTests {
    private static let frame = Rect(x: 0, y: 0, width: 1000, height: 1000)
    private static let picture = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 100, pixelHeight: 100)

    private static func element(_ id: String, _ role: ElementRole, _ name: String?, y: Double, enabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX", label: name,
                      frame: Rect(x: 0, y: y, width: 200, height: 40), isEnabled: enabled)
    }

    private static func snapshot(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: AppRef(bundleID: "com.example.front", name: "Fones", pid: 7), windowTitle: "Inscrições",
                              elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    private static let list = snapshot([
        element("e1", .row, "História do samba", y: 100), element("e2", .row, "Ciência em casa", y: 200),
        element("e3", .button, nil, y: 300), element("e4", .button, "Baixar", y: 400, enabled: false),
    ])

    private struct Outcome {
        var decision: RouteDecision
        var asked: Int
        var planned: [GenerationRequest]
        var clicked: Point? {
            guard case let .steps(steps, _, .decision) = decision, case let .click(.point(point), _, _)? = steps.first?.action else { return nil }
            return point
        }
        var isPlanned: Bool { if case .planned = decision { true } else { false } }
    }

    /// Routes `said`; the decision model answers a click in the middle of `box`, sure of it.
    private static func route(
        _ said: String, on snapshot: AccessibilitySnapshot = list, box: Point = Point(x: 100, y: 120),
        origin: RequestOrigin = .typed, textModel: Bool = true, textModelSees: Bool = true
    ) async throws -> Outcome {
        let decider = FakeDecisionProvider(
            answers: ["addressed": .noul(0.99), "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                      "target_visible": .noul(0.97),
                      "target_box": .box(Rect(x: box.x / 1000 - 0.01, y: box.y / 1000 - 0.01, width: 0.02, height: 0.02), confidence: 0.95)],
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput])
        let writer = FakeGeneratorProvider(
            capabilities: textModelSees ? [.textInput, .imageInput, .textGeneration, .streamingOutput]
                : [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))], canTurnThinkingOff: true)
        let engine = TurnRouterEngine(decisionProvider: decider, generator: textModel ? writer : nil, plannerSpeculationEnabled: false)
        let now = Date()
        let decision = try await engine.route(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", confidence: 1, startedAt: now,
                                   updatedAt: now, providerID: "test", origin: origin),
            snapshot: snapshot, screenImage: picture, screenImageFrameInPoints: frame,
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1), speculated: nil
        )
        if case let .planned(stream, _) = decision { for try await _ in stream {} }
        return Outcome(decision: decision, asked: await decider.recordedRequests().count, planned: writer.recordedRequests())
    }

    @Test(arguments: ["clica no ícone do sol", "click the green circle", "abre o podcast de cinema", "clica em baixar"])
    func aTargetWithNoKnownNameGoesStraightToThePlannerWithThePicture(_ said: String) async throws {
        let outcome = try await Self.route(said)
        #expect(outcome.isPlanned)
        #expect(outcome.asked == 0, "nobody waits for the decision model")
        #expect(outcome.planned.count == 1)
        #expect(outcome.planned.first.map { TurnRouterEngine.images(in: $0) } == [Self.picture])
    }

    @Test(arguments: ["abre a história do samba", "abre o podcast do samba", "abre o programa de ciência"])
    func aKnownNameOrPartOfItStaysWithTheDecisionModel(_ said: String) async throws {
        let outcome = try await Self.route(said, box: Point(x: 100, y: said.contains("samba") ? 120 : 220))
        if outcome.asked == 0 {
            // The grammar may close a whole name alone, with no model.
            guard case .steps(_, _, .local) = outcome.decision else { Issue.record("\(outcome.decision)"); return }
        } else {
            #expect(outcome.clicked != nil)
        }
        #expect(outcome.planned.isEmpty)
    }

    /// A word of the request is known, but the box is on something with no name: an icon of the picture.
    @Test func aBoxOffTheKnownNameIsNotClicked() async throws {
        for place in [Point(x: 100, y: 320), Point(x: 700, y: 700)] {
            let outcome = try await Self.route("clica no podcast do samba", box: place)
            #expect(outcome.asked == 1)
            #expect(outcome.isPlanned)
        }
    }

    /// "o primeiro resultado" names nothing: the decision model chooses among the known candidates, and only there.
    @Test func anOrdinalStillChoosesAmongKnownElements() async throws {
        let results = OrdinalFixtures.resultList(adFirst: true)
        let candidates = try #require(LocalScreenTargets.ordinalCandidates(for: "clica no primeiro resultado", on: results))
        let frame = try #require(results.elements.first { $0.id == candidates.last }?.frame)
        let on = try await Self.route("clica no primeiro resultado", on: results, box: frame.center)
        #expect(on.asked == 1)
        #expect(on.clicked != nil)
        let off = try await Self.route("clica no primeiro resultado", on: results, box: Point(x: 980, y: 980))
        #expect(off.asked == 1)
        #expect(off.isPlanned)
    }

    /// Words from a microphone nobody opened for them may be nobody's request: the decision model still judges that.
    @Test func wordsFromAnOpenMicrophoneAreStillJudgedFirst() async throws {
        let said = "clica nele"
        let fast = FastPathEngine().evaluate(
            transcript: LoopTestFixtures.transcript(said), sessionOpen: true, snapshot: Self.list, lastActionLine: nil)
        #expect(fast.route == .decision)
        #expect(fast.reason != .unresolvedTarget)
        #expect(try await Self.route(said, origin: .openMicrophone).asked == 1)
        #expect(try await Self.route(said, origin: .shortcut).asked == 0)
    }

    @Test(arguments: [false, true])
    func withoutATextModelThatSeesTheDecisionModelMayStillClick(textModel: Bool) async throws {
        let outcome = try await Self.route("clica no ícone do sol", box: Point(x: 700, y: 700), textModel: textModel,
                                           textModelSees: false)
        #expect(outcome.asked == 1)
        #expect(outcome.clicked != nil)
    }
}
