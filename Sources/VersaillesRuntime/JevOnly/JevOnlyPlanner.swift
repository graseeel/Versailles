import Foundation
import VersaillesCore
import VersaillesProviders

/// What one Jev-only round did. For logs and benches; never carries the request text or any screen text.
public struct JevOnlyStepMetrics: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// The local grammar closed the clause; no network call.
        case local
        /// One grouped Jev call chose an option.
        case jev
        /// The clause needs new text the person did not dictate.
        case composeNeeded
        /// No option fits (or the Jev was not sure enough).
        case noOption
        /// Nothing fit yet, but the screen was just changed by this turn: wait a little and look again.
        case lookAgain
        /// The Jev did not answer in time or at all.
        case failed
        /// Out of clauses: the request is done.
        case finished
        /// A limit of the turn was reached.
        case limit
    }

    public var transcriptID: UUID
    public var clauseIndex: Int
    public var clauseCount: Int
    public var kind: Kind
    public var optionCount: Int
    /// Time to build the options from the snapshot.
    public var buildDuration: Duration
    /// Time of the Jev call, when there was one.
    public var decisionDuration: Duration?
    /// Whole round, from entry to the steps being ready.
    public var totalDuration: Duration
    public var inputTokens: Int?
}

/// The "Jev only" planner: steps the rest of a request with no text model.
///
/// Each round is one `continuePlanner` of the coordinator (observe, plan one step, act). For the next
/// clause of the request it first asks the local grammar (`FastPathEngine`); a clause that closes there
/// costs no network call. Otherwise it builds the options from the accessibility snapshot of the window in
/// front and sends **one grouped Jev call** (choice + existence guard, plus a compose check when the verb
/// may mean "write something new"). The Jev picks an option; the step it stands for is the one the app
/// built. Nothing the Jev says becomes text on the screen.
///
/// What it does not do: write text that the person did not dictate. A clause that asks for it ends the
/// turn with a plain reason (the caller can hand it to a text model, or to the Apple on-device model).
public actor JevOnlyPlanner {
    public struct Configuration: Sendable {
        /// Options per call (`latencia-jev.md`: +0,4 ms per element, 4× fewer tokens at 50 than at 200).
        public var maxOptions = 40
        /// Minimum confidence of the chosen option (`benchmark-decisao.md`: 0,85; below it ~70–83%).
        public var minChoiceConfidence = 0.85
        /// The existence guard: below it the choice is treated as `none` (`benchmark-decisao.md`, item 2).
        public var minExistsProbability = 0.5
        /// At or above it, the clause is "compose new text".
        public var composeThreshold = 0.5
        /// Shortcut or scroll from the fixed menu. Higher than for an element: a wrong shortcut touches
        /// the app in front as a whole, not one item the person pointed at.
        public var minShortcutConfidence = 0.9
        /// Jev calls one request may use, so a loop that does not progress cannot burn calls.
        public var maxJevCallsPerTurn = 8
        /// Times a clause is tried again after its step failed.
        public var maxRetriesPerClause = 1
        /// Per Jev call. The router's decision budget is 600 ms; a step may wait longer than a triage.
        public var callTimeout: Duration = .seconds(3)
        /// After a step of this turn changed the screen (a page that is still loading, a panel that is still
        /// opening), a clause with no fitting option waits and looks again this many times before giving up.
        public var maxLookAgains = 2
        public var lookAgainDelay: Duration = .milliseconds(400)

        public init() {}
    }

    private struct Turn {
        var id: UUID
        /// Order of creation. An actor can be re-entered while a round waits for the Jev, so a round only
        /// stores its state back while no newer request has started (the stale state would overwrite it).
        var serial: Int
        var clauses: [String]
        var cursor = 0
        var attempts = 0
        var lookAgains = 0
        var jevCalls = 0
        /// The last round emitted a step for `clauses[cursor]`; the next round moves on (or retries).
        var advance = false
    }

    private let decision: any DecisionProvider
    private let fastPath: FastPathEngine
    private let builder: JevOnlyOptionBuilder
    private let configuration: Configuration
    private let redactor: PrivacyRedactor
    private let onMetrics: (@Sendable (JevOnlyStepMetrics) -> Void)?
    private var turn: Turn?
    private var newestSerial = 0

    public init(
        decision: any DecisionProvider,
        fastPath: FastPathEngine,
        configuration: Configuration = Configuration(),
        redactor: PrivacyRedactor = PrivacyRedactor(),
        onMetrics: (@Sendable (JevOnlyStepMetrics) -> Void)? = nil
    ) {
        self.decision = decision
        self.fastPath = fastPath
        self.configuration = configuration
        self.redactor = redactor
        self.builder = JevOnlyOptionBuilder(redactor: redactor, maxOptions: configuration.maxOptions)
        self.onMetrics = onMetrics
    }

    /// Pays the one-time costs (lazy tables and regular expressions of the local grammar and of the option
    /// builder) when listening starts, so the first step of a request does not. Nothing is sent anywhere.
    public func prewarm() {
        let sample = AccessibilitySnapshot(
            app: AppRef(bundleID: "warm.up", name: "Warm", pid: 0),
            elements: [ScreenElement(
                id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", title: nil, label: "Warm up",
                value: nil, placeholder: nil, frame: Rect(x: 0, y: 0, width: 10, height: 10), isEnabled: true,
                isFocused: false, actions: ["AXPress"], app: AppRef(bundleID: "warm.up", name: "Warm", pid: 0)
            )],
            capturedAt: Date()
        )
        _ = builder.build(clause: "clica no primeiro", snapshot: sample, metadata: nil, typedText: nil, fieldsOnly: false)
        let now = Date()
        _ = fastPath.evaluate(
            transcript: Transcript(
                id: UUID(), text: "clica em warm up", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                providerID: FastPathEngine.typedProviderID
            ),
            sessionOpen: true, snapshot: sample, lastActionLine: nil
        )
    }

    /// Plans the next step of the request from the screen as it is now.
    ///
    /// - Parameters:
    ///   - startsTurn: true when this is the first round of the request (from `route`); false for
    ///     `continuePlanner` rounds, which continue the turn of the same transcript.
    ///   - replanReason: set when the step of the previous round failed.
    ///   - done: redacted lines of the steps already done this turn (the last few go to the Jev).
    public func nextSteps(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot,
        metadata: ObservationMetadata?,
        generation: UInt64?,
        replanReason: String?,
        startsTurn: Bool,
        done: [String] = [],
        preferredLanguages: [String] = Locale.preferredLanguages
    ) async -> [PlannedStep] {
        let clock = ContinuousClock()
        let roundStarted = clock.now
        var state: Turn
        if !startsTurn, let existing = turn, existing.id == transcript.id {
            state = existing
        } else {
            state = makeTurn(transcript)
        }
        if state.advance {
            if replanReason == nil {
                state.cursor += 1
                state.attempts = 0
                state.lookAgains = 0
            } else {
                state.attempts += 1
            }
            state.advance = false
        }

        func finish(
            _ steps: [PlannedStep], _ kind: JevOnlyStepMetrics.Kind, options: Int = 0,
            build: Duration = .zero, decision: Duration? = nil, tokens: Int? = nil
        ) -> [PlannedStep] {
            onMetrics?(JevOnlyStepMetrics(
                transcriptID: transcript.id, clauseIndex: state.cursor, clauseCount: state.clauses.count,
                kind: kind, optionCount: options, buildDuration: build, decisionDuration: decision,
                totalDuration: roundStarted.duration(to: clock.now), inputTokens: tokens
            ))
            // Re-entrancy: while this round waited for the Jev, a newer request may have started.
            if state.serial == newestSerial { self.turn = state }
            return steps
        }

        if state.attempts > configuration.maxRetriesPerClause {
            let clause = state.cursor < state.clauses.count ? state.clauses[state.cursor] : ""
            return finish([.control(.cannot(JevOnlyMessages.stepFailed(clause, preferredLanguages))) ], .failed)
        }

        while state.cursor < state.clauses.count {
            let clause = state.clauses[state.cursor]
            let isLast = state.cursor == state.clauses.count - 1
            var typedText: String?
            var pressReturnAfterTyping = false
            // "escreve uma lista de compras": the grammar reads "escreve X" as literal typing, but the person
            // may be asking for new text. Only the Jev can tell, so the compose question rides the same call.
            let mayCompose = JevOnlyClauses.mayComposeText(clause)

            // 1. The local grammar: a clause that closes there costs no network call.
            let fast = fastPath.evaluate(
                transcript: clauseTranscript(clause, like: transcript),
                sessionOpen: true, snapshot: snapshot, lastActionLine: nil
            )
            if fast.stop {
                state.cursor += 1
                continue
            }
            // An open request the grammar answers with a sentence (an app that is not installed, two apps for
            // one name, an address that is not web): said as it is, never handed to the screen.
            if let clarification = fast.clarification {
                switch clarification {
                case .chooseApplication, .applicationNotFound, .applicationNotRunning, .unsupportedAddress:
                    return finish(
                        [.control(.cannot(SpokenMessages.clarification(clarification, preferredLanguages: preferredLanguages)))],
                        .local
                    )
                case .confirmApplication:
                    break
                }
            }
            if fast.route == .local, fast.clarification == nil, !fast.actions.isEmpty {
                if fast.actions.count == 1, case let .typeText(text, nil) = fast.actions[0],
                   mayCompose || !Self.focusedElementIsTextInput(snapshot) {
                    // Literal text with no field to receive it, or a verb that may mean "compose": the Jev
                    // answers in one call (and picks the field); the app types the person's own words.
                    typedText = text
                } else {
                    let steps = fast.actions.map { action in
                        PlannedStep.action(ActionStep(
                            id: UUID(), action: action, origin: .fastPath,
                            provenance: TurnRouterEngine.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation)
                        ))
                    }
                    state.advance = true
                    return finish(steps + (isLast ? [.control(.done)] : []), .local)
                }
            }
            // A clear ordinal or a search in the page's own field closes on the screen, without the Jev.
            if typedText == nil, let local = LocalScreenTargets.resolve(clause, on: snapshot) {
                let steps = local.actions.map { action in
                    PlannedStep.action(ActionStep(
                        id: UUID(), action: action, origin: local.origin,
                        provenance: TurnRouterEngine.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation)
                    ))
                }
                state.advance = true
                return finish(steps + (isLast ? [.control(.done)] : []), .local)
            }
            // "o quinto resultado" of three: said, not guessed.
            if typedText == nil, let available = LocalScreenTargets.ordinalItemsAvailable(for: clause, on: snapshot) {
                return finish(
                    [.control(.cannot(JevOnlyMessages.fewerItems(available, preferredLanguages)))], .noOption
                )
            }
            if typedText == nil, let query = Self.searchQuery(in: clause) {
                typedText = query
                pressReturnAfterTyping = true
            }

            // 2. One grouped Jev call over options built from the screen.
            guard state.jevCalls < configuration.maxJevCallsPerTurn else {
                return finish([.control(.cannot(JevOnlyMessages.limit(preferredLanguages)))], .limit)
            }
            let buildStarted = clock.now
            let options = builder.build(
                clause: clause, snapshot: snapshot, metadata: metadata,
                typedText: typedText, fieldsOnly: typedText != nil
            )
            let buildDuration = buildStarted.duration(to: clock.now)
            // An empty tree is a window still being built, not a screen to ask about (`lookAgainMayHelp`).
            guard !options.isEmpty else {
                if lookAgainMayHelp(state: state, startsTurn: startsTurn, done: done) {
                    state.lookAgains += 1
                    let wait = PlannedStep.action(ActionStep(
                        id: UUID(), action: .wait(milliseconds: Self.milliseconds(configuration.lookAgainDelay)),
                        origin: .fastPath, provenance: nil
                    ))
                    return finish([wait], .lookAgain, build: buildDuration)
                }
                return finish(
                    [.control(.cannot(JevOnlyMessages.noOption(clause, preferredLanguages)))], .noOption,
                    build: buildDuration
                )
            }
            state.jevCalls += 1
            let request = makeRequest(
                clause: clause, options: options, snapshot: snapshot, done: done, mayCompose: mayCompose,
                typing: typedText != nil
            )
            let callStarted = clock.now
            let response: DecisionResponse
            do {
                response = try await decision.decide(request)
            } catch {
                let problem: SpokenMessages.DecisionProblem = OpenCodeRefusal(error).map { .openCode($0) }
                    ?? ((error as? VersaillesError) == .timeout ? .timedOut : .failed)
                return finish(
                    [.control(.cannot(SpokenMessages.decisionUnavailable(problem, preferredLanguages: preferredLanguages)))],
                    .failed, options: options.count, build: buildDuration, decision: callStarted.duration(to: clock.now)
                )
            }
            let callDuration = callStarted.duration(to: clock.now)
            let tokens = response.usage.inputTokens

            if case let .noul(probability)? = response.answers["compose"], probability >= configuration.composeThreshold {
                return finish(
                    [.control(.cannot(JevOnlyMessages.composeNeeded(clause, preferredLanguages)))], .composeNeeded,
                    options: options.count, build: buildDuration, decision: callDuration, tokens: tokens
                )
            }
            if chosenOption(from: response, options: options) == nil, typedText == nil,
               let shortcut = chosenShortcut(from: response) {
                // No element does it, but a shortcut from the fixed menu does.
                let step = PlannedStep.action(ActionStep(
                    id: UUID(), action: shortcut.action, origin: .planner,
                    provenance: TurnRouterEngine.provenance(for: shortcut.action, snapshot: snapshot, snapshotGeneration: generation)
                ))
                state.advance = true
                return finish(
                    [step] + (isLast ? [.control(.done)] : []), .jev,
                    options: options.count, build: buildDuration, decision: callDuration, tokens: tokens
                )
            }
            guard let option = chosenOption(from: response, options: options) else {
                if lookAgainMayHelp(state: state, startsTurn: startsTurn, done: done) {
                    // The screen was just changed by this turn and may not have finished: wait, then the next
                    // round observes again and asks again (same clause, same budget of Jev calls).
                    state.lookAgains += 1
                    let wait = PlannedStep.action(ActionStep(
                        id: UUID(), action: .wait(milliseconds: Self.milliseconds(configuration.lookAgainDelay)),
                        origin: .fastPath, provenance: nil
                    ))
                    return finish(
                        [wait], .lookAgain, options: options.count, build: buildDuration,
                        decision: callDuration, tokens: tokens
                    )
                }
                return finish(
                    [.control(.cannot(JevOnlyMessages.noOption(clause, preferredLanguages)))], .noOption,
                    options: options.count, build: buildDuration, decision: callDuration, tokens: tokens
                )
            }
            var actions = [option.action]
            if pressReturnAfterTyping, let submit = try? KeyCombo(key: "return") {
                actions.append(.press(submit))
            }
            let steps = actions.map { action in
                PlannedStep.action(ActionStep(
                    id: UUID(), action: action, origin: .planner,
                    provenance: TurnRouterEngine.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation)
                ))
            }
            state.advance = true
            return finish(
                steps + (isLast ? [.control(.done)] : []), .jev,
                options: options.count, build: buildDuration, decision: callDuration, tokens: tokens
            )
        }
        return finish([.control(.done)], .finished)
    }

    /// A look-again only makes sense when this very turn already changed the screen, and only a few times.
    private func lookAgainMayHelp(state: Turn, startsTurn: Bool, done: [String]) -> Bool {
        guard state.lookAgains < configuration.maxLookAgains else { return false }
        return !startsTurn || !done.isEmpty
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int((Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15).rounded())
    }

    // MARK: - Turn and clauses

    private func makeTurn(_ transcript: Transcript) -> Turn {
        // A compound request that opened an app locally hands over only the rest.
        let fast = fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        let rest = fast.remainder ?? transcript.text
        newestSerial += 1
        return Turn(id: transcript.id, serial: newestSerial, clauses: JevOnlyClauses.split(rest))
    }

    private func clauseTranscript(_ clause: String, like transcript: Transcript) -> Transcript {
        Transcript(
            id: UUID(), text: clause, isFinal: true, locale: transcript.locale,
            startedAt: transcript.startedAt, updatedAt: transcript.updatedAt,
            providerID: FastPathEngine.typedProviderID
        )
    }

    private static func focusedElementIsTextInput(_ snapshot: AccessibilitySnapshot) -> Bool {
        guard let focused = snapshot.focusedElement,
              let element = snapshot.elements.first(where: { $0.id == focused }) else { return false }
        return element.role == .textField || element.role == .textArea || element.role == .comboBox
    }

    private static let searchVerbs: Set<String> = [
        "pesquisa", "pesquise", "pesquisar", "procura", "procure", "procurar", "busca", "busque", "buscar", "search",
    ]

    /// "pesquisa lo-fi" → "lo-fi": the words after a search verb, in the person's own spelling.
    static func searchQuery(in clause: String) -> String? {
        var tokens = clause.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = tokens.first, searchVerbs.contains(TextNormalizer.normalize(first)) else { return nil }
        tokens.removeFirst()
        var hadLead = false
        if let lead = tokens.first, ["por", "for", "sobre", "about"].contains(TextNormalizer.normalize(lead)) {
            tokens.removeFirst()
            hadLead = true
        }
        let query = tokens.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,;.!?"))
        // "procura o botão de salvar" asks to find something on the screen, not to search content.
        let words = TextNormalizer.words(TextNormalizer.normalize(query))
        guard SearchFieldTargeting.isContentQuery(words, hadLead: hadLead) else { return nil }
        return query.isEmpty ? nil : query
    }

    // MARK: - The Jev call

    private func makeRequest(
        clause: String, options: [JevOnlyOption], snapshot: AccessibilitySnapshot, done: [String], mayCompose: Bool,
        typing: Bool
    ) -> DecisionRequest {
        let requested = JevOnlyOptionBuilder.shortened(redactor.redactText(clause).text, 200)
        let appName = redactor.redactText(snapshot.app.name).text
        let app = snapshot.windowTitle.map { "\(appName) — \(redactor.redactText($0).text)" } ?? appName
        // Same shape the measured AX-choice bench used (`benchmark-decisao.md`): app, requested action and a
        // numbered listing in the state; the options again as the choice criteria.
        var evidence = [
            NamedEvidence(key: "app", value: .text(JevOnlyOptionBuilder.shortened(app, 120))),
            NamedEvidence(key: "requested_action", value: .text(requested)),
            NamedEvidence(key: "elements", value: .text(options.map { "\($0.key): \($0.label)" }.joined(separator: "\n"))),
        ]
        let recent = done.suffix(3).map { JevOnlyOptionBuilder.shortened($0, 100) }
        if !recent.isEmpty {
            evidence.append(NamedEvidence(key: "already_done", value: .text(recent.joined(separator: "\n"))))
        }
        var questions: [String: DecisionQuestion] = [
            "element": DecisionQuestion(
                instructions: "Select the single listed option that performs the requested action, or `none` if no listed option does it. Requested action: \"\(requested)\"",
                kind: .choice(options: options.map { ChoiceOption(key: $0.key, label: $0.label) }, allowNone: true)
            ),
            "exists": DecisionQuestion(
                instructions: "At least one listed option performs the requested action: \"\(requested)\".",
                kind: .noul
            ),
        ]
        if !typing {
            // Same grouped call: a step no element answers may be a shortcut or a scroll from the fixed menu.
            questions["shortcut"] = DecisionQuestion(
                instructions: "Select the single listed shortcut that performs the requested action, or `none` if the requested action is about a specific item that would be shown on the screen, or if no listed shortcut performs it. Requested action: \"\(requested)\"",
                kind: .choice(options: JevOnlyShortcuts.menu.map { ChoiceOption(key: $0.key, label: $0.label) }, allowNone: true)
            )
        }
        if mayCompose {
            questions["compose"] = DecisionQuestion(
                instructions: "The requested action asks to compose new text that the user did not dictate (for example write a list, summarize, reply, translate): \"\(requested)\".",
                kind: .noul
            )
        }
        return DecisionRequest(evidence: evidence, questions: questions, timeout: configuration.callTimeout)
    }

    /// The shortcut the Jev picked from the fixed menu, when it was sure enough.
    private func chosenShortcut(from response: DecisionResponse) -> JevOnlyShortcut? {
        guard case let .choice(key?, scores)? = response.answers["shortcut"], key != "none",
              let shortcut = JevOnlyShortcuts.menu.first(where: { $0.key == key }) else { return nil }
        guard (scores[key] ?? 0) >= configuration.minShortcutConfidence else { return nil }
        return shortcut
    }

    /// The option the Jev picked, or nil when it picked `none`, was not sure enough, or the existence guard
    /// says nothing listed does the step (`benchmark-decisao.md`: the guard is the fix for forced choices).
    private func chosenOption(from response: DecisionResponse, options: [JevOnlyOption]) -> JevOnlyOption? {
        if case let .noul(probability)? = response.answers["exists"], probability < configuration.minExistsProbability {
            return nil
        }
        guard case let .choice(key?, scores)? = response.answers["element"], key != "none",
              let option = options.first(where: { $0.key == key }) else { return nil }
        guard (scores[key] ?? 0) >= configuration.minChoiceConfidence else { return nil }
        return option
    }
}

/// Plain reasons the pill shows when the Jev-only loop stops (pt-BR and English, like `SpokenMessages`).
enum JevOnlyMessages {
    static func noOption(_ clause: String, _ languages: [String]) -> String {
        let shown = JevOnlyOptionBuilder.shortened(clause, 80)
        return SpokenMessages.isPortuguese(languages)
            ? "Não encontrei na tela um item para “\(shown)”."
            : "I did not find anything on screen for “\(shown)”."
    }

    static func composeNeeded(_ clause: String, _ languages: [String]) -> String {
        let shown = JevOnlyOptionBuilder.shortened(clause, 80)
        return SpokenMessages.isPortuguese(languages)
            ? "O passo “\(shown)” pede um texto novo, que eu não escrevo só com o modelo de decisão. Dite o texto ou conecte um modelo de texto."
            : "The step “\(shown)” asks for new text, which I do not write with the decision model alone. Dictate the text or connect a text model."
    }

    static func stepFailed(_ clause: String, _ languages: [String]) -> String {
        let shown = JevOnlyOptionBuilder.shortened(clause, 80)
        return SpokenMessages.isPortuguese(languages)
            ? "Não consegui fazer o passo “\(shown)” depois de tentar de novo."
            : "I could not do the step “\(shown)” after trying again."
    }

    static func fewerItems(_ available: Int, _ languages: [String]) -> String {
        if SpokenMessages.isPortuguese(languages) {
            return available == 1 ? "Só vejo 1 resultado na lista." : "Só vejo \(available) resultados na lista."
        }
        return available == 1 ? "I only see 1 result in the list." : "I only see \(available) results in the list."
    }

    static func limit(_ languages: [String]) -> String {
        SpokenMessages.isPortuguese(languages)
            ? "Atingi o limite de consultas deste pedido."
            : "I reached the limit of lookups for this request."
    }
}
