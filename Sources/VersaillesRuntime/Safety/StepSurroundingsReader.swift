import Foundation
import VersaillesCore
import VersaillesPlatform

/// Finds on the screen in hand what a step is about to do (`StepSurroundings`): how many items a key deletes, what goes to
/// whom, what is typed over, and whether the press of "Responder" or of a volume slider does no more than open or move.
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
        case deletes, writes, presses, moves

        init?(_ action: Action, on target: ScreenElement?) {
            switch action {
            // The click that comes before a text, and a key on a button that only opens.
            case .typeText where KeyOnAButton.clickBeforeTyping(action, on: target) != nil: self = .presses
            case .press where target.map { OpeningButton.kind(of: $0) != nil && KeyOnAButton.presses(action, $0) } == true: self = .presses
            case let .press(combo) where StepSurroundingsReader.deletes(combo): self = .deletes
            case let .press(combo) where StepSurroundingsReader.isReturn(combo) || StepSurroundingsReader.isPaste(combo)
                || combo.key == "d" && combo.modifiers == [.command, .shift]: self = .writes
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
            around.selectedText = selectedText
            around.selectedItems = selectedItems
        case .writes:
            around.selectedText = selectedText
            around.outgoing = sentByAKey
            if let target, flows.isEmpty, mayBreakALine, !isSomethingSelected {
                around.isInADocument = DocumentPage.isADocument(target, in: snapshot, tree: tree)
            }
        case .presses:
            guard let target else { break }
            // The button of a dialog may take the key instead, and in a reading cut short nobody knows of one.
            if case .press = step.action, !isWhole || isADialogOpen { break }
            switch OpeningButton.kind(of: target) {
            case .writing: around.onlyOpens = opensWhereToWrite(target)
            case .sharing: around.onlyOpens = opensTheMenuThatShares(target)
            case nil: break
            }
            // The text goes to what the click opens, and a Return in it may send that.
            if case .typeText = step.action, KeyOnAButton.typesReturn(step.action) { around.onlyOpens = false }
            if !around.onlyOpens { around.outgoing = sent(by: target) }
        case .moves:
            around.movesAPlayer = target.map(movesAPlayer) ?? false
        }
        return around
    }

    // MARK: - What is selected

    /// In the text that takes the step, and only while it has the focus: another one loses what it had selected.
    private var selectedText: StepSurroundings.SelectedText {
        guard let target, Self.isTextInput(target), target.isFocused || target.id == focus?.id else { return .unknown }
        return again?.selectedText ?? .unknown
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
    private var selectedItems: StepSurroundings.SelectedItems? {
        guard let place = focus ?? target, case let lists = ([place] + tree.holders(of: place)).filter(Self.isAList),
              let list = lists.first, let outer = lists.last else { return nil }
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
            return .init(text: text, recipient: recipient(around: field))
        case .press(let combo) where combo.key == "d":
            guard isInMail, !snapshot.truncated, let text = theOnlyText(among: snapshot.elements) else { return nil }
            return .init(text: text, recipient: recipient(in: snapshot.elements))
        case let .typeText(text, _) where text.last?.isNewline == true:
            // With a line break before the end, more than one message goes. Where the cursor is in what the field has, nobody knows.
            guard let field = target, Self.isTextInput(field), !text.dropLast().contains(where: \.isNewline),
                  sends(field, withCommand: false), step.replacesFieldText || !mayHoldADraft(field) else { return nil }
            return .init(text: String(text.dropLast()), recipient: recipient(around: field), isTypedByTheStep: true)
        default:
            return nil
        }
    }

    /// Whether Return sends what is in `field`. In the body of an e-mail it only breaks the line, and there Return with ⌘ sends.
    private func sends(_ field: ScreenElement, withCommand: Bool) -> Bool {
        if withCommand { return !isInMail && (flows.contains(.messaging) || ComposerNeighborhood.hasSendButton(for: field, in: snapshot)) }
        guard flows.contains(.messaging), !isInMail, (field.frame?.size.height ?? 0) < Self.tallBox else { return false }
        let names = Set([field.title, field.label, field.placeholder].compactMap { $0 }.flatMap(ItemButtonWords.words))
        return names.isDisjoint(with: ["corpo", "body"]) && !place(of: field).contains { isNamed($0, Self.subjects) }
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
        guard let text = theOnlyText(among: around) else { return nil }
        return .init(text: text, recipient: recipient(in: around), publishes: Self.publishing.contains(verb))
    }

    /// The text of the one field among `elements` with something written in it, a big one before the ones of a line. Nil when there
    /// is none, more than one, or one that cannot be read.
    private func theOnlyText(among elements: [ScreenElement]) -> String? {
        let fields = elements.filter { field in
            Self.isTextInput(field) && !SurfaceClassifier.isSecureTextField(field) && !isNamed(field, Self.subjects.union(Self.receivers))
                && mayHoldADraft(field)
        }
        let big = fields.filter { $0.role == .textArea }, chosen = big.isEmpty ? fields : big
        guard chosen.isEmpty, isInMail else { return chosen.count == 1 ? written(in: chosen[0]) : nil }
        // Mail writes in a page of its own, whose texts are the lines of the message.
        let pages = elements.filter(ScreenTree.isPage)
        guard pages.count == 1, elements.contains(where: { isNamed($0, Self.subjects) }) else { return nil }
        let lines = tree.inside(pages[0]).filter { $0.role == .staticText }.compactMap { $0.value ?? $0.label ?? $0.title }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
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

    /// Who receives it: whom the field "Para" says or, in a conversation, the title of the window when it is the name of the
    /// conversation. Wrong is worse than none.
    private func recipient(around field: ScreenElement) -> String? { recipient(in: place(of: field)) }

    private func recipient(in place: [ScreenElement]) -> String? {
        let fields = place.filter { Self.isTextInput($0) && isNamed($0, Self.receivers) }
        guard fields.isEmpty else {
            guard fields.filter({ isNamed($0, Self.mainReceivers) }).count == 1 else { return nil }
            var names: [String] = []
            for field in fields {
                // The ones in copy receive it too: one that cannot be read, and nobody is named.
                guard let value = receivers(in: field) else { return nil }
                if !value.isEmpty { names.append(value) }
            }
            let said = names.joined(separator: ", ")
            return said.contains(where: \.isLetter) ? said : nil
        }
        guard isAConversation(place), !isInMail, !place.contains(where: { isNamed($0, Self.subjects) }),
              let title = snapshot.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), title.contains(where: \.isLetter),
              title.caseInsensitiveCompare(snapshot.app.name) != .orderedSame else { return nil }
        let names = ListRowName.names(in: snapshot.elements)
        let isOpen = snapshot.elements.contains { row in
            guard row.isSelected, [.row, .cell].contains(row.role), let name = ConfirmationQuestion.name(of: row) ?? names[row.id],
                  name.hasPrefix(title) else { return false }
            // "Ana, Vou sim, 10:32": the whole of a row in one name.
            return name.dropFirst(title.count).first.map { !$0.isLetter && !$0.isNumber && !$0.isWhitespace } ?? true
        }
        return isOpen ? title : nil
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

    // MARK: - What only opens

    /// Whether "Responder", "Comentar" or "Encaminhar" opens where to write: nothing is written in its item, its dialog or its
    /// window. With something there it may be the button that sends it.
    private func opensWhereToWrite(_ button: ScreenElement) -> Bool {
        let holders = tree.holders(of: button), dialog = holders.first(where: ScreenTree.isDialog)
        // The text may be in what the reading left out: the fields were asked for again, all of them. It may be in a dialog open
        // over the button too. And what a dialog forwards was chosen before, with nothing to write.
        guard isWhole || again?.isSomethingWritten == false, dialog != nil ? !Self.forwards(button) : !isADialogOpen else { return false }
        guard let page = holders.last(where: ScreenTree.isPage) else {
            let fields = snapshot.elements.filter(Self.isTextInput)
            // Somebody else's window may draw its text box and tell nobody. One that tells of a field, a search too, does tell.
            return (isFromApple || !fields.isEmpty) && !fields.contains(where: mayHoldADraft)
        }
        let own = (dialog ?? item(among: holders)).map { Set(tree.inside($0).map(\.id)) }
        return !tree.inside(page).contains { other in
            let isBeside = own?.contains(other.id) == true || isNear(other, button)
            // A page inside the page may be the text itself, and tells nothing of it.
            if ScreenTree.isPage(other) { return isBeside }
            // With no item to tell them apart, any text of the page may be the one.
            return (isBeside || own == nil || !isWhole) && Self.isTextInput(other) && mayHoldADraft(other)
        }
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
        let place = page.map(tree.inside) ?? snapshot.elements
        // The boxes that share a file are often a page of their own; and where only controls were read, no dialog is known.
        guard holders.filter(ScreenTree.isPage).count < 2, place.contains(where: { [.staticText, .group].contains($0.role) }) else { return false }
        let own = item(among: holders).map { Set(tree.inside($0).map(\.id)) }
        let area = page.map(tree.visibleArea) ?? snapshot.elements.first { $0.rawRole == "AXWindow" }?.frame
        return !place.contains { field in
            guard Self.isTextInput(field), !ComposerNeighborhood.isSearchField(field), !fills(field, area) else { return false }
            let names = Set([field.title, field.label, field.placeholder].compactMap { $0 }.flatMap(ItemButtonWords.words))
            guard names.isDisjoint(with: ["legenda", "caption"]) else { return true }
            // Beside the button, a box still empty may be the caption of what goes. One for comments is not.
            if own?.contains(field.id) == true || isNear(field, button) { return mayHoldADraft(field) || names.isDisjoint(with: Self.answers) }
            return own == nil && mayHoldADraft(field)
        }
    }
    private static let answers: Set<String> = [
        "comentario", "comentar", "comente", "resposta", "responder", "responda", "comment", "comments", "reply",
    ]

    /// The document itself, and not a box for a caption: a text that takes most of `area`.
    private func fills(_ field: ScreenElement, _ area: Rect?) -> Bool {
        guard field.role == .textArea, let area, let shown = field.frame?.intersection(area) else { return false }
        return shown.size.width * shown.size.height > area.size.width * area.size.height / 2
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

    private static func namesAPlayersSlider(_ name: String) -> Bool {
        let own = ScreenControlVocabulary.volumeWords + ScreenControlVocabulary.progressWords
        guard ScreenControlVocabulary.mentions(own, in: [name]) else { return false }
        let known = Set(own.flatMap { $0.split(separator: " ") }.map(String.init)).union(sliderWords)
        return name.split(separator: " ").allSatisfy { known.contains(String($0)) || $0.allSatisfy(\.isNumber) }
    }
    private static let playersOwnWords = ["seek", "playback", "scrubber", "timeline", "linha do tempo", "reproducao", "busca"]
    private static let sliderWords: Set<String> = [
        "controle", "deslizante", "barra", "nivel", "slider", "control", "bar", "level", "do", "da", "de", "o", "a", "the", "of",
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
    static func holderOfTheSelection(_ action: Action, in snapshot: AccessibilitySnapshot) -> ScreenElement? {
        guard let focus = snapshot.elements.first(where: { $0.id == snapshot.focusedElement }) ?? snapshot.elements.first(where: \.isFocused)
        else { return nil }
        var deletes = false
        switch action {
        case let .typeText(_, into): guard into == nil || into == .focused || into == .element(focus.id) else { return nil }
        case let .press(combo):
            deletes = Self.deletes(combo)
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
