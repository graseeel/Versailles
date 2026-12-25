import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
// Restricted imports: importing all of WinSDK would shadow Foundation types.
import func WinSDK.GetCurrentThread
import func WinSDK.QueryThreadCycleTime
#endif
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime

private actor PlannerCancellationProbe {
    private var outputReceived = false
    private var upstreamTerminated = false

    func markOutputReceived() {
        outputReceived = true
    }

    func markUpstreamTerminated() {
        upstreamTerminated = true
    }

    // Synchronization waits, not performance assertions: the generous deadline
    // only bounds failure detection for a broken parser. A short deadline
    // would flake under parallel load, when task scheduling can stall.
    func waitForOutput() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: SignalWait.limit)
        while !outputReceived, ContinuousClock.now < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return outputReceived
    }

    func waitForUpstreamTermination() async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: SignalWait.limit)
        while !upstreamTerminated, ContinuousClock.now < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        return upstreamTerminated
    }
}

@Suite("StreamingPlanParser", .timeLimit(.minutes(5)))
struct StreamingPlanParserTests {
    @Test func fragmentedDeltasParseLinesQuotesAndElementIDsCorrectly() async throws {
        let events: [GenerationEvent] = [
            .textDelta("cl"),
            .textDelta("ick @e1\nty"),
            .textDelta("pe \"hello\\"),
            .textDelta("nworld\" @e2\nclick @e1"),
            .textDelta("2\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let stream = PlannerTestFixtures.throwingGenerationStream(events)
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(stream, snapshot: PlannerTestFixtures.snapshot())
        )
        let actions = PlannerTestFixtures.actions(from: steps)

        guard actions.count == 3 else {
            Issue.record("Expected 3 actions, got \(actions.count)")
            return
        }
        #expect(actions.allSatisfy { $0.origin == .planner })
        #expect(actions[0].action == .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        #expect(actions[1].action == .typeText(text: "hello\nworld", into: .element(ElementID(rawValue: "e2"))))
        #expect(actions[2].action == .click(target: .element(ElementID(rawValue: "e12")), button: .left, count: 1))
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
    }

    @Test func firstActionIsEmittedBeforeGenerationFinishes() async throws {
        var generationContinuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation!
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            generationContinuation = continuation
        }
        let parsed = StreamingPlanParser().parse(generation, snapshot: PlannerTestFixtures.snapshot())
        let firstTask = Task { () -> PlannedStep? in
            var iterator = parsed.makeAsyncIterator()
            return try await iterator.next()
        }

        var didFinishGeneration = false
        generationContinuation.yield(.textDelta("click @e1\n"))
        let first = try await withPlannerTestTimeout {
            try await firstTask.value
        }

        guard case let .action(step) = first else {
            Issue.record("Expected the first planner output to be an action")
            return
        }
        #expect(step.action == .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        #expect(didFinishGeneration == false)

        didFinishGeneration = true
        generationContinuation.yield(.finished(PlannerTestFixtures.usage()))
        generationContinuation.finish()
    }

    @Test func noiseIsIgnoredAndValidLinesResetTheInvalidLineCounter() async throws {
        let text = """
        ```
        # comment
        // comment
        invalid noise
        click @e1
        invalid again

        """
        let events: [GenerationEvent] = [
            .textDelta(text),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
        #expect(PlannerTestFixtures.lineErrors(from: steps).count == 2)
        #expect(PlannerTestFixtures.controls(from: steps).isEmpty)
    }

    @Test func tooManyConsecutiveInvalidLinesAbortTheStream() async {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxConsecutiveInvalidLines: 2))
        let events: [GenerationEvent] = [
            .textDelta("bad one\nbad two\nbad three\nclick @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let stream = parser.parse(
            PlannerTestFixtures.throwingGenerationStream(events),
            snapshot: PlannerTestFixtures.snapshot()
        )

        var steps: [PlannedStep] = []
        var thrown: Error?
        do {
            for try await step in stream {
                steps.append(step)
            }
        } catch {
            thrown = error
        }

        #expect(PlannerTestFixtures.lineErrors(from: steps).count == 3)
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
        guard let error = thrown as? VersaillesError, case .invalidInput = error else {
            Issue.record("Expected VersaillesError.invalidInput, got \(String(describing: thrown))")
            return
        }
    }

    @Test func unknownElementReferencesBecomeLineErrorsWithoutCrashing() async throws {
        let events: [GenerationEvent] = [
            .textDelta("click @e99\nclick @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        let errors = PlannerTestFixtures.lineErrors(from: steps)

        guard errors.count == 1 else {
            Issue.record("Expected 1 line error, got \(errors.count)")
            return
        }
        #expect(errors[0].reason.contains("unknown element reference"))
        #expect(errors[0].lineNumber == 1)
        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
    }

    @Test func doneIsTerminalAndIgnoresLaterGeneratedLines() async throws {
        let events: [GenerationEvent] = [
            .textDelta("click @e1\ndone\nclick @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
        #expect(PlannerTestFixtures.controls(from: steps) == [.done])
        #expect(steps.count == 2)
    }

    @Test func askParsesQuotedQuestionAndIsTerminal() async throws {
        let events: [GenerationEvent] = [
            .textDelta("ask \"Para qual data?\\n\"\nclick @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.controls(from: steps) == [.ask("Para qual data?")])
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
        #expect(steps.count == 1)
    }

    @Test func malformedAskControlsBecomeLineErrors() async throws {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxConsecutiveInvalidLines: 4))
        let events: [GenerationEvent] = [
            .textDelta("ask\nask \"\"\nask \"   \"\nask \"pergunta\" trailing\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            parser.parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        let errors = PlannerTestFixtures.lineErrors(from: steps)

        #expect(errors.count == 4)
        #expect(errors.allSatisfy { $0.reason.contains("ask") })
    }

    @Test func finishedFlushesATrailingLineWithoutNewline() async throws {
        let events: [GenerationEvent] = [
            .textDelta("click @e1"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
    }

    @Test func nonThrowingGenerationStreamsAreAccepted() async throws {
        let events: [GenerationEvent] = [
            .textDelta("click @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.generationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
    }

    @Test func crlfLineEndingsAreAccepted() async throws {
        let events: [GenerationEvent] = [
            .textDelta("click @e1\r"),
            .textDelta("\ntype \"texto\" @e2\r"),
            .textDelta("\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 2)
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
    }

    @Test func pendingCRBeforeLFDoesNotCountTowardLineByteLimit() async throws {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxLineBytes: 9))
        let events: [GenerationEvent] = [
            .textDelta("click @e1\r"),
            .textDelta("\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            parser.parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
    }

    @Test func quotedElementReferencesValidateAgainstTheSnapshot() async throws {
        let element = PlannerTestFixtures.element("ax id with spaces", role: .button)
        let stream = StreamingPlanParser().parse(
            PlannerTestFixtures.throwingGenerationStream([
                .textDelta(#"click "@ax id with spaces""# + "\n"),
                .finished(PlannerTestFixtures.usage()),
            ]),
            snapshot: PlannerTestFixtures.snapshot(elements: [element])
        )

        let steps = try await PlannerTestFixtures.collect(stream)
        let actions = PlannerTestFixtures.actions(from: steps)
        #expect(actions.count == 1)
        #expect(actions.first?.action == .click(
            target: .element(ElementID(rawValue: "ax id with spaces")),
            button: .left,
            count: 1
        ))
    }

    @Test func unknownElementReferencesAreCheckedInEveryTargetedActionKind() async throws {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxConsecutiveInvalidLines: 4))
        let events: [GenerationEvent] = [
            .textDelta("type \"x\" @e99\nscroll @e98 0,-1\nelement-action @e97 \"AXPress\"\nset-value @e96 \"x\"\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            parser.parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        let errors = PlannerTestFixtures.lineErrors(from: steps)

        guard errors.count == 4 else {
            Issue.record("Expected 4 line errors, got \(errors.count)")
            return
        }
        #expect(errors[0].reason.contains("unknown element reference"))
        #expect(errors[1].reason.contains("unknown element reference"))
        #expect(errors[2].reason.contains("unknown element reference"))
        #expect(errors[3].reason.contains("unknown element reference"))
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
    }

    @Test func lineErrorPreviewsDoNotCopyPayloadText() async throws {
        let secret = "senha ultra secreta"
        let invalidLine = "type \"\(secret)\" @e99"
        let events: [GenerationEvent] = [
            .textDelta(invalidLine + "\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        let errors = PlannerTestFixtures.lineErrors(from: steps)

        guard errors.count == 1 else {
            Issue.record("Expected 1 line error, got \(errors.count)")
            return
        }
        #expect(errors[0].linePreview == "type (\(invalidLine.utf8.count) bytes)")
        #expect(!errors[0].linePreview.contains(secret))
        #expect(!errors[0].linePreview.contains("@e99"))
    }

    @Test func lineByteLimitAbortsBeforeUnboundedBuffering() async {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxLineBytes: 8))
        let events: [GenerationEvent] = [
            .textDelta("click @e1"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let stream = parser.parse(
            PlannerTestFixtures.throwingGenerationStream(events),
            snapshot: PlannerTestFixtures.snapshot()
        )

        var thrown: Error?
        do {
            _ = try await PlannerTestFixtures.collect(stream)
        } catch {
            thrown = error
        }

        guard let error = thrown as? VersaillesError, case .invalidInput = error else {
            Issue.record("Expected VersaillesError.invalidInput, got \(String(describing: thrown))")
            return
        }
    }

    @Test func upstreamErrorsPropagateAfterAlreadyEmittedSteps() async {
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            continuation.yield(.textDelta("click @e1\n"))
            continuation.finish(throwing: VersaillesError.providerUnavailable("upstream failed"))
        }
        let stream = StreamingPlanParser().parse(generation, snapshot: PlannerTestFixtures.snapshot())

        var steps: [PlannedStep] = []
        var thrown: Error?
        do {
            for try await step in stream {
                steps.append(step)
            }
        } catch {
            thrown = error
        }

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
        #expect(thrown as? VersaillesError == .providerUnavailable("upstream failed"))
    }

    @Test func cancellingTheOutputStopsConsumingTheGenerationStream() async throws {
        let probe = PlannerCancellationProbe()
        var generationContinuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation!
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            generationContinuation = continuation
            continuation.onTermination = { _ in
                Task {
                    await probe.markUpstreamTerminated()
                }
            }
        }
        let parsed = StreamingPlanParser().parse(generation, snapshot: PlannerTestFixtures.snapshot())
        let consumer = Task {
            do {
                for try await step in parsed {
                    if case .action = step {
                        await probe.markOutputReceived()
                    }
                }
            } catch {
                // Cancellation of the output stream is expected in this test.
            }
        }

        generationContinuation.yield(.textDelta("click @e1\n"))
        #expect(await probe.waitForOutput())
        consumer.cancel()
        #expect(await probe.waitForUpstreamTermination())
    }

    @Test func provenanceCarriesReferencedElementsAndExactScreenTextPayloads() async throws {
        let button = PlannerTestFixtures.element("e1", role: .button, title: "Copiar isto")
        let field = PlannerTestFixtures.element("e2", role: .textField, label: "Campo", value: "Texto da tela")
        let snapshot = PlannerTestFixtures.snapshot(elements: [button, field])
        let events: [GenerationEvent] = [
            .textDelta("type \"Texto   da\\ntela\" @e2\nset-value @e2 \"outro\"\nclick @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: snapshot,
                snapshotGeneration: 42
            )
        )

        var provenance: [StepProvenance] = []
        for step in steps {
            if case let .action(actionStep) = step, let stepProvenance = actionStep.provenance {
                provenance.append(stepProvenance)
            }
        }
        guard provenance.count == 3 else {
            Issue.record("Expected 3 provenance records, got \(provenance.count)")
            return
        }
        #expect(provenance[0].referencedElementIDs == [ElementID(rawValue: "e2")])
        #expect(provenance[0].textFromScreen)
        #expect(provenance[0].snapshotGeneration == 42)
        #expect(provenance[1].referencedElementIDs == [ElementID(rawValue: "e2")])
        #expect(!provenance[1].textFromScreen)
        #expect(provenance[2].referencedElementIDs == [ElementID(rawValue: "e1")])
        #expect(!provenance[2].textFromScreen)
        #expect(steps.first?.snapshotGeneration == 42)
    }

    @Test func uppercaseDoneAndAskAreAcceptedAndAskIsTrimmed() async throws {
        let doneSteps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta("DONE\n"),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        #expect(PlannerTestFixtures.controls(from: doneSteps) == [.done])

        let askSteps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta("ASK \"  Qual data?  \"\n"),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        #expect(PlannerTestFixtures.controls(from: askSteps) == [.ask("Qual data?")])
    }

    @Test func solitaryCRAndInitialBOMAreAccepted() async throws {
        let events: [GenerationEvent] = [
            .textDelta("\u{FEFF}click @e1\rtype \"x\" @e2\rdone\r"),
            .finished(PlannerTestFixtures.usage()),
        ]
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream(events),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.actions(from: steps).count == 2)
        #expect(PlannerTestFixtures.controls(from: steps) == [.done])
        #expect(PlannerTestFixtures.lineErrors(from: steps).isEmpty)
    }

    @Test func ignoredNoiseResetsTheConsecutiveInvalidLineCounter() async throws {
        let text = "bad one\n```\nbad two\n# comment\nbad three\n// comment\nbad four\nclick @e1\n"
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta(text),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )

        #expect(PlannerTestFixtures.lineErrors(from: steps).count == 4)
        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
    }

    @Test func defaultInvalidLineLimitToleratesThreeAndAbortsOnTheFourth() async throws {
        let toleratedSteps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta("bad one\nbad two\nbad three\nclick @e1\n"),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot()
            )
        )
        #expect(PlannerTestFixtures.lineErrors(from: toleratedSteps).count == 3)
        #expect(PlannerTestFixtures.actions(from: toleratedSteps).count == 1)

        let stream = StreamingPlanParser().parse(
            PlannerTestFixtures.throwingGenerationStream([
                .textDelta("bad one\nbad two\nbad three\nbad four\n"),
                .finished(PlannerTestFixtures.usage()),
            ]),
            snapshot: PlannerTestFixtures.snapshot()
        )
        var steps: [PlannedStep] = []
        var thrown: Error?
        do {
            for try await step in stream { steps.append(step) }
        } catch {
            thrown = error
        }
        #expect(PlannerTestFixtures.lineErrors(from: steps).count == 4)
        guard let error = thrown as? VersaillesError, case .invalidInput = error else {
            Issue.record("Expected VersaillesError.invalidInput, got \(String(describing: thrown))")
            return
        }
    }

    /// Rows and texts of a sidebar often say they are disabled and still take the click; typing into one is still cut.
    @Test func aDisabledListItemCanBeClickedButNotTypedInto() async throws {
        let row = PlannerTestFixtures.element("e1", role: .row, title: "Receitas", enabled: false)
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta("click @e1\ntype @e1 \"oi\"\n"),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot(elements: [row])
            )
        )
        #expect(PlannerTestFixtures.actions(from: steps).map(\.action)
            == [.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)])
        #expect(PlannerTestFixtures.lineErrors(from: steps).count == 1)
    }

    @Test func disabledElementReferencesAreRejected() async throws {
        let disabled = PlannerTestFixtures.element("e1", role: .button, title: "Indisponível", enabled: false)
        let steps = try await PlannerTestFixtures.collect(
            StreamingPlanParser().parse(
                PlannerTestFixtures.throwingGenerationStream([
                    .textDelta("click @e1\n"),
                    .finished(PlannerTestFixtures.usage()),
                ]),
                snapshot: PlannerTestFixtures.snapshot(elements: [disabled])
            )
        )
        let errors = PlannerTestFixtures.lineErrors(from: steps)

        #expect(errors.count == 1)
        #expect(errors.first?.reason == "disabled element reference")
        #expect(PlannerTestFixtures.actions(from: steps).isEmpty)
    }

    @Test func totalOutputLineCapAbortsALoopingModel() async {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxOutputLines: 3))
        let stream = parser.parse(
            PlannerTestFixtures.throwingGenerationStream([
                .textDelta("click @e1\nclick @e1\nclick @e1\nclick @e1\n"),
                .finished(PlannerTestFixtures.usage()),
            ]),
            snapshot: PlannerTestFixtures.snapshot()
        )
        var steps: [PlannedStep] = []
        var thrown: Error?
        do {
            for try await step in stream { steps.append(step) }
        } catch {
            thrown = error
        }

        #expect(PlannerTestFixtures.actions(from: steps).count == 3)
        guard let error = thrown as? VersaillesError, case .invalidInput = error else {
            Issue.record("Expected VersaillesError.invalidInput, got \(String(describing: thrown))")
            return
        }
    }

    @Test func totalOutputByteCapAbortsBeforeTheConfiguredLimit() async {
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxOutputBytes: 12))
        let stream = parser.parse(
            PlannerTestFixtures.throwingGenerationStream([
                .textDelta("click @e1\ndone\n"),
                .finished(PlannerTestFixtures.usage()),
            ]),
            snapshot: PlannerTestFixtures.snapshot()
        )
        var steps: [PlannedStep] = []
        var thrown: Error?
        do {
            for try await step in stream { steps.append(step) }
        } catch {
            thrown = error
        }

        #expect(PlannerTestFixtures.actions(from: steps).count == 1)
        #expect(PlannerTestFixtures.controls(from: steps).isEmpty)
        guard let error = thrown as? VersaillesError, case .invalidInput = error else {
            Issue.record("Expected VersaillesError.invalidInput, got \(String(describing: thrown))")
            return
        }
    }

    @Test func doneTerminatesTheUpstreamGeneration() async throws {
        let probe = PlannerCancellationProbe()
        var generationContinuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation!
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            generationContinuation = continuation
            continuation.onTermination = { _ in
                Task { await probe.markUpstreamTerminated() }
            }
        }
        let parsed = StreamingPlanParser().parse(generation, snapshot: PlannerTestFixtures.snapshot())
        generationContinuation.yield(.textDelta("done\n"))

        var sawDone = false
        for try await step in parsed {
            if case .control(.done) = step { sawDone = true }
        }

        #expect(sawDone)
        #expect(await probe.waitForUpstreamTermination())
    }

    @Test func askTerminatesTheUpstreamGeneration() async throws {
        let probe = PlannerCancellationProbe()
        var generationContinuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation!
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            generationContinuation = continuation
            continuation.onTermination = { _ in
                Task { await probe.markUpstreamTerminated() }
            }
        }
        let parsed = StreamingPlanParser().parse(generation, snapshot: PlannerTestFixtures.snapshot())
        generationContinuation.yield(.textDelta("ask \"Qual data?\"\n"))

        var sawAsk = false
        for try await step in parsed {
            if case .control(.ask) = step { sawAsk = true }
        }

        #expect(sawAsk)
        #expect(await probe.waitForUpstreamTermination())
    }

    @Test func parserAbortTerminatesTheUpstreamGeneration() async throws {
        let probe = PlannerCancellationProbe()
        var generationContinuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation!
        let generation = AsyncThrowingStream<GenerationEvent, Error> { continuation in
            generationContinuation = continuation
            continuation.onTermination = { _ in
                Task { await probe.markUpstreamTerminated() }
            }
        }
        let parser = StreamingPlanParser(configuration: StreamingPlanParserConfiguration(maxConsecutiveInvalidLines: 0))
        let parsed = parser.parse(generation, snapshot: PlannerTestFixtures.snapshot())
        generationContinuation.yield(.textDelta("invalid\n"))

        var thrown: Error?
        do {
            for try await _ in parsed {}
        } catch {
            thrown = error
        }

        #expect(thrown != nil)
        #expect(await probe.waitForUpstreamTermination())
    }

    // The parser core is synchronous; stream and actor scheduling would only add
    // noise. Measure its own thread CPU time on a dedicated user-interactive
    // thread, interleaving sizes and keeping the fastest round. External load
    // and other parallel tests therefore cannot inflate this ratio.
    @Test(.timeLimit(.minutes(5)))
    func longLineInSingleCharacterDeltasParsesInLinearTime() async throws {
        let configuration = StreamingPlanParserConfiguration(
            maxLineBytes: 262_144,
            maxOutputBytes: 524_288
        )
        let snapshot = PlannerTestFixtures.snapshot()
        let publicParser = StreamingPlanParser(configuration: configuration)
        let publicEvents = PlannerTestFixtures.throwingGenerationStream([
            .textDelta("type \"hello\" @e1\n"),
            .finished(PlannerTestFixtures.usage()),
        ])
        let publicSteps = try await PlannerTestFixtures.collect(
            publicParser.parse(publicEvents, snapshot: snapshot)
        )
        #expect(PlannerTestFixtures.actions(from: publicSteps).count == 1)

        @Sendable func parse(payloadCount: Int) -> [PlannedStep] {
            var core = PlannerStreamCore(
                snapshot: snapshot,
                snapshotGeneration: 0,
                configuration: configuration
            )
            let line = "type \"\(String(repeating: "x", count: payloadCount))\" @e1"
            var steps: [PlannedStep] = []
            for character in line {
                steps.append(contentsOf: core.append(String(character)).steps)
            }
            steps.append(contentsOf: core.append("\n").steps)
            return steps
        }

        func fastestTimes() async -> (times: [Duration], allValid: Bool) {
            await withCheckedContinuation { continuation in
                let thread = Thread {
                    func threadCPUTime() -> Duration {
#if os(Windows)
                        // GetThreadTimes ticks at ~15.6 ms, too coarse for these workloads (they
                        // would measure 0 and pass vacuously). Thread cycle counts are
                        // fine-grained; the scaling check only uses the small/large ratio.
                        var cycles: UInt64 = 0
                        precondition(
                            QueryThreadCycleTime(GetCurrentThread(), &cycles),
                            "thread CPU clock unavailable"
                        ) // portable-allow-trap: test helper, must not measure with a dead clock
                        return .nanoseconds(Int64(cycles))
#else
                        var spec = timespec()
                        precondition(
                            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &spec) == 0,
                            "thread CPU clock unavailable"
                        ) // portable-allow-trap: test helper, must not measure with a dead clock
                        return .seconds(Int64(spec.tv_sec)) + .nanoseconds(Int64(spec.tv_nsec))
#endif
                    }
                    let sizes = [10_000, 40_000]
                    for size in sizes { _ = parse(payloadCount: size) }
                    var fastest = [Duration.seconds(Int64.max), Duration.seconds(Int64.max)]
                    var allValid = true
                    for _ in 0..<7 {
                        for (index, size) in sizes.enumerated() {
                            let started = threadCPUTime()
                            let steps = parse(payloadCount: size)
                            fastest[index] = min(fastest[index], threadCPUTime() - started)
                            allValid = allValid && PlannerTestFixtures.actions(from: steps).count == 1
                        }
                    }
                    continuation.resume(returning: (fastest, allValid))
                }
                thread.qualityOfService = .userInteractive
                thread.start()
            }
        }

        let result = await fastestTimes()
        let smallNanoseconds = nanoseconds(result.times[0])
        let largeNanoseconds = nanoseconds(result.times[1])
        #expect(result.allValid)
        #expect(smallNanoseconds > 0)
        #expect(
            largeNanoseconds < smallNanoseconds * 8,
            "parsing 4x the single-character deltas took \(largeNanoseconds / smallNanoseconds)x as long; linear predicts ~4x, quadratic ~16x"
        )
    }

    private func nanoseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000_000_000
            + Double(components.attoseconds) / 1_000_000_000
    }

}
