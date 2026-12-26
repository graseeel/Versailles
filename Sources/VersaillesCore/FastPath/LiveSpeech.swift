import Foundation

/// A complete clause found in a growing speech transcript.
public struct LiveSpeechSegment: Hashable, Sendable {
    /// The clause as the recognizer wrote it (case, accents and punctuation kept).
    public var text: String
    /// Normalized words of the clause: its identity, robust to the recognizer re-punctuating or re-casing it.
    public var words: [String]

    public init(text: String) {
        self.text = text
        self.words = LiveSpeechTokens(text).words
    }

    init(text: String, words: [String]) {
        self.text = text
        self.words = words
    }
}

/// One word of a transcript: its normalized form, where it sits in the original text, and whether a
/// punctuation mark (`, ; . ! ? :`) follows it.
struct LiveSpeechToken: Sendable {
    var word: String
    var range: Range<String.Index>
    var punctuationAfter: Bool
}

/// Word tokens of a transcript, tokenized the same way for partials, clauses and finals so their
/// identities always compare equal.
struct LiveSpeechTokens: Sendable {
    let text: String
    let tokens: [LiveSpeechToken]

    var words: [String] { tokens.map(\.word) }

    init(_ text: String) {
        self.text = text
        var tokens: [LiveSpeechToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard text[index].isLetter || text[index].isNumber else {
                if ",;.!?:".contains(text[index]), !tokens.isEmpty { tokens[tokens.count - 1].punctuationAfter = true }
                index = text.index(after: index)
                continue
            }
            let start = index
            while index < text.endIndex, text[index].isLetter || text[index].isNumber {
                index = text.index(after: index)
            }
            let word = TextNormalizer.normalize(String(text[start..<index]))
            guard !word.isEmpty else { continue }
            tokens.append(LiveSpeechToken(word: word, range: start..<index, punctuationAfter: false))
        }
        self.tokens = tokens
    }

    /// The original text of `tokens[range]`, from its first word to its last, punctuation inside kept.
    func text(of range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        return String(text[tokens[range.lowerBound].range.lowerBound..<tokens[range.upperBound - 1].range.upperBound])
    }

    /// Word `index` continues a written address ("x.com"): a dot, and no space, joins it to the word before.
    func continuesAddress(_ index: Int) -> Bool {
        guard index > 0, index < tokens.count else { return false }
        let gap = text[tokens[index - 1].range.upperBound..<tokens[index].range.lowerBound]
        return gap == "."
    }

    /// The original text from word `index` to the end, trailing punctuation kept.
    func text(from index: Int) -> String {
        guard index < tokens.count else { return "" }
        return String(text[tokens[index].range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Cheap, deterministic segmentation for Apple Speech-style partials.
///
/// A clause is complete when the next one has visibly started: a new action verb after punctuation, after a
/// connector ("e", "depois", "and", "then"), or, for short-object commands ("abre as notas cria uma nova
/// nota"), right after the object. Apple's partials rarely carry commas, and the recognizer re-punctuates and
/// re-cases earlier words as it goes ("Abre as notas cria" → "Abre as notas, cria"), so progress is tracked
/// in normalized words, never in raw characters. After a free-text verb (write, type, fill, send) nothing is
/// split: the rest is that clause's content.
public struct LiveSpeechSegmenter: Sendable {
    public static let stabilityDelay: Duration = .milliseconds(300)
    /// No new word for this long is a pause, not the gap between two bursts of partials (Apple sends one about
    /// every 0.96 s while someone speaks, measured 20/12/2026): a new note/window/tab said last may run.
    public static let pauseDelay: Duration = .milliseconds(1200)

    /// Words that join two clauses ("abre as notas e cria…"), normalized.
    public static let connectors: Set<String> = ["e", "and", "depois", "entao", "ai", "then"]
    static let actionVerbs: Set<String> = Set<String>([
        "abre", "abra", "abrir", "open", "cria", "crie", "criar", "create", "pesquisa", "pesquise",
        "procura", "procure", "busca", "busque", "search", "digita", "digite", "escreve", "escreva",
        "type", "write", "preenche", "preencha", "fill", "envia", "envie", "send", "apaga", "apague",
        "delete", "compra", "compre", "buy", "fecha", "feche", "close", "toca", "toque", "play",
        "entra", "entre", "acessa", "acesse", "visit", "mostra", "mostre", "show", "coloca", "coloque",
        "manda", "mande",
    ]).union(screenVerbs)
    /// Scrolling, media and navigation ("rola pra baixo", "pausa o vídeo", "sai da tela cheia", "take me to X"):
    /// each starts a clause of its own, so it runs while the person goes on speaking.
    static let screenVerbs: Set<String> = [
        "rolar", "rola", "role", "desce", "desca", "sobe", "suba", "scroll", "pausa", "pause", "play",
        "continua", "continue", "entra", "enter", "sai", "saia", "exit", "pula", "pule", "skip", "vai", "go",
        "take",
    ]
    /// Stop words said inside a request ("rola pra baixo, para, rola pra cima"): each starts a clause of its own.
    /// "para" is also a preposition, so it opens one only where `startsStopClause` allows.
    static let stopVerbs: Set<String> = ["para", "pare", "stop", "halt", "cancela", "cancele", "cancel"]
    /// Words that repeat the scroll just made ("rola pra baixo, mais"; "scroll down, more, up").
    static let repeatWords: Set<String> = ["mais", "more", "up", "down"]
    /// Starts of a repeat clause with more than one word.
    static let repeatPhrases: [[String]] = [
        ["mais", "um", "pouco"], ["um", "pouco", "mais"], ["mais", "um", "pouquinho"], ["a", "bit", "more"],
        ["a", "little", "more"], ["some", "more"],
    ]
    /// Screen verbs that cut a clause with no punctuation only before a known screen command; the others
    /// ("play", "entra") always could.
    static let gatedScreenVerbs: Set<String> = screenVerbs.subtracting(["play", "entra"])
    /// Words that name the media a stop or a pause is about ("para o vídeo" pauses it, it is no stop).
    static let mediaNouns: Set<String> = ["video", "videos", "musica", "som", "audio", "podcast", "filme", "tudo"]
    static let scrollVerbs: Set<String> = ["rola", "rolar", "role", "scroll"]
    static let shortScrollVerbs: Set<String> = ["desce", "desca", "sobe", "suba"]
    static let scrollDirections: Set<String> = ["pra", "para", "baixo", "cima", "up", "down"]
    /// Verbs whose object is short (an app, a window, a site): the next imperative starts a new clause even
    /// without a comma or a connector.
    static let shortObjectVerbs: Set<String> = Set<String>([
        "abre", "abra", "abrir", "open", "cria", "crie", "criar", "create", "fecha", "feche", "close",
        "toca", "toque", "play", "entra", "entre", "acessa", "acesse", "visit", "mostra", "mostre", "show",
    ]).union(screenVerbs)
    /// Verbs whose object is free text: what follows is content, never a new clause.
    static let contentVerbs: Set<String> = [
        "digita", "digite", "escreve", "escreva", "type", "write", "preenche", "preencha", "fill",
        "envia", "envie", "send", "manda", "mande", "coloca", "coloque",
    ]
    /// Verbs that say nothing complete without what comes after them ("toca… Go Easy", "abre o… Spotify").
    static let objectVerbs: Set<String> = [
        "toca", "toque", "play", "abre", "abra", "abrir", "open", "mostra", "mostre", "show",
    ]
    /// Imperatives (not infinitives) that may start a clause with no connector before them.
    static let bareImperatives: Set<String> = actionVerbs.subtracting(["abrir", "criar", "rolar"])
        .union(["pare", "stop", "halt", "cancela", "cancele", "cancel"])
    /// Words after which a verb-looking word is a noun ("abre a busca", "abre o app de compra").
    static let nounMarkers: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "de", "do", "da", "dos", "das", "no", "na", "nos", "nas", "em",
        "para", "pra", "com", "the", "an", "to", "of", "my", "meu", "minha",
        // A relative clause ("o site que vai…") or a key named ("aperta enter") is no new command either.
        "que", "that", "which", "press", "aperta", "aperte", "tecla", "key",
    ]

    private var consumed: [String] = []
    private var lastTokens: LiveSpeechTokens?

    public init() {}

    /// Normalized words already emitted (connectors between clauses included).
    var consumedWords: [String] { consumed }

    /// Returns clauses completed since the previous partial. `remaining` is the unfinished tail.
    public mutating func ingest(_ partial: String) -> (ready: [LiveSpeechSegment], remaining: String) {
        let result = ingestTokens(partial)
        return (result.ready, result.tail?.text ?? "")
    }

    /// The tail is a clause too (e.g. "abre as notas" with nothing after it yet). Consume it after acting on it.
    mutating func consumeTail() {
        guard let lastTokens else { return }
        consumed = lastTokens.words
    }

    struct Ingested {
        var ready: [LiveSpeechSegment]
        var tail: LiveSpeechSegment?
        /// The recognizer rewrote words already emitted: nothing more is emitted until the final decides.
        var rewritten: Bool
    }

    mutating func ingestTokens(_ partial: String) -> Ingested {
        let tokens = LiveSpeechTokens(partial)
        let words = tokens.words
        guard words.count >= consumed.count, Array(words.prefix(consumed.count)) == consumed else {
            return Ingested(ready: [], tail: nil, rewritten: true)
        }
        lastTokens = tokens
        var ready: [LiveSpeechSegment] = []
        var start = consumed.count
        while true {
            while start < words.count, Self.connectors.contains(words[start]) { start += 1 }
            guard start < words.count, let boundary = boundary(in: tokens, clauseStart: start) else { break }
            ready.append(LiveSpeechSegment(text: tokens.text(of: start..<boundary.end),
                                           words: Array(words[start..<boundary.end])))
            start = boundary.next
            consumed = Array(words.prefix(start))
        }
        let tail: LiveSpeechSegment? = start < words.count
            ? LiveSpeechSegment(text: tokens.text(of: start..<words.count), words: Array(words[start...]))
            : nil
        return Ingested(ready: ready, tail: tail, rewritten: false)
    }

    private func boundary(in transcript: LiveSpeechTokens, clauseStart: Int) -> (end: Int, next: Int)? {
        let words = transcript.words
        let tokens = transcript.tokens
        let verb = words[clauseStart]
        // "escreve compre pão e abre..." is one thing to type: never cut free text.
        if Self.contentVerbs.contains(verb) { return nil }
        // Read up to each pause too: "can you cancel that, turn up the volume" cancels no "turn".
        let pauses = tokens.indices[clauseStart...].filter { tokens[$0].punctuationAfter }.map { $0 + 1 } + [words.count]
        if let stop = pauses.lazy.compactMap({ StopPhrases.lengthOfAStopAsked(Array(words[clauseStart..<$0])) }).first {
            return Self.orderAfterAStop(in: transcript, from: clauseStart + stop)
        }
        // "tela cheia pausa o vídeo", "stop scroll up", "more up": a clause that opens with a screen command, a
        // stop or a repeat cuts like one that opens with a verb, one word in.
        let opensWithCommand = MediaCommands.startsWithIntent(words: Array(words[clauseStart...]))
            || (Self.stopVerbs.contains(verb) && Self.startsStopClause(words, at: clauseStart))
            || Self.startsRepeat(words, at: clauseStart)
        let bareAllowed = Self.shortObjectVerbs.contains(verb) || opensWithCommand
        let minimumLength = opensWithCommand ? 1 : 2
        var index = clauseStart + 1
        while index < words.count {
            let word = words[index]
            if Self.connectors.contains(word), let verbIndex = verbIndex(in: words, after: index, clauseStart: clauseStart) {
                return (index, verbIndex)
            }
            if Self.opensClause(words, at: index, clauseStart: clauseStart), tokens[index - 1].punctuationAfter,
               !Self.isObject(words, at: index, clauseStart: clauseStart) {
                return (index, index)
            }
            // "abre o Safari e não rola pra baixo": after a "não" the verb starts nothing of its own.
            if DeniedOrder.opens(transcript.tokens, at: index - 1) {
                index += 1
                continue
            }
            // "vai pro x.com rola…": the "com" of an address is no preposition.
            if bareAllowed, index - clauseStart >= minimumLength,
               !Self.nounMarkers.contains(words[index - 1]) || transcript.continuesAddress(index - 1),
               (Self.bareImperatives.contains(word) && Self.cutsWithoutPunctuation(words, at: index))
                || (Self.startsRepeat(words, at: index)
                    && Self.isFinishedScroll(Array(words[clauseStart..<index]))) {
                return (index, index)
            }
            index += 1
        }
        return nil
    }

    /// "Pode cancelar abre o Safari", "chega de rolar, aumenta o volume": what is said to stop ends where an order begins,
    /// right after it or after a pause. Recognizers seldom write the comma.
    private static func orderAfterAStop(in transcript: LiveSpeechTokens, from start: Int) -> (end: Int, next: Int)? {
        let words = transcript.words
        let first = words[start...].firstIndex { !StopPhrases.onlyInsists($0) } ?? words.count
        let next = (first..<words.count).first { index in
            (index == first || transcript.tokens[index - 1].punctuationAfter || connectors.contains(words[index - 1]))
                && StopPhrases.opensWithAnOrder(Array(words[index...]))
        }
        guard let next, let last = words[..<next].lastIndex(where: { !connectors.contains($0) }) else { return nil }
        return (last + 1, next)
    }

    private static func startsRepeat(_ words: [String], at index: Int) -> Bool {
        repeatWords.contains(words[index]) || repeatPhrases.contains { words[index...].starts(with: $0) }
    }

    /// A scroll clause that says which way ("rola pra baixo", "scroll down"), or a repeat: "more" may follow it.
    private static func isFinishedScroll(_ before: [String]) -> Bool {
        guard let first = before.first else { return false }
        if before.count >= 2, scrollVerbs.contains(first), scrollDirections.contains(before[1]) { return true }
        return startsRepeat(before, at: 0)
    }

    /// Whether word `index` starts a clause after a comma or a connector: an action verb, a stop, or a repeat.
    private static func opensClause(_ words: [String], at index: Int, clauseStart: Int) -> Bool {
        let word = words[index]
        if actionVerbs.contains(word) { return true }
        if stopVerbs.contains(word) { return startsStopClause(words, at: index) }
        guard index > clauseStart else { return false }
        // "scroll, down" is one clause: a scroll verb alone is not a finished clause to repeat.
        let before = words[clauseStart..<index]
        if before.count == 1, let first = before.first, scrollVerbs.contains(first) { return false }
        if repeatWords.contains(word) { return true }
        return repeatPhrases.contains { words[index...].starts(with: $0) }
    }

    /// "para" alone, or before the media it pauses or a verb, is a stop; "para mim", "para o café" is not.
    static func startsStopClause(_ words: [String], at index: Int) -> Bool {
        guard words[index] == "para" else { return true }
        guard index + 1 < words.count else { return true }
        let next = words[index + 1]
        if mediaNouns.contains(next) || actionVerbs.contains(next) { return true }
        if ["o", "a", "os", "as"].contains(next), index + 2 < words.count, mediaNouns.contains(words[index + 2]) { return true }
        return false
    }

    /// A word that cuts a clause with no punctuation before it: the old verbs always; the screen verbs only when
    /// what follows is a known screen command ("show me what I should take" is no command to take anything).
    private static func cutsWithoutPunctuation(_ words: [String], at index: Int) -> Bool {
        let word = words[index]
        guard gatedScreenVerbs.contains(word) else { return true }
        let rest = Array(words[index...])
        if scrollVerbs.contains(word) { return rest.count >= 2 && scrollDirections.contains(rest[1]) }
        if shortScrollVerbs.contains(word) { return true }
        switch word {
        case "vai": return rest.count >= 3 && ["pro", "pra", "para", "ao", "a", "na", "no"].contains(rest[1])
        case "go": return rest.count >= 3 && rest[1] == "to"
        case "take": return rest.count >= 4 && rest[1] == "me" && rest[2] == "to"
        default: return MediaCommands.startsWithIntent(words: rest)
        }
    }

    /// "Toca. Go Easy": the recognizer writes a full stop at a pause, and the verb alone is still waiting for its
    /// object. A screen verb right after it is the start of a name, unless it reads as a command ("go to…").
    private static func isObject(_ words: [String], at index: Int, clauseStart: Int) -> Bool {
        index == clauseStart + 1 && objectVerbs.contains(words[clauseStart])
            && gatedScreenVerbs.contains(words[index]) && !cutsWithoutPunctuation(words, at: index)
    }

    /// The action verb after one or more connectors ("e cria", "e aí cria"), if the next word is one.
    private func verbIndex(in words: [String], after connector: Int, clauseStart: Int) -> Int? {
        var index = connector + 1
        while index < words.count, Self.connectors.contains(words[index]) { index += 1 }
        guard index < words.count, Self.opensClause(words, at: index, clauseStart: clauseStart) else { return nil }
        return index
    }

    /// Where the clause starting at word `start` ends, cut as `ingest` cuts a partial; the end of the text when
    /// nothing visibly starts after it.
    static func clauseEnd(in tokens: LiveSpeechTokens, from start: Int) -> Int {
        guard start < tokens.tokens.count else { return tokens.tokens.count }
        return LiveSpeechSegmenter().boundary(in: tokens, clauseStart: start)?.end
            ?? tokens.tokens.count
    }

    /// The unstabilized tail at release; empty when every clause was already emitted.
    public func finish(_ final: String) -> LiveSpeechSegment? {
        let tokens = LiveSpeechTokens(final)
        let words = tokens.words
        let start = words.count >= consumed.count && Array(words.prefix(consumed.count)) == consumed ? consumed.count : 0
        let text = tokens.text(from: start)
        return text.isEmpty ? nil : LiveSpeechSegment(text: text)
    }

    /// Normalized identity used to suppress a segment repeated by the final transcript.
    public static func identity(_ text: String) -> String {
        LiveSpeechTokens(text).words.joined(separator: " ")
    }
}

/// What a clause would do, for the logs and the pill (never the words themselves).
public enum LiveSpeechClauseKind: String, Hashable, Sendable {
    /// `newItem`: any other new item made with Command-N (a document, a message…).
    /// `scroll`: a local scroll. `screen`: a `ScreenIntent` (full screen, media, seek…). `navigation`: a
    /// navigation key with no modifier (arrows, page up/down, home/end, Escape).
    case open, newNote, newWindow, newTab, newItem, search, scroll, screen, navigation, other

    /// A new note, window, tab or other item, created with its shortcut in the app in front.
    public var createsItem: Bool { [.newNote, .newWindow, .newTab, .newItem].contains(self) }
}

/// Stable clauses ready to run while the shortcut remains held.
public struct LiveSpeechRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case immediate(Transcript)
        /// A clause the local path does not run alone: its own turn now (the session routes it, safety gate
        /// included), in the serial queue after the clauses before it, while the person goes on speaking.
        case clauseTurn(Transcript)
        case finalTurn(Transcript)
        /// A stop said while the shortcut is held ("para", "pare", "stop", "cancela", "pausa" alone; after a request, "pode
        /// cancelar" and "chega de rolar" too). The panel runs it at once, never behind the queue: it interrupts the turn
        /// running and drops the clauses emitted before it that have not started. The clauses after it run as usual.
        case stop(Transcript)
        case finalHandled
        case deferred(String)
        case corrected(alreadyActed: String, final: String)
    }

    public var kind: Kind
    public var detail: String
    public var clause: LiveSpeechClauseKind
    /// For an opening: the app opened. For a new note/window/tab: the app that must be in front, opened
    /// earlier by this same request.
    public var application: FastPathApplication?
    /// For a final turn: clauses already done while the person spoke and left out of it.
    public var skippedClauses: Int

    public init(kind: Kind, detail: String, clause: LiveSpeechClauseKind = .other,
                application: FastPathApplication? = nil, skippedClauses: Int = 0) {
        self.kind = kind
        self.detail = detail
        self.clause = clause
        self.application = application
        self.skippedClauses = skippedClauses
    }

    /// What an early clause did, in the person's terms ("Opened Notes"); nil when there is no short way to say it.
    public static func doneSummary(clause: LiveSpeechClauseKind, application: FastPathApplication?) -> String? {
        switch clause {
        case .open: application.map { localizedText("Abri \($0.displayName)", "Opened \($0.displayName)") }
        case .newNote: localizedText("Criei uma nova nota", "Created a new note")
        case .newWindow: localizedText("Abri uma nova janela", "Opened a new window")
        case .newTab: localizedText("Abri uma nova aba", "Opened a new tab")
        case .newItem: localizedText("Criei um item novo", "Created a new item")
        case .search: localizedText("Abri a busca", "Opened the search")
        case .scroll: localizedText("Rolei a página", "Scrolled the page")
        case .screen, .navigation, .other: nil
        }
    }

    /// A new note, window, tab or other item: it runs only with `application` in front.
    public var requiresFrontmostApplication: Bool {
        guard case .immediate = kind else { return false }
        return clause.createsItem
    }

    /// Creating an item or writing happens in the app the clause before it named ("Abre as notas. Cria uma nova
    /// nota"): with that clause set aside, running this one alone would act on whatever app is in front.
    public var dependsOnThePreviousClause: Bool {
        if clause.createsItem { return true }
        switch kind {
        case let .immediate(transcript), let .clauseTurn(transcript), let .finalTurn(transcript):
            let opening = LiveSpeechTokens(transcript.text).words.first { !LiveSpeechSegmenter.connectors.contains($0) }
            return opening.map { Self.createVerbs.contains($0) || DirectWriteRequest.writeVerbs.contains($0) } ?? false
        case .deferred, .finalHandled, .corrected, .stop:
            return false
        }
    }

    private static let createVerbs: Set<String> = ["cria", "crie", "criar", "create"]
}

/// First-person verbs the on-device recognizer writes for a spoken imperative ("Abro as notas. Crio uma nota.
/// E escrevo um resumo", field test of 21/12/2026, 15h25), turned back into the imperative
/// at the start of a clause. Nobody gives the assistant a command in the first person, so at a clause start
/// these words are the request; anywhere else they are left alone.
public enum SpokenImperatives {
    static let firstPerson: [String: String] = [
        "abro": "abre", "crio": "cria", "escrevo": "escreve", "fecho": "fecha", "clico": "clica",
        "digito": "digita", "coloco": "coloca", "pesquiso": "pesquisa", "procuro": "procura", "busco": "busca",
        "toco": "toca", "aperto": "aperta", "mando": "manda", "envio": "envia", "copio": "copia",
        "entro": "entra", "acesso": "acessa", "pauso": "pausa", "preencho": "preenche", "apago": "apaga",
    ]
    /// Words after which a new clause starts ("…, e escrevo…", "…, depois abro…").
    static let clauseOpeners: Set<String> = LiveSpeechSegmenter.connectors.union(["agora", "por", "favor", "pode"])

    /// Whether `word` (normalized) is "abre" with its ending heard as another: "abriu", "abreu", "abri", "abro". Some are
    /// ordinary words, so the caller also needs a name that can be opened after it. "Abril" is the month: a title.
    static func soundsLikeOpen(_ word: String) -> Bool {
        word.hasPrefix("abr") && (4...5).contains(word.count) && !["abre", "abra", "abrir", "abril"].contains(word)
    }

    /// `text` with each first-person verb that opens a clause (the first word, a word after punctuation or after a
    /// connector) written as the imperative, in the case the recognizer wrote it. Everything else is kept as is.
    public static func canonical(_ text: String) -> String {
        let tokens = LiveSpeechTokens(text)
        var result = ""
        var cursor = text.startIndex
        for (index, token) in tokens.tokens.enumerated() {
            guard let imperative = firstPerson[token.word] else { continue }
            let opens = index == 0 || tokens.tokens[index - 1].punctuationAfter
                || clauseOpeners.contains(tokens.tokens[index - 1].word)
            guard opens else { continue }
            result += text[cursor..<token.range.lowerBound]
            result += text[token.range].first?.isUppercase == true
                ? imperative.prefix(1).uppercased() + imperative.dropFirst() : imperative
            cursor = token.range.upperBound
        }
        result += text[cursor...]
        return result
    }
}

/// Reconciles partial clauses with the recognizer's final correction.
///
/// While the shortcut is held, a clause runs at once when the local path resolves it alone and it is harmless:
/// opening an installed app named exactly (low risk), a new note/window/tab (`Cmd+N`/`Cmd+T`) in the app this
/// same request opened, a web search, a scroll, a screen command (`ScreenIntent`, the continuous scroll aside)
/// or a navigation key. Any other clause becomes a turn of its own (`clauseTurn`): the session routes it with
/// its safety gate, after the clauses before it and on the screen they left, and it holds back none of the
/// clauses after it. Only a site clause that the rest of the request goes on with, a continuous scroll, a clause
/// the grammar does not read as a request by itself ("do começo"), or one the panel could not run, waits for the
/// release with everything after it, and the final turn reads them together. The final transcript is
/// then cut after what already ran; when it contradicts a clause that ran, nothing more runs (`corrected`).
public struct LiveSpeechCoordinator: Sendable {
    private struct Acted: Sendable {
        var segment: LiveSpeechSegment
        var clause: LiveSpeechClauseKind
        var transcriptID: UUID
        /// What it did: the final may write the clause with other words and still ask for this. Both nil for a
        /// clause turn for the model.
        var action: Action?
        var intent: ScreenIntent?
        var application: FastPathApplication?
        /// The local action line before it ran ("desce mais" reads it).
        var lineBefore: String?
        /// Set for a stop.
        var stop: Stop?
    }

    private struct Stop: Sendable {
        /// Its words, with what the person said more of it after the pause: "chega… de rolar".
        var words: [String]
        /// Whether there was something to stop.
        var hadWork: Bool
    }

    /// What the local path makes of one clause.
    struct Reading {
        var kind: LiveSpeechClauseKind
        var action: Action?
        var intent: ScreenIntent?
        /// The clause is a stop phrase ("para", "pare", "stop"), not a pause of the media.
        var isStop = false
        /// The grammar does not read the clause as a request by itself ("do começo", "o volume tá muito alto").
        var isUnread = false
        /// It would run as a turn of the session, not on the local path.
        var isForTheSession: Bool { action == nil && intent == nil && !isStop && !isUnread }
        /// It only moves or plays, and the opposite request takes it back: scrolling, the top or the end, seeking,
        /// playing and pausing, full screen. Escape is not one: it may close something.
        var isReversible: Bool {
            guard !isStop, !isUnread else { return false }
            if let intent {
                return switch intent {
                case .fullScreen, .seek, .seekTo, .skip, .volume, .mute: true
                // "próximo" alone may be the start of anything, and a step back is not always the step undone.
                case let .media(command): command != .next && command != .previous
                // Half a name ("aba do You") would pick another tab: it waits for the pause.
                // "Coloca legenda" may go on: "… em inglês".
                case .captions, .leaveMedia, .scrollContinuously, .tab, .closeTab, .close, .item: false
                }
            }
            return switch action {
            case .scroll: true
            case let .press(combo):
                combo.modifiers.isEmpty && combo.key != "escape" && LiveSpeechCoordinator.navigationKeys.contains(combo.key)
            default: false
            }
        }
    }

    /// Words after an action that already ran, which ask for nothing more: "… um pouco", "… devagar", "… por favor".
    static let softWords: Set<String> = [
        "um", "pouco", "pouquinho", "devagar", "devagarinho", "por", "favor", "please", "a", "bit", "little",
        "slowly", "ai", "ja", "agora", "now", "obrigado", "obrigada", "thanks",
    ]
    private static let correctionWords: Set<String> = ["nao", "no", "minto", "alias", "ops", "desculpa", "actually"]
    /// "rola para baixo… até o fim", "… não, para cima": how what completes a scroll begins.
    private static let completionStarts: [[String]] = [
        ["ate"], ["to"], ["all", "the", "way"], ["para", "baixo"], ["para", "cima"], ["pra", "baixo"],
        ["pra", "cima"], ["pro", "baixo"], ["pro", "alto"], ["up"], ["down"], ["abaixo"], ["acima"],
    ]

    /// The provider of a clause that runs while the person still speaks; the final keeps its recognizer's.
    public static let clauseProviderID = "live-speech"

    /// Keys that only move around: harmless to press at once, never typing into a field.
    static let navigationKeys: Set<String> = ["escape", "home", "end", "page-up", "page-down", "up", "down", "left", "right"]

    /// Imperatives the local grammar does not take yet, said the way people say them ("crie uma nova nota").
    /// Only an early clause is rewritten, and only its first word, so the session's local path runs it.
    static let canonicalVerbs: [String: String] = ["crie": "cria", "feche": "fecha", "entre": "entra"]

    private var segmenter = LiveSpeechSegmenter()
    private var lastPartial = ""
    private var lastChange: ContinuousClock.Instant?
    /// When the first of the words not handed over yet was heard.
    private var wordsSince: ContinuousClock.Instant?
    /// The recognizer says the person paused after `lastPartial` (`Transcript.endsSegment`): it is stable already.
    private var segmentEnded = false
    /// They paused after `lastPartial` and are talking again, with the new words not read yet: a clause that waits for
    /// a pause does not run on the words from before it.
    private var speaksAgain = false
    private var acted: [Acted] = []
    private var openedApplication: FastPathApplication?
    /// The last local action that ran early, as a line: "desce mais" after a scroll goes on with it.
    private var lastLocalActionLine: String? {
        get { saidActionLine ?? recentLine?() }
        set { saidActionLine = newValue }
    }
    private var saidActionLine: String?
    /// What the request before this utterance left (`FollowUpRequest`): "mais 10" may be all that is said.
    private let recentLine: (@Sendable () -> String?)?
    private var hasDeferred = false
    private var finished = false
    private var finalTranscript: Transcript?
    /// Where the utterance came from, as its transcripts say; the clauses cut from it carry the same.
    private var source = Source(origin: .openMicrophone)
    private let fastPath: FastPathEngine
    private let applicationNames: (@Sendable () -> [String])?
    private let createsAfterPause: Bool
    private let now: @Sendable () -> ContinuousClock.Instant
    /// The date at one moment of that clock: a clause is dated by it.
    private let start: (date: Date, instant: ContinuousClock.Instant)
    /// Tests only: decides a clause before the grammar does (nil lets the grammar decide).
    private let decide: (@Sendable (Transcript, String?) -> FastPathDecision?)?

    /// `applicationNames`: installed app names, local only. With them, an opening runs as soon as its app name
    /// is stable and no other app's name continues it ("abre as notas" before the person says what comes next).
    /// Without them, an opening waits for the next clause to start.
    ///
    /// `createsAfterPause`: a new note/window/tab said last runs after a pause, before anything follows it.
    public init(
        fastPath: FastPathEngine = FastPathEngine(),
        applicationNames: (@Sendable () -> [String])? = nil,
        createsAfterPause: Bool = true,
        recentLine: (@Sendable () -> String?)? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.init(fastPath: fastPath, applicationNames: applicationNames, createsAfterPause: createsAfterPause,
                  recentLine: recentLine, now: now, decide: nil)
    }

    init(
        fastPath: FastPathEngine = FastPathEngine(),
        applicationNames: (@Sendable () -> [String])? = nil,
        createsAfterPause: Bool = true,
        recentLine: (@Sendable () -> String?)? = nil,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        decide: (@Sendable (Transcript, String?) -> FastPathDecision?)?
    ) {
        self.fastPath = fastPath
        self.applicationNames = applicationNames
        self.createsAfterPause = createsAfterPause
        self.recentLine = recentLine
        self.now = now
        start = (Date(), now())
        self.decide = decide
    }

    /// Clauses that already ran while the person was speaking.
    public var actedCount: Int { acted.count }

    /// Whether `request` is a command of this utterance, handed over before its final.
    public func handedOver(_ request: LiveSpeechRequest) -> Bool {
        switch request.kind {
        case let .immediate(clause), let .clauseTurn(clause): acted.contains { $0.transcriptID == clause.id }
        case .deferred, .finalTurn, .finalHandled, .corrected, .stop: false
        }
    }

    /// Whether a request said before this utterance runs or waits its turn, as in an open conversation. The caller says it
    /// before the words and before each poll.
    public var hasRequestRunning = false

    /// Something was handed over already, so "pode cancelar" and "chega de rolar" are about it.
    private var hasWork: Bool { hasRequestRunning || acted.contains { $0.stop == nil } }

    /// Records a changed partial; only `poll` may dispatch its completed clauses: after 300 ms, or at once when the
    /// partial says the person paused.
    ///
    /// Partials and the final are read with the recognizer's first-person verbs at the start of a clause
    /// turned into the imperative (`SpokenImperatives`), so "Abro as notas, crio uma nova nota" is read as the
    /// request it is, the same way in every partial and in the final.
    public mutating func ingest(_ transcript: Transcript) -> [LiveSpeechRequest] {
        guard !finished else { return [] }
        source = Source(origin: transcript.origin, conversation: transcript.conversation, locale: transcript.locale,
                        isJudgedRequest: transcript.isJudgedRequest, measured: transcript.measured)
        var transcript = transcript
        transcript.text = SpokenImperatives.canonical(transcript.text)
        if transcript.isFinal { return finish(transcript) }
        if transcript.text != lastPartial {
            lastPartial = transcript.text
            lastChange = now()
            speaksAgain = false
            if wordsSince == nil, LiveSpeechTokens(lastPartial).words.count > segmenter.consumedWords.count { wordsSince = lastChange }
        } else if transcript.endsSegment, speaksAgain {
            // What came back was no word (a cough, a door): the pause counts from here.
            lastChange = now()
            speaksAgain = false
        } else if segmentEnded, !transcript.endsSegment {
            speaksAgain = true
        }
        segmentEnded = transcript.endsSegment
        return []
    }

    /// Emits completed clauses only after the same partial stayed unchanged for 300 ms, or once the recognizer said
    /// the person paused. A request that something may still complete waits for a longer pause either way.
    public mutating func poll() -> [LiveSpeechRequest] {
        guard !finished, let lastChange,
              segmentEnded || lastChange.duration(to: now()) >= LiveSpeechSegmenter.stabilityDelay else { return [] }
        let unread = segmenter
        source.said = (date(of: wordsSince ?? lastChange), date(of: now()))
        let ingested = segmenter.ingestTokens(lastPartial)
        let paused = createsAfterPause && !speaksAgain
            && lastChange.duration(to: now()) >= LiveSpeechSegmenter.pauseDelay
        if !paused, let tail = ingested.tail, classify(tail.text, lastActionLine: lastLocalActionLine).isStop,
           ingested.ready.contains(where: { classify($0.text, lastActionLine: lastLocalActionLine).isForTheSession }) {
            // "organiza os compromissos, cancela": the stop is only certain after a longer pause ("para… o vídeo"),
            // and the request it takes back must not start meanwhile. With both read together, the stop drops it.
            segmenter = unread
            return []
        }
        var requests: [LiveSpeechRequest] = []
        for (index, segment) in ingested.ready.enumerated() {
            let next = index + 1 < ingested.ready.count ? ingested.ready[index + 1] : ingested.tail
            if !hasDeferred, asksForNothingMore(segment.words) {
                // Kept as done, or the final's cut would take these words for a change.
                acted.append(Acted(segment: segment, clause: .other, transcriptID: UUID(), action: nil, intent: nil,
                                   lineBefore: lastLocalActionLine))
                continue
            }
            if !hasDeferred, let stop = acted.last?.stop, saysMore(of: stop, segment.words) {
                acted.append(Acted(segment: segment, clause: .other, transcriptID: UUID(), lineBefore: lastLocalActionLine,
                                   stop: Stop(words: stop.words + segment.words, hadWork: stop.hadWork)))
                continue
            }
            requests.append(request(for: completed(segment) ?? segment, next: next))
        }
        if let tail = ingested.tail, acted.last?.stop.map({ saysMore(of: $0, tail.words) }) != true {
            let opening: LiveSpeechRequest? = hasDeferred || stopsTheWork(tail)
                ? (paused ? pausedStop(tail) : nil)
                : completed(tail).flatMap { immediate($0, clause: classify($0.text, lastActionLine: lastLocalActionLine)) }
                    ?? stableTailOpening(tail, paused: paused) ?? reversibleTailClause(tail)
                    ?? (segmentEnded ? fullScreenTailClause(tail) : nil)
                    ?? (paused ? pausedTailClause(tail) : nil)
            if let opening {
                segmenter.consumeTail()
                requests.append(opening)
            }
        }
        let read = segmenter.consumedWords.count
        if read != unread.consumedWords.count { wordsSince = LiveSpeechTokens(lastPartial).words.count > read ? lastChange : nil }
        return requests
    }

    /// The requests in `partial`, after which the person paused.
    mutating func atThePause(_ partial: Transcript) -> [LiveSpeechRequest] {
        var partial = partial
        partial.endsSegment = true
        return ingest(partial) + poll()
    }

    /// Every word of the last partial was handed over.
    var hasReadEverything: Bool { segmenter.consumedWords.count == LiveSpeechTokens(lastPartial).words.count }

    private func date(of instant: ContinuousClock.Instant) -> Date {
        start.date.addingTimeInterval(start.instant.duration(to: instant) / .seconds(1))
    }

    /// The panel could not run `request` (its app never came to the front), or the session set a clause turn
    /// aside without doing anything and the next clause depends on it: it and every clause after it go to the final turn
    /// instead, which reads them whole, with what was said around them. When the final already arrived, returns
    /// its requests recomputed, to replace the ones that assumed `request` ran.
    @discardableResult
    public mutating func revoke(_ request: LiveSpeechRequest) -> [LiveSpeechRequest]? {
        let transcript: Transcript
        switch request.kind {
        case let .immediate(ran), let .clauseTurn(ran): transcript = ran
        default: return nil
        }
        if let index = acted.lastIndex(where: { $0.transcriptID == transcript.id }) {
            acted.removeSubrange(index...)
        }
        hasDeferred = true
        return finalTranscript.map { finalRequests(for: $0) }
    }

    private mutating func request(for segment: LiveSpeechSegment, next: LiveSpeechSegment? = nil) -> LiveSpeechRequest {
        let clause = classify(segment.text, lastActionLine: lastLocalActionLine)
        // A stop never waits: not behind a clause held for the release, not behind the queue.
        if clause.isStop || stopsTheWork(segment) { return stopRequest(segment) }
        if hasDeferred {
            // The planner needs the screen left by the previous turn. Queue this clause until release;
            // the serial controller then runs it in order with the normal safety checks.
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: localizedText("Na fila para o fim da fala", "Queued until you finish speaking"), clause: clause.kind)
        }
        if Self.closesOrDeletes(segment, clause: clause, on: fastPath.system) {
            // "fecha a janela… não, cancela": what it does is not undone by the words that take it back, so it never
            // runs before the final, which reads both.
            hasDeferred = true
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: localizedText("Aguardando o fim da fala", "Waiting for you to finish speaking"), clause: clause.kind)
        }
        if clause.kind == .search, siteClauseWaits(for: next) {
            // The page must open in the app this request opened, or what comes next ("e coloca X") is part of
            // the same request to the site: only the whole request, read after the release from the opening on,
            // does that. Run early, this clause would open the home page in the default browser.
            hasDeferred = true
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: localizedText("Aguardando o fim da fala", "Waiting for you to finish speaking"), clause: .search)
        }
        if clause.isUnread {
            // Alone it may be half of what is being said ("do começo"), and as a turn of its own it would become a
            // request the person never made. It waits, and the final turn reads it with what follows.
            hasDeferred = true
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: localizedText("Aguardando o fim da fala", "Waiting for you to finish speaking"), clause: clause.kind)
        }
        if case .scrollContinuously? = clause.intent {
            // A loop until "pare" would hold the queue, and the microphone, while the person still speaks: it
            // and what follows wait for the release.
            hasDeferred = true
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: localizedText("Aguardando o fim da fala", "Waiting for you to finish speaking"), clause: .screen)
        }
        if let immediate = immediate(segment, clause: clause) { return immediate }
        // Risky or for the model, but a request by itself: a turn of its own, with the safety gate, after the ones before it.
        let transcript = Self.transcript(Self.canonical(segment.text), like: source)
        acted.append(Acted(segment: segment, clause: clause.kind, transcriptID: transcript.id, action: clause.action,
                           intent: clause.intent, lineBefore: lastLocalActionLine))
        return LiveSpeechRequest(kind: .clauseTurn(transcript), detail: localizedText("Fazendo este trecho", "Doing this part"), clause: clause.kind)
    }

    /// Closing a tab, a window or an app, leaving it, deleting, or cancelling something: by the shortcut the grammar
    /// reads in the clause, or by its verb, whoever would run it. Leaving full screen is none of these.
    private static func closesOrDeletes(_ segment: LiveSpeechSegment, clause: Reading, on system: HostSystem) -> Bool {
        if case let .press(combo)? = clause.action {
            if combo.modifiers.contains(.command), ["w", "q"].contains(combo.key) { return true }
            if ["delete", "backspace", "forward-delete"].contains(combo.key) { return true }
        }
        if case .closeTab? = clause.intent { return true }
        if case .close? = clause.intent { return true }
        guard clause.intent == nil, clause.kind != .navigation else { return false }
        let words = TextNormalizer.words(FastPathEngine.stripRequestLeadIns(TextNormalizer.normalize(canonical(segment.text))))
        guard let verb = words.first else { return false }
        // "aperta command q. Não": the grammar no longer reads the shortcut, and it is still the one asked for.
        return closingVerbs.contains(verb) || StopPhrases.cancelsSomethingElse(words)
            || StopPhrases.isRequestAtRest(normalized: TextNormalizer.normalize(segment.text), config: .default)
            || (pressVerbs.contains(verb) && words.contains { ["w", "q", "delete", "backspace"].contains($0) || system == .windows && ["d", "del", "f4"].contains($0) })
    }

    private static let pressVerbs: Set<String> = ["aperta", "aperte", "pressiona", "pressione", "press", "hit"]
    private static let closingVerbs = ActionVerbs.close.union(ActionVerbs.quit).union(ActionVerbs.delete).union(ActionVerbs.empty)

    /// "Pode cancelar", "chega de rolar", "chega mais perto": with nothing asked before they are a request, and wait for the
    /// final. Never "cancela a reunião", which names what to cancel.
    private func stopsTheWork(_ segment: LiveSpeechSegment) -> Bool {
        hasWork && StopPhrases.isRequestAtRest(normalized: TextNormalizer.normalize(segment.text), config: .default)
    }

    /// "Chega… de rolar", "chega… já entendi": the pause made a stop of the first word, and `words` only say more of it.
    private func saysMore(of stop: Stop, _ words: [String]) -> Bool {
        StopPhrases.saysMoreOfAStop(stop.words, words, stoppedSomething: stop.hadWork, config: .default)
    }

    /// A stop clause as a request of its own. It counts as done for the final's cut, except after a clause held for
    /// the release: the final then starts at that clause and carries the stop in its own words.
    private mutating func stopRequest(_ segment: LiveSpeechSegment) -> LiveSpeechRequest {
        let transcript = Self.transcript(Self.canonical(segment.text), like: source)
        if !hasDeferred {
            acted.append(Acted(segment: segment, clause: .other, transcriptID: transcript.id, action: nil, intent: nil,
                               lineBefore: lastLocalActionLine, stop: Stop(words: segment.words, hadWork: hasWork)))
        }
        return LiveSpeechRequest(kind: .stop(transcript), detail: localizedText("Parando", "Stopping"), clause: .other)
    }

    private mutating func immediate(_ segment: LiveSpeechSegment, clause: Reading) -> LiveSpeechRequest? {
        let transcript = Self.transcript(Self.canonical(segment.text), like: source)
        guard let action = clause.action else {
            // A screen command is resolved on the screen without a model; the continuous scroll never runs early.
            guard let intent = clause.intent, !intent.isContinuous else { return nil }
            acted.append(Acted(segment: segment, clause: .screen, transcriptID: transcript.id, intent: intent,
                               lineBefore: lastLocalActionLine))
            // "avança 10 segundos, mais 10".
            if let line = FollowUpRequest.line(of: intent, saying: segment.text) { saidActionLine = line }
            return LiveSpeechRequest(kind: .immediate(transcript), detail: localizedText("Ajustando a tela", "Adjusting the screen"), clause: .screen)
        }
        switch action {
        case let .openApplication(name):
            // The grammar already resolved this complete clause, by ear if need be ("not ion" for "Notion"): the
            // name in the action is the app's own, which resolves exactly.
            guard let app = lowRiskApplication(named: name, action: action), app.displayName == name else { return nil }
            openedApplication = app
            acted.append(Acted(segment: segment, clause: .open, transcriptID: transcript.id, action: action, application: app,
                               lineBefore: lastLocalActionLine))
            return LiveSpeechRequest(kind: .immediate(transcript), detail: localizedText("Abrindo \(app.displayName)", "Opening \(app.displayName)"),
                                     clause: .open, application: app)
        // Both run in the session's turn, through its safety gate with the real target, like any early clause.
        // A scroll is low risk by the classifier's own table; a navigation key moves, never types.
        case let .press(combo) where combo.modifiers.isEmpty && Self.navigationKeys.contains(combo.key):
            return localAction(segment, action: action, transcript: transcript, clause: .navigation,
                               detail: localizedText("Apertando a tecla", "Pressing the key"))
        case .scroll:
            return localAction(segment, action: action, transcript: transcript, clause: .scroll, detail: localizedText("Rolando a página", "Scrolling the page"))
        case let .press(combo):
            // Only creation, never arbitrary shortcuts (send/delete/close/save are turns), and only in the app
            // this request opened: Cmd+N must never land in whatever happened to be in front.
            guard combo.modifiers == [.command], ["n", "t"].contains(combo.key),
                  let app = openedApplication else { return nil }
            acted.append(Acted(segment: segment, clause: clause.kind, transcriptID: transcript.id, action: action,
                               application: app, lineBefore: lastLocalActionLine))
            let detail = switch clause.kind {
            case .newTab: localizedText("Criando uma nova aba", "Creating a new tab")
            case .newItem: localizedText("Criando um item novo", "Creating a new item")
            default: localizedText("Criando uma nova nota ou janela", "Creating a new note or window")
            }
            return LiveSpeechRequest(kind: .immediate(transcript), detail: detail, clause: clause.kind, application: app)
        case let .openURL(url):
            guard ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            acted.append(Acted(segment: segment, clause: .search, transcriptID: transcript.id, action: action,
                               lineBefore: lastLocalActionLine))
            return LiveSpeechRequest(kind: .immediate(transcript), detail: localizedText("Abrindo a busca", "Opening the search"), clause: .search)
        default:
            return nil
        }
    }

    /// A scroll or a navigation key: it runs at once, and what follows ("desce mais") may go on with it.
    private mutating func localAction(_ segment: LiveSpeechSegment, action: Action, transcript: Transcript,
                                      clause: LiveSpeechClauseKind, detail: String) -> LiveSpeechRequest {
        acted.append(Acted(segment: segment, clause: clause, transcriptID: transcript.id, action: action,
                           lineBefore: lastLocalActionLine))
        if let line = try? action.line { lastLocalActionLine = line }
        return LiveSpeechRequest(kind: .immediate(transcript), detail: detail, clause: clause)
    }


    /// "abre as notas" with nothing after it yet: run it when the grammar resolved it to an installed app (the
    /// name as heard, or written the way a recognizer writes it) and no installed app's name continues it
    /// ("abre o Safari" waits: "Safari Technology Preview" might follow). A name of one or two letters waits for a
    /// longer pause: "abre o X" is also how "x ponto com" starts.
    private mutating func stableTailOpening(_ tail: LiveSpeechSegment, paused: Bool) -> LiveSpeechRequest? {
        guard let names = applicationNames?() else { return nil }
        let clause = classify(tail.text, lastActionLine: lastLocalActionLine)
        guard clause.kind == .open, case let .openApplication(name)? = clause.action,
              let app = lowRiskApplication(named: name, action: .openApplication(name: name)), app.displayName == name else { return nil }
        let spoken = Self.object(of: tail.words).joined(separator: " ")
        guard paused || spoken.count > 2 else { return nil }
        let probes = [spoken, LiveSpeechSegmenter.identity(app.displayName)]
        // The resolver knows which names count (a build folder's copy never continues the installed app's
        // name); without it, any installed name that goes on from the spoken one does.
        let answers = probes.compactMap { fastPath.isApplicationNameContinued($0) }
        let continued = answers.isEmpty
            ? names.contains { name in
                let normalized = LiveSpeechSegmenter.identity(name)
                return probes.contains { normalized.hasPrefix($0 + " ") }
            }
            : answers.contains(true)
        guard !continued else { return nil }
        return immediate(tail, clause: clause)
    }

    /// A stop said last, about what was asked before it or with a clause held for the release: it still runs after a pause.
    private mutating func pausedStop(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        stopsTheWork(tail) || classify(tail.text, lastActionLine: lastLocalActionLine).isStop ? stopRequest(tail) : nil
    }

    /// A request said last that runs as soon as its words hold still, whatever comes next: a pause, a scroll with its
    /// direction, the top or the end. Playing, seeking, full screen and "sobe" or "desce" alone wait for the person to
    /// stop: what follows asks for something else ("toca a música… Go Easy", "volta dez… segundos", "sobe… o arquivo").
    private mutating func reversibleTailClause(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        if acted.isEmpty, Self.isPlayerPause(tail.words) {
            // Read as a stop. With nothing of the assistant running it is for the player, and the session tells which.
            return immediate(tail, clause: Reading(kind: .screen, intent: .media(.pause)))
        }
        let clause = classify(tail.text, lastActionLine: lastLocalActionLine)
        guard clause.isReversible, Self.isWhole(clause, words: tail.words) else { return nil }
        return immediate(tail, clause: clause)
    }

    /// "tela cheia" waits for the recognizer's mark of a pause, not for the longer one.
    private mutating func fullScreenTailClause(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        let clause = classify(tail.text, lastActionLine: lastLocalActionLine)
        guard case .fullScreen? = clause.intent else { return nil }
        return immediate(tail, clause: clause)
    }

    private static func isWhole(_ clause: Reading, words: [String]) -> Bool {
        if case .media(.pause)? = clause.intent { return true }
        guard words.count > 1 else { return false }
        return switch clause.action {
        case .scroll: !directionWords.union(edgeWords).isDisjoint(with: words)
        case let .press(combo): ["home", "end"].contains(combo.key) && !edgeWords.isDisjoint(with: words)
        default: false
        }
    }

    private static let directionWords: Set<String> = ["baixo", "cima", "abaixo", "acima", "down", "up"]
    private static let edgeWords: Set<String> = [
        "topo", "fim", "final", "inicio", "comeco", "top", "bottom", "end", "beginning", "start",
    ]

    /// "pausa" alone, which names a player; "para" and "pare" may still become "para… o vídeo" or stop the assistant.
    private static func isPlayerPause(_ words: [String]) -> Bool {
        words.count == 1 && ["pausa", "pause"].contains(words[0])
    }

    /// The last action that ran early, when it was a reversible one.
    private var lastReversible: Acted? {
        guard let last = acted.last(where: { $0.action != nil || $0.intent != nil }),
              Reading(kind: last.clause, action: last.action, intent: last.intent).isReversible else { return nil }
        return last
    }

    private func asksForNothingMore(_ words: [String]) -> Bool {
        lastReversible != nil && !words.isEmpty && words.allSatisfy(Self.softWords.contains)
    }

    /// What `segment` asks for when it only completes the scroll that ran ("… até o fim", "… não, para cima"), as a
    /// request of its own; its words stay the ones said, for the final's cut. Nil when it is not such a completion.
    private func completed(_ segment: LiveSpeechSegment) -> LiveSpeechSegment? {
        // Words that are a request by themselves ("mais", "up") are left as they are.
        guard let last = lastReversible, case .scroll? = last.action,
              !classify(segment.text, lastActionLine: lastLocalActionLine).isReversible else { return nil }
        let tokens = LiveSpeechTokens(segment.text)
        var start = 0
        while start < tokens.words.count, Self.correctionWords.contains(tokens.words[start])
            || LiveSpeechSegmenter.connectors.contains(tokens.words[start]) { start += 1 }
        let rest = Array(tokens.words[start...])
        guard Self.completionStarts.contains(where: { rest.starts(with: $0) }) else { return nil }
        let verb = acted.contains { $0.segment.words.contains("scroll") } ? "scroll" : "rola"
        let text = verb + " " + tokens.text(from: start)
        guard classify(text, lastActionLine: lastLocalActionLine).isReversible else { return nil }
        return LiveSpeechSegment(text: text, words: segment.words)
    }

    /// "crie uma nova nota", "rola pra baixo" or "tela cheia" and then a pause: the person finished the clause.
    private mutating func pausedTailClause(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        let clause = classify(tail.text, lastActionLine: lastLocalActionLine)
        if clause.isStop { return stopRequest(tail) }
        guard clause.kind.createsItem || [.scroll, .screen, .navigation].contains(clause.kind) else { return nil }
        return immediate(tail, clause: clause)
    }

    /// A site clause waits for the final turn when the request opened an app (the page opens in it) or when the
    /// next clause goes on with the site ("coloca X", "pesquisa X").
    private func siteClauseWaits(for next: LiveSpeechSegment?) -> Bool {
        if openedApplication != nil { return true }
        guard let word = next?.words.first else { return false }
        return SearchSites.playVerbs.contains(word) || SearchSites.searchVerbs.contains(word)
    }

    /// The installed app called exactly `object` (the name the grammar settled on, not the words as heard),
    /// when opening it is harmless.
    private func lowRiskApplication(named object: String, action: Action) -> FastPathApplication? {
        guard !object.isEmpty, let app = fastPath.resolveApplicationForLiveSpeech(named: object) else { return nil }
        let step = ActionStep(id: UUID(), action: action, origin: .fastPath)
        let classified = RiskClassifier.classify(step: step, context: SafetyContext(target: TargetContext(), now: Date()),
                                                 bundleIdentifier: app.bundleID)
        return classified.risk == .low && classified.reasons.isEmpty ? app : nil
    }

    private static func object(of words: [String]) -> ArraySlice<String> {
        words.dropFirst().drop(while: { ["o", "a", "os", "as", "um", "uma", "the", "an", "app", "aplicativo"].contains($0) })
    }

    static func canonical(_ text: String) -> String {
        let tokens = LiveSpeechTokens(text)
        // "up" or "down" alone, after a scroll: the way to scroll.
        if tokens.tokens.count == 1, let only = tokens.tokens.first, ["up", "down"].contains(only.word) {
            return "scroll " + only.word
        }
        guard let first = tokens.tokens.first, let verb = canonicalVerbs[first.word] else { return text }
        return verb + text[first.range.upperBound...]
    }

    private func classify(_ text: String, lastActionLine: String? = nil) -> Reading {
        // Read as overheard speech on purpose: only the grammar's own verdict tells a request from half a sentence.
        let transcript = Self.transcript(Self.canonical(text), like: Source(origin: .openMicrophone))
        let decision = decide?(transcript, lastActionLine)
            ?? fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: lastActionLine)
        if decision.route == .local, decision.stop { return Reading(kind: .other, isStop: true) }
        if decision.route == .ignore { return Reading(kind: .other, isUnread: true) }
        guard decision.route == .local, !decision.stop, decision.clarification == nil else {
            return Reading(kind: .other)
        }
        if decision.actions.isEmpty, let intent = decision.intent { return Reading(kind: .screen, intent: intent) }
        // An opening and a command in one clause go to the session together.
        if decision.intent != nil { return Reading(kind: .other) }
        guard decision.actions.count == 1 else { return Reading(kind: .other) }
        let action = decision.actions[0]
        switch action {
        case .openApplication: return Reading(kind: .open, action: action)
        case .openURL: return Reading(kind: .search, action: action)
        case .scroll: return Reading(kind: .scroll, action: action)
        case let .press(combo) where combo.modifiers.isEmpty && Self.navigationKeys.contains(combo.key):
            return Reading(kind: .navigation, action: action)
        case let .press(combo) where combo.modifiers == [.command] && combo.key == "t": return Reading(kind: .newTab, action: action)
        case let .press(combo) where combo.modifiers == [.command] && combo.key == "n":
            let normalized = TextNormalizer.normalize(Self.canonical(text))
            let words = TextNormalizer.words(FastPathEngine.stripRequestLeadIns(normalized))
            let kind: LiveSpeechClauseKind = switch NewItemRequest.match(ArraySlice(words))?.item {
            case .note?: .newNote
            case .window?: .newWindow
            case .other?: .newItem
            case .tab?, nil: words.contains("janela") || words.contains("window") ? .newWindow : .newNote
            }
            return Reading(kind: kind, action: action)
        default: return Reading(kind: .other, action: action)
        }
    }

    private struct Source {
        var origin: RequestOrigin
        var conversation: ConversationSound?
        var locale = "pt-BR"
        var isJudgedRequest = false
        var measured: MeasuredVoice?
        /// When the words of a clause cut now began, and when it is cut.
        var said: (since: Date, until: Date)?
    }

    private static func transcript(_ text: String, like source: Source) -> Transcript {
        let now = Date()
        var clause = Transcript(id: UUID(), text: text, isFinal: true, locale: source.locale, startedAt: source.said?.since ?? now,
                                updatedAt: source.said?.until ?? now, providerID: clauseProviderID, origin: source.origin,
                                conversation: source.conversation, isJudgedRequest: source.isJudgedRequest)
        clause.measured = source.measured
        return clause
    }

    private mutating func finish(_ transcript: Transcript) -> [LiveSpeechRequest] {
        finished = true
        finalTranscript = transcript
        return finalRequests(for: transcript)
    }

    private func finalRequests(for transcript: Transcript) -> [LiveSpeechRequest] {
        // "pausa" alone, already said as a stop while held: with nothing of the assistant running it is for the
        // player, which only the session can tell, so it gets the final too.
        // Not when it ran as a request while held: a second one could start the player again.
        if acted.first.map({ Self.isPlayerPause($0.segment.words) && $0.intent != nil }) != true,
           StopPhrases.isBarePause(normalized: TextNormalizer.normalize(transcript.text), config: .default) {
            return [LiveSpeechRequest(kind: .finalTurn(transcript), detail: localizedText("Concluindo o pedido", "Finishing the request"))]
        }
        let tokens = LiveSpeechTokens(transcript.text)
        let words = tokens.words
        // Nothing ran early: the unchanged final flow sees every word, including deferred risky clauses.
        if acted.isEmpty {
            return stopAtTheRelease(of: transcript, in: tokens, from: 0)
                ?? [LiveSpeechRequest(kind: .finalTurn(transcript), detail: localizedText("Concluindo o pedido", "Finishing the request"))]
        }
        // "Cancela… a reunião das três", "chega… mais perto", "para de seguir… a Ana Luz": the pause made a stop of the first
        // words, and the whole is a request. Not the second one when it stopped something: it was about that.
        if acted.count == 1, let stop = acted[0].stop,
           StopPhrases.asksToCancelSomethingElse(words) || fastPath.stopsFollowing(transcript.text) != nil
            || !stop.hadWork && StopPhrases.isRequestAtRest(normalized: TextNormalizer.normalize(transcript.text), config: .default,
                                                             isQuestion: StopPhrases.endsAsAQuestion(transcript.text)) {
            return [LiveSpeechRequest(kind: .finalTurn(transcript), detail: localizedText("Concluindo o pedido", "Finishing the request"))]
        }
        var cursor = 0
        var starts: [Int] = []
        for clause in acted {
            while cursor < words.count, LiveSpeechSegmenter.connectors.contains(words[cursor]) { cursor += 1 }
            // The final stops before what already ran: nothing is left to do, and nothing it says contradicts it.
            guard cursor < words.count else {
                return [LiveSpeechRequest(kind: .finalHandled, detail: localizedText("Pedido concluído", "Request finished"), skippedClauses: acted.count)]
            }
            let end: Int
            if words[cursor...].starts(with: clause.segment.words) {
                end = cursor + clause.segment.words.count
            } else if let rewritten = rewrittenEnd(of: clause, in: tokens, from: cursor) {
                // The final is a new transcription of the whole utterance: it may write a clause that already ran
                // with other words ("abra" for "abre"). Asking for the same thing, it is that clause; go on.
                end = rewritten
            } else {
                return [LiveSpeechRequest(
                    kind: .corrected(alreadyActed: clause.segment.text, final: transcript.text),
                    detail: correctionDetail(),
                    skippedClauses: acted.count
                )]
            }
            starts.append(cursor)
            cursor = end
        }
        let restStart = cursor
        while cursor < words.count, LiveSpeechSegmenter.connectors.contains(words[cursor]) { cursor += 1 }
        guard cursor < words.count else {
            return [LiveSpeechRequest(kind: .finalHandled, detail: localizedText("Pedido concluído", "Request finished"), skippedClauses: acted.count)]
        }
        let remaining = LiveSpeechSegment(text: tokens.text(from: restStart), words: Array(words[restStart...]))
        if asksForNothingMore(remaining.words) {
            return [LiveSpeechRequest(kind: .finalHandled, detail: localizedText("Pedido concluído", "Request finished"), skippedClauses: acted.count)]
        }
        if let completion = completed(remaining) {
            var tail = transcript
            tail.text = completion.text
            return [LiveSpeechRequest(kind: .finalTurn(tail), detail: localizedText("Concluindo o pedido", "Finishing the request"), skippedClauses: acted.count)]
        }
        if let rest = restOfTheStop(of: transcript, in: tokens, starts: starts, from: cursor)
            ?? stopAtTheRelease(of: transcript, in: tokens, from: cursor) { return rest }
        var skipped = acted.count
        // The rest keeps the connector the person said before it ("e preencha uma lista"): the session's local
        // grammar reads "e …" as a request, and "preencha …" alone it would ignore.
        var start = restStart
        // "abre a calculadora e calcula…": a connector, or a full stop, then words that are no object of the opening,
        // is a request of its own; the app is open already and is not opened again.
        let saidApart = (restStart < cursor || (restStart > 0 && tokens.tokens[restStart - 1].punctuationAfter))
            && !LiveSpeechSegmenter.nounMarkers.contains(words[cursor]) && !["ponto", "dot"].contains(words[cursor])
        if acted.last?.clause == .open, !saidApart && !LiveSpeechSegmenter.actionVerbs.contains(words[cursor])
            || SearchSites.request(words: Array(words[cursor...]), original: nil) != nil {
            // "abre as notas do trabalho": the opening ran on a stable name the person then went on qualifying.
            // Or "…, entra no <site> e coloca X": the page opens in the app just opened, which only the request
            // said whole, from the opening on, can do. Hand the whole clause over; opening an app that is already
            // open only brings it to the front.
            start = starts.last ?? restStart
            skipped -= 1
        }
        var tail = transcript
        if let continued = continuedAction(by: remaining) {
            // "pausa o vídeo… daqui a dez minutos": what is left has no verb, and means nothing without the words that
            // already ran. The whole request goes on, marked, so that part is not done twice.
            let whole = tokens.text(from: starts[continued])
            let reading = classify(whole, lastActionLine: acted[continued].lineBefore)
            let done = acted[continued...].last { $0.action != nil || $0.intent != nil }
            if reading.action != nil || reading.intent != nil, reading.action == done?.action, reading.intent == done?.intent {
                return [LiveSpeechRequest(kind: .finalHandled, detail: localizedText("Pedido concluído", "Request finished"), skippedClauses: acted.count)]
            }
            start = starts[continued]
            skipped = continued
            tail.continuesLastAction = true
        }
        tail.text = tokens.text(from: start)
        return [LiveSpeechRequest(kind: .finalTurn(tail), detail: localizedText("Concluindo o pedido", "Finishing the request"), skippedClauses: skipped)]
    }

    /// What is left opens with a stop, and there is something to stop: it goes ahead of the queue, as at a pause, and only what
    /// was said after it is a turn. "Pausa" names a player, which only the session can tell.
    private func stopAtTheRelease(of transcript: Transcript, in tokens: LiveSpeechTokens, from start: Int) -> [LiveSpeechRequest]? {
        guard hasWork, var first = tokens.words[start...].firstIndex(where: { !LiveSpeechSegmenter.connectors.contains($0) }) else { return nil }
        // "Versailles, cancela": the name only calls.
        let afterTheName = first + Addressing.lengthOfTheName(Array(tokens.words[first...]))
        if afterTheName < tokens.words.count { first = afterTheName }
        let end = LiveSpeechSegmenter.clauseEnd(in: tokens, from: first)
        let clause = LiveSpeechSegment(text: tokens.text(of: first..<end), words: Array(tokens.words[first..<end]))
        let isAsked = StopPhrases.lengthOfAStopAsked(clause.words) != nil && classify(clause.text, lastActionLine: lastLocalActionLine).isStop
        // "Abre as notas para" is not over; "abre as notas, para" is.
        let isOneWord = clause.words.count == 1 && StopPhrases.stopVerbs.contains(clause.words[0]) && !Self.isPlayerPause(clause.words)
            && (acted.last?.clause != .open || first > start || tokens.tokens[first - 1].punctuationAfter)
        // "Cancela isso", "espera um pouco": over sound, a video may have said it.
        guard isAsked || isOneWord || stopsTheWork(clause) || clause.words.count > 1 && !transcript.mayBeTheLoudspeaker && StopPhrases.onlyStopsTheWork(clause.text) else { return nil }
        var stop = transcript
        stop.text = clause.text
        return [LiveSpeechRequest(kind: .stop(stop), detail: localizedText("Parando", "Stopping"), clause: .other),
                turn(of: transcript, in: tokens, from: end)]
    }

    /// What is left goes on with the stop right before it. "Cancela… a reunião das três" and "para de seguir… a Ana Luz" are
    /// requests, whole; "chega… de rolar" was the stop, and what counts is what comes after it.
    private func restOfTheStop(of transcript: Transcript, in tokens: LiveSpeechTokens, starts: [Int], from cursor: Int) -> [LiveSpeechRequest]? {
        guard let stop = acted.last?.stop, let head = acted.lastIndex(where: { $0.stop?.words == $0.segment.words }) else { return nil }
        let end = LiveSpeechSegmenter.clauseEnd(in: tokens, from: starts[head])
        guard end > cursor else { return nil }
        if StopPhrases.asksToCancelSomethingElse(Array(tokens.words[starts[head]..<end]))
            || fastPath.stopsFollowing(tokens.text(of: starts[head]..<end)) != nil {
            var whole = turn(of: transcript, in: tokens, from: starts[head])
            whole.skippedClauses = head
            return [whole]
        }
        return saysMore(of: stop, Array(tokens.words[cursor..<end])) ? [turn(of: transcript, in: tokens, from: end)] : nil
    }

    /// The words of the final from `start` on as its turn, with the connector before them; nothing left when there are none.
    private func turn(of transcript: Transcript, in tokens: LiveSpeechTokens, from start: Int) -> LiveSpeechRequest {
        guard tokens.words[start...].contains(where: { !LiveSpeechSegmenter.connectors.contains($0) }) else {
            return LiveSpeechRequest(kind: .finalHandled, detail: localizedText("Pedido concluído", "Request finished"), skippedClauses: acted.count)
        }
        var rest = transcript
        rest.text = tokens.text(from: start)
        return LiveSpeechRequest(kind: .finalTurn(rest), detail: localizedText("Concluindo o pedido", "Finishing the request"), skippedClauses: acted.count)
    }

    /// The clause that ran early and that `rest` goes on with: `rest` is no request by itself, and nothing but words
    /// like "um pouco" came between. A completion ("… até o fim") counts with the scroll it completed.
    private func continuedAction(by rest: LiveSpeechSegment) -> Int? {
        guard var index = acted.lastIndex(where: { !$0.segment.words.allSatisfy(Self.softWords.contains) }),
              Reading(kind: acted[index].clause, action: acted[index].action, intent: acted[index].intent).isReversible,
              let first = rest.words.first(where: { !LiveSpeechSegmenter.connectors.contains($0) }),
              !LiveSpeechSegmenter.actionVerbs.contains(first), classify(rest.text).isUnread else { return nil }
        while index > 0, LiveSpeechTokens(acted[index].segment.text).words != acted[index].segment.words { index -= 1 }
        return index
    }

    /// Where `clause` ends in the final when the recognizer wrote it with other words, or nil when the final
    /// asks for something else there (another app, another search).
    private func rewrittenEnd(of clause: Acted, in tokens: LiveSpeechTokens, from start: Int) -> Int? {
        let words = tokens.words
        let sameLength = start + clause.segment.words.count
        // The clause as the grammar cuts the final decides when the local path understands it; the span as long
        // as what ran covers a cut the rewrite moved.
        let finalEnd = LiveSpeechSegmenter.clauseEnd(in: tokens, from: start)
        for end in [finalEnd, min(sameLength, words.count)] where end > start {
            let reading = classify(tokens.text(of: start..<end), lastActionLine: clause.lineBefore)
            guard reading.action != nil || reading.intent != nil else { continue }
            return reading.action == clause.action && reading.intent == clause.intent ? end : nil
        }
        // Nothing there that the local path understands: one misheard word keeps the clause, more is a change.
        guard sameLength <= words.count else { return nil }
        // A clause turn the local path never understood: the final cutting it longer asks for something else
        // ("take me to X" ran, the final says "take me to the news site").
        if clause.action == nil, clause.intent == nil, finalEnd > sameLength { return nil }
        let differing = zip(words[start..<sameLength], clause.segment.words).filter { $0 != $1 }.map(\.0)
        // Nor is it misheard when it denies ("don't" is two words here), or asks for another action.
        let isAnotherRequest = differing.contains {
            $0 == "don" || WithheldRequestData.negations.contains($0) || LiveSpeechSegmenter.actionVerbs.contains($0)
        }
        return differing.count <= 1 && !isAnotherRequest ? sameLength : nil
    }

    /// What already ran, in the person's terms, then why nothing more runs.
    private func correctionDetail() -> String {
        let done = acted.compactMap { LiveSpeechRequest.doneSummary(clause: $0.clause, application: $0.application) }
        guard let first = done.first else {
            return localizedText(
                "A fala final mudou um trecho que já tinha feito. Parei aqui; confira o que foi feito.",
                "Your final words changed a part I had already done. I stopped here; check what was done.")
        }
        let rest = done.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() }
        let list = rest.isEmpty ? first : ([first] + rest.dropLast()).joined(separator: ", ") + localizedText(" e ", " and ") + rest.last!
        return localizedText(
            "\(list), mas a fala final mudou esse trecho. Parei aqui.",
            "\(list), but your final words changed that part. I stopped here.")
    }
}

extension ScreenIntent {
    /// A loop that runs until a stop phrase: never early, while the person still speaks.
    var isContinuous: Bool {
        if case .scrollContinuously = self { return true }
        return false
    }
}
