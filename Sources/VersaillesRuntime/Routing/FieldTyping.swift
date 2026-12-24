import Foundation
import VersaillesCore

/// The field of the screen that a request to type names ("digita X no campo de busca"), without a model.
///
/// The field is told by its role, its name, its label and its placeholder, never by what it holds. Exactly one visible
/// field or none: two that answer to the same name are a guess, which is the model's. So is any field that may hold a
/// secret or payment data, whatever its label says.
enum FieldFinder {
    enum Match: Equatable {
        case one(ScreenElement)
        case none
        /// More than one, or one that is not typed into from here.
        case leave
    }

    static func find(_ request: FieldTypingRequest, on snapshot: AccessibilitySnapshot) -> Match {
        let fields = visibleFields(of: snapshot)
        // "digita João no Nome e Silva no Sobrenome": a second field, said inside the text.
        if !request.isQuoted {
            let places = FieldTypingRequest.placesNamed(in: request.text)
            let says = places.contains { place in fields.contains { names(of: $0).contains { (place + " ").hasPrefix($0 + " ") } } }
            if says { return .leave }
        }
        let found: [ScreenElement]
        switch request.field {
        case .search:
            found = fields.filter(isSearch)
        case let .named(name):
            let exact = fields.filter { names(of: $0).contains(name) }
            // "Nome" in "Seu nome completo"; not in "Buscar por nome", which is no field of that name.
            found = exact.isEmpty ? fields.filter { !isSearch($0) && names(of: $0).contains { " \($0) ".contains(" \(name) ") } } : exact
        case let .perhapsNamed(name):
            found = fields.filter { names(of: $0).contains(name) }
        }
        guard let field = found.first else { return .none }
        return found.count == 1 && takesOrdinaryText(field, in: snapshot) ? .one(field) : .leave
    }

    /// The field with the keyboard focus, when it takes ordinary text.
    static func focused(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        withTheFocus(on: snapshot).flatMap { $0.isEnabled && takesOrdinaryText($0, in: snapshot) ? $0 : nil }
    }

    /// The same, whatever it takes: what may not go there is for the gate to say.
    static func withTheFocus(on snapshot: AccessibilitySnapshot) -> ScreenElement? {
        (snapshot.elements.first { $0.id == snapshot.focusedElement } ?? snapshot.elements.first(where: \.isFocused)).flatMap { isTextField($0) ? $0 : nil }
    }

    /// Whether the field searches: Return there starts the search and sends nothing to anyone.
    static func isSearch(_ field: ScreenElement) -> Bool {
        // The safety gate has the last word on what Return does, so both have to say so.
        guard ComposerNeighborhood.isSearchField(field) else { return false }
        return field.role == .textArea || SearchFieldTargeting.isSearchField(field)
    }

    /// Neither a secret, payment or identity data by anything the field says of itself, nor a terminal or a password manager.
    private static func takesOrdinaryText(_ field: ScreenElement, in snapshot: AccessibilitySnapshot) -> Bool {
        takesOrdinaryText(field, app: field.app ?? snapshot.app)
    }

    static func takesOrdinaryText(_ field: ScreenElement, app: AppRef) -> Bool {
        guard !SurfaceClassifier.isSecureTextField(field), !ObservationValuePolicy.isSecureSingleElement(field),
              // Judged as on a page that sells: a bare "validade" may be the card's.
              !PaymentAndIdentityData.isBlockedField(field, flows: [.checkout]),
              !SurfaceClassifier.isShellSurface(app: app), !SurfaceClassifier.isPasswordManagerSurface(app: app) else { return false }
        let said = TextNormalizer.words(TextNormalizer.normalize(
            [field.title, field.label, field.placeholder, field.help].compactMap { $0 }.joined(separator: " ")))
        return !said.contains(where: ["cartao", "card", "cardholder", "titular"].contains)
    }

    static func isTextField(_ element: ScreenElement) -> Bool {
        [.textField, .textArea, .comboBox].contains(element.role) || WrittenTextCheck.textRawRoles.contains(element.rawRole)
    }

    private static func visibleFields(of snapshot: AccessibilitySnapshot) -> [ScreenElement] {
        let windows = snapshot.elements.filter { $0.rawRole == "AXWindow" }.compactMap(\.frame)
        // In a browser the fields are the page's: the address bar searches too, and calls itself a search field.
        let pages = KnownApplications.isBrowser(snapshot.app.bundleID)
            ? snapshot.elements.filter { $0.rawRole == "AXWebArea" }.compactMap(\.frame) : nil
        return snapshot.elements.filter { element in
            guard isTextField(element), element.isEnabled, let frame = element.frame, frame.size.width > 1, frame.size.height > 1 else { return false }
            return (windows.isEmpty || windows.contains { $0.contains(frame.center) }) && pages?.contains { $0.contains(frame.center) } != false
        }
    }

    /// What the person can call the field: its title, its label or its placeholder, without "obrigatório".
    static func names(of field: ScreenElement) -> [String] {
        [field.title, field.label, field.placeholder].compactMap { text in
            var words = TextNormalizer.words(FieldTypingRequest.normalizedName(text ?? ""))
            while words.count > 1, let last = words.last, ["obrigatorio", "obrigatoria", "opcional", "required", "optional"].contains(last) { words.removeLast() }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
    }
}

/// What the router does with a request to type into a field.
enum FieldTypingPlan {
    /// The typing, and the Return of a search.
    case steps([ActionStep])
    /// The typing; what comes after it ("e envia") is the model's, under the rules it always had.
    case typeThenModel(ActionStep, rest: String)
    /// The screen does not settle which field, so the model reads it.
    case model
}

extension TurnRouterEngine {
    /// The request to type into a field that `transcript` makes, if the grammar found nothing else in it.
    func fieldTyping(_ transcript: Transcript, _ fast: FastPathDecision, on snapshot: AccessibilitySnapshot?) -> FieldTypingRequest? {
        let onlyTypes = fast.actions.allSatisfy { if case .typeText(_, nil) = $0 { true } else { false } }
        guard fast.route != .ignore, !fast.stop, fast.intent == nil, fast.clarification == nil, onlyTypes,
              let request = fastPath.fieldTyping(in: transcript) else { return nil }
        // "Coloca a música X no Y": something to play, unless a field was said.
        guard request.isCertain || PlayByName.read(transcript, front: snapshot?.app, windowTitle: snapshot?.windowTitle) == nil else { return nil }
        return request
    }

    /// Nil when the screen has no field by a name that may not be one: the request is what it was without it.
    func plan(_ request: FieldTypingRequest, on snapshot: AccessibilitySnapshot, generation: UInt64?) -> FieldTypingPlan? {
        let field: ScreenElement
        switch FieldFinder.find(request, on: snapshot) {
        case let .one(found): field = found
        case .leave: return .model
        case .none: return request.isCertain ? .model : nil
        }
        // A search box that takes several lines may hold a question the person is writing: that is not typed over.
        if ExistingTextProtection.isMultiline(field), FieldFinder.isSearch(field), Self.holdsALongText(field) { return .model }
        func step(_ action: Action) -> ActionStep {
            ActionStep(id: UUID(), action: action, origin: .fastPath,
                       provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))
        }
        var typing = step(.typeText(text: request.text, into: .element(field.id)))
        // A document keeps what it has: the text goes in at the cursor.
        typing.replacesFieldText = !ExistingTextProtection.isMultiline(field) || FieldFinder.isSearch(field)
        switch request.ending {
        case nil:
            return .steps([typing])
        case .search, .enter:
            if FieldFinder.isSearch(field), let submit = try? KeyCombo(key: "return") { return .steps([typing, step(.press(submit))]) }
        case .send:
            break
        }
        // The other planner reads the request in clauses of its own, from the first one.
        return generator == nil && jevOnly != nil ? .model : .typeThenModel(typing, rest: request.endingText ?? "")
    }

    private static func holdsALongText(_ field: ScreenElement) -> Bool {
        guard let value = field.value else { return false }
        return value.contains(where: \.isNewline) || value.split(whereSeparator: \.isWhitespace).count > 12
    }

    /// Whether the grammar would type with no field to take it: in many sites and applications each letter is then a command. Where the words go
    /// is for the model, which opens the answer, the note or the field.
    func typesIntoNoField(_ fast: FastPathDecision, on snapshot: AccessibilitySnapshot?, context: RouterSessionContext) -> Bool {
        guard let snapshot, !context.writesInAnItem, fast.route == .local, fast.actions.contains(where: { if case .typeText(_, nil) = $0 { true } else { false } }) else { return false }
        return FieldFinder.withTheFocus(on: snapshot) == nil
    }

    /// A dictation too long for the grammar, typed where the cursor is when that is a field for ordinary text.
    /// So is what somebody is to be told, when there is no text model to put it in other words.
    func dictationSteps(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, generation: UInt64?) -> [ActionStep]? {
        guard let snapshot, let text = fastPath.longDictation(in: transcript) ?? (generator == nil ? fastPath.wordsTold(in: transcript) : nil),
              FieldFinder.focused(on: snapshot) != nil else { return nil }
        let action = Action.typeText(text: text, into: nil)
        return [ActionStep(id: UUID(), action: action, origin: .fastPath,
                           provenance: Self.provenance(for: action, snapshot: snapshot, snapshotGeneration: generation))]
    }
}
