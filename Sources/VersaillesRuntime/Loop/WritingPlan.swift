import Foundation
import VersaillesCore

/// How a request about a piece of text is done (`WritingRequest`), from the words, the last text the assistant left and the
/// screen in front. What is typed still goes through the usual typing action and the safety gate.
enum WritingPlan: Hashable {
    /// As any other request.
    case asUsual
    /// The model plans it, told of that text (`PlannerPromptBuilder.earlierBlock`) and of the field.
    case model(hint: String?)
    /// This text, as it is.
    case type(String, TextPlacement)
    /// New text, from the text model.
    case write(TextPlacement)
    /// `text` written again, or what comes after it.
    case rewrite(String, goingOn: Bool, TextPlacement)
    /// `text`, as they ask for it to be: only what they ask for changes, and it takes its place. All that the person wrote or dictated is
    /// changed so, and any text of which they name a part.
    case revise(String)
    /// More than is written again at once.
    case tooLong

    /// `there`: what the field holds, with that text in it just as it is given here. A list is then changed where it is, wherever the cursor is, and never
    /// written once more below; and so is a text that a cursor away from it would leave in doubt (`TextPlacement.replacing`).
    init(_ asked: WritingRequest, about text: RecentConversation.Text?, on observation: ObservationUpdate?, in there: FieldText? = nil) {
        let editor = Self.editor(on: observation, named: asked.place)
        if asked.kind == .compose {
            // The line of a chat is no place for it, unless a model that reads the screen says so.
            guard let editor, (editor.frame?.size.height ?? 0) >= RiskClassifier.tallBox else { self = .asUsual; return }
            self = asked.isWhole ? .write(.ownLine) : .model(hint: Self.hint)
            return
        }
        guard let text else { self = .asUsual; return }
        guard let editor, asked.isWhole else { self = .model(hint: nil); return }
        // The subject of an e-mail, the title of a post: a field of its own, and not the first line.
        if asked.isOfAPart, WritingRequest.isTitle(asked.noun), Self.hasATitle(observation?.snapshot, besides: editor) { self = .model(hint: nil); return }
        // Where it was typed: only that text gives way to the new one, and only while it is there as it was typed.
        let isThere = observation.map { SessionCoordinator.sameApplication(text.app, $0.snapshot.app) } == true
        // "Faz uma lista maior", with only a poem there: the poem stays.
        let isThatOne = WritingRequest.isSame(asked.noun, as: text.noun) ?? true
        let isTheirs = text.isOfThePerson || text.isDictated, laidOut = isThere ? asked.layout?.of(text.whole, isOwn: !isTheirs) : nil
        let whereItWas = TextPlacement.replacing(text.whole, from: text.start), isSeen = there.map { there in
            Self.place(of: text, in: there) != nil && (ListInText(text.whole) != nil || !whereItWas.selection(in: there.whole, selected: there.selected).foundText)
        } == true
        let inItsPlace = isTheirs || isSeen ? TextPlacement.instead(of: text.whole) : whereItWas
        switch asked.kind {
        // Of the list that is in the field (`overTheirs`).
        case .remake where asked.added != nil: self = .asUsual
        case .put: self = .type(text.whole, isThere ? .unlessThere(text.whole) : .ownLine)
        // The words that are there are enough: no model.
        case .remake where isThatOne && laidOut != nil:
            self = .type(laidOut ?? text.whole, inItsPlace)
        case .remake where isThere && isThatOne && (isTheirs || asked.isOfAPart):
            self = text.whole.utf16.count > Self.mostRevised ? .tooLong : .revise(text.whole)
        case .remake where isThere && isThatOne: self = .rewrite(text.whole, goingOn: false, inItsPlace)
        case .goOn where isThere: self = .rewrite(text.whole, goingOn: true, .after(text.whole))
        // "Faz um poema maior", with the one on the pill. "Mais curto" is of what the pill says, and stays there.
        case .remake where asked.namesText && !asked.isOfAPart: self = .rewrite(text.whole, goingOn: false, .ownLine)
        default: self = .model(hint: nil)
        }
    }

    // MARK: - Over the person's own text

    /// How much is written again at once, how much of what comes before it the model reads to go on, and how much of the top to give it a
    /// title, in UTF-16 units.
    static let mostRevised = 8_000, mostReadToGoOn = 6_000, mostReadForATitle = 1_500

    /// `asked` of what the person has in the field they are in (`theirs`): what they selected, else all of it. `last`: the text the
    /// assistant left last. Nil when the words are about that one, and with nothing in the field.
    init?(_ asked: WritingRequest, over theirs: FieldText, after last: RecentConversation.Text?, in field: ScreenElement, on snapshot: AccessibilitySnapshot) {
        guard asked.kind == .remake || asked.kind == .goOn, !theirs.whole.allSatisfy(\.isWhitespace) else { return nil }
        // "Não, melhor sexta", "tira o último item": of what was just written, and of nothing they had.
        if asked.isOfAPart, asked.isLoose, asked.swapped == nil { return nil }
        if let added = asked.added {
            self = Self.adding(added, to: theirs, after: last) ?? .asUsual
            return
        }
        // Another list of theirs, or some lines that may be one, and the cursor there.
        if let layout = asked.layout, let place = theirs.selected, place.isEmpty, let own = Self.place(of: last, in: theirs), Self.isFreeToLeave(theirs.whole) {
            let there = ListInText(theirs.whole, near: place)
            if let there, there.isHere, !there.place.overlaps(own), let new = layout.of(theirs.whole, near: place) { self = .type(new, .instead(of: theirs.whole)); return }
            if there == nil, let lines = ListInText.linesOfTheirs(in: theirs.whole, around: place), !lines.overlaps(own) {
                // A picture would be lost with the text.
                self = theirs.whole.contains("\u{FFFC}") || theirs.whole.utf16.count > Self.mostRevised ? .asUsual : .revise(theirs.whole)
                return
            }
        }
        // Of two lists, the one the cursor is in now.
        if let layout = asked.layout, let last, last.isOfThePerson || last.isDictated, theirs.selected?.isEmpty == true, TextPlacement.isAll(last.whole, of: theirs.whole),
           Self.isFreeToLeave(theirs.whole), let new = layout.of(theirs.whole, near: theirs.selected) {
            self = .type(new, .instead(of: theirs.whole))
            return
        }
        if let last {
            if WritingRequest.isSame(asked.pointed ?? asked.noun, as: last.noun) == true { return nil }
            // Where that one was typed, and right after an answer on the pill, only something else they selected is meant.
            let isElsewhere = last.app.map { !SessionCoordinator.sameApplication($0, snapshot.app) } ?? false
            if !isElsewhere, theirs.selection.map({ TextPlacement.isAll(last.whole, of: $0) }) != false { return nil }
        }
        self = Self.overTheirs(asked, theirs, in: field, on: snapshot) ?? .asUsual
    }

    /// Nil when it is not surely about their text, and when the text has a secret in it, which no model reads. The model that sees the
    /// screen does what takes more than the words of the request, told of the text.
    private static func overTheirs(_ asked: WritingRequest, _ theirs: FieldText, in field: ScreenElement, on snapshot: AccessibilitySnapshot) -> WritingPlan? {
        let named = asked.pointed ?? asked.noun, isATitle = WritingRequest.isTitle(asked.part)
        guard asked.isOfAText || asked.swapped != nil, asked.fits(theirs.whole, askedAs: ""),
              !WritingRequest.isTitle(named) || isATitle && !hasATitle(snapshot, besides: field) else { return nil }
        let text = asked.kind == .goOn ? before(theirs) : isATitle ? top(of: theirs.whole) : asked.isOfAPart ? around(asked, theirs) : theirs.selection ?? theirs.whole
        // Windows and files are put in order too: only a text with something in it to be laid out is meant.
        guard asked.layout?.fits(text) != false, isFreeToLeave(text) else { return nil }
        let isAll = TextPlacement.isAll(text, of: theirs.whole), toChange = asked.kind == .remake && isFreeToLeave(theirs.whole) ? WritingPlan.model(hint: hint(toChange: theirs.whole, in: field)) : nil
        // "Traduz isso", "esse e-mail", beside something else to read: only what is selected is surely meant.
        if theirs.selection == nil, asked.mayBeOf == .page || WritingRequest.sort(of: named) != nil, hasMoreToRead(snapshot, besides: field) { return nil }
        guard asked.isWhole, asked.told.isEmpty else { return toChange }
        guard asked.kind == .remake else { return .rewrite(text, goingOn: true, .after(text)) }
        // Nobody knows whether some of it is selected, which says nothing of a part they name; and a picture in the middle of the text
        // would be lost with it.
        guard theirs.selected != nil || asked.isOfAPart && isAll, !text.contains("\u{FFFC}") else { return toChange }
        if let new = asked.layout?.of(text, near: theirs.selection == nil ? theirs.selected : nil) { return .type(new, .instead(of: text)) }
        return text.utf16.count > mostRevised ? .tooLong : .revise(text)
    }

    /// `added` in the list they mean, with no model when there is no doubt of which one it is and of what is in it. In doubt, the text model reads all of
    /// the text. Nil with no list there, and for what one has already: the words are as any others.
    private static func adding(_ added: WritingRequest.Added, to theirs: FieldText, after last: RecentConversation.Text?) -> WritingPlan? {
        guard isFreeToLeave(theirs.whole) else { return nil }
        var list = ListInText(theirs.whole, near: theirs.selected), own = place(of: last, in: theirs)
        // One that the assistant wrote is a list whatever is around it, but where the cursor is in another one, or in lines of theirs.
        if let place = own {
            let there = list.map { $0.isHere ? $0.place : place } ?? theirs.selected.flatMap { ListInText.linesOfTheirs(in: theirs.whole, around: $0) } ?? place
            let mine = there.overlaps(place) ? ListInText(in: theirs.whole, at: place, near: theirs.selected) : nil
            (list, own) = (mine ?? list, mine == nil ? nil : place)
        }
        if let new = list?.adding(added.items, atTheTop: added.isAtTheTop, of: added.whole) {
            // It stays its own, and theirs around it is not touched.
            if let own, let last {
                let units = Array(new.utf16), below = theirs.whole.utf16.count - own.upperBound
                return .type(String(decoding: units[own.lowerBound..<units.count - below], as: UTF16.self), .instead(of: last.whole))
            }
            return .type(new, .instead(of: theirs.whole))
        }
        // "Põe Mercado no começo" may be a title.
        let mayBeATitle = added.isAtTheTop && added.items.contains { $0.first?.isUppercase == true }
        guard list?.has(added.items) != true, !mayBeATitle, theirs.selected != nil, own != nil || ListInText.isIn(theirs.whole, near: theirs.selected), !theirs.whole.contains("\u{FFFC}"),
              theirs.whole.utf16.count <= mostRevised else { return nil }
        return .revise(theirs.whole)
    }

    /// Where the field has `text`, which the assistant wrote, when it has it once and tells where the cursor is.
    private static func place(of text: RecentConversation.Text?, in theirs: FieldText) -> Range<Int>? {
        guard let text, !text.isOfThePerson, !text.isDictated, theirs.selected != nil else { return nil }
        let there = TextPlacement.instead(of: text.whole).selection(in: theirs.whole, selected: nil)
        return there.foundText ? there.range : nil
    }

    /// Whether this changes `text` and nothing else, and the assistant wrote it: it is still its own.
    func isOf(_ text: RecentConversation.Text?) -> Bool {
        guard case let .type(_, place) = self, let text, !text.isOfThePerson, !text.isDictated else { return false }
        return place.givesWay == text.whole
    }

    /// Whether nothing in `text` is for its owner alone: no key, no card, no number of a document, by the rule of the gate, and no password beside
    /// its name nor in the line under it. It is told by the value: "dinheiro ou cartão" and "renovar o passaporte" are of any list.
    static func isFreeToLeave(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        guard PrivacyRedactor().redactText(text).report.replacements == 0, !PaymentAndIdentityData.containsBlockedValue(text),
              lines.allSatisfy({ AnswerText.withoutPasswords($0) == $0 }), !PlainPassword.isNoted(in: lines) else { return false }
        // "CVV", and "123" under it.
        return !zip(lines, lines.dropFirst()).contains { name, value in
            !name.contains(where: \.isNumber) && value.contains(where: \.isNumber) && name.split(whereSeparator: \.isWhitespace).count <= 6
                && PaymentAndIdentityData.containsBlockedValue(name + " " + value)
        }
    }

    /// What comes before the end of the paragraph the cursor is in, from the start of a line. With the cursor before everything, or
    /// nobody knows where: all of it.
    private static func before(_ text: FieldText) -> String {
        let units = Array(text.whole.utf16)
        func isBreak(_ unit: UInt16) -> Bool { [0x0A, 0x0D, 0x2028, 0x2029].contains(unit) }
        var end = min(text.selected?.upperBound ?? units.count, units.count)
        if String(decoding: units[..<end], as: UTF16.self).allSatisfy(\.isWhitespace) { end = units.count }
        while end < units.count, !isBreak(units[end]) { end += 1 }
        let read = max(0, end - mostReadToGoOn)
        let start = read == 0 ? 0 : units[read..<end].firstIndex(where: isBreak) ?? units[read..<end].firstIndex(of: 0x20) ?? end
        return String(decoding: units[start..<end], as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The lines at the top, where a title is.
    private static func top(of text: String) -> String {
        guard text.utf16.count > mostReadForATitle else { return text }
        let start = text[..<String.Index(utf16Offset: mostReadForATitle, in: text)]
        return String(start[..<(start.lastIndex(where: \.isNewline) ?? start.lastIndex(of: " ") ?? start.endIndex)])
    }

    /// The text of which `asked` names a part: what they selected, when there is more than that part in it. "Apaga a última estrofe", with
    /// that one selected, is of all the text, and so is what goes at its start.
    private static func around(_ asked: WritingRequest, _ theirs: FieldText) -> String {
        guard let selection = theirs.selection else { return theirs.whole }
        let inside = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasMore = if asked.swapped != nil { asked.fits(selection, askedAs: "") } else {
            switch asked.part.flatMap(WritingRequest.size) {
            case .lines: inside.contains(where: \.isNewline)
            case .sentences: inside.dropLast().contains { ".!?\u{2026}\n".contains($0) }
            case .words: true
            case nil: false
            }
        }
        return hasMore ? selection : theirs.whole
    }

    /// Another field of the window, for what they call a title.
    private static func hasATitle(_ snapshot: AccessibilitySnapshot?, besides field: ScreenElement) -> Bool {
        snapshot?.elements.contains { element in
            guard element.id != field.id, FieldFinder.isTextField(element) else { return false }
            let told = [element.title, element.label, element.placeholder, element.help].compactMap { $0 }.joined(separator: " ")
            return !titleFields.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(told)))
        } == true
    }
    private static let titleFields: Set<String> = ["titulo", "title", "assunto", "subject"]

    /// Whether `field` holds the text of a new item, or its title. Whom it is for, who comes and what is looked for are typed in the same request, each in a
    /// field of its own. `noun`: what the item is called, which a title may be too, "Novo lembrete".
    static func isOfAnItem(_ field: ScreenElement, app: AppRef, called noun: String?, isMessage: Bool) -> Bool {
        guard FieldFinder.isTextField(field), !FieldFinder.isSearch(field) else { return false }
        let told = TextNormalizer.words(TextNormalizer.normalize([field.title, field.label, field.placeholder, field.help].compactMap { $0 }.joined(separator: " ")))
        guard !["para", "to"].contains(told.joined(separator: " ")), receivers.isDisjoint(with: told) else { return false }
        // One line with no name may be whom a message is for, and anything on a page.
        return isEditor(field, app: app) || told.contains { titleFields.contains($0) || $0 == noun } || told.isEmpty && !isMessage && !KnownApplications.isBrowser(app.bundleID)
    }
    private static let receivers: Set<String> = [
        "destinatario", "destinatarios", "recipient", "recipients", "cc", "cco", "bcc", "convidado", "convidados", "guest", "guests", "invitees", "contato", "contatos", "contact", "contacts",
    ]

    /// Something long to read in the window besides the field: a message that is being answered, an article.
    static func hasMoreToRead(_ snapshot: AccessibilitySnapshot, besides field: ScreenElement) -> Bool {
        snapshot.elements.contains { element in
            guard element.id != field.id, element.parent != field.id else { return false }
            return [element.value, element.label, element.title].contains { ($0?.count ?? 0) >= 120 }
        }
    }

    /// For the model, with such a field in focus and text to write from more than the words of the request.
    static let hint = "The user is writing in the focused field, which holds several lines, and asks for text to go there: it is no question, even "
        + "for a summary or a list of what is shown. Write it with type \"TEXT\" focused, unless they name another place; never with answer, which "
        + "only shows it for a moment."

    /// For the model, when they ask for a text to be another and no shorter way is sure which one or how much of it. `text`: what the field
    /// they are in holds, which the screen may tell by its length alone. Somebody else may have written part of it, a mail that is answered: it
    /// comes after `dataFollows`, and the prompt puts it in a block of data, out of the one where the loop speaks for itself.
    static func hint(toChange text: String? = nil, in field: ScreenElement? = nil) -> String {
        let told = "The user asks for a text that is on this screen to be another: shorter, corrected, in another tone or language, or with a part of it "
            + "changed. You can do that. In a field that takes text, put the whole new version there with set-value, the rest of it as it was, and never "
            + "a second copy; a text nobody can edit, answer with the new version. Do not say it cannot be done, and do not ask which text when only one fits."
        guard let text, let field, text.utf16.count <= mostRevised else { return told }
        return told + " The last screen block has all that the \(field.isFocused ? "focused " : "")field @\(field.id.rawValue) holds."
            + String(dataFollows) + text
    }

    /// Between what a hint tells the model and the text of the screen that goes with it.
    static let dataFollows: Character = "\u{1E}"

    // MARK: - Of the text, or of the screen

    /// Whether `asked` is about something else than `text`: "resume esse artigo", "corrige o texto", "continua", "outro e-mail". Never
    /// where it was typed, with the person still there, unless it names another sort of text.
    static func isOfTheScreen(_ asked: WritingRequest, about text: RecentConversation.Text, on snapshot: AccessibilitySnapshot?) -> Bool {
        let named = asked.pointed ?? (asked.kind == .goOn ? asked.noun : nil)
        if let isThatOne = WritingRequest.isSame(named, as: text.noun) { return !isThatOne }
        guard let snapshot else { return false }
        let field = FieldFinder.focused(on: snapshot).flatMap { isEditor($0, app: snapshot.app) ? $0 : nil }
        if field != nil, SessionCoordinator.sameApplication(text.app, snapshot.app) { return false }
        let isOverText = field.map { !isEmpty($0) } == true
        // What was asked for as a text is what they are looking at; the answer to a question may be over and done.
        let isShown = text.app == nil && text.noun != nil
        if asked.mayBeOf == .video, !isShown,
           PlayerControls.presence(in: snapshot) == .player || !ScreenIntentResolver.buttons(in: snapshot.elements, named: goingOnButtons).isEmpty { return true }
        switch asked.kind {
        // "Põe no YouTube" is of the song an answer told of.
        case .put: return asked.mayBeOf != nil && text.app == nil && !isShown
        // "Mais um parágrafo", in a document of the person's, and "adiciona mais um" in a shop.
        case .goOn: return named != nil ? isOverText : asked.mayBeOf == .page && !isShown
        case .remake, .compose:
            if asked.mayBeOf != nil { return text.app != nil || isOverText && !isShown }
            // What was read from the screen is no better guess for "o texto" than the screen.
            return named != nil ? isOverText || !isShown || text.isFromScreen : isOverText && asked.kind == .remake && WritingRequest.isTitle(asked.noun)
        }
    }

    private static let goingOnButtons: Set<String> = ["continuar", "continue", "retomar", "resume"]

    // MARK: - The field

    /// The field of several lines the person is in, when it is the one they named. Told by its role, its name, its window and its
    /// application, never by what it holds; never one that searches or that may hold a secret, nor a terminal (`FieldFinder`).
    static func editor(on observation: ObservationUpdate?, named place: WritingRequest.Place?) -> ScreenElement? {
        guard let observation, let field = FieldFinder.focused(on: observation.snapshot), isEditor(field, app: observation.snapshot.app),
              isOfTheFront(field, on: observation), observation.metadata?.focusedElement.map({ $0.id == field.id }) != false else { return nil }
        guard case let .named(name)? = place, !anyEditor.contains(name) else { return field }
        return calls(field, name, on: observation.snapshot) ? field : nil
    }

    private static func isOfTheFront(_ field: ScreenElement, on observation: ObservationUpdate) -> Bool {
        guard let metadata = observation.metadata else { return true }
        let front = observation.snapshot.app
        return metadata.focusedApp.map { SessionCoordinator.sameApplication($0, front) } != false
            && metadata.elementOwners[field.id].map { SessionCoordinator.sameApplication($0, front) } != false
            && !metadata.secureElementIDs.contains(field.id) && !metadata.ownVersaillesElementIDs.contains(field.id)
    }

    /// The one field in view that holds a text of theirs, with the focus somewhere else. Two of them, and nobody knows which one is meant.
    static func onlyDraft(on observation: ObservationUpdate?) -> ScreenElement? {
        let drafts = drafts(on: observation)
        return drafts.count == 1 ? drafts[0] : nil
    }
    static func drafts(on observation: ObservationUpdate?) -> [ScreenElement] {
        guard let observation else { return [] }
        return observation.snapshot.elements.filter { field in
            field.value != nil && !isEmpty(field) && isEditor(field, app: observation.snapshot.app) && isOfTheFront(field, on: observation)
        }
    }

    static func isEditor(_ field: ScreenElement, app: AppRef) -> Bool {
        ExistingTextProtection.isMultiline(field) && !FieldFinder.isSearch(field) && FieldFinder.takesOrdinaryText(field, app: field.app ?? app)
    }

    /// What an editor holds reaches the session by its length alone.
    static func isEmpty(_ field: ScreenElement) -> Bool { field.value.map { $0.isEmpty || $0 == ObservationValuePolicy.hiddenValueMarker(for: "") } == true }

    /// Whether the field, its window or its application says it is `name`.
    private static func calls(_ field: ScreenElement, _ name: String, on snapshot: AccessibilitySnapshot) -> Bool {
        let told = [field.title, field.label, field.placeholder, field.help, snapshot.windowTitle, snapshot.app.name, snapshot.app.bundleID].compactMap { $0 }
        let words = TextNormalizer.normalize(told.joined(separator: " ")).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let kind = kinds.first(where: { $0.names.contains(name) }) else {
            // The name of an application or of a site.
            return Set(name.split(separator: " ").map(String.init)).isSubset(of: words)
        }
        // "Gmail" and "OneNote" end with what they are.
        return words.contains { word in kind.words.contains { word == $0 || $0.count >= 4 && word.hasSuffix($0) } }
    }

    private static let anyEditor: Set<String> = ["documento", "doc", "arquivo", "texto", "editor", "document", "file", "text", "text field", "text box"]
    private static let kinds: [(names: Set<String>, words: Set<String>)] = [
        (["nota", "notas", "bloco de notas", "note", "notes"], ["nota", "notas", "note", "notes", "anotacao", "anotacoes"]),
        (["email", "corpo do email", "body"], ["email", "mail", "corpo", "body"]),
        (["mensagem", "message"], ["mensagem", "mensagens", "message", "messages", "conversa", "chat"]),
        (["post", "postagem", "publicacao"], ["post", "posts", "postagem", "postar", "publicacao", "publicar", "publish"]),
        (["legenda", "caption"], ["legenda", "caption"]),
        (["comentario", "comment"], ["comentario", "comentarios", "comentar", "comment", "comments"]),
    ]
}
