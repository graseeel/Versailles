import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// The router of the app of each system, over the engine. Preserve the invocation's privacy boundary during speculation and final routing.
public struct InvokedRouter: TurnRouter, DirectTextWriting, EarlyRoundPlanning, ScreenlessRouting {
    public let engine: TurnRouterEngine
    /// What on the screen is the assistant's own.
    private let agent: AgentProcessIdentity
    /// Nil for a router that goes from one press to the next.
    private let warming: OnceTask?
    private let log: @Sendable (String) -> Void

    /// `isOfOnePress`: each press of the shortcut has a router of its own, so its connections are opened once.
    public init(engine: TurnRouterEngine, agent: AgentProcessIdentity, isOfOnePress: Bool, log: @escaping @Sendable (String) -> Void) {
        (self.engine, self.agent, self.log) = (engine, agent, log)
        warming = isOfOnePress ? OnceTask() : nil
    }

    public func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed {
        transcript.isFinal ? engine.screenNeed(transcript, context: context) : .wholeScreen
    }

    public func settles(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.settles(transcript, on: snapshot, context: context)
    }

    public func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }

    /// Direct writing uses the planner's own split and text model, fallback and limits included.
    private var writer: DirectTextWriter {
        DirectTextWriter(fastPath: engine.fastPath, generator: engine.generator,
                         limits: engine.textModelWait, onCall: engine.onPlannerCall)
    }

    public func directWritingInstruction(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> String? {
        writer.directWritingInstruction(for: transcript, snapshot: nil)
    }

    public func directWritingPlan(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> DirectWritePlan? {
        writer.directWritingPlan(for: transcript, snapshot: nil)
    }

    public func directTextStream(instruction: String, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale)
    }

    public func directTextStream(instruction: String, locale: String, hasTitle: Bool) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale, hasTitle: hasTitle)
    }

    public func directTextStream(instruction: String, rewriting text: String, goingOn: Bool, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, rewriting: text, goingOn: goingOn, locale: locale)
    }

    public func directTextStream(instruction: String, revising text: String, isAgain: Bool, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, revising: text, isAgain: isAgain, locale: locale)
    }

    /// Once per press: the press asks for it, and so does the session when the pill opens.
    public func warmUp() async {
        let work: @Sendable () async -> Void = { [engine] in
            async let grammar: Void? = engine.jevOnly?.prewarm()
            async let decision: Void? = engine.decisionProvider?.warmUp()
            async let writing: Void? = engine.generator?.warmUp()
            _ = await (grammar, decision, writing)
        }
        if let warming { await warming.run(work) } else { await work() }
    }

    // Keep the original observation available to the safety gate. Only the outbound
    // tree is pruned, including descendants whose owner was not populated.
    public static func externalSnapshot(_ source: AccessibilitySnapshot?, metadata: ObservationMetadata? = nil,
                                        besides identity: AgentProcessIdentity) -> AccessibilitySnapshot? {
        guard var snapshot = source, !identity.matches(snapshot.app) else { return nil }
        var removed = Set(snapshot.elements.filter { identity.matches($0.app) }.map(\.id))
        if !removed.isEmpty {
            var children: [ElementID: [ElementID]] = [:]
            for element in snapshot.elements {
                if let parent = element.parent { children[parent, default: []].append(element.id) }
            }
            var pending = Array(removed)
            while let parent = pending.popLast() {
                for child in children[parent, default: []] where removed.insert(child).inserted {
                    pending.append(child)
                }
            }
            snapshot.elements.removeAll { removed.contains($0.id) }
            if let focus = snapshot.focusedElement, removed.contains(focus) { snapshot.focusedElement = nil }
        }
        var secureIDs: Set<ElementID> = []
        if let metadata {
            secureIDs.formUnion(metadata.secureElementIDs)
            secureIDs.formUnion(metadata.hiddenValueElementIDs)
            if metadata.focusedElementIsSecure,
               let focusedID = metadata.focusedElement?.id ?? snapshot.focusedElement {
                secureIDs.insert(focusedID)
            }
        }
        for index in snapshot.elements.indices {
            let element = snapshot.elements[index]
            if secureIDs.contains(element.id) || SurfaceClassifier.isSecureTextField(element) {
                snapshot.elements[index].value = nil
                snapshot.elements[index].placeholder = nil
                snapshot.elements[index].help = nil
            }
        }
        return snapshot
    }

    /// The same, with only what may leave this computer.
    private func outbound(_ context: RoutingContext) -> RoutingContext {
        var outbound = context
        outbound.snapshot = Self.externalSnapshot(context.snapshot, metadata: context.observationMetadata, besides: agent)
        return outbound
    }

    public func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        await engine.speculate(transcript: transcript, context: outbound(context))
    }

    public func cancelSpeculation() async {
        await engine.cancelSpeculation()
    }

    public func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await route(transcript: transcript, context: context, preparedRoute: nil)
    }

    public func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
        guard transcript.isFinal else { return .ignore }
        let snapshot = outbound(context).snapshot
        let session = RouterSessionContext(context)
        // Keep the spoken explanation for an unavailable route.
        switch try await engine.route(transcript: transcript, snapshot: snapshot,
            screenImage: context.screenImage, context: session,
            speculated: preparedRoute) {
        // A menu item already did it (`screenIntentDecision`): there is nothing to run and nothing to explain.
        case let .steps(steps, metrics, .local) where steps.isEmpty
            && (metrics.pressedMenuItem || engine.fastPath.evaluate(
                transcript: transcript, sessionOpen: context.sessionOpen, snapshot: snapshot,
                lastActionLine: context.history.last?.redactedLine).intent != nil):
            return .local(steps: [], spokenReply: nil)
        case let .steps(steps, _, .local) where steps.isEmpty:
            return .local(steps: [], spokenReply: setAsideReply(transcript, context: context, snapshot: snapshot))
        case let .steps(steps, _, .local):
            // A search opened in the browser (the screen could not be read) says so on the pill.
            let searched = steps.count == 1 && steps[0].rationale == SearchSites.browserSearchRationale
            return .local(steps: steps, spokenReply: searched ? SpokenMessages.searchedInBrowser() : nil)
        case let .steps(steps, _, .decision): return .decision(steps: steps)
        case let .planned(stream, _): return .planner(stream: stream)
        case let .unableToDecide(message, _): return .local(steps: [], spokenReply: message)
        // A request made with the shortcut or the keyboard is set aside only when it is noise or half a sentence.
        // The person called on purpose, so it is answered on the pill, never with silence ("thinking" then idle
        // in 60 ms, nothing done and nothing said). Not words that nobody said were for the assistant.
        case .ignored where transcript.goesOn == .perhaps: return .ignore
        case .ignored: return .local(steps: [], spokenReply: setAsideReply(transcript, context: context, snapshot: snapshot))
        case let .continuous(request, _): return .continuous(request)
        case .steps: return .ignore
        }
    }

    /// Why the FastPath set the request aside, in the person's words, and one log line with the reason tag
    /// and the word count (never the words). Nil for a stop phrase: stopping needs no answer.
    func setAsideReply(_ transcript: Transcript, context: RoutingContext,
                       snapshot: AccessibilitySnapshot?) -> String? {
        let fast = engine.fastPath.evaluate(transcript: transcript, sessionOpen: context.sessionOpen,
                                            snapshot: snapshot, lastActionLine: context.history.last?.redactedLine)
        let words = TextNormalizer.words(TextNormalizer.normalize(transcript.text)).count
        log("router: set aside reason=\(fast.reason?.rawValue ?? "none") words=\(words) "
            + "input=\(transcript.providerID == FastPathEngine.typedProviderID ? "typed" : "voice") "
            + "origin=\(transcript.origin.rawValue)")
        if fast.stop { return nil }
        switch fast.reason {
        case .incompleteUtterance:
            return SpokenMessages.notARequest(.incomplete)
        case .trivialFragment:
            return SpokenMessages.notARequest(.nothingHeard)
        case .notAddressed where words <= 2:
            // A sound or a word or two ("hum", "tá bom"): nothing that reads as a request was heard.
            return SpokenMessages.notARequest(.nothingHeard)
        default:
            return SpokenMessages.notARequest(.notACommand)
        }
    }

    public func continuePlanner(transcript: Transcript, context: RoutingContext) async throws
        -> AsyncThrowingStream<PlannedStep, Error>? {
        // The planner sees only the outbound tree; without a text model the engine says what is missing.
        try await engine.continuePlanner(transcript: transcript, context: outbound(context))
    }

    public func earlyRound(transcript: Transcript, context: RoutingContext) async -> EarlyPlannerRound? {
        await engine.earlyRound(transcript: transcript, context: outbound(context))
    }
}

/// Runs its work the first time; whoever asks again, meanwhile or later, waits for that one.
private final class OnceTask: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func run(_ work: @escaping @Sendable () async -> Void) async {
        await lock.withLock {
            if let task { return task }
            let started = Task { await work() }
            task = started
            return started
        }.value
    }
}
