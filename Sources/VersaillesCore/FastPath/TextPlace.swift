import Foundation

/// A new item that a request wants a text in, said by the place it goes: "escreve um poema nas notas", "faz uma lista de compras
/// no bloco de notas", "write a poem in Pages", "escreve uma carta num documento", "anota nas notas: comprar pão".
///
/// "Na nota", "nessa nota" and "aqui" are what the person has open, and none of this (`WritingRequest.Place`). "Nas notas da
/// reunião" names one that exists.
public struct TextPlace: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// As it was said.
        case words(String)
        /// Still to be written: the request, without the place and the title.
        case toWrite(String)
        /// The text the assistant has just written or shown: "escreva nas notas".
        case lastText
    }

    public var kind: NewItemKind
    /// The application the words name. Nil of "num documento", which any that makes one serves, and with none installed.
    public var application: FastPathApplication?
    /// How the request calls it, normalized: "notas". Empty of a new item, whatever is open: "cria uma nota com isso", "cria uma nota que diga X".
    public var name: String
    public var content: Content
    public var title: String?
    /// "Cria uma nota com isso" asks for the item, and the text is in the words after it: the request to put that one there, which says which
    /// one it is. Always for a new item, whatever is open.
    public var asPut: String?

    static let prepositions: Set<String> = ["em", "no", "na", "nos", "nas", "num", "numa", "in", "into", "on", "to"]
    fileprivate static let english: Set<String> = ["in", "into", "on", "to"]
    /// The place ends before one of these: "nas notas musicais" is no application.
    fileprivate static let goingOn: Set<String> = [
        "sobre", "falando", "contando", "dizendo", "com", "sem", "para", "pra", "pro", "em", "e", "que", "um", "uma", "uns", "umas", "por", "agora", "chamado",
        "chamada", "intitulado", "intitulada",
        "about", "telling", "saying", "with", "without", "for", "in", "and", "that", "a", "an", "some", "please", "now", "titled", "called", "named",
    ]
    /// It goes on with one of these: "nas notas da reunião".
    fileprivate static let ofSomething: Set<String> = ["de", "do", "da", "dos", "das", "of", "from"]
    fileprivate static let pointers: Set<String> = ["isso", "isto", "aquilo", "tudo", "it", "this", "that", "everything", "all"]
}

extension FastPathEngine {
    /// The installed application that `name` says, when it makes `kind`: "notas", "bloco de notas", "word". Normalized.
    func maker(named name: String, of kind: NewItemKind) -> FastPathApplication? {
        guard let appResolver else { return nil }
        if let called = appResolver.application(wholeNamed: name),
           ItemApplications.kinds(madeBy: called.bundleID, on: system).contains(kind) { return called }
        guard ItemApplications.kind(keptIn: name, on: system) == kind else { return nil }
        return ItemApplications.makers(of: kind, on: system).lazy.compactMap { appResolver.resolveExactApplication(named: $0) }.first
    }

    /// The new item `request` wants a text in; nil when it names no such place, when it asks for something else too, or when the
    /// text needs more than the words of the request, which only a model that reads the screen has.
    public func textPlace(in request: String) -> TextPlace? {
        let said = Self.withoutCourtesy(LiveSpeechTokens(withoutTheCall(request)))
        if let item = holding(said.words) ?? itemWithItsWords(request) { return item }
        for start in said.words.indices where TextPlace.prepositions.contains(said.words[start]) {
            guard var place = named(in: said, at: start) else { continue }
            guard let content = noted(said, around: start..<place.end) ?? dictated(said, around: start..<place.end)
                    ?? composed(said, around: start..<place.end, asks: request.contains("?")) else { continue }
            (place.found.content, place.found.title) = content
            return place.found
        }
        return nil
    }

    /// "Cria uma nota com isso", "abre um documento novo com esse poema", "create a note with that": the text there is, in an item of its own.
    private func holding(_ said: [String]) -> TextPlace? {
        let words = said.drop(while: NoteRequest.isLeadIn)
        guard let with = words.firstIndex(where: { ["com", "with"].contains($0) }), let item = NewItemRequest.match(words[..<with]), item.title == nil,
              ItemApplications.pagesOfText.contains(item.kind), with + 1 < words.endIndex,
              // "Cria uma nota com o título", with the title still to come.
              !NewItemRequest.titleIntroducers.contains(where: { words[with...].starts(with: $0.words) }) else { return nil }
        // What points at a text here does in "põe isso nas notas" too.
        let put = ["poe"] + words[(with + 1)...] + ["nas", "notas"]
        guard WritingRequest.read(put, afterText: true)?.kind == .put else { return nil }
        return TextPlace(kind: item.kind, name: "", content: .lastText, asPut: put.joined(separator: " "))
    }

    /// The same place for a text made from what the screen shows, which only the model that sees it writes: "resume essa página nas notas", "put a
    /// summary of this page in my notes". Nil of what is in the place itself: "resume a nota que está aberta nas notas".
    public func placeForWhatIsShown(in request: String) -> (kind: NewItemKind, name: String)? {
        let said = Self.withoutCourtesy(LiveSpeechTokens(withoutTheCall(request))), words = said.words
        for start in words.indices where TextPlace.prepositions.contains(words[start]) {
            guard let place = named(in: said, at: start), start == 0 || place.end == words.count,
                  WritingRequest.isMadeFromWhatIsShown(Array(words[..<start] + words[place.end...]), butNot: place.found.kind) else { continue }
            return (place.found.kind, place.found.name)
        }
        return nil
    }

    /// "Por favor" at the end is not of what is to be kept.
    static func withoutCourtesy(_ said: LiveSpeechTokens) -> LiveSpeechTokens {
        guard let courtesy = [["por", "favor"], ["please"]].first(where: { Array(said.words.suffix($0.count)) == $0 }),
              said.words.count > courtesy.count else { return said }
        return LiveSpeechTokens(said.text(of: 0..<(said.words.count - courtesy.count)))
    }

    /// "Nas notas", "no meu bloco de notas", "in Pages", "num documento": the words from `start` that name a place.
    func named(in said: LiveSpeechTokens, at start: Int) -> (found: TextPlace, end: Int)? {
        let words = said.words
        var index = start + 1, isAnyOne = ["num", "numa"].contains(words[start])
        while index < words.count {
            if ["um", "uma", "an"].contains(words[index]) || words[index] == "a" && TextPlace.english.contains(words[start]) { isAnyOne = true }
            guard isAnyOne && ["um", "uma", "an", "a"].contains(words[index]) || CompoundRequest.placeDeterminers.contains(words[index]) else { break }
            index += 1
        }
        guard index < words.count else { return nil }
        for end in (index + 1...min(words.count, index + 4)).reversed() {
            let name = words[index..<end].joined(separator: " ")
            func found(_ kind: NewItemKind, _ application: FastPathApplication?) -> (TextPlace, Int) {
                (TextPlace(kind: kind, application: application, name: WritingRequest.keepers[name] ?? name, content: .lastText), end)
            }
            if isAnyOne {
                if let item = NewItemRequest.items.first(where: { $0.words == Array(words[index..<end]) }), ItemApplications.pagesOfText.contains(item.kind) {
                    return found(item.kind, nil)
                }
            } else if let kind = ItemApplications.kind(keptIn: name, on: system) {
                return found(kind, maker(named: name, of: kind))
            } else if let made = [NewItemKind.note, .document].lazy.compactMap({ kind in self.maker(named: name, of: kind).map { (kind, $0) } }).first {
                return found(made.0, made.1)
            }
        }
        return nil
    }

    /// "Anota nas notas: comprar pão", "anota comprar pão nas notas", "write this down in my notes: call the bank".
    private func noted(_ said: LiveSpeechTokens, around place: Range<Int>) -> (TextPlace.Content, String?)? {
        let words = said.words
        guard NoteRequest.reading(said.text) == .somewhere, let start = NoteRequest.start(in: words), start <= place.lowerBound else { return nil }
        let isIntroduced = said.tokens[place.upperBound - 1].punctuationAfter
        var kept = start..<place.lowerBound
        if start == place.lowerBound {
            kept = place.upperBound..<words.count
            guard let next = words[kept].first, isIntroduced || !TextPlace.ofSomething.contains(next) else { return nil }
            if !isIntroduced, NoteRequest.opensWhatIsKept(next) { kept = (kept.lowerBound + 1)..<kept.upperBound }
        } else if place.upperBound != words.count {
            return nil
        }
        guard !words[kept].allSatisfy(TextPlace.pointers.contains) else { return nil }
        // "Anota nas notas quanto custa a obra" asks for the answer, which is on the screen.
        if !isIntroduced, WritingRequest.asksForAnAnswer(["anota"] + (start == place.lowerBound ? words[place.upperBound...] : words[kept])) { return nil }
        // "Anota nas notas uma lista de presentes" asks for the list.
        if !isIntroduced, WrittenComposition.isComposition(words[kept].joined(separator: " ")) {
            guard WritingRequest.read(["escreve"] + words[kept], afterText: false)?.isWhole == true else { return nil }
            return (.toWrite(said.text(of: 0..<start) + " " + said.text(of: kept)), nil)
        }
        return (.words(Self.kept(said, kept)), nil)
    }

    /// "Escreve nas notas: comprar pão": what comes after the colon is the text.
    private func dictated(_ said: LiveSpeechTokens, around place: Range<Int>) -> (TextPlace.Content, String?)? {
        let words = said.words
        guard place.lowerBound > 0, place.upperBound < words.count,
              CompoundRequest.textVerbs.union(FieldTypingRequest.puttingVerbs).contains(words[place.lowerBound - 1]),
              words[..<(place.lowerBound - 1)].allSatisfy(NoteRequest.isLeadIn),
              said.text[said.tokens[place.upperBound - 1].range.upperBound..<said.tokens[place.upperBound].range.lowerBound].contains(":") else { return nil }
        return (.words(Self.kept(said, place.upperBound..<words.count)), nil)
    }

    /// The words as they were said, without the stop a recognizer puts at the end of one sentence.
    static func kept(_ said: LiveSpeechTokens, _ range: Range<Int>) -> String {
        guard range.upperBound == said.tokens.count else { return said.text(of: range) }
        let text = said.text(from: range.lowerBound)
        return text.hasSuffix(".") && !text.dropLast().contains(where: ".!?\n".contains) ? String(text.dropLast()) : text
    }

    /// "Escreve um poema nas notas", "nas notas, faz uma lista de compras", "escreve um poema nas notas com o título Mar",
    /// "escreva nas notas".
    private func composed(_ said: LiveSpeechTokens, around place: Range<Int>, asks: Bool) -> (TextPlace.Content, String?)? {
        let words = said.words
        if place.upperBound < words.count, !said.tokens[place.upperBound - 1].punctuationAfter, place.lowerBound > 0 {
            guard TextPlace.goingOn.contains(words[place.upperBound])
                    || NewItemRequest.words(words, at: place.upperBound, are: ["de", "nome"]) else { return nil }
        }
        var before = 0..<place.lowerBound, after = place.upperBound..<words.count, title: String?
        for part in [before, after] {
            guard title == nil, let introduced = Self.title(in: words, within: part) else { continue }
            title = DirectWriteRequest.cleanTitle(said.text(of: introduced.title))
            if part == before { before = 0..<introduced.start } else { after = after.lowerBound..<introduced.start }
        }
        let rest = Array(words[before] + words[after])
        // "Cria uma nota nas notas" asks for the item itself, and is read with the others (`CompoundRequest`).
        if let kind = NewItemRequest.requestedKind(in: rest.joined(separator: " ")), kind != .message { return nil }
        guard let asked = WritingRequest.read(rest, afterText: false, asks: asks, isPlace: isApplicationOrSite), asked.kind != .put else {
            // Only the place was said, or "isso" with it.
            let whole = WritingRequest.read(words, afterText: true, asks: asks, isPlace: isApplicationOrSite)
            return whole?.kind == .put && title == nil ? (.lastText, nil) : nil
        }
        guard asked.kind == .compose, asked.isWhole, asked.place == nil else { return nil }
        let request = [before, after].filter { !$0.isEmpty }.map { said.text(of: $0) }.joined(separator: " ")
        return (.toWrite(request), title)
    }

    /// A title said with the text: "com o título Mar" anywhere, and "chamado Mar" only right after what the text is called or
    /// the place, since "uma carta para uma pessoa chamada Ana" gives none. "Uma lista com nome e telefone" gives none either.
    private static func title(in words: [String], within part: Range<Int>) -> (start: Int, title: Range<Int>)? {
        guard let found = NewItemRequest.title(in: words, within: part) else { return nil }
        let isUnmistakable = DirectWriteRequest.titleIntroducers.contains { NewItemRequest.words(words, at: found.start, are: $0) }
        let isCalled = ["chamado", "chamada", "called", "named"].contains(words[found.start]) || NewItemRequest.words(words, at: found.start, are: ["de", "nome"])
        let isOfTheText = found.start > 0 && (found.start == part.lowerBound || WritingRequest.isText(words[found.start - 1]))
        return isUnmistakable || isCalled && isOfTheText ? (found.start, found.title) : nil
    }
}
