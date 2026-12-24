import Foundation
import VersaillesCore

/// What comes after the button of an item was pressed, read on each new screen: nothing more for a like, the choice in the
/// menu for a repost, the field and then the button that publishes for a comment. The loop runs the steps, each behind the
/// safety gate; here is only which one comes next. At most one press sends anything.
struct ItemFlow {
    static let rationale = ItemRequest.rationale
    /// How long each step may take to show on the screen.
    static let wait: Duration = .seconds(2)
    static let pollInterval: Duration = .milliseconds(80)

    enum Stage: String {
        /// The item's own button.
        case opening
        /// The one choice in the menu or in the dialog it opened.
        case choosing
        case writing
        case publishing
    }

    enum Move: Hashable {
        case wait
        case run(Action)
        case done
        /// Going on would be a guess, or would take what somebody wrote.
        case stop

        var name: String {
            switch self {
            case .wait: "wait"
            case .run: "run"
            case .done: "done"
            case .stop: "stop"
            }
        }
    }

    let request: ItemRequest
    let item: ItemButtonFinder.Item
    private let app: AppRef
    private let hadDialog: Bool
    /// The menu of another item was open when this one was asked for: its choice is not this one's.
    private var isOldMenuOpen = false
    /// The step being run, or last run.
    private(set) var stage: Stage = .opening
    private var isFieldTaken = false

    init?(_ request: ItemRequest, button: ElementID, on screen: AccessibilitySnapshot) {
        guard let item = ItemButtonFinder(screen).item(of: button, for: request.action) else { return nil }
        self.request = request
        self.item = item
        app = screen.app
        hadDialog = screen.elements.contains(where: ItemButtonFinder.isDialog)
        isOldMenuOpen = screen.elements.contains { $0.role == .menuItem && ItemButtonWords.reading(of: $0)?.action == request.action }
    }

    static func press(_ element: ScreenElement) -> Action { .performElementAction(element.id, name: "AXPress") }

    /// What the screen asks for now.
    mutating func read(_ screen: AccessibilitySnapshot) -> Move {
        // Another application came in front: whatever it shows is not of this item.
        guard screen.app.pid == app.pid else { return .wait }
        let tree = ItemButtonFinder(screen)
        switch (request.action, stage) {
        case (.comment, .opening):
            guard let field = field(on: screen, tree) else { return .wait }
            guard Self.isEmpty(field), let text = request.text else {
                isFieldTaken = true
                return .stop
            }
            stage = .writing
            return .run(.typeText(text: text, into: .element(field.id)))
        case (.comment, .writing):
            guard let field = field(on: screen, tree) else { return .wait }
            // What is sent is what was dictated and nothing else.
            guard let written = field.value, Self.folded(written) == Self.folded(request.text ?? "") else { return .wait }
            guard let button = publishButton(beside: field, on: screen, tree) else { return .wait }
            stage = .publishing
            return .run(Self.press(button))
        case (.comment, _):
            // A field that only lost the focus still has the words: they were not sent. Neither a page read halfway nor one without
            // the item says that they were.
            let written = Self.folded(request.text ?? "")
            let isStillThere = screen.elements.contains { Self.isWritten(in: $0) && Self.folded($0.value ?? "") == written }
            return isStillThere || screen.truncated || tree.again(item, for: .comment) == nil ? .wait : .done
        case (_, .opening):
            if tree.again(item, for: request.action)?.isDone == !request.undoes { return .done }
            if isOldMenuOpen {
                isOldMenuOpen = screen.elements.contains { $0.role == .menuItem && ItemButtonWords.reading(of: $0)?.action == request.action }
                return .wait
            }
            guard request.action == .repost || request.undoes, let choice = choice(on: screen, tree) else { return .wait }
            stage = .choosing
            return .run(Self.press(choice))
        default:
            return tree.again(item, for: request.action)?.isDone == !request.undoes ? .done : .wait
        }
    }

    // MARK: - After the answer

    enum Asked {
        case press(ScreenElement)
        case alreadyDone
        case gone
    }

    /// The button the question was about, on a `screen` read after the yes: a question may wait for half a minute, and by then the list has
    /// moved and somebody else's post may be where this one was.
    mutating func buttonAskedAbout(on screen: AccessibilitySnapshot) -> Asked {
        guard screen.app.pid == app.pid else { return .gone }
        let tree = ItemButtonFinder(screen)
        switch stage {
        case .opening:
            guard let same = tree.still(item, for: request.action), let flow = ItemFlow(request, button: same.button.id, on: screen) else { return .gone }
            // What the button charges is part of what the yes was for.
            guard Self.price(on: same.button) == Self.price(on: item.button) else { return .gone }
            // Done by hand meanwhile, pressing it would take it back.
            guard same.isDone == item.isDone else { return same.isDone == !request.undoes ? .alreadyDone : .gone }
            self = flow
            return .press(same.button)
        case .choosing:
            return choice(on: screen, tree).map(Asked.press) ?? .gone
        case .writing, .publishing:
            // The answer may have taken the focus: the field is the one with the words.
            let written = Self.folded(request.text ?? ""), holder = tree.again(item, for: .comment)?.holder
            let fields = screen.elements.filter { field in
                guard Self.isWritten(in: field), field.isEnabled, Self.folded(field.value ?? "") == written else { return false }
                return tree.isInDialog(field.id) ? !hadDialog : holder.map { tree.holds($0, field.id) } == true
            }
            guard fields.count == 1 else { return .gone }
            return publishButton(beside: fields[0], on: screen, tree).map(Asked.press) ?? .gone
        }
    }

    /// All that is on a button with a price. Without one, its numbers are only counts, which change by themselves.
    private static func price(on button: ScreenElement) -> String? {
        // "Inscrever-se · 9,90" names no currency.
        [button.label, button.title, button.value].compactMap { $0 }.first { $0.unicodeScalars.contains { $0.properties.generalCategory == .currencySymbol } }
            ?? PaidFollow.price(on: button)
    }

    // MARK: - What it opened

    /// "Repostar" in the menu, "Deixar de seguir" in the dialog: the only one there. "Comentário", which quotes, is no repost.
    private func choice(on screen: AccessibilitySnapshot, _ tree: ItemButtonFinder) -> ScreenElement? {
        let choices = screen.elements.filter { element in
            guard element.isEnabled, ItemButtonWords.does(request.action, undoing: request.undoes, element) else { return false }
            return element.role == .menuItem || element.role == .button && !hadDialog && tree.isInDialog(element.id)
        }
        return choices.count == 1 ? choices[0] : nil
    }

    /// The field that has the focus, when it is in the dialog the button opened or in the item itself.
    private func field(on screen: AccessibilitySnapshot, _ tree: ItemButtonFinder) -> ScreenElement? {
        guard let field = screen.elements.first(where: { ($0.isFocused || $0.id == screen.focusedElement) && Self.isWritten(in: $0) && $0.isEnabled })
        else { return nil }
        if tree.isInDialog(field.id) { return hadDialog ? nil : field }
        guard let holder = tree.again(item, for: .comment)?.holder, tree.holds(holder, field.id) else { return nil }
        return field
    }

    private func publishButton(beside field: ScreenElement, on screen: AccessibilitySnapshot, _ tree: ItemButtonFinder) -> ScreenElement? {
        let own = tree.again(item, for: .comment)
        for around in tree.groups(around: field.id, upTo: own?.holder) {
            // With another text written in there, the button may be the one that sends it.
            let isAlone = !around.contains { $0.id != field.id && Self.isWritten(in: $0) && !Self.isEmpty($0) && $0.value != field.value }
            guard isAlone else { return nil }
            let buttons = around.filter { $0.role == .button && $0.id != own?.button.id && ItemButtonWords.publishes($0) }
            guard !buttons.isEmpty else { continue }
            // Two that would send, or one not ready: not this one.
            return buttons.count == 1 && buttons[0].isEnabled ? buttons[0] : nil
        }
        return nil
    }

    /// A field for a text of one's own: never a search, a password or a number.
    static func isWritten(in element: ScreenElement) -> Bool {
        [.textField, .textArea].contains(element.role) && !["AXSecureTextField", "AXSearchField"].contains(element.subrole ?? "")
    }

    /// Some editors tell their placeholder, or a line break, as what is written.
    static func isEmpty(_ field: ScreenElement) -> Bool {
        let written = folded(field.value ?? "")
        return written.isEmpty || [field.placeholder, field.label, field.title].contains { $0.map(folded) == written }
    }

    private static func folded(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    // MARK: - What is said

    private func shown(_ portuguese: Bool) -> String { request.item(named: item.name, isPerson: item.isPerson, portuguese: portuguese) }

    /// The question of the step about to run, when the gate asks one. Writing asks as any writing does. `ofAll`: about all that was
    /// asked, with the text, and not only about the press that opens where to write it.
    func question(ofAll: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages) -> String? {
        guard stage != .writing else { return nil }
        return ConfirmationQuestion.text(
            for: request, named: item.name, isPerson: item.isPerson, opens: stage == .opening && request.action == .comment && !ofAll,
            preferredLanguages: preferredLanguages)
    }

    /// What `question` asks to do, to know it said back.
    func act(askedAs question: String) -> ItemAct {
        ItemAct(request: request, item: item, isAsked: [self.question(), self.question(ofAll: true)].contains(question))
    }

    func doneMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemDone(request, shown(SpokenMessages.isPortuguese(preferredLanguages)), preferredLanguages: preferredLanguages)
    }

    /// What became of the one that a correction said no to.
    enum TakenBack {
        case undone
        /// Somebody had already undone it: there is nothing to tell.
        case unneeded
        /// It is not on this reading, or the press did not show: it may still be there, and nobody else would say so.
        case failed
    }

    /// The same, after it was taken from `wrong`.
    func movedMessage(from wrong: ItemButtonFinder.Item, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemMoved(request, shown(SpokenMessages.isPortuguese(preferredLanguages)), from: wrong.isPerson ? wrong.name : "", preferredLanguages: preferredLanguages)
    }

    func alreadyDoneMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        SpokenMessages.itemAlreadySo(request, shown(SpokenMessages.isPortuguese(preferredLanguages)), preferredLanguages: preferredLanguages)
    }

    /// The yes came, and what it was for is not there to press.
    func goneMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch (request.action, stage) {
        case (_, .opening): SpokenMessages.chosenItemGone(preferredLanguages: preferredLanguages)
        case (.comment, _): SpokenMessages.replyNotPublished(preferredLanguages: preferredLanguages)
        default: unfinishedMessage(preferredLanguages: preferredLanguages)
        }
    }

    /// How far it went, when what was waited for did not show.
    func unfinishedMessage(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        switch (request.action, stage) {
        case (.comment, .opening):
            isFieldTaken ? SpokenMessages.replyFieldTaken(preferredLanguages: preferredLanguages)
                : SpokenMessages.replyFieldMissing(preferredLanguages: preferredLanguages)
        case (.comment, .writing): SpokenMessages.replyNotPublished(preferredLanguages: preferredLanguages)
        case (.repost, .opening): SpokenMessages.repostChoiceMissing(preferredLanguages: preferredLanguages)
        default: SpokenMessages.itemNotConfirmed(preferredLanguages: preferredLanguages)
        }
    }
}

extension SpokenMessages {
    /// "O post de Caio Prado já estava curtido.": what a correction asked for was so before. `item` is `ItemRequest.item(named:…)`.
    static func itemWasAlreadySo(_ request: ItemRequest, _ item: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let named = item.prefix(1).uppercased() + item.dropFirst()
        guard isPortuguese(preferredLanguages) else {
            return "\(named) \(request.undoes ? "wasn't" : "was already") \(request.action == .save ? "saved" : "liked")."
        }
        return "\(named) \(request.undoes ? "não" : "já") estava \(request.action == .save ? "salv" : "curtid")\(item.hasPrefix("a ") ? "a" : "o")."
    }

    /// "Desfiz no de Davi Rocha.", or that it could not be done. `wrong` is empty when it has no name.
    static func itemTakenBack(from wrong: String, isUndone: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if isPortuguese(preferredLanguages) { return "\(isUndone ? "Desfiz" : "Não consegui desfazer") \(wrong.isEmpty ? "no outro" : "no de \(wrong)")." }
        return "\(isUndone ? "I undid" : "I couldn't undo") \(wrong.isEmpty ? "the other one" : "the one by \(wrong)")."
    }
}

extension TurnRouterEngine {
    /// Presses the button of the item asked about, tells that it is done already, or asks which. Nil when the screen does not
    /// settle it: the model reads it, and each line of its prompt says whose button it is.
    func itemDecision(
        _ request: ItemRequest, snapshot: AccessibilitySnapshot?, context: RouterSessionContext,
        metrics initial: RoutingMetrics, started: ContinuousClock.Instant
    ) -> RouteDecision? {
        if request.lacksText { return .unableToDecide(message: SpokenMessages.commentLacksText(), metrics: initial) }
        guard let snapshot else { return nil }
        let clock = ContinuousClock()
        func report(_ outcome: ScreenIntentReport.Outcome, candidates: Int = 0) {
            onScreenIntent?(ScreenIntentReport(kind: "item.\(request.action.rawValue)", outcome: outcome, candidates: candidates,
                                               duration: started.duration(to: clock.now)))
        }
        var metrics = initial
        let finder = ItemButtonFinder(snapshot)
        let found = context.chosenItem.map { finder.find(chosen: $0, for: request) } ?? finder.find(request, pointer: context.pointer)
        metrics.totalDuration = started.duration(to: clock.now)
        switch found {
        case let .press(item):
            report(.button)
            let action = ItemFlow.press(item.button)
            var step = ActionStep(
                id: UUID(), action: action, rationale: ItemFlow.rationale, origin: .fastPath,
                provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: context.snapshotGeneration))
            step.opensAReply = request.action == .comment
            step.mayBeAnotherItem = context.chosenItem == nil && finder.mayBeAnother(request, pointer: context.pointer)
            return .steps([step], metrics: metrics, route: .local)
        case let .alreadyDone(item):
            report(.alreadyDone)
            let name = request.item(named: item.name, isPerson: item.isPerson, portuguese: SpokenMessages.isPortuguese())
            // Of a page read halfway, the one meant may be another, by the same person: whose this one is tells.
            let isInDoubt = context.chosenItem == nil && finder.mayBeAnother(request, pointer: context.pointer)
            let said = PlannerAnswer(text: isInDoubt ? SpokenMessages.itemSeenAlreadySo(request, name) : SpokenMessages.itemAlreadySo(request, name), readsScreen: false)
            return .planned(Self.stream(of: [.control(.answer(said))]), metrics: metrics)
        case let .several(items):
            report(.which, candidates: items.count)
            return .unableToDecide(message: SpokenMessages.chooseItem(items.map { ($0.name, $0.isPerson) }), metrics: metrics)
        case .none:
            if context.chosenItem != nil {
                // No other one is chosen in its place, by this Mac or by a model.
                report(.alreadyDone)
                return .unableToDecide(message: SpokenMessages.chosenItemGone(), metrics: metrics)
            }
            if let button = finder.charging(request, pointer: context.pointer) {
                report(.charges)
                return .unableToDecide(message: SpokenMessages.itemCharges(button, isKnown: finder.isPaid(button)), metrics: metrics)
            }
            report(.planner)
            return nil
        }
    }
}
