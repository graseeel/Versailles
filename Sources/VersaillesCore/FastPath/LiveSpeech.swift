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
    static let actionVerbs: Set<String> = [
        "abre", "abra", "abrir", "open", "cria", "crie", "criar", "create", "pesquisa", "pesquise",
        "procura", "procure", "busca", "busque", "search", "digita", "digite", "escreve", "escreva",
        "type", "write", "preenche", "preencha", "fill", "envia", "envie", "send", "apaga", "apague",
        "delete", "compra", "compre", "buy", "fecha", "feche", "close", "toca", "toque", "play",
        "entra", "entre", "acessa", "acesse", "visit", "mostra", "mostre", "show", "coloca", "coloque",
        "manda", "mande",
    ]
    /// Verbs whose object is short (an app, a window, a site): the next imperative starts a new clause even
    /// without a comma or a connector.
    static let shortObjectVerbs: Set<String> = [
        "abre", "abra", "abrir", "open", "cria", "crie", "criar", "create", "fecha", "feche", "close",
        "toca", "toque", "play", "entra", "entre", "acessa", "acesse", "visit", "mostra", "mostre", "show",
    ]
    /// Verbs whose object is free text: what follows is content, never a new clause.
    static let contentVerbs: Set<String> = [
        "digita", "digite", "escreve", "escreva", "type", "write", "preenche", "preencha", "fill",
        "envia", "envie", "send", "manda", "mande", "coloca", "coloque",
    ]
    /// Imperatives (not infinitives) that may start a clause with no connector before them.
    static let bareImperatives: Set<String> = actionVerbs.subtracting(["abrir", "criar"])
    /// Words after which a verb-looking word is a noun ("abre a busca", "abre o app de compra").
    static let nounMarkers: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "de", "do", "da", "dos", "das", "no", "na", "nos", "nas", "em",
        "para", "pra", "com", "the", "an", "to", "of", "my", "meu", "minha",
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
            guard start < words.count, let boundary = boundary(in: words, tokens: tokens.tokens, clauseStart: start) else { break }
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

    private func boundary(in words: [String], tokens: [LiveSpeechToken], clauseStart: Int) -> (end: Int, next: Int)? {
        let verb = words[clauseStart]
        // "escreve compre pão e abre..." is one thing to type: never cut free text.
        if Self.contentVerbs.contains(verb) { return nil }
        let bareAllowed = Self.shortObjectVerbs.contains(verb)
        var index = clauseStart + 1
        while index < words.count {
            let word = words[index]
            if Self.connectors.contains(word), let verbIndex = verbIndex(in: words, after: index) {
                return (index, verbIndex)
            }
            if Self.actionVerbs.contains(word), tokens[index - 1].punctuationAfter {
                return (index, index)
            }
            if bareAllowed, Self.bareImperatives.contains(word), index - clauseStart >= 2,
               !Self.nounMarkers.contains(words[index - 1]) {
                return (index, index)
            }
            index += 1
        }
        return nil
    }

    /// The action verb after one or more connectors ("e cria", "e aí cria"), if the next word is one.
    private func verbIndex(in words: [String], after connector: Int) -> Int? {
        var index = connector + 1
        while index < words.count, Self.connectors.contains(words[index]) { index += 1 }
        guard index < words.count, Self.actionVerbs.contains(words[index]) else { return nil }
        return index
    }

    /// Where the clause starting at word `start` ends, cut as `ingest` cuts a partial; the end of the text when
    /// nothing visibly starts after it.
    static func clauseEnd(in tokens: LiveSpeechTokens, from start: Int) -> Int {
        guard start < tokens.tokens.count else { return tokens.tokens.count }
        return LiveSpeechSegmenter().boundary(in: tokens.words, tokens: tokens.tokens, clauseStart: start)?.end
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
    case open, newNote, newWindow, newTab, newItem, search, other

    /// A new note, window, tab or other item, created with its shortcut in the app in front.
    public var createsItem: Bool { [.newNote, .newWindow, .newTab, .newItem].contains(self) }
}

/// Stable clauses ready to run while the shortcut remains held.
public struct LiveSpeechRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case immediate(Transcript)
        case finalTurn(Transcript)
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

    /// What an early clause did, in the person's terms ("Abri Notas"); nil when there is no short way to say it.
    public static func doneSummary(clause: LiveSpeechClauseKind, application: FastPathApplication?) -> String? {
        switch clause {
        case .open: application.map { "Abri \($0.displayName)" }
        case .newNote: "Criei uma nova nota"
        case .newWindow: "Abri uma nova janela"
        case .newTab: "Abri uma nova aba"
        case .newItem: "Criei um item novo"
        case .search: "Abri a busca"
        case .other: nil
        }
    }

    /// A new note, window, tab or other item: it runs only with `application` in front.
    public var requiresFrontmostApplication: Bool {
        guard case .immediate = kind else { return false }
        return clause.createsItem
    }
}

/// Reconciles partial clauses with the recognizer's final correction.
///
/// While the shortcut is held, a clause runs at once only when the local path resolves it alone and it is
/// harmless: opening an installed app named exactly (low risk), a new note/window/tab (`Cmd+N`/`Cmd+T`) in
/// the app this same request opened, or a web search. Anything else, and everything after it, waits for the
/// release and the normal turn with the safety gate. The final transcript is then cut after what already ran.
public struct LiveSpeechCoordinator: Sendable {
    private struct Acted: Sendable {
        var segment: LiveSpeechSegment
        var clause: LiveSpeechClauseKind
        var transcriptID: UUID
        /// What it did: the final may write the clause with other words and still ask for this.
        var action: Action
        var application: FastPathApplication?
    }

    /// Imperatives the local grammar does not take yet, said the way people say them ("crie uma nova nota").
    /// Only an early clause is rewritten, and only its first word, so the session's local path runs it.
    static let canonicalVerbs: [String: String] = ["crie": "cria", "feche": "fecha", "entre": "entra"]

    private var segmenter = LiveSpeechSegmenter()
    private var lastPartial = ""
    private var lastChange: ContinuousClock.Instant?
    private var acted: [Acted] = []
    private var openedApplication: FastPathApplication?
    private var hasDeferred = false
    private var finished = false
    private var finalTranscript: Transcript?
    private let fastPath: FastPathEngine
    private let applicationNames: (@Sendable () -> [String])?
    private let createsAfterPause: Bool
    private let now: @Sendable () -> ContinuousClock.Instant

    /// `applicationNames`: installed app names, local only. With them, an opening runs as soon as its app name
    /// is stable and no other app's name continues it ("abre as notas" before the person says what comes next).
    /// Without them, an opening waits for the next clause to start.
    ///
    /// `createsAfterPause`: a new note/window/tab said last runs after a pause, before anything follows it.
    public init(
        fastPath: FastPathEngine = FastPathEngine(),
        applicationNames: (@Sendable () -> [String])? = nil,
        createsAfterPause: Bool = true,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
    ) {
        self.fastPath = fastPath
        self.applicationNames = applicationNames
        self.createsAfterPause = createsAfterPause
        self.now = now
    }

    /// Clauses that already ran while the person was speaking.
    public var actedCount: Int { acted.count }

    /// Records a changed partial; only `poll`, after 300 ms, may dispatch its completed clauses.
    public mutating func ingest(_ transcript: Transcript) -> [LiveSpeechRequest] {
        guard !finished else { return [] }
        if transcript.isFinal { return finish(transcript) }
        if transcript.text != lastPartial {
            lastPartial = transcript.text
            lastChange = now()
        }
        return []
    }

    /// Emits completed clauses only after the same partial stayed unchanged for 300 ms.
    public mutating func poll() -> [LiveSpeechRequest] {
        guard !finished, let lastChange,
              lastChange.duration(to: now()) >= LiveSpeechSegmenter.stabilityDelay else { return [] }
        let ingested = segmenter.ingestTokens(lastPartial)
        var requests: [LiveSpeechRequest] = []
        for (index, segment) in ingested.ready.enumerated() {
            let next = index + 1 < ingested.ready.count ? ingested.ready[index + 1] : ingested.tail
            requests.append(request(for: segment, next: next))
        }
        if !hasDeferred, let tail = ingested.tail {
            let paused = createsAfterPause && lastChange.duration(to: now()) >= LiveSpeechSegmenter.pauseDelay
            if let opening = stableTailOpening(tail) ?? (paused ? pausedTailCreation(tail) : nil) {
                segmenter.consumeTail()
                requests.append(opening)
            }
        }
        return requests
    }

    /// The panel could not run `request` (its app never came to the front): it and every clause after it go
    /// to the final turn instead. When the final already arrived, returns its requests recomputed, to replace
    /// the ones that assumed `request` ran.
    @discardableResult
    public mutating func revoke(_ request: LiveSpeechRequest) -> [LiveSpeechRequest]? {
        guard case let .immediate(transcript) = request.kind else { return nil }
        if let index = acted.lastIndex(where: { $0.transcriptID == transcript.id }) {
            acted.removeSubrange(index...)
        }
        hasDeferred = true
        return finalTranscript.map { finalRequests(for: $0) }
    }

    private mutating func request(for segment: LiveSpeechSegment, next: LiveSpeechSegment? = nil) -> LiveSpeechRequest {
        let clause = classify(segment.text)
        if hasDeferred {
            // The planner needs the screen left by the previous turn. Queue this clause until release;
            // the serial controller then runs it in order with the normal safety checks.
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: "Na fila para o fim da fala", clause: clause.kind)
        }
        if clause.kind == .search, siteClauseWaits(for: next) {
            // The page must open in the app this request opened, or what comes next ("e coloca X") is part of
            // the same request to the site: only the whole request, read after the release from the opening on,
            // does that. Run early, this clause would open the home page in the default browser.
            hasDeferred = true
            return LiveSpeechRequest(kind: .deferred(segment.text), detail: "Aguardando o fim da fala", clause: .search)
        }
        if let immediate = immediate(segment, clause: clause) { return immediate }
        // No early planner for unknown/risky clauses: the final turn owns them and the safety gate.
        hasDeferred = true
        return LiveSpeechRequest(kind: .deferred(segment.text), detail: "Aguardando o fim da fala", clause: clause.kind)
    }

    private mutating func immediate(_ segment: LiveSpeechSegment,
                                    clause: (kind: LiveSpeechClauseKind, action: Action?)) -> LiveSpeechRequest? {
        guard let action = clause.action else { return nil }
        let transcript = Self.transcript(Self.canonical(segment.text))
        switch action {
        case let .openApplication(name):
            // The grammar already resolved this complete clause, by ear if need be ("not ion" for "Notion"): the
            // name in the action is the app's own, which resolves exactly.
            guard let app = lowRiskApplication(named: name, action: action), app.displayName == name else { return nil }
            openedApplication = app
            acted.append(Acted(segment: segment, clause: .open, transcriptID: transcript.id, action: action, application: app))
            return LiveSpeechRequest(kind: .immediate(transcript), detail: "Abrindo \(app.displayName)",
                                     clause: .open, application: app)
        case let .press(combo):
            // Only creation, never arbitrary shortcuts (send/delete/close/save stay deferred), and only in the
            // app this request opened: Cmd+N must never land in whatever happened to be in front.
            guard combo.modifiers == [.command], ["n", "t"].contains(combo.key),
                  let app = openedApplication else { return nil }
            acted.append(Acted(segment: segment, clause: clause.kind, transcriptID: transcript.id, action: action,
                               application: app))
            let detail = switch clause.kind {
            case .newTab: "Criando uma nova aba"
            case .newItem: "Criando um item novo"
            default: "Criando uma nova nota ou janela"
            }
            return LiveSpeechRequest(kind: .immediate(transcript), detail: detail, clause: clause.kind, application: app)
        case let .openURL(url):
            guard ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            acted.append(Acted(segment: segment, clause: .search, transcriptID: transcript.id, action: action))
            return LiveSpeechRequest(kind: .immediate(transcript), detail: "Abrindo a busca", clause: .search)
        default:
            return nil
        }
    }

    /// "abre as notas" with nothing after it yet: run it when the grammar resolved it to an installed app (the
    /// name as heard, or written the way a recognizer writes it) and no installed app's name continues it
    /// ("abre o Safari" waits: "Safari Technology Preview" might follow).
    private mutating func stableTailOpening(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        guard let names = applicationNames?() else { return nil }
        let clause = classify(tail.text)
        guard clause.kind == .open, case let .openApplication(name)? = clause.action,
              let app = lowRiskApplication(named: name, action: .openApplication(name: name)), app.displayName == name else { return nil }
        let spoken = Self.object(of: tail.words).joined(separator: " ")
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

    /// "crie uma nova nota" and then a pause: the person finished the clause.
    private mutating func pausedTailCreation(_ tail: LiveSpeechSegment) -> LiveSpeechRequest? {
        let clause = classify(tail.text)
        guard clause.kind.createsItem else { return nil }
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
        guard let first = tokens.tokens.first, let verb = canonicalVerbs[first.word] else { return text }
        return verb + text[first.range.upperBound...]
    }

    private func classify(_ text: String) -> (kind: LiveSpeechClauseKind, action: Action?) {
        let decision = fastPath.evaluate(transcript: Self.transcript(Self.canonical(text)), sessionOpen: true,
                                         snapshot: nil, lastActionLine: nil)
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.actions.count == 1 else {
            return (.other, nil)
        }
        let action = decision.actions[0]
        switch action {
        case .openApplication: return (.open, action)
        case .openURL: return (.search, action)
        case let .press(combo) where combo.modifiers == [.command] && combo.key == "t": return (.newTab, action)
        case let .press(combo) where combo.modifiers == [.command] && combo.key == "n":
            let normalized = TextNormalizer.normalize(Self.canonical(text))
            let words = TextNormalizer.words(FastPathEngine.stripRequestLeadIns(normalized))
            switch NewItemRequest.match(ArraySlice(words))?.item {
            case .note?: return (.newNote, action)
            case .window?: return (.newWindow, action)
            case .other?: return (.newItem, action)
            case .tab?, nil: return (words.contains("janela") || words.contains("window") ? .newWindow : .newNote, action)
            }
        default: return (.other, action)
        }
    }

    private static func transcript(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "live-speech")
    }

    private mutating func finish(_ transcript: Transcript) -> [LiveSpeechRequest] {
        finished = true
        finalTranscript = transcript
        return finalRequests(for: transcript)
    }

    private func finalRequests(for transcript: Transcript) -> [LiveSpeechRequest] {
        // Nothing ran early: the unchanged final flow sees every word, including deferred risky clauses.
        if acted.isEmpty { return [LiveSpeechRequest(kind: .finalTurn(transcript), detail: "Concluindo o pedido")] }
        let tokens = LiveSpeechTokens(transcript.text)
        let words = tokens.words
        var cursor = 0
        var lastActedStart = 0
        for clause in acted {
            while cursor < words.count, LiveSpeechSegmenter.connectors.contains(words[cursor]) { cursor += 1 }
            // The final stops before what already ran: nothing is left to do, and nothing it says contradicts it.
            guard cursor < words.count else {
                return [LiveSpeechRequest(kind: .finalHandled, detail: "Pedido concluído", skippedClauses: acted.count)]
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
            lastActedStart = cursor
            cursor = end
        }
        let restStart = cursor
        while cursor < words.count, LiveSpeechSegmenter.connectors.contains(words[cursor]) { cursor += 1 }
        guard cursor < words.count else {
            return [LiveSpeechRequest(kind: .finalHandled, detail: "Pedido concluído", skippedClauses: acted.count)]
        }
        var skipped = acted.count
        // The rest keeps the connector the person said before it ("e preencha uma lista"): the session's local
        // grammar reads "e …" as a request, and "preencha …" alone it would ignore.
        var start = restStart
        if acted.last?.clause == .open, !LiveSpeechSegmenter.actionVerbs.contains(words[cursor])
            || SearchSites.request(words: Array(words[cursor...]), original: nil) != nil {
            // "abre as notas do trabalho": the opening ran on a stable name the person then went on qualifying.
            // Or "…, entra no <site> e coloca X": the page opens in the app just opened, which only the request
            // said whole, from the opening on, can do. Hand the whole clause over; opening an app that is already
            // open only brings it to the front.
            start = lastActedStart
            skipped -= 1
        }
        var tail = transcript
        tail.text = tokens.text(from: start)
        return [LiveSpeechRequest(kind: .finalTurn(tail), detail: "Concluindo o pedido", skippedClauses: skipped)]
    }

    /// Where `clause` ends in the final when the recognizer wrote it with other words, or nil when the final
    /// asks for something else there (another app, another search).
    private func rewrittenEnd(of clause: Acted, in tokens: LiveSpeechTokens, from start: Int) -> Int? {
        let words = tokens.words
        let sameLength = start + clause.segment.words.count
        // The clause as the grammar cuts the final decides when the local path understands it; the span as long
        // as what ran covers a cut the rewrite moved.
        for end in [LiveSpeechSegmenter.clauseEnd(in: tokens, from: start), min(sameLength, words.count)] where end > start {
            guard let action = classify(tokens.text(of: start..<end)).action else { continue }
            return action == clause.action ? end : nil
        }
        // Nothing there that the local path understands: one misheard word keeps the clause, more is a change.
        guard sameLength <= words.count else { return nil }
        let differing = zip(words[start..<sameLength], clause.segment.words).filter { $0 != $1 }.count
        return differing <= 1 ? sameLength : nil
    }

    /// What already ran, in the person's terms, then why nothing more runs.
    private func correctionDetail() -> String {
        let done = acted.compactMap { LiveSpeechRequest.doneSummary(clause: $0.clause, application: $0.application) }
        guard let first = done.first else {
            return "A fala final mudou um trecho que já tinha feito. Parei aqui; confira o que foi feito."
        }
        let rest = done.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() }
        let list = rest.isEmpty ? first : ([first] + rest.dropLast()).joined(separator: ", ") + " e " + rest.last!
        return "\(list), mas a fala final mudou esse trecho. Parei aqui."
    }
}
