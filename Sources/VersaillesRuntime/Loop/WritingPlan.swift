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
    /// `text`, which the person wrote, as they ask for it to be: only what they ask for changes, and it takes its place.
    case revise(String)
    /// More than is written again at once.
    case tooLong

    init(_ asked: WritingRequest, about text: RecentConversation.Text?, on observation: ObservationUpdate?) {
        let editor = Self.editor(on: observation, named: asked.place)
        if asked.kind == .compose {
            // The line of a chat is no place for it, unless a model that reads the screen says so.
            guard let editor, (editor.frame?.size.height ?? 0) >= RiskClassifier.tallBox else { self = .asUsual; return }
            self = asked.isWhole ? .write(.ownLine) : .model(hint: Self.hint)
            return
        }
        guard let text else { self = .asUsual; return }
        guard editor != nil, asked.isWhole else { self = .model(hint: nil); return }
        // Where it was typed: only that text gives way to the new one, and only while it is there as it was typed.
        let isThere = observation.map { SessionCoordinator.sameApplication(text.app, $0.snapshot.app) } == true
        // "Faz uma lista maior", with only a poem there: the poem stays.
        let isThatOne = WritingRequest.isSame(asked.noun, as: text.noun) ?? true
        switch asked.kind {
        case .put: self = .type(text.whole, isThere ? .unlessThere(text.whole) : .ownLine)
        case .remake where isThere && isThatOne && text.isOfThePerson: self = text.whole.utf16.count > Self.mostRevised ? .tooLong : .revise(text.whole)
        case .remake where isThere && isThatOne: self = .rewrite(text.whole, goingOn: false, .replacing(text.whole, from: text.start))
        case .goOn where isThere: self = .rewrite(text.whole, goingOn: true, .after(text.whole))
        // "Faz um poema maior", with the one on the pill. "Mais curto" is of what the pill says, and stays there.
        case .remake where asked.namesText: self = .rewrite(text.whole, goingOn: false, .ownLine)
        default: self = .model(hint: nil)
        }
    }

    // MARK: - Over the person's own text

    /// How much is written again at once, and how much of what comes before it the model reads to go on, in UTF-16 units.
    static let mostRevised = 8_000, mostReadToGoOn = 6_000

    /// `asked` of what the person has in the field they are in (`theirs`): what they selected, else all of it. `last`: the text the
    /// assistant left last. Nil when the words are about that one, and with nothing in the field.
    init?(_ asked: WritingRequest, over theirs: FieldText, after last: RecentConversation.Text?, in field: ScreenElement, on snapshot: AccessibilitySnapshot) {
        guard asked.kind == .remake || asked.kind == .goOn, !theirs.whole.allSatisfy(\.isWhitespace) else { return nil }
        if let last {
            if WritingRequest.isSame(asked.pointed ?? asked.noun, as: last.noun) == true { return nil }
            // Where that one was typed, and right after an answer on the pill, only something else they selected is meant.
            let isElsewhere = last.app.map { !SessionCoordinator.sameApplication($0, snapshot.app) } ?? false
            if !isElsewhere, theirs.selection.map({ TextPlacement.isAll(last.whole, of: $0) }) != false { return nil }
        }
        self = Self.overTheirs(asked, theirs, in: field, on: snapshot) ?? .asUsual
    }

    /// Nil when it is not surely about their text, when it takes more than the words of the request, and when the text has a secret in
    /// it, which no model reads.
    private static func overTheirs(_ asked: WritingRequest, _ theirs: FieldText, in field: ScreenElement, on snapshot: AccessibilitySnapshot) -> WritingPlan? {
        let named = asked.pointed ?? asked.noun
        guard asked.isOfAText, asked.isWhole, asked.swapped == nil, asked.told.isEmpty, !WritingRequest.isTitle(named) else { return nil }
        // "Traduz isso", "esse e-mail", beside something else to read: only what is selected is surely meant.
        if theirs.selection == nil, asked.mayBeOf == .page || WritingRequest.sort(of: named) != nil, hasMoreToRead(snapshot, besides: field) { return nil }
        let text = asked.kind == .goOn ? before(theirs) : theirs.selection ?? theirs.whole
        guard PrivacyRedactor().redactText(text).report.replacements == 0, AnswerText.withoutPasswords(text) == text else { return nil }
        guard asked.kind == .remake else { return .rewrite(text, goingOn: true, .after(text)) }
        // Nobody knows whether some of it is selected; and a picture in the middle of the text would be lost with it.
        guard theirs.selected != nil, !text.contains("\u{FFFC}") else { return nil }
        return text.utf16.count > mostRevised ? .tooLong : .revise(text)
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

    /// Something long to read in the window besides the field: a message that is being answered, an article.
    private static func hasMoreToRead(_ snapshot: AccessibilitySnapshot, besides field: ScreenElement) -> Bool {
        snapshot.elements.contains { element in
            guard element.id != field.id, element.parent != field.id else { return false }
            return [element.value, element.label, element.title].contains { ($0?.count ?? 0) >= 120 }
        }
    }

    /// For the model, with such a field in focus and text to write from more than the words of the request.
    static let hint = "The user is writing in the focused field, which holds several lines, and asks for text to go there: it is no question, even "
        + "for a summary or a list of what is shown. Write it with type \"TEXT\" focused, unless they name another place; never with answer, which "
        + "only shows it for a moment."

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
        guard let observation, let field = FieldFinder.focused(on: observation.snapshot), isEditor(field, app: observation.snapshot.app) else { return nil }
        let front = observation.snapshot.app
        if let metadata = observation.metadata {
            guard metadata.focusedApp.map({ SessionCoordinator.sameApplication($0, front) }) != false,
                  metadata.elementOwners[field.id].map({ SessionCoordinator.sameApplication($0, front) }) != false,
                  metadata.focusedElement.map({ $0.id == field.id }) != false,
                  !metadata.secureElementIDs.contains(field.id), !metadata.ownVersaillesElementIDs.contains(field.id) else { return nil }
        }
        guard case let .named(name)? = place, !anyEditor.contains(name) else { return field }
        return calls(field, name, on: observation.snapshot) ? field : nil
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
