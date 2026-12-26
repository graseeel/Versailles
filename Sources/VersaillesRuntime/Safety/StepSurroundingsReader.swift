import Foundation
import VersaillesCore
import VersaillesPlatform

/// Finds on the screen in hand what a step is about to do (`StepSurroundings`): how many items a key deletes, what goes to
/// whom, what a button deletes or accepts, what is typed over, and whether the press of "Responder" or of a volume slider does no more than
/// open or move.
///
/// What is not certain stays out. The question then keeps the key or the button for words, and the gate asks.
struct StepSurroundingsReader {
    private let step: ActionStep
    /// What the gate judges the step by.
    private let target: ScreenElement?
    private let focus: ScreenElement?
    private let flows: Set<SensitiveFlow>
    private let again: StepReread?
    private let snapshot: AccessibilitySnapshot
    private let tree: ScreenTree

    static func read(
        _ step: ActionStep, target: ScreenElement?, focus: ScreenElement?, flows: Set<SensitiveFlow>, again: StepReread?,
        in snapshot: AccessibilitySnapshot?
    ) -> StepSurroundings {
        guard let snapshot, let part = Part(step.action, on: target) else { return StepSurroundings() }
        return StepSurroundingsReader(
            step: step, target: target, focus: focus, flows: flows, again: again, snapshot: snapshot, tree: ScreenTree(snapshot)
        ).read(part)
    }

    /// What of a step the surroundings say something about. Most steps have none, and cost nothing here.
    private enum Part {
        case deletes, writes, presses, moves, styles

        init?(_ action: Action, on target: ScreenElement?) {
            switch action {
            // The click that comes before a text, and a key on a button that only opens.
            case .typeText where KeyOnAButton.clickBeforeTyping(action, on: target) != nil: self = .presses
            case .press where target.map { OpeningButton.kind(of: $0) != nil && KeyOnAButton.presses(action, $0) } == true: self = .presses
            case let .press(combo) where StepSurroundingsReader.deletes(combo): self = .deletes
            case let .performElementAction(_, name) where AskedDeletion.deletes(name): self = .deletes
            case let .press(combo) where StepSurroundingsReader.isReturn(combo) || StepSurroundingsReader.isPaste(combo)
                || combo.key == "d" && combo.modifiers == [.command, .shift]: self = .writes
            case let .press(combo) where combo.modifiers == [.command, .shift] && DocumentPage.stylingKeys.contains(combo.key): self = .styles
            case .typeText, .setValue: self = .writes
            case .click(_, .left, 1): self = .presses
            case .performElementAction(_, "AXPress"): self = .presses
            case .performElementAction(_, "AXIncrement"), .performElementAction(_, "AXDecrement"): self = .moves
            default: return nil
            }
        }
    }

    private func read(_ part: Part) -> StepSurroundings {
        var around = StepSurroundings()
        switch part {
        case .deletes:
            let lists = ItemLists(snapshot)
            around.isAmongDeletedItems = Self.isAmongDeletedItems(target, in: snapshot, tree: tree) || again?.hasNoBin == true
            around.showsWhereDeletedThingsStay = lists.whereDeletedThingsStay(besides: target ?? focus) != nil
            around.messages = target.flatMap { lists.line(for: $0) }.flatMap(lists.messages)
            // An action of its own is for that item alone, whatever is selected. How its list calls it, when the reading hides that, is for the question.
            guard case .press = step.action else {
                around.selectedItems = again?.selectedItems
                break
            }
            around.isACellOfATable = target.map(isACellOfATable) ?? false
            around.selectedText = selectedText
            around.selectedItems = selectedItems
        case .writes:
            around.selectedText = keepsTheSelection ? .unknown : selectedText
            around.outgoing = sentByAKey
            if let target, flows.isEmpty, mayBreakALine, !isSomethingSelected {
                around.isInADocument = DocumentPage.isADocument(target, in: snapshot, tree: tree)
            }
        case .presses:
            guard let target else { break }
            if OpeningButton.mayOpen(target) {
                around.hasSomethingToSend = isSomethingChosen(for: target) || written(around: target) == .something
            }
            // The button of a dialog may take the key instead, and in a reading cut short nobody knows of one.
            if case .press = step.action, !isWhole || isADialogOpen { break }
            switch OpeningButton.kind(of: target) {
            case .writing: around.onlyOpens = !around.hasSomethingToSend && opensWhereToWrite(target)
            case .sharing: around.onlyOpens = opensTheMenuThatShares(target)
            case nil: break
            }
            // The text goes to what the click opens, and a Return in it may send that.
            if case .typeText = step.action, KeyOnAButton.typesReturn(step.action) { around.onlyOpens = false }
            if !around.onlyOpens { around.outgoing = sent(by: target) }
            around.itemActedOn = itemActedOn(by: target)
        case .styles:
            // A style is for what is selected too, and takes nothing from it.
            around.isInADocument = target.map { flows.isEmpty && DocumentPage.isADocument($0, in: snapshot, tree: tree) } ?? false
        case .moves:
            around.movesAPlayer = target.map(movesAPlayer) ?? false
            around.isOrdinarySlider = target.map(isOrdinary) ?? false
        }
        if let target, let message = around.outgoing { around.outgoing = withTheRest(message, around: target) }
        return around
    }

    /// The window, a place chosen in the list beside this one, or what the line itself says of its place, is where deleted things stay.
    static func isAmongDeletedItems(_ target: ScreenElement?, in snapshot: AccessibilitySnapshot, tree: ScreenTree? = nil) -> Bool {
        if AskedDeletion.isWhereDeletedThingsStay(snapshot.windowTitle) { return true }
        guard let target, !Self.isTextInput(target) else { return false }
        let tree = tree ?? ScreenTree(snapshot), lists = ItemLists(snapshot, inPages: true)
        if lists.line(for: target).map(lists.saysItIsDeleted) == true { return true }
        let own = Set(([target] + tree.holders(of: target)).map(\.id)), names = ListRowName.names(in: snapshot.elements)
        return snapshot.elements.contains { other in
            other.isSelected && !own.contains(other.id) && AskedDeletion.isWhereDeletedThingsStay(names[other.id] ?? ConfirmationQuestion.name(of: other))
        }
    }

    /// One cell of a line that has others, and not all of them: what is written in it is all that a key would take. A list of sheets has one in each line.
    private func isACellOfATable(_ target: ScreenElement) -> Bool {
        guard target.role == .cell, let line = tree.holders(of: target).first, [.row, .list].contains(line.role) else { return false }
        let cells = tree.inside(line).filter { $0.role == .cell }
        guard cells.count > 1 else { return false }
        return line.role == .list || !cells.allSatisfy(\.isSelected) && (!line.isSelected || cells.contains(where: \.isSelected))
    }

    // MARK: - What is selected

    /// In the text that takes the step, and only while it has the focus: another one loses what it had selected.
    private var selectedText: StepSurroundings.SelectedText {
        guard let target, Self.isTextInput(target), target.isFocused || target.id == focus?.id else { return .unknown }
        return again?.selectedText ?? .unknown
    }

    /// The text has a place of its own (`TextPlacement`), and what is selected stays.
    private var keepsTheSelection: Bool {
        switch step.textPlacement {
        case .ownLine, .after, .unlessThere, .atTop, .atEnd, .afterSelected, .apart, .cursor: true
        case nil, .instead, .beside, .replacing: false
        }
    }

    private var isSomethingSelected: Bool { if case .something = selectedText { true } else { false } }

    /// Return, a text with one in it, or a paste that may have one.
    private var mayBreakALine: Bool {
        switch step.action {
        case .press: true
        case let .typeText(text, _), let .setValue(_, text): text.contains(where: \.isNewline)
        default: false
        }
    }

    /// The items selected in the list that takes the key; nil when nobody could count them.
    private var selectedItems: StepSurroundings.SelectedItems? { (focus ?? target).flatMap { selectedItems(around: $0) } }

    private func selectedItems(around place: ScreenElement) -> StepSurroundings.SelectedItems? {
        let lists = ([place] + tree.holders(of: place)).filter(Self.isAList)
        guard let list = lists.first, let outer = lists.last else { return nil }
        let inside = tree.inside(list), marked = Set(tree.inside(outer).filter(\.isSelected).map(\.id))
        // The cell of a selected row is part of it.
        var shown = inside.filter { item in marked.contains(item.id) && !tree.holders(of: item).contains { marked.contains($0.id) } }
        // The header of the column that sorts the rows may be marked too, and is no item.
        if shown.contains(where: { [.row, .cell].contains($0.role) }) { shown.removeAll { $0.role == .button } }
        // One group of a list in groups is not all of it, and the boxes ticked in a page's list are what it selects.
        let known = Set(inside.map(\.id)).union(tree.holders(of: list).map(\.id)).union([list.id])
        guard marked.isSubset(of: known), tree.page(of: list) == nil || !inside.contains(where: { $0.role == .checkbox }),
              let items = rows(of: shown) else { return nil }

        let name = (items.first { $0.id == target?.id } ?? items.first).flatMap(name(of:))
        guard var told = again?.selectedItems else { return isWhole && !items.isEmpty ? .init(count: items.count, firstName: name) : nil }
        // What the list itself says includes the ones out of sight. Fewer than the screen shows, it speaks of something else.
        guard told.count > 0, told.count >= items.count else { return nil }
        if let name { (told.firstName, told.isNameHidden) = (name, false) }
        return told
    }

    /// How the screen calls `item`; nil when the reading hides it. A file of the Finder has its name in a field, and the date
    /// beside it is no name.
    private func name(of item: ScreenElement) -> String? {
        let texts = tree.inside(item).filter { inner in
            Self.isTextInput(inner) || inner.role == .staticText && ConfirmationQuestion.name(of: inner)?.contains { !$0.isWhitespace } == true
        }
        let first = ListRowName.ordered(texts.map { .init(text: $0.id.rawValue, frame: $0.frame) }).first?.text
        if let field = texts.first(where: { $0.id.rawValue == first }), Self.isTextInput(field) {
            return Self.isReadable(field.value) ? field.value : nil
        }
        return ConfirmationQuestion.name(of: ListItemName.named(item, in: snapshot))
    }

    /// `selected` as items: two cells of a row are one. Nil when they are not alike, or when nobody knows where one ends.
    private func rows(of selected: [ScreenElement]) -> [ScreenElement]? {
        guard Set(selected.map(\.rawRole)).count <= 1 else { return nil }
        let owners = selected.compactMap { tree.holders(of: $0).first }
        if owners.allSatisfy(Self.isAList) { return selected }
        let apart = owners.reduce(into: [ScreenElement]()) { if $0.last?.id != $1.id { $0.append($1) } }
        if owners.allSatisfy({ $0.role == .row }) { return apart }
        return apart.count == selected.count ? selected : nil
    }

    // MARK: - What goes, and to whom

    /// What Return, or the key that sends in Mail, takes with it.
    private var sentByAKey: StepSurroundings.OutgoingMessage? {
        switch step.action {
        case let .press(combo) where Self.isReturn(combo):
            guard let field = target, Self.isTextInput(field), sends(field, withCommand: combo.modifiers.contains(.command)),
                  let text = written(in: field) else { return nil }
            return message(text, in: place(of: field), from: field)
        case .press(let combo) where combo.key == "d":
            guard isInMail, !snapshot.truncated else { return nil }
            return letter(in: snapshot.elements)
        case let .typeText(text, _) where text.last?.isNewline == true:
            // With a line break before the end, more than one message goes. Where the cursor is in what the field has, nobody knows.
            guard let field = target, Self.isTextInput(field), !text.dropLast().contains(where: \.isNewline),
                  sends(field, withCommand: false), step.replacesFieldText || !mayHoldADraft(field) else { return nil }
            var typed = message(String(text.dropLast()), in: place(of: field), from: field)
            typed.isTypedByTheStep = true
            return typed
        default:
            return nil
        }
    }

    /// `text`, written in `box`, with whom it goes to as far as `place` says.
    private func message(_ text: String, in place: [ScreenElement], from box: ScreenElement?) -> StepSurroundings.OutgoingMessage {
        var message = StepSurroundings.OutgoingMessage(text: text, recipient: recipient(in: place, from: box)?.name)
        let isALetter = isInMail || place.contains { isNamed($0, Self.mainReceivers) }
        message.subject = isALetter ? subject(in: place) : nil
        // What is written in a form goes to whoever has the page.
        message.isToSomebody = isALetter || message.recipient != nil || isAConversation(place) || (box ?? target).flatMap(tree.page) == nil
        return message
    }

    /// The subject written in `place`: empty when there is none, nil when nobody can tell.
    private func subject(in place: [ScreenElement]) -> String? {
        let fields = place.filter { isNamed($0, Self.subjects) }
        guard fields.count == 1, let value = fields[0].value, Self.isReadable(value) || Self.hiddenLength(value) == 0 else { return nil }
        return written(in: fields[0]) ?? ""
    }

    /// Whether Return sends what is in `field`. In the body of an e-mail it only breaks the line, and there Return with ⌘ sends.
    private func sends(_ field: ScreenElement, withCommand: Bool) -> Bool {
        if withCommand { return !isInMail && (flows.contains(.messaging) || ComposerNeighborhood.hasSendButton(for: field, in: snapshot)) }
        guard flows.contains(.messaging), !isInMail, (field.frame?.size.height ?? 0) < Self.tallBox else { return false }
        let names = Set([field.title, field.label, field.placeholder].compactMap { $0 }.flatMap(ItemButtonWords.words))
        return names.isDisjoint(with: ["corpo", "body"]) && !place(of: field).contains { isNamed($0, Self.subjects) }
    }

    /// `message` with what else goes with it: an attachment and other fields with something written. The subject of an e-mail and whom
    /// it is for are no news.
    private func withTheRest(_ message: StepSurroundings.OutgoingMessage, around element: ScreenElement) -> StepSurroundings.OutgoingMessage {
        var message = message
        let place = place(of: element)
        message.hasAttachment = place.contains(where: AttachmentButton.takesOut)
        message.hasMoreFields = place.contains { field in
            isATextBox(field) && !SurfaceClassifier.isSecureTextField(field) && !isNamed(field, Self.subjects.union(Self.receivers))
                && field.value != nil && mayHoldADraft(field) && field.id != element.id && field.value != message.text
        }
        return message
    }

    /// The text fields that say what `step` sends and to whom, its own first, and the header or the row with the name of the conversation: what a
    /// question shows, to be asked again after the yes.
    static func fieldsSent(by step: ActionStep, from target: ScreenElement, in snapshot: AccessibilitySnapshot) -> [ScreenElement] {
        let reader = StepSurroundingsReader(
            step: step, target: target, focus: nil, flows: [], again: nil, snapshot: snapshot, tree: ScreenTree(snapshot))
        let place = reader.place(of: target)
        let fields = ([target] + place.filter { $0.id != target.id }).filter(reader.isATextBox).filter { !SurfaceClassifier.isSecureTextField($0) }.prefix(4)
        let box = isTextInput(target) ? target : reader.theOnlyText(among: place)?.box
        // Another conversation may be open by then, with the same words in its box.
        guard !fields.isEmpty, let header = reader.recipient(in: place, from: box)?.source else { return Array(fields) }
        return fields + [header]
    }

    /// What the button named `Enviar`, `Publicar`, `Send`... sends: the one text written around it. Nil when it may be another.
    private func sent(by button: ScreenElement) -> StepSurroundings.OutgoingMessage? {
        guard !snapshot.truncated, let verb = Self.sendingVerb(of: button) else { return nil }
        let around = place(of: button)
        if Self.answering.contains(verb) {
            // "Responder" sends only beside what was written, on a page, and never when another button there does.
            guard tree.page(of: button) != nil, !around.contains(where: { other in
                other.id != button.id && Self.sendingVerb(of: other).map { !Self.answering.contains($0) } == true
            }) else { return nil }
        }
        var sent = letter(in: around)
        sent?.publishes = Self.publishing.contains(verb)
        return sent
    }

    /// The one text written among `elements`. A letter is known by its subject too, when the text itself cannot be read.
    private func letter(in elements: [ScreenElement]) -> StepSurroundings.OutgoingMessage? {
        if let (text, box) = theOnlyText(among: elements) { return message(text, in: elements, from: box) }
        let letter = message("", in: elements, from: nil)
        return letter.subject?.isEmpty == false ? letter : nil
    }

    /// The text of the one field among `elements` with something written in it, a big one before the ones of a line. Nil when there
    /// is none, more than one, or one that cannot be read.
    private func theOnlyText(among elements: [ScreenElement]) -> (text: String, box: ScreenElement?)? {
        let fields = elements.filter { field in
            Self.isTextInput(field) && !SurfaceClassifier.isSecureTextField(field) && !isNamed(field, Self.subjects.union(Self.receivers))
                && mayHoldADraft(field)
        }
        let big = fields.filter { $0.role == .textArea }, chosen = big.isEmpty ? fields : big
        guard chosen.isEmpty, isInMail else { return chosen.count == 1 ? written(in: chosen[0]).map { ($0, chosen[0]) } : nil }
        // Mail writes in a page of its own, whose texts are the lines of the message.
        let pages = elements.filter(ScreenTree.isPage)
        guard pages.count == 1, elements.contains(where: { isNamed($0, Self.subjects) }) else { return nil }
        let lines = tree.inside(pages[0]).filter { $0.role == .staticText }.compactMap { $0.value ?? $0.label ?? $0.title }
        return lines.isEmpty ? nil : (lines.joined(separator: " "), nil)
    }

    /// Everything in the dialog, the item or the window `element` belongs to; on a page with none of them, what is near it.
    private func place(of element: ScreenElement) -> [ScreenElement] {
        let holders = tree.holders(of: element)
        if let dialog = holders.first(where: ScreenTree.isDialog) { return tree.inside(dialog) }
        guard let page = holders.last(where: ScreenTree.isPage) else { return snapshot.elements }
        if let item = item(among: holders), case let inside = tree.inside(item), inside.contains(where: { Self.isTextInput($0) && $0.id != element.id }) {
            return inside
        }
        return tree.inside(page).filter { isNear($0, element) }
    }

    /// Who receives it: whom the field "Para" says or, in a conversation, the name it has (`ConversationName`). Wrong is worse than none.
    /// The header, or one more field, may be in what was not read: there nobody is named, by the key as by the button.
    private func recipient(in place: [ScreenElement], from box: ScreenElement?) -> ConversationName.Reading? {
        guard !snapshot.truncated else { return nil }
        let fields = place.filter { Self.isTextInput($0) && isNamed($0, Self.receivers) }
        guard fields.isEmpty else {
            guard fields.filter({ isNamed($0, Self.mainReceivers) }).count == 1 else { return nil }
            var names: [String] = []
            for field in fields {
                // The ones in copy receive it too: one that cannot be read, and nobody is named.
                guard let value = receivers(in: field) else { return nil }
                // Some pages draw the names beside the field, and then the ones in copy are not all.
                if value.isEmpty, isNamed(field, Self.mainReceivers) { return nil }
                if !value.isEmpty { names.append(value) }
            }
            let said = names.joined(separator: ", ")
            return said.contains(where: \.isLetter) ? .init(name: said) : nil
        }
        guard !isInMail, !place.contains(where: { isNamed($0, Self.subjects) }) else { return nil }
        return ConversationName(of: box, in: snapshot, tree: tree).read(isAConversation: isAConversation(place))
    }

    /// Whether what is written in `place` goes to somebody: the step says so, or the box does ("Digite uma mensagem"). The press
    /// of "Enviar" does not say it: its name is enough for the gate.
    private func isAConversation(_ place: [ScreenElement]) -> Bool {
        flows.contains(.messaging) || place.contains { box in
            Self.isTextInput(box) && !ComposerNeighborhood.isSearchField(box) && [box.title, box.label, box.placeholder].compactMap { $0 }
                .flatMap(ItemButtonWords.words).contains { ["mensagem", "message", "imessage"].contains($0) }
        }
    }

    /// What a field of receivers holds: its text or, where each one is drawn apart, the texts inside it. Nil when it is not known.
    private func receivers(in field: ScreenElement) -> String? {
        let own = field.value.map { $0.replacingOccurrences(of: "\u{FFFC}", with: "") }
        if let own, Self.hiddenLength(own) != nil { return own == ObservationValuePolicy.hiddenValueMarker(for: "") ? "" : nil }
        if let own, own.contains(where: \.isLetter) { return ItemFlow.isEmpty(field) ? "" : own.trimmingCharacters(in: .whitespacesAndNewlines) }
        let inner = tree.inside(field).filter { [.staticText, .button, .popUpButton].contains($0.role) }
            .compactMap { ConfirmationQuestion.name(of: $0) ?? $0.value }.filter { $0.contains(where: \.isLetter) }
        if !inner.isEmpty { return inner.joined(separator: ", ") }
        // A picture of somebody with no name says that there is somebody.
        return field.value == nil || field.value?.contains("\u{FFFC}") == true ? nil : own
    }

    // MARK: - What a button does it to

    /// The one thing "Apagar Evento", "Aceitar" or "Cancelar reserva" can be about: the title of the popover or of the dialog, of the row or the
    /// card around the button or, for a button with nothing but the verb, what is selected in the list with the focus.
    private func itemActedOn(by button: ScreenElement) -> StepSurroundings.SelectedItems? {
        guard ConfirmationQuestion.actsOnAnItem(button), !snapshot.truncated else { return nil }
        let holders = tree.holders(of: button), page = tree.page(of: button)
        let around = holders.first(where: ScreenTree.isDialog) ?? item(among: holders)
            ?? holders.prefix { $0.role != .window && !ScreenTree.isPage($0) }.first { tree.inside($0).contains(where: Self.isAHeading) }
                .flatMap { fills($0, area(of: page)) ? nil : $0 }
        if let around {
            // "Excluir evento", over a button "Excluir", is what the dialog does.
            let verb = ItemButtonWords.words(button.title ?? button.label ?? "").first
            return title(of: around, for: button).flatMap { ItemButtonWords.words($0).first == verb ? nil : .init(count: 1, firstName: $0) }
        }
        // "Excluir conta" says of what, and "Sair" is of the application.
        guard page == nil, ConfirmationQuestion.actsOnAnItem(button, thatIsSelected: true),
              [button.title, button.label].compactMap({ $0 }).allSatisfy({ ItemButtonWords.words($0).count == 1 }) else { return nil }
        return selectedWithTheFocus
    }

    /// How `place` is called. Nil when there are more names than one, or more buttons like `button`: then it is a list of them.
    private func title(of place: ScreenElement, for button: ScreenElement) -> String? {
        let inside = tree.inside(place)
        guard !inside.contains(where: { $0.id != button.id && $0.role == button.role && ($0.title ?? $0.label) == (button.title ?? button.label) }) else { return nil }
        for names in [Self.titles, ["nome", "name"]] {
            let fields = inside.filter { field in
                Self.isTextInput(field) && [field.title, field.label, field.placeholder].contains { $0.map { !names.isDisjoint(with: ItemButtonWords.words($0)) } == true }
            }
            if !fields.isEmpty { return fields.count == 1 ? written(in: fields[0]) : nil }
        }
        // One under the button is of what comes next.
        let headings = inside.filter { Self.isAHeading($0) && ($0.frame?.minY ?? 0) <= (button.frame?.maxY ?? .infinity) }.map { heading in
            ConfirmationQuestion.name(of: heading) ?? tree.inside(heading).compactMap(ConfirmationQuestion.name).joined(separator: " ")
        }.filter { $0.contains(where: \.isLetter) }
        // A dialog that asks is called by its question.
        if !headings.isEmpty { return headings.count == 1 && !headings[0].contains("?") ? headings[0] : nil }
        let texts = inside.filter { $0.role == .staticText || Self.isTextInput($0) }
        let order = ListRowName.ordered(texts.map { .init(text: $0.id.rawValue, frame: $0.frame) }).map(\.text)
        let read = order.lazy.compactMap { id in texts.first { $0.id.rawValue == id } }
            .compactMap { text in Self.isTextInput(text) ? written(in: text) : ConfirmationQuestion.name(of: text) }
        guard ScreenTree.isDialog(place) else {
            return ConfirmationQuestion.name(of: place) ?? read.first { $0.filter(\.isLetter).count > 1 }
        }
        // What opens over an item starts with its name, and the item is still there, under it.
        let own = Set(inside.map(\.id)).union([place.id])
        return read.first.flatMap { first in
            first.contains(where: \.isLetter) && snapshot.elements.contains { other in
                !own.contains(other.id) && ConfirmationQuestion.name(of: other).map { name in
                    name.hasPrefix(first) && name.dropFirst(first.count).first.map { !$0.isLetter && !$0.isNumber } ?? true
                } == true
            } ? first : nil
        }
    }

    /// What is selected in the list with the focus. With another list at its right, what it has selected is only where the items are: a folder,
    /// "Todos os contatos".
    private var selectedWithTheFocus: StepSurroundings.SelectedItems? {
        guard isWhole, let focus = focus ?? snapshot.elements.first(where: { $0.id == snapshot.focusedElement }),
              let list = ([focus] + tree.holders(of: focus)).last(where: Self.isAList), let place = list.frame else { return nil }
        let own = Set(tree.inside(list).map(\.id))
        let isWhereTheyAre = snapshot.elements.contains { other in
            Self.isAList(other) && other.id != list.id && !own.contains(other.id) && (other.frame.map { $0.minX >= place.maxX - 1 } ?? true)
        }
        return isWhereTheyAre ? nil : selectedItems(around: focus)
    }

    private static func isAHeading(_ element: ScreenElement) -> Bool { element.rawRole == "AXHeading" }
    private static let titles: Set<String> = ["titulo", "title", "assunto", "subject"]

    // MARK: - What only opens

    /// Whether "Responder", "Comentar" or "Encaminhar" opens where to write: nothing is written in its item, its dialog or its
    /// window. With something there it may be the button that sends it.
    private func opensWhereToWrite(_ button: ScreenElement) -> Bool {
        let holders = tree.holders(of: button), isInADialog = holders.contains(where: ScreenTree.isDialog)
        // The text may be in what the reading left out: the fields were asked for again, all of them. It may be in a dialog open
        // over the button too. And what a dialog forwards was chosen before, with nothing to write.
        guard isWhole || again?.isSomethingWritten == false, isInADialog ? !Self.forwards(button) : !isADialogOpen else { return false }
        // Somebody else's window may draw its text box and tell nobody. One that tells of a field, a search too, does tell.
        guard holders.contains(where: ScreenTree.isPage) || isFromApple || snapshot.elements.contains(where: Self.isTextInput) else { return false }
        return written(around: button) == .nothing
    }

    private enum Written { case nothing, perhaps, something }

    /// Whether a text is written around `button`: in its item, in its dialog or near it. In another place of a page or of a window with
    /// no items, and in what does not tell, there is perhaps one.
    private func written(around button: ScreenElement) -> Written {
        let holders = tree.holders(of: button), page = holders.last(where: ScreenTree.isPage)
        let own = (holders.first(where: ScreenTree.isDialog) ?? item(among: holders)).map { Set(tree.inside($0).map(\.id)) }
        var found = Written.nothing
        for other in page.map(tree.inside) ?? snapshot.elements {
            let isBeside = own?.contains(other.id) == true || isNear(other, button)
            // A page inside the page may be the text itself, and tells nothing of it.
            if ScreenTree.isPage(other), page != nil, isBeside { found = .perhaps }
            guard Self.isTextInput(other), mayHoldADraft(other) else { continue }
            if isBeside, other.value != nil { return .something }
            // With no item to tell them apart, any text of the page may be the one.
            if isBeside || page == nil || own == nil || !isWhole { found = .perhaps }
        }
        return found
    }

    /// Whether "Compartilhar" opens the menu that asks with whom. In a dialog it is what was chosen there that it shares, in a call
    /// it shows the screen, and beside a caption it publishes.
    private func opensTheMenuThatShares(_ button: ScreenElement) -> Bool {
        let holders = tree.holders(of: button), page = holders.last(where: ScreenTree.isPage)
        guard !snapshot.truncated, !isADialogOpen, !isInACall else { return false }
        if page == nil {
            // The button of a browser's own bar, when the page is there to tell them apart, or of the system's own application.
            if KnownApplications.isBrowser(snapshot.app.bundleID) { return snapshot.elements.contains(where: ScreenTree.isPage) }
            if isFromApple { return true }
        }
        guard !isSomethingChosen(for: button) else { return false }
        let place = page.map(tree.inside) ?? snapshot.elements
        // The boxes that share a file are often a page of their own; and where only controls were read, no dialog is known.
        guard holders.filter(ScreenTree.isPage).count < 2, place.contains(where: { [.staticText, .group].contains($0.role) }) else { return false }
        let own = item(among: holders).map { Set(tree.inside($0).map(\.id)) }
        let area = area(of: page)
        return !place.contains { field in
            guard Self.isTextInput(field), !ComposerNeighborhood.isSearchField(field), field.role != .textArea || !fills(field, area) else { return false }
            let names = Set([field.title, field.label, field.placeholder].compactMap { $0 }.flatMap(ItemButtonWords.words))
            guard names.isDisjoint(with: ["legenda", "caption"]) else { return true }
            // Beside the button, a box still empty may be the caption of what goes. One for comments is not.
            if own?.contains(field.id) == true || isNear(field, button) { return mayHoldADraft(field) || names.isDisjoint(with: Self.answers) }
            return own == nil && mayHoldADraft(field)
        }
    }
    static let answers: Set<String> = [
        "comentario", "comentar", "comente", "resposta", "responder", "responda", "comment", "comments", "reply",
    ]

    /// Whether `element` takes most of `area`: the document itself, and not a box for a caption.
    private func fills(_ element: ScreenElement, _ area: Rect?) -> Bool {
        guard let area, let shown = element.frame?.intersection(area) else { return false }
        return shown.size.width * shown.size.height > area.size.width * area.size.height / 2
    }

    /// What is in sight of `page` or, with none, of the window.
    private func area(of page: ScreenElement?) -> Rect? {
        page.map(tree.visibleArea) ?? snapshot.elements.first { $0.rawRole == "AXWindow" }?.frame
    }

    // MARK: - What goes besides a text

    static func isSomethingChosen(for button: ScreenElement, by step: ActionStep, in snapshot: AccessibilitySnapshot) -> Bool {
        StepSurroundingsReader(step: step, target: button, focus: nil, flows: [], again: nil, snapshot: snapshot, tree: ScreenTree(snapshot))
            .isSomethingChosen(for: button)
    }

    /// Whether the press of `button` would take with it something that is in no text box: what was attached, the answer picked in a
    /// question and, to forward or to share, whoever was chosen. A picture alone is no sign, since it may be the one of the post.
    private func isSomethingChosen(for button: ScreenElement) -> Bool {
        let holders = tree.holders(of: button), page = holders.last(where: ScreenTree.isPage)
        let passesOn = Self.forwards(button) || OpeningButton.kind(of: button) == .sharing
        let own = holders.first(where: ScreenTree.isDialog) ?? item(among: holders)
        let above = holders.prefix { $0.id != own?.id && !ScreenTree.isPage($0) && $0.role != .window } + [own].compactMap { $0 }
        // What is filled in and the one button that sends it. With more buttons like it, it is a list of comments.
        let form = above.first { holder in
            let inside = tree.inside(holder)
            guard !inside.contains(where: { $0.id != button.id && OpeningButton.kind(of: $0) != nil }) else { return false }
            // Boxes to tick over most of the page are its own, and what is ticked in them may be far from an answer.
            return inside.contains(where: isATextBox) || inside.contains { Self.isTextInput($0) && passesOn || isAnOption($0) } && !fills(holder, area(of: page))
        }.map { Set(tree.inside($0).map(\.id)) } ?? []
        let beside = form.union(own.map { tree.inside($0).map(\.id) } ?? [])

        return (page.map(tree.inside) ?? snapshot.elements).contains { other in
            guard other.id != button.id else { return false }
            let isBeside = beside.contains(other.id) || isNear(other, button)
            if AttachmentButton.takesOut(other) { return isBeside }
            if AttachmentButton.takesOutWithoutSayingWhat(other) { return form.contains(other.id) }
            // A picture in the text box is written there.
            if Self.isTextInput(other) { return isBeside && isATextBox(other) && tree.inside(other).contains { $0.role == .image } }
            if isPicked(other) { return passesOn ? beside.contains(other.id) || isInOnePanel(other, button, page) : isBeside }
            guard isSelectedInAList(other), !tree.inside(other).contains(where: { $0.id == button.id }) else { return false }
            if beside.contains(other.id) { return true }
            // In the system's own applications the row selected is what is open. In a page, a list of messages is beside the message.
            return passesOn ? (page != nil || !isFromApple) && isInOnePanel(other, button, page)
                : ![.row, .cell].contains(other.role) && isRightUnder(button, other)
        }
    }

    /// A box for a text of one's own.
    private func isATextBox(_ element: ScreenElement) -> Bool { Self.isTextInput(element) && !ComposerNeighborhood.isSearchField(element) }

    /// An option, a box to tick or a list to choose from. Not a button that stays down ("Curtir", "Negrito"), nor the tab in front, nor the
    /// star of a message.
    private func isAnOption(_ element: ScreenElement) -> Bool {
        guard [.radio, .checkbox, .popUpButton].contains(element.role), case let holders = tree.holders(of: element),
              !holders.contains(where: { $0.role == .toolbar }) else { return false }
        return element.role == .checkbox ? !["AXToggle", "AXSwitch"].contains(element.subrole ?? "") && ItemButtonWords.reading(of: element) == nil
            : holders.first?.rawRole != "AXTabGroup"
    }

    /// An option or a box that is ticked, or a list that shows what was chosen in it.
    private func isPicked(_ element: ScreenElement) -> Bool {
        guard isAnOption(element) else { return false }
        guard element.role == .popUpButton else { return element.isSelected || ["1", "2", "true"].contains(element.value?.lowercased() ?? "") }
        guard let first = element.value.map(ItemButtonWords.words)?.first, !Self.prompts.contains(first) else { return false }
        return Self.arranging.isDisjoint(with: [element.title, element.label, element.help].compactMap { $0 }.flatMap(ItemButtonWords.words))
    }
    private static let prompts: Set<String> = [
        "selecione", "selecionar", "escolha", "escolher", "nenhum", "nenhuma", "select", "choose", "pick", "none",
    ]
    /// Of a list that only says how the page is shown.
    private static let arranging: Set<String> = [
        "ordenar", "ordem", "ordenacao", "classificar", "filtrar", "filtro", "exibir", "mostrar", "idioma", "sort", "order", "filter", "show", "view", "language",
    ]

    private func isSelectedInAList(_ element: ScreenElement) -> Bool {
        element.isSelected && element.role != .tab && ([.row, .cell].contains(element.role) || tree.holders(of: element).first.map(Self.isAList) == true)
    }

    /// Whether `chosen` and `button` are in one box drawn over the rest: what holds them both is not most of the page or of the window.
    /// With no box around them, the button is right under the list.
    private func isInOnePanel(_ chosen: ScreenElement, _ button: ScreenElement, _ page: ScreenElement?) -> Bool {
        let its = Set(tree.holders(of: chosen).map(\.id))
        if let both = tree.holders(of: button).first(where: { its.contains($0.id) }), both.role != .window, !ScreenTree.isPage(both),
           !fills(both, area(of: page)) { return true }
        return isRightUnder(button, tree.holders(of: chosen).first(where: Self.isAList) ?? chosen)
    }

    private func isRightUnder(_ button: ScreenElement, _ list: ScreenElement) -> Bool {
        guard let own = button.frame, let above = list.frame else { return true }
        return isNear(button, list) && own.center.y > above.center.y && own.minX < above.maxX && above.minX < own.maxX
    }

    private var isADialogOpen: Bool { snapshot.elements.contains(where: ScreenTree.isDialog) }

    private static func forwards(_ button: ScreenElement) -> Bool {
        [button.title, button.label].compactMap { $0 }.contains { ItemButtonWords.words($0).contains { ["encaminhar", "forward"].contains($0) } }
    }

    /// Controls of a meeting in sight: there, sharing is showing the screen.
    private var isInACall: Bool {
        snapshot.elements.contains { element in
            guard [.button, .checkbox, .popUpButton].contains(element.role) else { return false }
            return [element.title, element.label, element.help].compactMap { $0 }.map(ItemButtonWords.words).contains { words in
                !Self.callWords.isDisjoint(with: words)
                    || words.first.map(["sair", "encerrar", "leave", "end"].contains) == true
                        && !Set(words).isDisjoint(with: ["chamada", "ligacao", "reuniao", "call", "meeting"])
            }
        }
    }
    private static let callWords: Set<String> = ["microfone", "microphone", "camera", "participantes", "participants"]

    // MARK: - The player

    /// Whether `slider` is the volume or the position of a player: its whole name says so, and there is a player to see.
    private func movesAPlayer(_ slider: ScreenElement) -> Bool {
        guard slider.rawRole == "AXSlider", slider.isEnabled, !SurfaceClassifier.isSystemSettingsSurface(app: slider.app ?? snapshot.app) else { return false }
        let names = ScreenIntentResolver.names(of: slider)
        guard !names.isEmpty, names.allSatisfy(Self.namesAPlayersSlider) else { return false }
        // "Tempo" and "volume" may be of anything; the name of a seek bar is a player's.
        return ScreenControlVocabulary.mentions(Self.playersOwnWords, in: names)
            || !ScreenIntentResolver.buttons(in: snapshot.elements, named: ScreenControlVocabulary.play.union(ScreenControlVocabulary.pause)).isEmpty
            || snapshot.elements.contains { $0.role == .slider && ScreenControlVocabulary.mentions(Self.playersOwnWords, in: ScreenIntentResolver.names(of: $0)) }
    }

    /// Whether `slider` only changes what is seen or heard, by its name and by what is written around it (`OrdinarySlider`). With a button that
    /// pays in sight, it may change what is paid.
    private func isOrdinary(_ slider: ScreenElement) -> Bool {
        guard slider.rawRole == "AXSlider", !ComposerNeighborhood.hasPayButton(in: snapshot) else { return false }
        let holders = tree.holders(of: slider).prefix { $0.role != .window && !ScreenTree.isPage($0) }
        let texts = snapshot.elements.filter { $0.role == .staticText && Self.isBeside($0, slider) }
        return OrdinarySlider.isOne(slider, beside: (holders + texts).flatMap { [$0.title, $0.label, $0.value] }.compactMap { $0 })
    }

    /// On its line, or right over or under it.
    private static func isBeside(_ text: ScreenElement, _ slider: ScreenElement) -> Bool {
        guard let one = text.frame, let other = slider.frame else { return true }
        let across = max(one.minX - other.maxX, other.minX - one.maxX), down = max(one.minY - other.maxY, other.minY - one.maxY)
        return across <= 0 && down <= 40 || down <= 0 && across <= 160
    }

    private static func namesAPlayersSlider(_ name: String) -> Bool {
        let own = ScreenControlVocabulary.volumeWords + ScreenControlVocabulary.progressWords
        guard ScreenControlVocabulary.mentions(own, in: [name]) else { return false }
        let known = Set(own.flatMap { $0.split(separator: " ") }.map(String.init)).union(sliderWords)
        return name.split(separator: " ").allSatisfy { known.contains(String($0)) || $0.allSatisfy(\.isNumber) }
    }
    private static let playersOwnWords = ["seek", "playback", "scrubber", "timeline", "linha do tempo", "reproducao", "busca"]
    private static let sliderWords: Set<String> = [
        "controle", "botao", "deslizante", "barra", "nivel", "slider", "control", "bar", "level", "do", "da", "de", "o", "a", "the", "of",
        "alterar", "ajustar", "mudar", "change", "adjust",
        "video", "audio", "musica", "faixa", "midia", "tocador", "atual", "music", "song", "track", "media", "player", "current",
    ]

    // MARK: - Fields

    /// Whether something may be written in `field`. What the application does not tell may be anything. The words of a search are
    /// no draft.
    static func mayHoldADraft(_ field: ScreenElement) -> Bool {
        guard !ComposerNeighborhood.isSearchField(field) else { return false }
        guard let value = field.value else { return true }
        return hiddenLength(value).map { $0 > 0 } ?? !ItemFlow.isEmpty(field)
    }

    /// The same with the texts it shows inside it: some editors tell nothing of them.
    private func mayHoldADraft(_ field: ScreenElement) -> Bool {
        Self.mayHoldADraft(field) || !ComposerNeighborhood.isSearchField(field) && tree.inside(field).contains { inner in
            guard inner.role == .staticText else { return false }
            var shown = field
            shown.value = inner.value ?? inner.label ?? inner.title
            return !ItemFlow.isEmpty(shown)
        }
    }

    /// The text of `field`, when there is one to read.
    private func written(in field: ScreenElement) -> String? {
        Self.isReadable(field.value) && !ItemFlow.isEmpty(field) ? field.value : nil
    }

    /// The reading has a value, and does not hide it.
    static func isReadable(_ value: String?) -> Bool { value.map { hiddenLength($0) == nil } ?? false }

    /// The length in the mark that takes the place of a value the reading hides; nil for any other text.
    private static func hiddenLength(_ value: String) -> Int? {
        guard value.hasPrefix("<hidden len="), let length = Int(value.filter(\.isNumber)) else { return nil }
        return length
    }

    private func isNamed(_ element: ScreenElement, _ names: Set<String>) -> Bool {
        guard Self.isTextInput(element) else { return false }
        return [element.title, element.label, element.placeholder].contains { $0.map { names.contains(ItemButtonWords.words($0).joined(separator: " ")) } == true }
    }

    private static func isTextInput(_ element: ScreenElement) -> Bool { [.textField, .textArea, .comboBox].contains(element.role) }

    /// The text fields of the page, or of the window, `element` is in.
    static func textFields(around element: ScreenElement, in snapshot: AccessibilitySnapshot) -> [ScreenElement] {
        let tree = ScreenTree(snapshot)
        return (tree.page(of: element).map(tree.inside) ?? snapshot.elements).filter(isTextInput)
    }

    /// What `action` may change where it is selected: the text or, for a key that deletes, the list with the focus. Nil for any
    /// other step, and in a page, whose lists tell in no common way what is selected.
    static func holderOfTheSelection(_ action: Action, in snapshot: AccessibilitySnapshot, of system: HostSystem) -> ScreenElement? {
        guard let focus = snapshot.elements.first(where: { $0.id == snapshot.focusedElement }) ?? snapshot.elements.first(where: \.isFocused)
        else { return nil }
        var deletes = false
        switch action {
        case let .typeText(_, into): guard into == nil || into == .focused || into == .element(focus.id) else { return nil }
        case let .press(combo):
            deletes = DeletingKeyGuard.deletes(combo, on: snapshot, of: system)
            guard deletes || isReturn(combo) || isPaste(combo) else { return nil }
        default: return nil
        }
        if isTextInput(focus) { return focus }
        guard deletes, case let tree = ScreenTree(snapshot), tree.page(of: focus) == nil else { return nil }
        return ([focus] + tree.holders(of: focus)).first(where: isAList)
    }

    private static func isAList(_ element: ScreenElement) -> Bool { element.role == .list }

    // MARK: - Places and words

    /// Everything the window or the page has is in the reading.
    private var isWhole: Bool { !snapshot.truncated && snapshot.offscreenLeftOut != true }
    private var isFromApple: Bool { snapshot.app.bundleID?.lowercased().hasPrefix("com.apple.") == true }
    private var isInMail: Bool { snapshot.app.bundleID?.lowercased() == "com.apple.mail" }

    /// The post, the message or the row around an element, the nearest first.
    private func item(among holders: [ScreenElement]) -> ScreenElement? {
        for (holder, above) in zip(holders, holders.dropFirst()) {
            if ScreenTree.isPage(holder) { return nil }
            if [.row, .cell].contains(holder.role) || holder.subrole == "AXDocumentArticle"
                || above.rawRole == "AXList" && [.group, .other].contains(holder.role) { return holder }
        }
        return nil
    }

    private func isNear(_ one: ScreenElement, _ other: ScreenElement) -> Bool {
        guard let one = one.frame, let other = other.frame else { return true }
        return max(one.minX - other.maxX, other.minX - one.maxX, one.minY - other.maxY, other.minY - one.maxY) <= Self.nearby
    }
    /// The most between a text and the button that sends it, in points, with nothing else to say that they go together.
    private static let nearby = 200.0
    /// From this height a text box is an editor, where Return breaks the line.
    private static let tallBox = 120.0

    private static func isReturn(_ combo: KeyCombo) -> Bool { ["return", "enter"].contains(combo.key) }
    private static func deletes(_ combo: KeyCombo) -> Bool { ["delete", "forward-delete"].contains(combo.key) }
    private static func isPaste(_ combo: KeyCombo) -> Bool { combo.key == "v" && combo.modifiers.contains(.command) }

    /// The verb of a button whose whole name says that it sends a text ("Enviar mensagem", "Post reply"); nil when it says more.
    private static func sendingVerb(of button: ScreenElement) -> String? {
        guard [.button, .link, .other, .image, .group].contains(button.role) else { return nil }
        let names = [button.title, button.label].compactMap { $0 }
            .map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0.properties.generalCategory != .format })) }
            .map { ItemButtonWords.words(ShortcutHint.removed(from: $0)) }.filter { !$0.isEmpty }
        guard let verb = names.first?.first, sending.union(publishing).union(answering).contains(verb),
              names.allSatisfy({ $0.first == verb && $0.dropFirst().allSatisfy(objects.contains) }) else { return nil }
        return verb
    }
    private static let sending: Set<String> = ["enviar", "mandar", "send"]
    private static let publishing: Set<String> = ["publicar", "postar", "tuitar", "tweetar", "comentar", "publish", "post", "tweet", "comment"]
    private static let answering: Set<String> = ["responder", "comentar", "reply", "comment"]
    private static let objects: Set<String> = [
        "a", "o", "e", "mail", "email", "mensagem", "resposta", "comentario", "agora", "texto", "post", "tweet", "publicacao",
        "the", "message", "reply", "comment", "now", "text",
    ]

    private static let subjects: Set<String> = ["assunto", "subject"]
    private static let mainReceivers: Set<String> = ["para", "to", "destinatario", "destinatarios", "recipient", "recipients"]
    private static let receivers = mainReceivers.union(["cc", "cco", "bcc", "co", "copia", "copia oculta"])
}
