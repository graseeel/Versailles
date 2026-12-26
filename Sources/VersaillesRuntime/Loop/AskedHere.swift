import Foundation
import VersaillesCore

/// A request for one thing on the screen it is said on, and nothing after it: "abre o segundo vídeo", "toca esse ali", "clica no link do edital". It is
/// one act, the press on that thing, and it ends with it. Asked again, the model reads the same words over the page that opened and finds more to do.
/// Nor does it leave that screen for an address, a search or another tab: what was pointed at is in none of them. That holds only for what is there
/// for certain. With a word left that nothing there has, or a place said, the request goes on as any other.
///
/// `OnePressRequest` is the same for what every screen has, by the words alone. Here the thing has a kind or a name, held against what the screen shows.
struct AskedHere {
    /// "Esse", "aquele ali", "na tela": it is in view, and nothing else will do.
    private let isInView: Bool
    /// "O segundo vídeo", "the last link".
    private let place: OrdinalReference?
    /// What it is called or whose it is, without the kind of thing. Empty for "esse", "o segundo", "o vídeo".
    private let name: [String]
    private let isMedia: Bool
    /// "Clica em …", "press …": the press is all that is asked for, whatever it does.
    private let isPress: Bool
    /// "Abre o Djavan" names no kind of thing: it may be an application or a site as well.
    private let mayBeElsewhere: Bool
    /// The name as the local way reads it, and by itself: the first one that finds something.
    private let named: [PlayByName]
    /// "O último vídeo da Ana": that one of hers is there does not say which is the last.
    private let isCounted: Bool
    /// "A conversa com a Ana", "a foto do Rui": a page that has the name somewhere has no such thing. How many lines of a row say whose it is.
    private let linesOfARow: Int?
    private let isLink: Bool
    /// "Assiste", "roda", "quero ver": open and stopped, it was not watched.
    let isToWatch: Bool
    /// "Isso", "essa música", and nothing that says where: right after an answer it may be what that one told of.
    let mayBeOfAnAnswer: Bool

    /// Nil for anything else: a second order, something to search for, a new tab, any one of a kind ("um vídeo").
    init?(_ request: Transcript, on screen: AccessibilitySnapshot?) {
        let text = Self.withoutACall(request.text), parts = Self.split(text), written = parts.map(\.word), said = written.map(Self.folded)
        guard let verb = said.indices.first(where: { !Self.leadIns.contains(said[$0]) }), NextOrder.after(text, firstPart: { _ in true }) == nil,
              PlaybackRequest.orderAfterPlaying(text) == nil, PlaybackRequest.otherRequests.isDisjoint(with: said) else { return nil }
        let isPut = Self.putting.contains(said[verb]), isPlay = Self.playing.contains(said[verb])
        guard isPut || isPlay || Self.opening.contains(said[verb]) || Self.pressing.contains(said[verb]) else { return nil }
        let plays = PlaybackRequest.asks(text, opened: [])
        guard plays || !isPut else { return nil }
        var start = verb + 1, end = said.count
        while start < end, Self.courtesy.contains(said[start]) { start += 1 }
        while end > start, Self.courtesy.contains(said[end - 1]) || said[end - 1] == "tocar" && ["pra", "para"].contains(said[end - 2]) { end -= 1 }
        // "… e baixa o arquivo": more is asked, though no order is known in it. A name goes on with a capital ("Romeu e Julieta").
        guard start < end, !(start..<(end - 1)).contains(where: {
            (parts[$0].endsAPart || Self.joining.contains(said[$0])) && written[$0 + 1].first?.isUppercase != true
        }) else { return nil }
        // "… no YouTube", with another page in front: it is there and not here.
        let title = Set(Self.words([screen?.windowTitle, screen?.app.name].compactMap { $0 }.joined(separator: " ")))
        if let at = said[start..<end].lastIndex(where: Self.prepositions.contains), at > start, at + 1 < end, !Self.placeWords.contains(said[at + 1]),
           written[at + 1].first?.isUppercase == true || SearchSites.standard.contains(where: { $0.names.map(Self.folded).contains(said[at + 1]) }) {
            guard title.isSuperset(of: said[(at + 1)..<end]) else { return nil }
            end = at
        }
        let first = start + said[start..<end].prefix(while: Self.small.contains).count, object = Array(said[first..<end])
        guard let head = object.first, Self.elsewhere.isDisjoint(with: object), !Self.anyOne.contains(head),
              !(Self.english.contains(said[verb]) && said[start..<first].contains("a")) else { return nil }
        // "Em outra loja" is not here, and "o meu e-mail" is theirs, wherever it is. "Esse outro" and "esse meu" are pointed at.
        let ofAnother = object.indices.filter { Self.ofAnother.contains(object[$0]) && written[first + $0].first?.isUppercase != true }
        guard ofAnother.allSatisfy({ $0 > 0 && Self.near.union(Self.far).contains(object[$0 - 1]) }) else { return nil }

        var name: [String] = [], isNear = false, isFar = false, hasPlace = false, hasKind = false, isMedia = plays, saysWhere = false, lines: Int?
        for (index, word) in object.enumerated() {
            let next = object.dropFirst(index + 1).first { !Self.small.contains($0) }
            let isWritten = written[first + index].first?.isUppercase == true && index > 0
            if Self.small.contains(word) || ofAnother.contains(index) { continue }
            if name.isEmpty, Self.near.contains(word) || Self.far.contains(word), !Self.isTitle(object.dropFirst(index + 1), written[(first + index + 1)..<end]) {
                if Self.near.contains(word) { isNear = true } else { isFar = true }
            } else if name.isEmpty, Self.ordinals.contains(word) || word.first?.isNumber == true && OrdinalReference.position(alone: word) != nil {
                hasPlace = true
            } else if Self.kinds.contains(word) || PlaybackRequest.mediaWords.contains(word) || PlayByName.namesMedia(word), !isWritten || name.isEmpty {
                hasKind = true
                isMedia = isMedia || Self.played.contains(word)
                lines = lines ?? Self.linesOfARow[word]
            } else if Self.placeWords.contains(word), !isWritten, next.map(Self.placeWords.contains) ?? true, name.isEmpty || hasKind || isNear || isFar {
                (isNear, saysWhere) = (true, true)
            } else if !Self.beingInView.contains(word) || isWritten {
                name.append(word)
            }
        }
        let play = isMedia && !name.isEmpty ? PlayByName.read(request, front: screen?.app, windowTitle: screen?.windowTitle) : nil
        // One word alone, with no kind of thing, is inside many a title that is not it.
        let itself = PlayByName(query: name.joined(separator: " "), page: nil, site: "", namesTheKind: true, isPointed: hasKind, asksWhich: true)
        named = isMedia && !name.isEmpty ? [play, itself].compactMap { $0 } : []
        isPress = Self.pressing.contains(said[verb]) || ["toca", "toque", "tocar"].contains(said[verb]) && !plays
        // "Entra nessa reunião" may need another place to be done, which a video or a link on the page never does.
        isInView = play.map { $0.isPointed } ?? ((isNear || isFar && name.isEmpty) && (name.isEmpty || hasKind || isMedia || isPress))
        place = name.isEmpty ? OrdinalReference.parse(text) : nil
        (self.name, self.isMedia, linesOfARow) = (name, isMedia, lines)
        (isCounted, isLink) = (hasPlace && !name.isEmpty, object.contains("link"))
        isToWatch = isMedia && !plays && (isPlay || ["ver", "see"].contains(said[verb]))
        mayBeOfAnAnswer = isInView && name.isEmpty && !hasPlace && !saysWhere && !isPress
        mayBeElsewhere = !hasKind && !isPress && !isMedia && !hasPlace
        // "Toca música" and "abre as fotos" point at nothing, and "toca o vídeo" at the one there is.
        guard isInView || hasPlace || !name.isEmpty || isMedia && Self.isTheOne(said[start..<first], object) else { return nil }
    }

    // MARK: - On the screen

    /// Whether `screen` has it: pointed at, in its place in a list there, or by its name.
    func isOn(_ screen: AccessibilitySnapshot) -> Bool {
        // "Toca essa música", with nothing to play there, is of what was talked about before.
        let mayPlay = isMedia && (Self.hasAPlayer(screen) || !ShownByName(screen).items.isEmpty)
        // "Esse artigo em português", "esse produto mais barato": what nothing there is called may be in another place.
        if isInView { return (!isMedia || mayPlay) && (name.isEmpty || shows(screen) || Set(Self.words(screen.windowTitle ?? "")).isSuperset(of: name)) }
        if !name.isEmpty { return !mayBeElsewhere && !isCounted && shows(screen) }
        // A page of videos has a fifth one, and it is no message.
        if place?.noun == .message { return !OrdinalTargeting.messageRows(in: screen).isEmpty }
        if let place, !OrdinalTargeting().clickAreas(place, on: screen).isEmpty { return true }
        return mayPlay
    }

    /// Whether the name is of something to press there. In a text of the page it says nothing: a song is not on the page that speaks of its author.
    private func shows(_ screen: AccessibilitySnapshot) -> Bool {
        if isMedia {
            if !found(on: screen).isEmpty { return true }
            let finder = ItemButtonFinder(screen)
            return Self.controls(of: screen).contains { finder.item(holding: $0.id).map { isCalled($0.words) } == true }
        }
        if let linesOfARow, !isInView { return Self.rows(on: screen, lines: linesOfARow).contains { isCalled($0.words) } }
        return screen.elements.contains { Self.pressed.contains($0.role) && $0.subrole != ScreenElement.floatingPlayerSubrole && isCalled(Self.words(of: $0)) }
    }

    private func found(on screen: AccessibilitySnapshot) -> [ShownByName.Item] {
        let shown = ShownByName(screen)
        return named.lazy.map { play -> [ShownByName.Item] in
            switch shown.find(play) {
            case let .one(item): [item]
            case let .several(items): items
            case .none: []
            }
        }.first { !$0.isEmpty } ?? []
    }

    /// Whether `action` goes somewhere else: an address, a search, another tab, window or application. Never when that is what was named, nor when
    /// the address is written there or was just `told`. The search field of the screen is a part of it, until what was asked for `isOpen`.
    func leaves(_ action: Action, on screen: AccessibilitySnapshot?, told: [String] = [], isOpen: Bool = false) -> Bool {
        switch action {
        case let .openURL(url):
            // A link in a picture has nothing to press: its address is all there is of it.
            if isNamed(by: url.host() ?? "") || isLink && isInView && !PlaybackRequest.onlyLooked(action) && UncertainAnswer.wordsSearched(url) == nil { return false }
            return !Self.isWritten(url, in: told + (screen?.elements.flatMap { [$0.title, $0.label, $0.value].compactMap { $0 } } ?? []))
        case let .openApplication(name): return !isNamed(by: name) && Self.words(name) != Self.words(screen?.app.name ?? "")
        case .activate: return true
        case let .typeText(_, into): return isOpen || !Self.isItsSearchField(into, on: screen)
        case let .setValue(id, _): return isOpen || !Self.isItsSearchField(.element(id), on: screen)
        case let .press(combo):
            if combo.modifiers.contains(.command) {
                return ["t", "n", "l", "tab", "space"].contains(combo.key) || combo.key.first?.isNumber == true
                    || combo.modifiers.contains(.option) && ["left", "right"].contains(combo.key)
            }
            return combo.modifiers.contains(.control) && combo.key == "tab"
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            guard let screen, let tab = screen.elements.first(where: { $0.id == id }), tab.role == .tab else { return false }
            // The tabs of a page are a part of it.
            let page = screen.elements.first { $0.rawRole == "AXWebArea" }?.frame
            return page.map { page in tab.frame.map { !page.contains($0.center) } ?? true } ?? false
        default: return false
        }
    }

    private func isNamed(by place: String) -> Bool {
        let place = Self.words(place).joined()
        return !name.isEmpty && name.allSatisfy(place.contains)
    }

    /// The whole address as a word of one of `texts`, with or without what comes before the site's name.
    private static func isWritten(_ url: URL, in texts: [String]) -> Bool {
        func bare(_ text: String) -> String {
            var text = (text.removingPercentEncoding ?? text).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"“”'’.,;:!?/|"))
            for start in ["https://", "http://", "www."] where text.hasPrefix(start) { text.removeFirst(start.count) }
            return text
        }
        let address = bare(url.absoluteString)
        return texts.contains { $0.contains(".") && $0.split(whereSeparator: \.isWhitespace).contains { bare(String($0)) == address } }
    }

    /// The search field of the page or of the application in front. A browser's own, over the page, opens another one.
    private static func isItsSearchField(_ target: ActionTarget?, on screen: AccessibilitySnapshot?) -> Bool {
        guard let screen else { return false }
        let field: ScreenElement? = switch target {
        case let .element(id)?: screen.elements.first { $0.id == id }
        case .point?: nil
        default: screen.elements.first { $0.isFocused || $0.id == screen.focusedElement }
        }
        guard let field, SearchFieldTargeting.isSearchField(field) else { return false }
        guard KnownApplications.isBrowser(screen.app.bundleID) else { return true }
        return field.frame.map { field in screen.elements.first { $0.rawRole == "AXWebArea" }?.frame?.contains(field.center) == true } == true
    }

    // MARK: - The end

    /// Whether the last step of the turn, taken on `before`, was the press asked for, and `now` is what it opened.
    func isDone(by last: RepeatedStepGuard.Worked?, on before: AccessibilitySnapshot?, leaving now: AccessibilitySnapshot?) -> Bool {
        guard let last, let before, let now, isIt(last, on: before) else { return false }
        if isToWatch, PlaybackRequest.isSeenStopped(on: now) { return false }
        // A question that opened over the window is still to be answered. On another page, the box is how it shows what was pressed.
        guard now.isAnotherPage(than: before) || !now.elements.contains(where: DialogText.isDialog) || before.elements.contains(where: DialogText.isDialog) else {
            return false
        }
        if PlaybackRequest.isAnotherScreen(now, than: before) {
            // A notice or a sign-in page may come first: the page of a video has one, or is called what was pressed.
            return !isMedia || Self.hasAPlayer(now) || last.scene.targetName.map { Self.title(of: now, isOf: $0) } == true
        }
        return isPress ? last.changedScreen : isMedia && Self.hasAPlayer(now) && !Self.hasAPlayer(before)
    }

    /// Whether `step`, taken by the model on `before`, pressed what was asked for.
    func isIt(_ step: RepeatedStepGuard.Worked, on before: AccessibilitySnapshot) -> Bool {
        guard step.byModel, AfterStep.isClick(step.action), !step.scene.isInDialog else { return false }
        let id: ElementID?, at: Point?
        switch step.action {
        case let .click(.element(element), _, _), let .performElementAction(element, _): (id, at) = (element, step.scene.targetFrame?.center)
        case let .click(.point(point), _, _): (id, at) = (nil, point)
        default: return false
        }
        if name.isEmpty {
            guard let place, let at else { return true }
            let areas = OrdinalTargeting().clickAreas(place, on: before)
            return areas.isEmpty || areas.contains { $0.contains(at) }
        }
        if isCounted, !isInView { return false }
        if let linesOfARow, !isInView { return at.map { at in Self.rows(on: before, lines: linesOfARow).contains { $0.frame.contains(at) && isCalled($0.words) } } == true }
        if isMedia {
            // The picture or the title of its card. The link to who made it opens something else.
            let ids = Set(found(on: before).map(\.element.id))
            guard ids.isEmpty else {
                return OrdinalTargeting.playable(in: before).contains { card in
                    ids.contains(card.element.id) && (card.element.id == id || at.map { at in card.areas.contains { $0.contains(at) } } == true)
                }
            }
            // In a post, the video itself or its own button.
            guard step.scene.targetRole != .link, step.scene.targetRole != .button || Self.controls(of: before).contains(where: { $0.id == id }) else { return false }
        }
        return step.scene.targetName.map { isCalled(Self.words($0)) } == true
            || id.flatMap { ItemButtonFinder(before).item(holding: $0) }.map { isCalled($0.words) } == true
            // Pressed by its place, only its own words say what it was: the line around it has other things to press.
            || id == nil && !isMedia && at.flatMap { Self.thing(under: $0, on: before) }.map { isCalled(Self.words(of: $0)) } == true
    }

    /// The smallest thing to press there.
    private static func thing(under point: Point, on screen: AccessibilitySnapshot) -> ScreenElement? {
        func area(_ element: ScreenElement) -> Double { element.frame.map { $0.size.width * $0.size.height } ?? 0 }
        return screen.elements.filter { pressed.contains($0.role) && $0.frame?.contains(point) == true }.min { area($0) < area($1) }
    }

    /// For the round after a step that would leave the screen.
    static let note = "What was asked for is on this screen: press it there. Do not leave this screen for an address, a search page, another tab or another application."
    static var notDoneMessage: String { appText("Não consegui fazer isso sem sair desta tela.", "I couldn't do that without leaving this screen.") }
    static var notSureMessage: String { appText("Abri uma coisa, mas não sei se era a que você pediu.", "I opened something, but I can't tell if it's what you asked for.") }
    static var nothingHappenedMessage: String { appText("Cliquei, mas nada mudou na tela.", "I clicked it, but nothing changed on the screen.") }

    // MARK: - Words

    /// Written or, for a name long enough to tell, only sounding like it.
    private func isCalled(_ words: [String]) -> Bool {
        if Set(words).isSuperset(of: name) { return true }
        let said = NameSound(name)
        guard said.count >= 5 else { return false }
        return words.indices.contains { start in
            (1...3).contains { length in
                guard start + length <= words.count else { return false }
                let sound = NameSound(Array(words[start..<(start + length)]))
                return abs(sound.count - said.count) <= 2 && said.distance(to: sound) <= 0.12
            }
        }
    }

    static func hasAPlayer(_ screen: AccessibilitySnapshot) -> Bool { !controls(of: screen).isEmpty || PlayerOnScreen.surface(among: screen.elements) != nil }

    private static func controls(of screen: AccessibilitySnapshot) -> [ScreenElement] {
        ScreenIntentResolver.buttons(in: screen.elements, named: ScreenControlVocabulary.pause.union(ScreenControlVocabulary.play))
            .filter { $0.subrole != ScreenElement.floatingPlayerSubrole }
    }

    private static func title(of screen: AccessibilitySnapshot, isOf pressed: String) -> Bool {
        let name = Set(PlayByName.terms(PlayByName.shownTitle(pressed))), title = Set(PlayByName.terms(screen.windowTitle ?? ""))
        return !name.isEmpty && name.intersection(title).count * 3 >= name.count * 2
    }

    /// The first lines of each row of a list of conversations or messages. Who wrote last is in one further down, and may be anybody of a group.
    private static func rows(on screen: AccessibilitySnapshot, lines count: Int) -> [(words: [String], frame: Rect)] {
        OrdinalTargeting.messageRows(in: screen).map { row in
            let texts = screen.elements.filter { $0.role == .staticText && $0.frame.map { row.frame.contains($0.center) } == true }
            let tops = Set(texts.compactMap { $0.frame?.center.y.rounded() }).sorted().reduce(into: [Double]()) { tops, y in
                if tops.last.map({ y - $0 > 4 }) ?? true { tops.append(y) }
            }
            guard let below = tops.dropFirst(count).first else { return (texts.flatMap(words), row.frame) }
            return (texts.filter { $0.frame.map { $0.center.y.rounded() < below } == true }.flatMap(words), row.frame)
        }
    }

    private static func words(of element: ScreenElement) -> [String] { [element.title, element.label, element.value].compactMap { $0 }.flatMap(words) }

    /// "O vídeo", "the song": the one there is, and not "música".
    private static func isTheOne(_ before: ArraySlice<String>, _ object: [String]) -> Bool {
        before.contains { ["o", "a", "the"].contains($0) } && object.allSatisfy { small.contains($0) || played.contains($0) && $0 != "musica" }
    }

    /// "Toca Esse Cara Sou Eu": what comes after "esse" is the rest of a title, and not a thing or whose it is.
    private static func isTitle(_ rest: ArraySlice<String>, _ written: ArraySlice<String>) -> Bool {
        guard let next = rest.first, let shown = written.first else { return false }
        if kinds.contains(next) || PlaybackRequest.mediaWords.contains(next) || small.contains(next) || placeWords.contains(next) || ordinals.contains(next) { return false }
        guard shown.first?.isUppercase != true else { return true }
        if ofAnother.contains(next) { return false }
        return rest.dropFirst().first.map { !small.contains($0) && !placeWords.contains($0) && !beingInView.contains($0) } ?? false
    }

    /// "Meu filho, abre …": who is spoken to first is no part of what is asked, unless it says something of its own. "No YouTube, abre …" says
    /// where, and is read as at the end.
    private static func withoutACall(_ text: String) -> String {
        guard let comma = text.firstIndex(of: ",") else { return text }
        let said = String(text[..<comma]), call = words(said), rest = String(text[text.index(after: comma)...])
        guard call.count <= 3, opening.union(playing).union(putting).union(pressing).union(["nao", "not", "dont", "como", "how"]).isDisjoint(with: call) else { return text }
        let isAPlace = !toAPlace.union(elsewhere).isDisjoint(with: call) || SearchSites.standard.contains { $0.names.map(folded).contains(call.joined(separator: " ")) }
        return isAPlace ? rest.trimmingCharacters(in: CharacterSet(charactersIn: " .,;!?")) + " " + said : rest
    }

    /// The words as written, "Caio" for "Caio's", and whether a comma or a stop comes after each.
    private static func split(_ text: String) -> [(word: String, endsAPart: Bool)] {
        text.split(whereSeparator: \.isWhitespace).map { piece in
            (piece.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?\"“”")).replacingOccurrences(of: "['’]s$", with: "", options: .regularExpression),
             piece.last.map { ",;:.!?".contains($0) } == true)
        }.filter { !$0.word.isEmpty }
    }

    private static func folded(_ word: String) -> String {
        word.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().replacingOccurrences(of: "e-mail", with: "email")
    }

    private static func words(_ text: String) -> [String] { folded(text).split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    private static let pressed: Set<ElementRole> = [.link, .button, .row, .cell, .menuItem, .checkbox]
    private static let opening: Set<String> = [
        "abre", "abra", "abrir", "entra", "entre", "entrar", "mostra", "mostre", "mostrar", "ver", "acessa", "acesse", "open", "enter", "show", "see", "view",
    ]
    private static let playing: Set<String> = [
        "toca", "toque", "tocar", "play", "assiste", "assista", "assistir", "roda", "rode", "rodar", "watch", "start",
    ]
    private static let putting: Set<String> = ["coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha", "put"]
    private static let pressing: Set<String> = [
        "clica", "clique", "clicar", "aperta", "aperte", "apertar", "seleciona", "selecione", "selecionar", "escolhe", "escolha", "escolher",
        "click", "tap", "press", "select", "choose", "pick",
    ]
    private static let english: Set<String> = ["open", "enter", "show", "see", "view", "play", "watch", "start", "put", "click", "tap", "press", "select", "choose", "pick"]
    /// What may come before the verb.
    private static let leadIns: Set<String> = [
        "versailles", "por", "favor", "please", "e", "ai", "entao", "agora", "so", "ei", "oi", "ola", "olha", "ok", "okay", "hey", "hi", "and", "then", "now", "just",
        "pode", "podia", "poderia", "consegue", "voce", "ce", "tu", "o", "um", "can", "could", "would", "you", "me", "for", "quero", "queria", "gostaria", "de", "que", "vamos", "bora",
        "vai", "la", "deixa", "deixe", "eu", "i", "want", "to", "wanna", "like", "id", "let", "lets", "us", "go", "ahead", "da", "pra", "para", "mim",
    ]
    private static let joining: Set<String> = ["e", "and", "depois", "then", "entao", "mas", "but", "ou", "or"]
    private static let courtesy: Set<String> = ["por", "favor", "gentileza", "please", "agora", "now", "mim", "me", "pra", "para", "for", "ta", "obrigado", "obrigada", "thanks", "vai", "ai"]
    private static let small: Set<String> = [
        "o", "a", "os", "as", "ao", "no", "na", "nos", "nas", "em", "do", "da", "de", "dos", "das", "pro", "pra", "para", "com", "que", "se", "chama", "chamado", "chamada", "e",
        "the", "to", "on", "in", "into", "of", "by", "from", "at", "with", "called", "and", "up", "over",
    ]
    private static let near: Set<String> = [
        "esse", "essa", "esses", "essas", "este", "esta", "estes", "estas", "isso", "isto", "nesse", "nessa", "neste", "nesta", "this", "these", "it",
    ]
    private static let far: Set<String> = ["aquele", "aquela", "aqueles", "aquelas", "aquilo", "naquele", "naquela", "that", "those"]
    private static let placeWords: Set<String> = [
        "ali", "aqui", "ai", "la", "here", "there", "cima", "baixo", "embaixo", "lado", "meio", "canto", "direita", "esquerda", "topo", "tela", "pagina", "lista",
        "screen", "page", "list", "left", "right", "top", "bottom", "middle", "side", "corner", "above", "below",
    ]
    private static let beingInView: Set<String> = [
        "esta", "ta", "estao", "aparece", "aparecendo", "apareceu", "mostrando", "vendo", "to", "estou", "eu", "is", "are", "am", "im", "i", "showing", "shown", "bem", "mais", "mesmo",
    ]
    private static let ordinals: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta", "sexto", "sexta", "setimo", "setima",
        "oitavo", "oitava", "nono", "nona", "decimo", "decima", "ultimo", "ultima", "penultimo", "penultima", "first", "second", "third", "fourth", "fifth", "sixth",
        "seventh", "eighth", "ninth", "tenth", "last",
    ]
    private static let played: Set<String> = [
        "video", "videos", "clipe", "clip", "musica", "cancao", "song", "movie", "filme", "trailer", "episodio", "episode", "reel", "reels", "short", "live", "playlist",
    ]
    private static let kinds: Set<String> = played.union([
        "link", "item", "resultado", "result", "opcao", "option", "botao", "button", "post", "publicacao", "postagem", "tweet", "foto", "photo", "imagem", "image", "picture",
        "noticia", "materia", "artigo", "reportagem", "article", "story", "news", "produto", "product", "card", "anuncio", "comentario", "comment", "thread", "topico",
        "one", "thing", "nome", "name", "coisa", "negocio", "menu", "icone", "icon", "capa", "miniatura", "thumbnail", "email", "mensagem", "message", "conversa", "chat",
    ])
    /// One of many, whichever: it may have to be looked for.
    private static let anyOne: Set<String> = ["um", "uma", "uns", "umas", "algum", "alguma", "alguns", "algumas", "qualquer", "outro", "outra", "some", "any", "an", "another", "something", "algo"]
    /// Words that ask for another place, or for what is not on a page.
    private static let elsewhere: Set<String> = [
        "aba", "abas", "guia", "guias", "janela", "tab", "tabs", "window", "site", "app", "aplicativo", "programa", "endereco", "address", "url", "google", "internet", "web",
        "navegador", "browser", "arquivo", "pasta", "file", "folder", "pesquisa", "busca", "search",
    ]
    private static let prepositions: Set<String> = ["no", "na", "pelo", "pela", "on", "in", "at"]
    private static let toAPlace: Set<String> = prepositions.union(["nos", "nas", "em", "num", "numa", "nesse", "nessa", "neste", "nesta", "naquele", "naquela", "from"])
    /// Not the one there, or theirs: "outra loja", "o meu e-mail".
    private static let ofAnother: Set<String> = [
        "outro", "outra", "outros", "outras", "other", "another", "meu", "minha", "meus", "minhas", "nosso", "nossa", "nossos", "nossas", "my", "our",
    ]
    /// Things that are somebody's, by the lines of a row that say whose: a conversation by its first, a message by who sent it and what it is
    /// about. No row says whose a photo is.
    private static let linesOfARow: [String: Int] = ["conversa": 1, "chat": 1, "mensagem": 2, "message": 2, "email": 2, "foto": 0, "photo": 0, "imagem": 0, "image": 0, "picture": 0]
}
