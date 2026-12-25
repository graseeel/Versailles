import Foundation
import VersaillesCore
import VersaillesProviders

/// Builds the single grouped `DecisionRequest` for one turn and maps its
/// answers back to canonical steps.
///
/// Grouping rule (latencia-jev.md, measured): all questions share one
/// `state`; keep every question about the same subject in one request.
/// The router asks, in order:
/// 1. `addressed` (noul) — is this for me? (only when addressed is uncertain)
/// 2. `route` (choice) — local_command / agent_task / not_for_me
///    A request made with the shortcut or the keyboard (`RequestOrigin.isDeliberate`) is for the assistant by
///    construction: (1) is not asked and `not_for_me` is not offered, so the model cannot drop it as conversation.
/// 3. `target_box` (box) — only for screenshot-guided utterances
/// 4. `target_visible` (noul) — asked with the box, in the same call: is that target on the screen at all? A box
///    question always gets a box, so without this any request became a click (`TargetClickCheck`)
///
/// Evidence: the utterance text (`utterance`), the serialized snapshot
/// (`snapshot`, when present), the screenshot (`screen_img`, when present)
/// and a short intent hint from the FastPath reason. The state defines the
/// semantics of every question.
///
/// Every text evidence value passes through the `PrivacyRedactor` before
/// it leaves the machine (R6): the utterance, the snapshot app name and
/// element labels/titles/placeholders, and the intent hint. Secure or
/// hidden-value fields follow the `PlannerPromptBuilder` rule — the
/// placeholder (and help, which is never serialized) is omitted entirely
/// and the value is never emitted, as before.
public struct DecisionBatchBuilder: Sendable {
    /// Redactor applied to every text evidence channel.
    public var privacyRedactor: PrivacyRedactor
    /// What a located box must pass before it becomes a click.
    public var clickCheck: TargetClickCheck

    public init(privacyRedactor: PrivacyRedactor = PrivacyRedactor(), clickCheck: TargetClickCheck = TargetClickCheck()) {
        self.privacyRedactor = privacyRedactor
        self.clickCheck = clickCheck
    }

    /// Evidence keys used in the batch request.
    public enum EvidenceKey {
        public static let utterance = "utterance"
        public static let mentionedApps = "mentioned_apps"
        public static let snapshot = "snapshot"
        public static let intent = "fastpath_intent"
        public static let targetDescription = "target_description"
        public static let screenImage = "screen_img"
    }

    /// Question keys used in the batch request.
    public enum QuestionKey {
        public static let addressed = "addressed"
        public static let route = "route"
        public static let targetBox = "target_box"
        public static let targetVisible = "target_visible"
        public static let clickTarget = "click_target"
        public static let pointedItem = "pointed_item"
    }

    /// Option keys of the `route` choice question.
    public enum RouteOption {
        public static let localCommand = "local_command"
        public static let agentTask = "agent_task"
        public static let notForMe = "not_for_me"
    }

    /// Smallest score of the item chosen in `pointedItem` for it to be pressed: a click on what nobody named has to be sure.
    static let minimumPointedScore = 0.85
    /// Items offered in `pointedItem`.
    static let maximumPointedItems = 12

    /// Which of the videos and songs in view the person pointed at, when nothing there sounds like the name that was heard: the
    /// list is the options, beside the picture of the screen.
    func makePointedRequest(_ transcript: Transcript, among items: [ShownByName.Item], screenImage: ImagePayload?) -> DecisionRequest {
        var evidence = [NamedEvidence(key: EvidenceKey.utterance, value: .text(privacyRedactor.redactText(transcript.text).text))]
        if let screenImage { evidence.append(NamedEvidence(key: EvidenceKey.screenImage, value: .image(screenImage))) }
        let options = items.prefix(Self.maximumPointedItems).enumerated().map { index, item in
            ChoiceOption(key: Self.pointedKey(index),
                         label: privacyRedactor.redactText(([item.title] + item.lines.prefix(3)).joined(separator: " | ")).text)
        }
        return DecisionRequest(evidence: evidence, questions: [
            QuestionKey.pointedItem: DecisionQuestion(
                instructions: "The utterance in `utterance` points at one of the videos or songs listed on the screen, which are the options (title | channel and details), and asks to play it. Speech recognition may have written its name as other words that sound like it. Choose the one it points at.",
                criteria: "Choose none unless one option is clearly the one meant, by the sound of its name, by what its picture shows, or by where it is on the screen.",
                kind: .choice(options: options, allowNone: true))
        ])
    }

    /// The item chosen, when the model is sure of it.
    func pointedItem(from response: DecisionResponse, among items: [ShownByName.Item]) -> ShownByName.Item? {
        guard case let .choice(key?, scores)? = response.answers[QuestionKey.pointedItem],
              (scores[key] ?? 0) >= Self.minimumPointedScore else { return nil }
        return items.prefix(Self.maximumPointedItems).enumerated().first { Self.pointedKey($0.offset) == key }?.element
    }

    private static func pointedKey(_ index: Int) -> String { "item_\(index + 1)" }

    /// Builds the grouped request for one final transcript.
    public func makeRequest(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        observationMetadata: ObservationMetadata? = nil,
        screenImage: ImagePayload? = nil,
        fastPathReason: FastPathReason?,
        needsAddressedCheck: Bool,
        needsTargetBox: Bool
    ) -> DecisionRequest {
        var evidence: [NamedEvidence] = [
            NamedEvidence(
                key: EvidenceKey.utterance,
                value: .text(privacyRedactor.redactText(transcript.text).text)
            ),
        ]
        if !transcript.mentionedApplications.isEmpty {
            let tagged = transcript.mentionedApplications.map { app in
                let displayName = privacyRedactor.redactText(app.displayName).text
                let bundleID = privacyRedactor.redactText(app.bundleID).text
                return "\(displayName) (bundle: \(bundleID))"
            }.joined(separator: ", ")
            evidence.append(NamedEvidence(key: EvidenceKey.mentionedApps, value: .text(tagged)))
        }
        if let snapshotText = Self.evidenceSnapshot(for: transcript, snapshot: snapshot).map({
            Self.serializeSnapshot($0, metadata: observationMetadata, privacyRedactor: privacyRedactor)
        }), !snapshotText.isEmpty {
            evidence.append(NamedEvidence(key: EvidenceKey.snapshot, value: .text(snapshotText)))
        }
        if let screenImage {
            evidence.append(NamedEvidence(key: EvidenceKey.screenImage, value: .image(screenImage)))
        }
        if let fastPathReason {
            evidence.append(
                NamedEvidence(
                    key: EvidenceKey.intent,
                    value: .text(privacyRedactor.redactText(fastPathReason.rawValue).text)
                )
            )
        }

        var questions: [String: DecisionQuestion] = [:]
        let deliberate = transcript.isDeliberate
        if needsAddressedCheck, !deliberate {
            questions[QuestionKey.addressed] = DecisionQuestion(
                instructions: "The speaker's utterance in `utterance` is directly addressed to a desktop assistant named Versailles (a wake word, a command, or a question for it) rather than side conversation, a citation, or speech to someone else.",
                criteria: "Respond with a calibrated probability that the utterance is addressed to the assistant.",
                kind: .noul
            )
        }
        var routeInstructions = "Classify the utterance in `utterance`: local_command = one instant command with a single clear target; agent_task = open-ended, multi-step, or needs composing text"
        var routeOptions = [
            ChoiceOption(key: RouteOption.localCommand, label: "One instant command with a single clear target"),
            ChoiceOption(key: RouteOption.agentTask, label: "Open-ended or multi-step task, or text to compose"),
        ]
        if !deliberate {
            routeInstructions += "; not_for_me = conversational, cited, or addressed to someone else"
            routeOptions.append(ChoiceOption(key: RouteOption.notForMe, label: "Not addressed to the assistant"))
        }
        questions[QuestionKey.route] = DecisionQuestion(
            instructions: routeInstructions + ".",
            kind: .choice(options: routeOptions, allowNone: false)
        )
        if needsTargetBox, screenImage != nil {
            questions[QuestionKey.targetBox] = DecisionQuestion(
                instructions: "Locate the UI element the utterance refers to in the screenshot evidence.",
                kind: .box(imageEvidenceKey: EvidenceKey.screenImage)
            )
            questions[QuestionKey.targetVisible] = DecisionQuestion(
                instructions: Self.targetVisibleQuestion,
                criteria: "Respond with a calibrated probability.",
                kind: .noul
            )
        }
        return DecisionRequest(evidence: evidence, questions: questions)
    }

    static let targetVisibleQuestion = "The exact UI element that `utterance` asks to act on is visible in the screenshot right now, and a single click on it does what `utterance` asks. False when it names an app, site, folder, tab or control that is not shown, or when only something related or similarly named is shown."

    /// Steps for a request the screen settles alone, with no decision call: a clear ordinal ("clica no primeiro
    /// resultado": the Nth title of the page's main list) or a search with no site named ("pesquisa X": the
    /// page's single, empty search field, then Return). Nil leaves the request to the decision and the planner.
    ///
    /// The router asks this before the grouped decision. The safety gate judges every step: an ordinal click
    /// carries the planner's origin (its target was picked by place on the page, not named by the person), a
    /// search the FastPath's (the person's own words).
    public func localSteps(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        snapshotGeneration: UInt64?
    ) -> [ActionStep]? {
        guard let local = LocalScreenTargets.resolve(transcript.text, on: snapshot), !local.actions.isEmpty else {
            return nil
        }
        return local.actions.map { action in
            ActionStep(
                id: UUID(), action: action, origin: local.origin,
                provenance: TurnRouterEngine.provenance(for: action, snapshot: snapshot, snapshotGeneration: snapshotGeneration)
            )
        }
    }

    /// The snapshot the decision sees: for an ordinal the screen could not settle, only its candidates (a shorter
    /// list, in reading order); otherwise the whole snapshot.
    static func evidenceSnapshot(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> AccessibilitySnapshot? {
        guard var snapshot else { return nil }
        guard let candidates = LocalScreenTargets.ordinalCandidates(for: transcript.text, on: snapshot) else {
            return snapshot
        }
        let byID = Dictionary(snapshot.elements.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        snapshot.elements = candidates.compactMap { byID[$0] }
        return snapshot
    }

    /// Maps a decision response to steps; `.planner` when the model wants the
    /// slow path or a local command has no reliable target, `.ignore` when it
    /// rules the utterance not ours.
    ///
    /// `screenImageFrameInPoints` is the frame of the screenshot the
    /// normalized `target_box` answer refers to, in global points (same
    /// convention as `ScreenFrame.frameInPoints`). Without it, a located box
    /// cannot be turned into a global click point, so a `local_command` goes
    /// to the planner and never clicks blind.
    ///
    /// `requestText` is what the person asked, for the words under the point (`TargetClickCheck`). With `onlyKnown`, only
    /// an element accessibility knows by the asked name is clicked.
    public func steps(
        from response: DecisionResponse,
        requestText: String,
        snapshot: AccessibilitySnapshot?,
        screenImageFrameInPoints: Rect? = nil,
        snapshotGeneration: UInt64? = nil,
        addressedProbabilityThreshold: Double = 0.5,
        onlyKnown: Bool = false
    ) -> DecisionOutcome {
        if let answer = response.answers[QuestionKey.addressed],
           case let .noul(probability) = answer,
           probability < addressedProbabilityThreshold {
            return .ignore
        }
        guard let routeAnswer = response.answers[QuestionKey.route],
              case let .choice(key, _) = routeAnswer else {
            return .planner
        }
        switch key {
        case RouteOption.notForMe:
            return .ignore
        case RouteOption.agentTask:
            return .planner
        case RouteOption.localCommand:
            guard let steps = decisionSteps(
                from: response,
                requestText: requestText,
                snapshot: snapshot,
                screenImageFrameInPoints: screenImageFrameInPoints,
                snapshotGeneration: snapshotGeneration,
                onlyKnown: onlyKnown
            ), !steps.isEmpty else {
                // A local command without a located target is not success with
                // zero steps: it goes to the planner instead of clicking blind.
                return .planner
            }
            return .local(steps)
        default:
            return .planner
        }
    }

    /// Builds steps from a `local_command` verdict: a click on the located
    /// box center, converted to a global point, when the model located the
    /// target and `clickCheck` lets it through. Nil means no reliable target
    /// and therefore no executable local command.
    private func decisionSteps(
        from response: DecisionResponse,
        requestText: String,
        snapshot: AccessibilitySnapshot?,
        screenImageFrameInPoints: Rect?,
        snapshotGeneration: UInt64?,
        onlyKnown: Bool
    ) -> [ActionStep]? {
        guard let answer = response.answers[QuestionKey.targetBox],
              case let .box(rect, boxConfidence) = answer,
              let located = Self.globalPoint(fromNormalizedBox: rect, frameInPoints: screenImageFrameInPoints) else {
            return nil
        }
        var visible: Double?
        if case let .noul(probability)? = response.answers[QuestionKey.targetVisible] { visible = probability }
        guard let point = clickCheck.clickPoint(
            for: requestText, at: located, visible: visible, boxConfidence: boxConfidence, on: snapshot,
            onlyKnown: onlyKnown
        ) else { return nil }
        let action: Action = .click(target: .point(point), button: .left, count: 1)
        let provenance = StepProvenance(
            referencedElementIDs: [],
            textFromScreen: false,
            snapshotGeneration: snapshotGeneration ?? 0
        )
        // The target was chosen by the decision model looking at the screen, not by the local
        // grammar from the person's words, so the step is a planner step for the safety gate.
        return [ActionStep(id: UUID(), action: action, origin: .planner, provenance: provenance)]
    }

    /// The single conversion point from a normalized [0,1] decision box to a
    /// global point, in `screenImageFrameInPoints` coordinates:
    /// `x = frame.minX + nx * frame.width`, `y = frame.minY + ny * frame.height`
    /// (same convention as `ScreenFrame.frameInPoints`).
    ///
    /// Returns nil — the caller must not click — when the box is not a finite,
    /// non-inverted rect inside [0,1] (RT1b), the frame is missing, or the
    /// converted center falls outside the frame.
    static func globalPoint(fromNormalizedBox rect: Rect, frameInPoints: Rect?) -> Point? {
        guard let frameInPoints, isValidNormalizedBox(rect) else { return nil }
        let center = rect.center
        let point = Point(
            x: frameInPoints.minX + center.x * frameInPoints.size.width,
            y: frameInPoints.minY + center.y * frameInPoints.size.height
        )
        guard point.x.isFinite, point.y.isFinite, frameInPoints.contains(point) else { return nil }
        return point
    }

    /// Finite, non-inverted, inside [0,1] on every edge (RT1b): a hostile or
    /// non-conforming provider answer is treated as "no box located".
    static func isValidNormalizedBox(_ rect: Rect) -> Bool {
        let values = [rect.minX, rect.minY, rect.maxX, rect.maxY]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1 }) else { return false }
        return rect.size.width >= 0 && rect.size.height >= 0
    }

    /// One line per element, preceded by the redacted app-name header;
    /// reused as decision evidence (bounded).
    ///
    /// All displayed text comes from the `PrivacyRedactor`-redacted
    /// snapshot (labels, titles, placeholders and the app name), never
    /// from the original snapshot. For secure-classified fields the
    /// placeholder is omitted entirely (it may itself carry the secret);
    /// only the redacted label/title remains, and the value is never
    /// emitted for any element. Quoted text escapes quotes and control
    /// characters so a label cannot break out of its line or forge an
    /// element line. There are no data-block delimiters in this evidence
    /// (unlike the planner's `<screen>` block), so block-delimiter
    /// neutralization does not apply here.
    static func serializeSnapshot(
        _ snapshot: AccessibilitySnapshot,
        maxElements: Int = 40,
        metadata: ObservationMetadata? = nil,
        privacyRedactor: PrivacyRedactor = PrivacyRedactor()
    ) -> String {
        let redactedSnapshot = privacyRedactor.redactAccessibilitySnapshot(snapshot).snapshot
        let secureIDs = secureClassifiedIDs(
            in: snapshot,
            redactedSnapshot: redactedSnapshot,
            metadata: metadata
        )
        var lines = ["app \(quoted(privacyRedactor.redactText(snapshot.app.name).text))"]
        lines.append(contentsOf: redactedSnapshot.elements.prefix(max(1, maxElements)).map { element in
            var parts = [elementToken(element.id), element.role.rawValue]
            // Secure-classified (R6/R2): placeholder omitted; label/title only,
            // already redacted by the PrivacyRedactor pass above. Every other
            // element shows its first useful redacted label/title/placeholder.
            let candidates: [String?] = secureIDs.contains(element.id)
                ? [element.label, element.title]
                : [element.label, element.title, element.placeholder]
            if let text = candidates.compactMap({ $0 }).first(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) {
                parts.append(quoted(text))
            }
            if element.isFocused { parts.append("focused") }
            if !element.isEnabled { parts.append("disabled") }
            return parts.joined(separator: " ")
        })
        return lines.joined(separator: "\n")
    }

    /// Union of every secure-field signal available at this layer, mirroring
    /// `PlannerPromptBuilder`: the observer metadata sets
    /// (`secureElementIDs`, `hiddenValueElementIDs`, focused-secure flag),
    /// the observer value policy classification
    /// (`ObservationValuePolicy.classify`), the safety surface classifier,
    /// the planner heuristic, and fields whose value the `PrivacyRedactor`
    /// masked to nil. Classification does not require a value: a secure
    /// field with no value still has its placeholder omitted.
    private static func secureClassifiedIDs(
        in snapshot: AccessibilitySnapshot,
        redactedSnapshot: AccessibilitySnapshot,
        metadata: ObservationMetadata?
    ) -> Set<ElementID> {
        var secureIDs = ObservationValuePolicy.classify(snapshot).hiddenElementIDs
        if let metadata {
            secureIDs.formUnion(metadata.secureElementIDs)
            secureIDs.formUnion(metadata.hiddenValueElementIDs)
            if metadata.focusedElementIsSecure {
                if let focusedID = metadata.focusedElement?.id ?? snapshot.focusedElement {
                    secureIDs.insert(focusedID)
                }
            }
        }
        let redactedValuesByID = Dictionary(
            zip(snapshot.elements, redactedSnapshot.elements).map { pair in (pair.0.id, pair.1.value) },
            uniquingKeysWith: { first, _ in first }
        )
        for element in snapshot.elements {
            let redactorMaskedValue = element.value != nil && redactedValuesByID[element.id] == nil
            if redactorMaskedValue
                || isSecureElementEvidence(element)
                || SurfaceClassifier.isSecureTextField(element) {
                secureIDs.insert(element.id)
            }
        }
        return secureIDs
    }

    /// The `PlannerPromptBuilder` secure-field heuristic, replicated because
    /// that helper is private to the planner: secure role evidence anywhere,
    /// or a text field whose label evidence mentions password/secret terms.
    private static func isSecureElementEvidence(_ element: ScreenElement) -> Bool {
        let roleEvidence = normalizedForMatching(
            [element.rawRole, element.subrole].compactMap { $0 }.joined(separator: " ")
        )
        if roleEvidence.contains("axsecuretextfield")
            || roleEvidence.contains("securetextfield")
            || roleEvidence.contains("secure text") {
            return true
        }
        guard element.role == .textField else { return false }
        let labelEvidence = normalizedForMatching(
            [element.title, element.label, element.placeholder, element.help]
                .compactMap { $0 }.joined(separator: " ")
        )
        return labelEvidence.contains("password") || labelEvidence.contains("senha")
            || labelEvidence.contains("passcode") || labelEvidence.contains("pin")
    }

    private static func normalizedForMatching(_ text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
        .lowercased()
    }

    private static func elementToken(_ elementID: ElementID) -> String {
        let token = "@\(elementID.rawValue)"
        let needsQuotes = elementID.rawValue.isEmpty || token.contains { character in
            character.isWhitespace || character == "\"" || character == "\\"
        }
        return needsQuotes ? quoted(token) : token
    }

    private static func quoted(_ text: String) -> String {
        var result = "\""
        for character in text {
            switch character {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case "\t": result += "\\t"
            case "\r": result += "\\r"
            default: result.append(character)
            }
        }
        result += "\""
        return result
    }
}

/// What a grouped decision decided for the turn.
public enum DecisionOutcome: Hashable, Sendable {
    case local([ActionStep])
    case planner
    case ignore
}
