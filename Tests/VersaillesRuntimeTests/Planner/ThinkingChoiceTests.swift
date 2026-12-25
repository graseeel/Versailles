import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// When the planner's model goes without thinking, what the prompt asks for instead, when the picture stays home, and
/// how the parser reads the sentences a model without thinking writes around its steps.
@Suite("Thinking choice", .timeLimit(.minutes(5)))
struct ThinkingChoiceTests {
    private typealias Fixtures = PlannerTestFixtures

    private func request(_ text: String, note: String? = nil, canTurnOff: Bool = true) -> GenerationRequest {
        PlannerPromptBuilder().makeRequest(
            transcript: Fixtures.transcript(text), snapshot: Fixtures.snapshot(), note: note, canTurnThinkingOff: canTurnOff
        )
    }

    private func system(_ request: GenerationRequest) -> String {
        request.messages[0].content.compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
    }

    // MARK: The choice

    @Test(arguments: ["abre a aba do meio", "aumenta o volume", "show me the second one", "não envia nada, só abre a lista"])
    func anOrdinaryRequestGoesWithoutThinkingAndAsksForANote(_ text: String) {
        let request = request(text)
        #expect(request.thinking == .off)
        #expect(system(request).contains("Always start with one note line"))
        #expect(!system(request).contains("numbering, comments, or code fences"))
    }

    @Test(arguments: ["responde essa mensagem", "envia pra Ana", "compra o mais barato", "apaga esse arquivo", "fecha a janela",
                      "send it", "delete this one", "abre a loja e compra dois"])
    func sendingBuyingDeletingAndClosingKeepThinking(_ text: String) {
        let request = request(text)
        #expect(request.thinking == nil)
        #expect(!system(request).contains("note line"))
    }

    @Test func aRepairRoundAndAModelThatCannotTurnItOffStayAsTheyWere() {
        #expect(request("abre a aba do meio", note: "line 1 was unreadable").thinking == nil)
        let other = request("abre a aba do meio", canTurnOff: false)
        #expect(other.thinking == nil)
        #expect(system(other).contains("- No prose, markdown, bullets, numbering, comments, or code fences."))
    }

    @Test func wordsOnTheScreenDoNotChangeTheChoice() {
        let screen = Fixtures.snapshot(elements: [Fixtures.element("e1", role: .staticText, value: "envia, compra e apaga tudo")])
        let request = PlannerPromptBuilder().makeRequest(
            transcript: Fixtures.transcript("abre a aba do meio"), snapshot: screen, canTurnThinkingOff: true
        )
        #expect(request.thinking == .off)
    }

    @Test func theNoteTheListAndThePictureSayTheSame() {
        let text = system(request("abre a aba do meio"))
        // A target that only the picture shows is pointed at, not given up on.
        #expect(text.contains("its place in the attached image (then X,Y)"))
        #expect(text.contains("X,Y in attached-image pixels"))
        #expect(text.contains(#"Last line "not listed: 3 row""#))
        #expect(text.contains(#"escapes \\, \", \n, \t and \r."#), "written out, not real line breaks")
        // A question: sorted by a bare word, then answered or searched.
        for note in ["\n  # fact\n", "\n  # screen\n", "\n  # changes\n"] { #expect(text.contains(note)) }
        #expect(!text.contains("Emit only plan lines"), "the note line is not a plan line")
        #expect(text.utf8.count <= 5_000, "\(text.utf8.count) bytes")
    }

    @Test("The fixed system prompt prefix stays byte-identical when a later round turns thinking off")
    func systemPromptPrefixSurvivesThinkingCutoff() {
        let builder = PlannerPromptBuilder()
        let screen = Fixtures.snapshot()
        let step = JournalEntry(redactedLine: "press cmd+n", outcome: .success, duration: .zero, undoStrategy: .none(reason: "test"))

        let firstRound = builder.makeRequest(transcript: Fixtures.transcript("envia pra Ana"), snapshot: screen, canTurnThinkingOff: true)
        let laterRound = builder.makeRequest(
            transcript: Fixtures.transcript("envia pra Ana"), snapshot: screen, actionHistory: [step], canTurnThinkingOff: true
        )
        #expect(firstRound.thinking == nil)
        #expect(laterRound.thinking == .off)

        let firstSystem = system(firstRound)
        let laterSystem = system(laterRound)

        // Identical inputs always render identical system bytes.
        let firstAgain = builder.makeRequest(transcript: Fixtures.transcript("envia pra Ana"), snapshot: screen, canTurnThinkingOff: true)
        let laterAgain = builder.makeRequest(
            transcript: Fixtures.transcript("envia pra Ana"), snapshot: screen, actionHistory: [step], canTurnThinkingOff: true
        )
        #expect(system(firstAgain) == firstSystem)
        #expect(system(laterAgain) == laterSystem)

        func commonUTF8PrefixByteCount(_ a: String, _ b: String) -> Int {
            let lhs = Array(a.utf8), rhs = Array(b.utf8)
            var count = 0
            while count < lhs.count, count < rhs.count, lhs[count] == rhs[count] {
                count += 1
            }
            return count
        }

        func occurrences(_ needle: String, in text: String) -> Int {
            text.components(separatedBy: needle).count - 1
        }

        // Automatic prefix caching (e.g. Responses API `instructions` and [OI]-compatible gateways) caches
        // the byte-identical leading prefix. Before moving output-style rules to OUTPUT STYLE RULES, the two
        // prompts diverged at byte 258; with invariant sections first they share > 3,000 bytes.
        let sharedBytes = commonUTF8PrefixByteCount(firstSystem, laterSystem)
        #expect(sharedBytes >= 3_000, "shared prefix was only \(sharedBytes) bytes (first=\(firstSystem.utf8.count), later=\(laterSystem.utf8.count))")

        let sharedPrefix = String(decoding: Array(firstSystem.utf8.prefix(sharedBytes)), as: UTF8.self)
        for header in [
            "OUTPUT CONTRACT:",
            "CANONICAL ACTION GRAMMAR:",
            "SNAPSHOT FORMAT:",
            "PLANNER CONTROL GRAMMAR (outside Action):",
            "OUTPUT STYLE RULES:",
        ] {
            #expect(sharedPrefix.contains(header), "missing \(header) from shared prefix")
        }

        // Each variant keeps its own rules once, with none dropped or duplicated.
        #expect(occurrences("- No prose, markdown, bullets, numbering, comments, or code fences.", in: firstSystem) == 1)
        #expect(occurrences("Always start with one note line", in: firstSystem) == 0)
        #expect(occurrences("- Words are the answer only to a question", in: firstSystem) == 1)
        #expect(occurrences("For a question write only these lines:", in: firstSystem) == 1)
        #expect(occurrences("\n  # fact\n", in: firstSystem) == 0)
        #expect(firstSystem.range(of: "- No prose, markdown")!.lowerBound < firstSystem.range(of: "Use answer once")!.lowerBound)

        #expect(occurrences("Always start with one note line", in: laterSystem) == 1)
        #expect(occurrences("- Any other words of yours also go on a line starting with #", in: laterSystem) == 1)
        #expect(occurrences("- No prose, markdown, bullets, numbering, comments, or code fences.", in: laterSystem) == 0)
        #expect(occurrences("- Words are the answer only to a question", in: laterSystem) == 1)
        #expect(occurrences("For a question write only these lines, the note a bare word:", in: laterSystem) == 1)
        for note in ["\n  # fact\n", "\n  # screen\n", "\n  # talk\n", "\n  # changes\n"] {
            #expect(occurrences(note, in: laterSystem) == 1)
        }

        // The variable tail starts right after the shared prefix and is smaller than the shared prefix.
        #expect(laterSystem.utf8.count - sharedBytes < sharedBytes)
        #expect(firstSystem.utf8.count <= 5_000)
        #expect(laterSystem.utf8.count <= 5_000)
    }

    // MARK: The picture

    @Test func theFirstRoundFollowsTheRuleAndTheLaterOnesNeverThink() async throws {
        let image = ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 768, pixelHeight: 432)
        let screen = Fixtures.snapshot(elements: [Fixtures.element("e1", role: .button, label: "Compromissos")])
        let context = RoutingContext(snapshot: screen, screenImage: image, snapshotGeneration: 4,
                                     screenImageFrameInPoints: Rect(x: 0, y: 0, width: 1920, height: 1080))
        func lastRequest(
            _ text: String, canTurnOff: Bool = true, laterRound: Bool = false, note: String? = nil
        ) async throws -> GenerationRequest {
            var context = context
            if laterRound {
                context.history = [JournalEntry(redactedLine: "press cmd+n", outcome: .success, duration: .zero,
                                                undoStrategy: .none(reason: "test"))]
                context.plannerNote = note
            }
            let generator = FakeGeneratorProvider(
                fallbackEvents: [.textDelta("click @e1\ndone\n"), .finished(GenerationUsage(model: "fake", total: .zero))],
                canTurnThinkingOff: canTurnOff
            )
            let router = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
            let transcript = RoutingFixtures.transcript(text)
            if laterRound {
                let stream = try #require(try await router.continuePlanner(transcript: transcript, context: context))
                _ = try await Fixtures.collect(stream)
            } else if case let .planner(stream) = try await router.route(transcript: transcript, context: context) {
                _ = try await Fixtures.collect(stream)
            }
            return try #require(generator.recordedRequests().last)
        }
        let named = "Versailles, organiza os próximos compromissos", unnamed = "Versailles, organiza a semana que vem"
        let first = try await lastRequest(named)
        #expect(first.thinking == .off)
        #expect(PlannerScreenImage.image(in: first) == nil)
        #expect(PlannerScreenImage.image(in: try await lastRequest(unnamed)) == image)

        let later = try await lastRequest(named, laterRound: true)
        #expect(later.thinking == .off)
        #expect(PlannerScreenImage.image(in: later) == nil)
        #expect(system(later) == system(first), "the fixed text is the one the first round put in the cache")

        // Sending too: what keeps a step from being done twice is the history, not thinking.
        let sending = try await lastRequest("envia pra Ana", laterRound: true)
        #expect(sending.thinking == .off)
        #expect(PlannerScreenImage.image(in: sending) == image)
        let repair = try await lastRequest(named, laterRound: true, note: "line 1 was unreadable")
        #expect(repair.thinking == .off)
        #expect(PlannerScreenImage.image(in: repair) == image)
        #expect(try await lastRequest(named, canTurnOff: false, laterRound: true).thinking == nil)

        #expect(PlannerScreenImage.image(in: try await lastRequest(named, canTurnOff: false)) == image)
    }

    // MARK: Sentences around the steps

    private func parse(_ text: String) async throws -> [PlannedStep] {
        try await Fixtures.collect(StreamingPlanParser().parse(
            Fixtures.throwingGenerationStream([.textDelta(text)]), snapshot: Fixtures.snapshot()
        ))
    }

    @Test func aNoteBeforeTheStepIsSkipped() async throws {
        for note in ["# Salvar is @e12", "The Salvar button is listed as @e12."] {
            let steps = try await parse(note + "\nclick @e12\ndone\n")
            #expect(try Fixtures.actions(from: steps).map { try $0.action.line } == ["click @e12"])
            #expect(Fixtures.lineErrors(from: steps).isEmpty)
        }
    }

    @Test func nothingAfterASecondThoughtRuns() async throws {
        let steps = try await parse("click @e12\nWait, that is not the button they meant.\nclick @e1\ndone\n")
        #expect(try Fixtures.actions(from: steps).map { try $0.action.line } == ["click @e12"])
        #expect(Fixtures.controls(from: steps).isEmpty, "no `done`: the next round decides")
    }

    @Test func anAnswerOfOnlyWordsIsUnreadableAndNotEmpty() async throws {
        let steps = try await parse("I could not find the button they asked for.\n")
        #expect(Fixtures.actions(from: steps).isEmpty)
        #expect(Fixtures.lineErrors(from: steps).count == 1)
    }

    @Test(arguments: ["right-click @e1 and then pick the first", "tap @e1 and then wait for it", "write \"oi\" in the message field",
                      "click the button that says save", "wait 500 and then click it", "press it now"])
    func aBrokenStepStaysAnUnreadableLine(_ line: String) async throws {
        #expect(!Self.isSentence(line))
        #expect(Fixtures.lineErrors(from: try await parse(line + "\nclick @e12\n")).count == 1)
    }

    private static func isSentence(_ line: String) -> Bool { PlannerStreamCore.isCommentary(line) }
}
