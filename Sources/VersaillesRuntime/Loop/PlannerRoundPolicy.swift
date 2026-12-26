import Foundation
import VersaillesCore

/// When the planner loop asks the text model for one more round, and when it does not.
///
/// Every round is a whole new answer (about 6 s in the field, more with a long text). The field log of
/// 21/12/2026 paid rounds that changed nothing: a `done` already
/// written was thrown away with the answer that held it, a long text was written again after a step that
/// came after it failed, and an answer of unreadable lines was answered with another answer.
enum PlannerRoundPolicy {
    /// From this many characters, a planner `type` or `set-value` is the text the request asked for (a
    /// paragraph, a letter), not a search term or a name. Short writes keep the usual replan after a failure.
    static let longTextMinimumCharacters = 120

    /// Whether the step writes a long text (see `longTextMinimumCharacters`).
    static func writesLongText(_ action: Action) -> Bool {
        switch action {
        case let .typeText(text, _):
            return text.count >= longTextMinimumCharacters
        case let .setValue(_, value):
            return value.count >= longTextMinimumCharacters
        default:
            return false
        }
    }

    /// Whether the step was planned against one particular screen: it names an element of that screen's
    /// snapshot, or a point on it. After the screen changed, such a step belongs to a new round. Keys, typing
    /// into the focused field, opening an app or an address and waiting do not depend on it.
    static func pointsAtEarlierScreen(_ action: Action) -> Bool {
        switch action {
        case let .click(target, _, _), let .scroll(target, _, _):
            return pointsAtScreen(target)
        case let .typeText(_, target):
            return target.map(pointsAtScreen) ?? false
        case .performElementAction, .setValue, .moveMouse, .drag:
            return true
        case .press, .openApplication, .openURL, .activate, .wait:
            return false
        }
    }

    private static func pointsAtScreen(_ target: ActionTarget) -> Bool {
        switch target {
        case .element, .point: return true
        case .focused: return false
        }
    }

    // MARK: - A step for the screen before a change (M11)

    /// Frames this close (in points) are the same place: the reader rounds, a redraw can move a frame by one.
    static let samePlaceTolerance = 1.0

    /// The step addressed to the screen as it is now, when the change did not touch what it points at; nil
    /// when it did, and the answer is cut there as before.
    ///
    /// Every element the step names, or the element under the point it clicks, must still be on `now`: same
    /// role, same name (title, label, placeholder), same place, still enabled, in the same app and in the same item:
    /// one "Archive" per row is told apart by a text only that row has (`TargetIdentity`). The value of a control with a
    /// name does not count: a calculator's display, a counter or a field the step before typed into changes value,
    /// not role or place. A text, a link or a cell without a name is its value. The element is found again by those traits, never by its `@eN` (the reader numbers
    /// elements in order, so one element more or less shifts every number after it). Two candidates are as bad
    /// as none. A move, a drag and a `set-value` are never carried: they depend on the screen as a whole, and
    /// a `set-value` writes over what the steps before may have changed.
    static func carriedOver(
        _ step: ActionStep,
        plannedOn earlier: AccessibilitySnapshot,
        now: AccessibilitySnapshot,
        nowGeneration: UInt64,
        written: [ScreenElement] = []
    ) -> ActionStep? {
        guard nowGeneration > 0, earlier.app.pid == now.app.pid else { return nil }
        var mapped: [ElementID: ElementID] = [:]
        func element(_ id: ElementID) -> ElementID? {
            if let known = mapped[id] { return known }
            guard let before = earlier.elements.first(where: { $0.id == id }),
                  let after = sameElement(as: before, on: earlier, in: now, written: written) else { return nil }
            mapped[id] = after.id
            return after.id
        }
        func target(_ target: ActionTarget) -> ActionTarget? {
            switch target {
            case .focused:
                return .focused
            case let .element(id):
                return element(id).map(ActionTarget.element)
            case let .point(point):
                return pointStillHits(point, earlier: earlier, now: now, written: written) ? .point(point) : nil
            }
        }

        let action: Action
        switch step.action {
        case let .click(old, button, count):
            guard let new = target(old) else { return nil }
            action = .click(target: new, button: button, count: count)
        case let .scroll(old, dx, dy):
            guard let new = target(old) else { return nil }
            action = .scroll(target: new, dx: dx, dy: dy)
        case let .typeText(text, old):
            guard let old else { return step }
            guard let new = target(old) else { return nil }
            action = .typeText(text: text, into: new)
        case let .performElementAction(id, name):
            guard let new = element(id),
                  let before = earlier.elements.first(where: { $0.id == id }),
                  let after = now.elements.first(where: { $0.id == new }),
                  !before.actions.contains(name) || after.actions.contains(name) else { return nil }
            action = .performElementAction(new, name: name)
        case .setValue, .moveMouse, .drag:
            return nil
        case .press, .openApplication, .openURL, .activate, .wait:
            return step
        }

        var carried = step
        carried.action = action
        carried.provenance = StepProvenance(
            referencedElementIDs: (step.provenance?.referencedElementIDs ?? []).compactMap { mapped[$0] },
            textFromScreen: step.provenance?.textFromScreen ?? false,
            snapshotGeneration: nowGeneration
        )
        return carried
    }

    /// A step of a plan made while the person still spoke (`SpeculativePlannerStream`), addressed to the screen as
    /// it is now; nil when it does not hold there, and the answer is cut.
    ///
    /// `carriedOver`, with two rules more, because between that plan and this screen nobody watched:
    /// - A point with no element is a place in a picture of the earlier screen: never carried, even when the same
    ///   element seems to be under it.
    /// - `focusIsThePlanned`: no step of this plan moved the focus on purpose yet (`movesFocus`), so what it types or
    ///   presses without naming an element was meant for the focus of the earlier screen. The focus must still be
    ///   there, and no dialog may have opened or closed.
    ///
    /// `routed`: the first screen after the words ended. What changed until then nobody meant, so it must be the page
    /// the plan was made for (`DraftScreen.holds`); what changed after it is mostly the plan's own doing.
    static func draftCarriedOver(
        _ step: ActionStep,
        plannedOn earlier: AccessibilitySnapshot,
        routed: AccessibilitySnapshot,
        now: AccessibilitySnapshot,
        nowGeneration: UInt64,
        focusIsThePlanned: Bool
    ) -> ActionStep? {
        if aimsAtBarePoint(step.action) { return nil }
        if let id = actedOn(by: step.action) {
            guard let target = earlier.elements.first(where: { $0.id == id }),
                  DraftScreen.holds(for: target, earlier, now: routed) else { return nil }
        } else if focusIsThePlanned, landsOnFocus(step.action), !DraftScreen.holds(for: nil, earlier, now: routed) {
            return nil
        }
        if focusIsThePlanned {
            guard DraftScreen.sameOverlays(earlier, now) else { return nil }
            if landsOnFocus(step.action), !sameFocus(earlier, now) { return nil }
        }
        return carriedOver(step, plannedOn: earlier, now: now, nowGeneration: nowGeneration)
    }

    /// Whether a step is meant to take the focus somewhere: what comes after it goes there, not to the planned focus.
    /// Scrolling, waiting, moving the pointer, writing where the focus is and an arrow key leave it alone.
    static func movesFocus(_ action: Action) -> Bool {
        switch action {
        case .click, .typeText(_, .some(.element)), .typeText(_, .some(.point)), .performElementAction,
             .openApplication, .openURL, .activate:
            return true
        case let .press(combo):
            if combo.modifiers.contains(.command) || combo.modifiers.contains(.control) {
                return !["a", "c", "v", "x", "z"].contains(combo.key)
            }
            return ["tab", "return", "enter", "escape"].contains(combo.key)
        case .scroll, .wait, .moveMouse, .drag, .setValue, .typeText:
            return false
        }
    }

    /// The element a step changes; scrolling it changes nothing.
    private static func actedOn(by action: Action) -> ElementID? {
        switch action {
        case let .click(.element(id), _, _), let .typeText(_, .some(.element(id))), let .setValue(id, _),
             let .performElementAction(id, _):
            return id
        default:
            return nil
        }
    }

    private static func aimsAtBarePoint(_ action: Action) -> Bool {
        switch action {
        case .click(.point, _, _), .scroll(.point, _, _), .typeText(_, .some(.point)), .moveMouse, .drag:
            return true
        default:
            return false
        }
    }

    private static func landsOnFocus(_ action: Action) -> Bool {
        switch action {
        case .press, .typeText(_, nil), .typeText(_, .some(.focused)), .click(.focused, _, _), .scroll(.focused, _, _):
            return true
        default:
            return false
        }
    }

    private static func sameFocus(_ earlier: AccessibilitySnapshot, _ now: AccessibilitySnapshot) -> Bool {
        guard let before = earlier.focusedElement, let after = now.focusedElement else {
            return earlier.focusedElement == nil && now.focusedElement == nil
        }
        guard let element = earlier.elements.first(where: { $0.id == before }) else { return false }
        return sameElement(as: element, on: earlier, in: now)?.id == after
    }

    /// The one element of `snapshot` with the role, name and place of `element`, still enabled, and still of the same
    /// item: the row that holds it keeps a text of its own (`TargetIdentity`, also for `written`).
    static func sameElement(
        as element: ScreenElement, on earlier: AccessibilitySnapshot, in snapshot: AccessibilitySnapshot,
        written: [ScreenElement] = []
    ) -> ScreenElement? {
        guard let frame = element.frame else { return nil }
        let matches = snapshot.elements.filter { candidate in
            candidate.isEnabled
                && candidate.role == element.role
                && candidate.rawRole == element.rawRole
                && candidate.subrole == element.subrole
                && candidate.title == element.title
                && candidate.label == element.label
                && candidate.placeholder == element.placeholder
                && candidate.frame.map { samePlace($0, frame) } == true
        }
        guard matches.count == 1,
              TargetIdentity.isSameItem(element, on: earlier, matches[0], on: snapshot, written: written) else {
            return nil
        }
        return matches[0]
    }

    /// Whether the element under `point` is the same before and after: found again, and still the one on top.
    private static func pointStillHits(
        _ point: Point, earlier: AccessibilitySnapshot, now: AccessibilitySnapshot, written: [ScreenElement]
    ) -> Bool {
        guard let before = topElement(at: point, in: earlier),
              let after = topElement(at: point, in: now),
              let again = sameElement(as: before, on: earlier, in: now, written: written) else { return false }
        return again.id == after.id
    }

    /// The deepest, then smallest, element whose frame holds `point`; nil when none or when two tie.
    private static func topElement(at point: Point, in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        let hits = snapshot.elements.filter { $0.frame?.contains(point) == true }
        func area(_ element: ScreenElement) -> Double {
            element.frame.map { $0.size.width * $0.size.height } ?? .infinity
        }
        let ordered = hits.sorted { lhs, rhs in
            lhs.depth != rhs.depth ? lhs.depth > rhs.depth : area(lhs) < area(rhs)
        }
        guard let first = ordered.first else { return nil }
        if ordered.count > 1, ordered[1].depth == first.depth, area(ordered[1]) == area(first) { return nil }
        return first
    }

    static func isSamePlace(_ lhs: Rect?, _ rhs: Rect?) -> Bool {
        guard let lhs, let rhs else { return false }
        return samePlace(lhs, rhs)
    }

    /// Whether two frames begin at the same point, or neither is known.
    static func isSameCorner(_ lhs: Rect?, _ rhs: Rect?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return abs(lhs.origin.x - rhs.origin.x) <= samePlaceTolerance && abs(lhs.origin.y - rhs.origin.y) <= samePlaceTolerance
    }

    private static func samePlace(_ lhs: Rect, _ rhs: Rect) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= samePlaceTolerance
            && abs(lhs.origin.y - rhs.origin.y) <= samePlaceTolerance
            && abs(lhs.size.width - rhs.size.width) <= samePlaceTolerance
            && abs(lhs.size.height - rhs.size.height) <= samePlaceTolerance
    }

    // MARK: - An answer cut after some of its steps ran

    /// What the next round is told when an answer was cut after it wrote something: the history lists those steps, but a
    /// request read from the start asks for the text again, and it would be written twice. Only sizes, never the text.
    /// An answer of which only waits ran is told not to open with another one: only the wait would run again.
    /// Nil when there is nothing to say.
    static func cutAnswerNote(ran: [Action]) -> String? {
        let waits = ran.filter { if case .wait = $0 { true } else { false } }
        if !ran.isEmpty, waits.count == ran.count {
            return "Your previous answer already waited, and the screen went on changing. Do not wait again: start with "
                + "the step itself, from this screen."
        }
        let sizes = ran.compactMap { action -> Int? in
            switch action {
            case let .typeText(text, _): text.count
            case let .setValue(_, value): value.count
            default: nil
            }
        }
        guard !sizes.isEmpty else { return nil }
        let written = sizes.map { "\($0) characters" }.joined(separator: ", then ")
        return "Your previous answer stopped halfway because the screen changed, not because a step failed. What it had "
            + "written so far is already on the screen (\(written)). Never write it again, even if the request asks for "
            + "it. Write only the steps that are left."
    }

    // MARK: - An unreadable step in the middle of a plan (M8)

    /// What the next round is told after an answer had a step that could not be read: which line, why, and the
    /// steps after it the loop kept. Built only from the parser's own words and the kept steps' verbs and sizes,
    /// never from the person's request nor the kept text (it is not written again: the loop types it).
    static func unreadableStepNote(lines: [PlannerLineError], kept: [PlannedStep]) -> String {
        var note = "Your previous answer had a step that could not be read: \(told(lines)). "
            + "Nothing after it ran."
        let keptDescriptions = kept.compactMap(keptDescription)
        if keptDescriptions.isEmpty {
            note += " Write the step that line was meant to do, from this screen, then the rest of the request."
        } else {
            note += " The runtime kept the steps after it and runs them right after your answer, in this order: "
                + keptDescriptions.joined(separator: ", ") + ". "
                + "Write only the step(s) that line was meant to do, from this screen, then done. "
                + "Never write the kept steps again."
        }
        return note
    }

    /// The same of an answer with nothing in it that could be read: nothing of it was done, and it is asked for again.
    /// `inDoubt`: nobody knows yet whether the words are for the assistant, and to be asked again says nothing of it.
    static func unreadableAnswerNote(lines: [PlannerLineError], inDoubt: Bool = false) -> String {
        "Nothing in your previous answer could be read, so nothing was done: \(told(lines)). Answer the request again from this screen, in plan "
            + "lines only; words for the person go in answer \"TEXT\"." + (inDoubt ? " Words that are not for you are still \(PlannerPromptBuilder.notForItLine)." : "")
    }

    private static func told(_ lines: [PlannerLineError]) -> String {
        lines.prefix(3).map { "line \($0.lineNumber) (\($0.linePreview): \($0.reason))" }.joined(separator: "; ")
    }

    /// M8: what the next round is told when a step would have written into an item that was already open, with
    /// content, while the request asks for a new one. Fixed words; only the kind of item and the step's verb.
    static func newItemFirstNote(kind: NewItemKind, refusedVerb: String, on system: HostSystem = .current) -> String {
        let newItem = system == .windows ? "ctrl+n" : "cmd+n"
        return "The request asks for a new \(kind.rawValue), but your \(refusedVerb) step would have written into the "
            + "\(kind.rawValue) already open, which has someone's text in it. It did not run, and nothing was written. "
            + "Create the new item first (its app's New command, usually press \(newItem)), then write the text into it, "
            + "then done. Never write into the item that was already open."
    }

    /// One question the model asked and the person's answer (M17).
    struct Exchange: Sendable, Hashable {
        var question: String
        var answer: String
    }

    /// Words quoted in a note: one line, no quotes of their own, 300 characters at most.
    static func oneLine(_ text: String) -> String {
        let flat = text.components(separatedBy: .newlines).joined(separator: " ")
            .replacingOccurrences(of: "\"", with: "'")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > 300 ? String(flat.prefix(299)) + "…" : flat
    }

    /// M17: what the planner is told when this turn answers its own question: the request it is given is the one
    /// the question was about; the question and the person's answer follow. Each piece is cut to one short line.
    static func answeredQuestionNote(_ exchanges: [Exchange]) -> String? {
        guard !exchanges.isEmpty else { return nil }
        let shown = exchanges.suffix(3).map { "You asked: \"\(oneLine($0.question))\" The person answered: \"\(oneLine($0.answer))\"" }
        return "This turn continues the request above, which ended with your question. "
            + shown.joined(separator: " ") + " "
            + "Do the request with that answer, from this screen. If the answer is a new request instead, do that one."
    }

    /// N2: what the planner is told when the request names data Versailles never types (M16). The person
    /// was already told it stays empty; the model must not ask for it nor fill it in, and asks, when it must, only
    /// about the rest. Fixed words; only the kinds, never the request's text.
    static func withheldDataNote(_ kinds: [WithheldRequestData.Kind]) -> String? {
        guard !kinds.isEmpty else { return nil }
        let names = kinds.map { kind -> String in
            switch kind {
            case .password: "passwords"
            case .card: "card numbers"
            case .cpf: "CPF numbers"
            case .payment: "payment details"
            }
        }
        return "The request names data that is never typed here (\(names.joined(separator: ", "))); "
            + "the person has already been told it stays empty. Never ask for it and never use it: fill in only "
            + "the other fields. If you must ask, ask only about the other fields, without naming that data."
    }

    /// Two notes for one round, in order, without empty ones.
    static func joinedNotes(_ first: String?, _ second: String?) -> String? {
        let parts = [first, second].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    private static func keptDescription(_ step: PlannedStep) -> String? {
        switch step {
        case let .action(action):
            switch action.action {
            case let .typeText(text, _):
                return "type (\(text.count) characters, kept)"
            case let .setValue(id, value):
                return "set-value @\(id.rawValue) (\(value.count) characters, kept)"
            default:
                return (try? action.action.line) ?? LoopDiagnostics.verb(of: action.action)
            }
        case .control(.done):
            return "done"
        case .control, .lineError, .answering, .named:
            return nil
        }
    }

    /// The next round's answer, then the steps kept from the answer that had the unreadable line.
    ///
    /// The new answer's own `done` means "my part is done": it is dropped, and the kept steps run after it (with
    /// the kept `done`, if the first answer had one). An `ask` or a `cannot` ends the turn as usual, and the kept
    /// steps are dropped. If the new answer writes a long text itself, a kept long text is dropped, so the text
    /// is never typed twice, and neither is any other step it wrote again.
    static func answerThenKept(
        _ answer: AsyncThrowingStream<PlannedStep, Error>,
        kept: [PlannedStep]
    ) -> AsyncThrowingStream<PlannedStep, Error> {
        // Nothing to run after it: its `done` is the end of the request.
        if kept.isEmpty { return answer }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var answerWroteLongText = false
                    var written: [Action] = []
                    reading: for try await step in answer {
                        switch step {
                        case .control(.done):
                            break reading
                        case .control(.ask), .control(.cannot), .control(.answer), .control(.notForIt):
                            continuation.yield(step)
                            continuation.finish()
                            return
                        case let .action(action):
                            if writesLongText(action.action) { answerWroteLongText = true }
                            written.append(action.action)
                            continuation.yield(step)
                        case .lineError, .answering, .named:
                            continuation.yield(step)
                        }
                    }
                    try Task.checkCancellation()
                    for step in kept {
                        if case let .action(action) = step {
                            if answerWroteLongText, writesLongText(action.action) { continue }
                            if let again = written.firstIndex(of: action.action) {
                                written.remove(at: again)
                                continue
                            }
                        }
                        continuation.yield(step)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Said when the one new round asked after an unreadable step had an unreadable step too.
    static func unreadableAgainMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages)
            ? "O modelo de texto mandou de novo um passo que não consegui ler. Parei sem fazer o resto do pedido."
            : "The text model sent a step I could not read again. I stopped without doing the rest of the request."
    }

    // The messages of the new try after a late answer (M1) are in `TextModelRetry`.

    /// Told in the round after a wait that brought nothing: asked again with the same words, the model waits again, over a screen
    /// that has the control it needs. Nil when what was opened last may still be on its way.
    static func waitedForNothingNote(after last: Action?) -> String? {
        switch last {
        case .openURL, .openApplication, .activate: nil
        default: "The wait is over and the screen is the same: nothing on it is still loading, and these are all its controls. Do now what is left, "
            + "or write only done if nothing is."
        }
    }

    /// Said when the model only waited, again and again, and nothing came.
    static func waitedForNothingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages)
            ? "Esperei, mas a tela não mudou. Parei sem terminar o pedido."
            : "I waited, but the screen did not change. I stopped without finishing the request."
    }

    /// Said when a step failed after the long text was written: the text is there, the rest is not.
    static func failedAfterWritingMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages)
            ? "Escrevi o texto, mas o passo seguinte não deu certo."
            : "I wrote the text, but the step after it did not work."
    }

    /// Said when, after some steps, the model's next answer could not be read at all.
    static func unreadableAfterStepsMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.isPortuguese(preferredLanguages)
            ? "Fiz uma parte, mas não consegui ler o resto da resposta do modelo de texto."
            : "I did part of it, but I could not read the rest of the text model's answer."
    }
}
