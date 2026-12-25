import Foundation
import VersaillesCore

/// What was just said and what came of it, so that the next request may lean on it: "e menos 200?" after a sum, "e em
/// Londres?" after the time, "e quantos habitantes tem?" after an answer.
///
/// Only in memory: never written to disk, to the log (which gets a count) or to a failure report. It holds the last few
/// exchanges and ends `window` after the last one, or when the screen is locked or the call by voice is turned off
/// (`forget`). An exchange that shows a secret, or that happened on a page that gives orders to the agent, on a bank's or on a
/// checkout, is not kept, and takes the others with it: what comes next must not go on from something older.
///
/// It is not the line of `RecentRequest`, which ends with the open window and after 10 s, and repeats an action: this one
/// never makes anything be done.
public final class RecentConversation: Sendable {
    public static let window: Duration = .seconds(120)
    /// With no name, how long after an answer a short question is still about it, and after a text the words that do not name it.
    static let questionWindow: Duration = .seconds(20)
    /// With no name, how long after an exchange "valeu" and "muito bom" are still said to the assistant.
    static let courtesyWindow: Duration = .seconds(15)
    /// With no name, how long after an exchange any words may still be about it.
    static let goingOnWindow: Duration = .seconds(25)
    /// Up to this many words need nothing else; up to `longestGoingOn`, an order or a question in one of the clauses.
    static let goingOnWords = 10
    static let longestGoingOn = 25
    /// This many in a row were for somebody else: people are talking there.
    static let notForItLimit = 2
    static let kept = 3

    /// What this Mac can go on from by itself.
    enum Thread: Hashable, Sendable {
        /// The exact value, not the rounded one that was shown, and what it did last, for another number to be said in the place of that one.
        case sum(SpokenAmount, last: SpokenArithmetic.Step = .init())
        /// `heardIn`: the language the names of places are looked up in.
        case clock(ClockQuestion, heardIn: String)
    }

    struct Exchange: Hashable, Sendable {
        enum Outcome: Hashable, Sendable {
            case answered(String)
            /// The question the assistant asked back.
            case asked(String)
            /// The steps done, in few words.
            case did([String])
            case notDone
        }

        var said: String
        var outcome: Outcome
        var thread: Thread?
        /// The text it left, typed or only shown.
        var text: Text?

        var isAnswer: Bool { if case .answered = outcome { true } else { false } }
        /// What was answered, asked or done.
        var told: [String] {
            switch outcome {
            case let .answered(text), let .asked(text): [text]
            case let .did(steps): steps
            case .notDone: []
            }
        }
        var asks: Bool {
            switch outcome {
            case .asked: true
            case let .answered(text): text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
            case .did, .notDone: false
            }
        }
        /// A question that was searched for is still what the next one goes on with, and "there" is not the search page.
        var isAboutAnAnswer: Bool {
            guard case let .did(steps) = outcome else { return isAnswer }
            return steps.count == 1 && steps[0].hasPrefix("open-url ") && StandaloneQuestion.searchWords(said).isQuestion || searchedFor != nil
        }
        /// What the web was searched for, when that is all that was done. "E em Cambará do Sul", with no "?" from the recognizer, was asked too.
        var searchedFor: String? {
            guard case let .did(steps) = outcome, steps.count == 1, steps[0].hasPrefix("open-url "),
                  let page = URL(string: String(steps[0].dropFirst("open-url ".count))) else { return nil }
            return UncertainAnswer.wordsSearched(page).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// A text the assistant wrote, whole: what "escreva nas notas", "faz maior" and "continua" are about.
    struct Text: Hashable, Sendable {
        var whole: String
        /// Where it was typed; nil when it was only shown.
        var app: AppRef?
        /// Some of it may be what a page says.
        var isFromScreen = false
        /// The person's own words, typed as they were said.
        var isDictated = false
        /// Dictated for a place or as a title, and not where they were writing: what is dictated next starts another line.
        var isALineOfItsOwn = false
        /// The person wrote it, and it has only the change they asked for: it is changed again as theirs (`WritingPlan.revise`), and its
        /// words go in no request that is not about it.
        var isOfThePerson = false
        /// Where it begins in the field, in UTF-16 units; nil when nobody can say.
        var start: Int?
        /// It goes on with the text there was before, and is still called what that one is.
        var isMoreOfTheLast = false
        /// It stopped in the middle of a line, before its end: what goes on with it is of that line.
        var isCut = false
        /// The model put it in a text that was there.
        var isAdded = false
        /// Its first line is the title a new note was asked for with, typed as it was said.
        var hasTitle = false
        /// "Poema": what it was asked for as. Set as it is kept (`note`).
        fileprivate(set) var noun: String?
        fileprivate(set) var at: ContinuousClock.Instant?

        init(whole: String, app: AppRef? = nil, isFromScreen: Bool = false) {
            (self.whole, self.app, self.isFromScreen) = (whole, app, isFromScreen)
        }

        /// What is below its title, for that alone to be written again: nobody asked for another title. Nil with none, or with nothing below it.
        var belowItsTitle: Text? {
            guard hasTitle, let end = whole.firstIndex(where: \.isNewline), let first = whole[end...].firstIndex(where: { !$0.isWhitespace }) else { return nil }
            var text = self
            (text.whole, text.start, text.hasTitle) = (String(whole[first...]), start.map { $0 + whole[..<first].utf16.count }, false)
            return text
        }

        /// Whether the first line of `new`, which takes its place, is a title too: this one, or another above the same text.
        func keepsATitle(as new: String) -> Bool {
            var next = self
            next.whole = new
            guard let below = belowItsTitle, let nextBelow = next.belowItsTitle else { return false }
            return TextPlacement.isAll(below.whole, of: nextBelow.whole) || whole.prefix { !$0.isNewline } == new.prefix { !$0.isNewline }
        }

        /// The very words of one of the `earlier` texts, put in another place or shown, are still whose they were. Said again, they are
        /// what was said now.
        mutating func keepOwner(from earlier: [Text]) {
            guard !isDictated else { return }
            for text in earlier where TextPlacement.isAll(text.whole, of: whole) {
                if text.isOfThePerson { isOfThePerson = true }
                if text.isDictated { (isDictated, isALineOfItsOwn) = (true, true) }
            }
        }

        /// A line more in a list of theirs, or a date after a sentence: "make it shorter" is then of all that is there, and not of that alone.
        /// A sentence of its own is a text.
        var isAPieceOfAnother: Bool {
            guard isAdded, !isMoreOfTheLast else { return false }
            func words(_ line: some StringProtocol) -> Int { line.split(whereSeparator: \.isWhitespace).count }
            return words(whole) < 3 || whole.split(whereSeparator: \.isNewline).allSatisfy { line in
                words(line) <= 8 && line.last { !$0.isWhitespace }.map { !".!?\u{2026}".contains($0) } != false
            }
        }
    }

    private struct Kept {
        var exchanges: [Exchange] = []
        var at: ContinuousClock.Instant?
        /// How many words in a row, since the last exchange, the model said were not for it.
        var notForIt = 0
        /// How many times small talk was answered, for the next reply to be another.
        var replies = 0
        /// When it last got more than a word back ("quem é você?"). That is no exchange, and who thanks for it is still talking to it.
        var talkedAt: ContinuousClock.Instant?
        /// How many times all of it was forgotten.
        var forgotten = 0
        /// How many of those ended the conversation.
        var ended = 0
        /// How many times only the exchanges up to then were (`forgetExchanges`).
        var cleared = 0
        /// What was changed in a text, oldest first, and whether something else was done since.
        var changes: [ChangedText] = [], didMore = false

        /// Only the counts stay, and that it was talked to.
        mutating func drop() { (exchanges, at, notForIt, changes, didMore) = ([], nil, 0, [], false) }
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var kept = Kept()
        func with<Value>(_ body: (inout Kept) -> Value) -> Value { lock.withLock { body(&kept) } }
    }
    private let box = Box()
    /// Answers "e em Londres?"; its clock and places are replaced in tests.
    let clock: SpokenClock

    public convenience init() { self.init(clock: SpokenClock()) }
    init(clock: SpokenClock) { self.clock = clock }

    /// Oldest first; empty once the time passed.
    func exchanges(now: ContinuousClock.Instant = .now) -> [Exchange] {
        box.with { kept in
            guard Self.isRecent(kept.at, now, Self.window) else {
                kept.drop()
                return []
            }
            // What came after it makes no text last longer.
            for index in kept.exchanges.indices where !Self.isRecent(kept.exchanges[index].text?.at, now, Self.window) { kept.exchanges[index].text = nil }
            return kept.exchanges
        }
    }

    /// What `said` may go on from. Words nobody called for may be somebody's talk in the room: once too late for what they say
    /// (`comesTooLate`), the text they would change is not there for them.
    func exchanges(for said: Transcript, now: ContinuousClock.Instant, with engine: FastPathEngine) -> [Exchange] {
        var exchanges = exchanges(now: now)
        guard comesTooLate(said, on: nil, now: now, with: engine) != nil else { return exchanges }
        for index in exchanges.indices { exchanges[index].text = nil }
        return exchanges
    }

    /// Whether `said` can only be of the last text, and comes too late for it: "continua", a minute after the poem, with nothing on the
    /// `screen` that goes on. The open window takes it as it takes any order, and it was said to somebody there.
    func isForSomebodyThere(_ said: Transcript, on screen: AccessibilitySnapshot?, now: ContinuousClock.Instant, with engine: FastPathEngine) -> Bool {
        guard let (asked, text) = comesTooLate(said, on: screen, now: now, with: engine) else { return false }
        // "Põe no YouTube" is a request by itself, and so is "traduz isso" before a page, once an answer is gone from the pill.
        if case .named? = asked.place { return false }
        return asked.mayBeOf != .page || text.app != nil
    }

    /// What `said` asks of the last text, when nobody was called for it and it comes too late (`reaches`). `screen`: as in `writing`.
    private func comesTooLate(
        _ said: Transcript, on screen: AccessibilitySnapshot?, now: ContinuousClock.Instant, with engine: FastPathEngine
    ) -> (asked: WritingRequest, text: Text)? {
        // A conversation is opened with the shortcut, for its first words: the window judged only the ones after them.
        guard said.origin == .openMicrophone, said.conversation != .silence || said.isJudgedRequest,
              !Addressing.stripWake(normalized: TextNormalizer.normalize(said.text), original: said.text, config: engine.config).hasWakeWord,
              let (asked, text) = Self.writing(said.text, after: exchanges(now: now), with: engine, on: screen), let text, asked.kind != .compose,
              !Self.reaches(text, asked, in: said.text, now: now, with: engine) else { return nil }
        return (asked, text)
    }

    /// `begun`: `timesForgotten` when the request began. One that was still running when the screen was locked is not kept
    /// either. `cleared`: `timesCleared` when it ended, for one noted later than that: what was forgotten meanwhile stays forgotten.
    /// `changes`: the ones of a text that there are now to go back from; nil when it did nothing to one.
    func note(_ exchange: Exchange, at now: ContinuousClock.Instant, begun: Int? = nil, cleared: Int? = nil, changes: [ChangedText]? = nil) {
        guard !Self.isSensitive(exchange) else { return forget() }
        var exchange = exchange
        if let text = exchange.text {
            // What was typed, or dictated, is a text whatever it says. What was only shown is one when it answers.
            let whole = (text.app == nil && !text.isDictated && !text.isOfThePerson ? UncertainAnswer.told(in: text.whole, to: exchange.said) : text.whole).trimmingCharacters(in: .whitespacesAndNewlines)
            exchange.text = whole.isEmpty ? nil : text
            exchange.text?.whole = whole
            exchange.text?.at = now
            let before = exchanges(now: now)
            exchange.text?.noun = text.isDictated ? nil : Self.noun(of: text, asked: exchange.said, after: before)
                ?? (text.isMoreOfTheLast ? before.last { $0.text?.app == text.app && $0.text?.isDictated == false }?.text?.noun : nil)
        }
        box.with { [exchange] kept in
            if let begun, begun != kept.forgotten { return }
            if let cleared, cleared != kept.cleared { return }
            // The look at its page took longer than all of the next turn: what came last stays the last.
            if let last = kept.at, now < last { return }
            if !Self.isRecent(kept.at, now, Self.window) { kept.drop() }
            kept.exchanges = (kept.exchanges + [exchange]).suffix(Self.kept)
            kept.at = now
            kept.notForIt = 0
            if let changes {
                (kept.changes, kept.didMore) = (changes.suffix(ChangedText.kept), false)
            } else if case let .did(steps) = exchange.outcome, !steps.allSatisfy({ $0 == "press cmd+z" }) {
                kept.didMore = true
            }
        }
    }

    // MARK: - A text as it was

    /// What was changed in a text, oldest first; empty once the time passed.
    func changes(now: ContinuousClock.Instant) -> [ChangedText] {
        box.with { Self.isRecent($0.at, now, Self.window) ? $0.changes : [] }
    }
    /// Nobody knows any more what a text was: a change of it was stopped halfway.
    func forgetChanges() { box.with { $0.changes = [] } }

    /// What `said` asks to have back of the last change. With something else done since, only words that name a text are of it; and words
    /// nobody called for are, only right after it and when they say what they are of.
    func goingBack(_ said: Transcript, now: ContinuousClock.Instant, with engine: FastPathEngine) -> GoingBack? {
        guard !changes(now: now).isEmpty, let going = engine.goingBack(in: said.text) else { return nil }
        let isRightAfter = box.with { Self.isRecent($0.at, now, Self.questionWindow) }, hasMore = box.with { $0.didMore }
        if hasMore, WritingRequest.noun(naming: TextNormalizer.words(TextNormalizer.normalize(said.text))[...]) == nil { return nil }
        let isForIt = said.origin != .openMicrophone || said.conversation == .silence && !said.isJudgedRequest
            || Addressing.stripWake(normalized: TextNormalizer.normalize(said.text), original: said.text, config: engine.config).hasWakeWord
        return isForIt || isRightAfter && engine.goingBack(in: said.text, saysOfWhat: true) != nil ? going : nil
    }

    /// The model said that words let in by `mayGoOn` are not for it. Nothing else of them is kept, and they do not make the last
    /// exchange any newer.
    func noteNotForIt() { box.with { $0.notForIt += 1 } }

    /// The conversation is over, as when the screen is locked: a question that waits for its answer (`RecentRequest`) goes too.
    public func forget() {
        box.with { kept in
            kept.drop()
            kept.talkedAt = nil
            kept.forgotten += 1
            kept.ended += 1
        }
    }
    /// The page it was said on, a bank's or a checkout's, lets nothing be kept. The conversation goes on, and so does its question.
    func forgetWhatWasSaid() {
        box.with { kept in
            kept.drop()
            kept.forgotten += 1
        }
    }
    /// Only what was said up to now: a request that still runs is kept when it ends.
    func forgetExchanges() {
        box.with { kept in
            kept.drop()
            kept.cleared += 1
        }
    }
    var timesForgotten: Int { box.with { $0.forgotten } }
    var timesCleared: Int { box.with { $0.cleared } }
    var timesEnded: Int { box.with { $0.ended } }
    /// When the last exchange was kept; nil with none.
    var lastKept: ContinuousClock.Instant? { box.with { $0.at } }

    /// Small talk is no exchange: "menos 200", after "muito bom", still goes on with the sum.
    func reply(to talk: SmallTalk, now: ContinuousClock.Instant = .now) -> String {
        talk.reply(box.with { kept in
            defer { kept.replies &+= 1 }
            // A "de nada" is the last word: people who thank each other go on for longer than that.
            if !talk.kind.isCourtesy { kept.talkedAt = now }
            return kept.replies
        })
    }

    // MARK: - Going on, with no model

    /// What the next words may go on from: what this Mac kept, or the number the answer came to, whoever worked it out.
    private static func thread(after exchanges: [Exchange], locale: String) -> Thread? {
        guard let exchange = exchanges.last else { return nil }
        if let thread = exchange.thread { return thread }
        // A code read out loud, or asked for, is no amount.
        guard case let .answered(text) = exchange.outcome, !hasACode(exchange.said), !namesACode(exchange.said + " " + text),
              let value = SpokenArithmetic.outcome(of: text, locale: locale) else { return nil }
        // The model had the conversation: "quanto mesmo?" is still of what was divided before it.
        return .sum(value, last: .init(kinds: exchanges.reduce(into: []) { $0.formUnion(SpokenArithmetic.step(asked: $1.said, locale: locale).kinds) }))
    }

    /// What this Mac answers to words that only go on with the last exchange; nil when they do not, or not for sure.
    func answer(_ request: String, locale: String, now: ContinuousClock.Instant) async -> (text: String, thread: Thread)? {
        switch Self.thread(after: exchanges(now: now), locale: locale) {
        case let .sum(value, last):
            guard let result = SpokenArithmetic.goOn(request, from: value, after: last, locale: locale) else { return nil }
            return (result.text, .sum(result.value, last: result.last))
        case let .clock(question, language):
            guard let next = question.goOn(request), let told = await clock.answer(next, locale: language) else { return nil }
            return (told, .clock(next, heardIn: language))
        case nil:
            return nil
        }
    }

    /// Whether `answer` may have something to say: no draft of the model is worth paying for then.
    func mayAnswer(_ request: String, locale: String, now: ContinuousClock.Instant) -> Bool {
        switch Self.thread(after: exchanges(now: now), locale: locale) {
        case let .sum(value, last): SpokenArithmetic.goOn(request, from: value, after: last, locale: locale) != nil
        case let .clock(question, language): question.goOn(request).map { clock.places.isKnown($0, language: language) } ?? false
        case nil: false
        }
    }

    /// What `said` leaves to go on from, now that `answer` was given to it.
    func thread(of said: String, answered answer: String, locale: String, wakeWords: Set<String>) -> Thread? {
        if let sum = SpokenArithmetic.answer(said, locale: locale), sum.text == answer { return .sum(sum.value, last: sum.last) }
        if let question = ClockQuestion.read(said, wakeWords: wakeWords) { return .clock(question, heardIn: question.language(heard: locale)) }
        return nil
    }

    // MARK: - Text

    /// What `request` asks of a text and the text it is about; nil for any other request. With other things done since, only
    /// words that can be about nothing else reach the last text: "abre as notas" may come before "escreva nas notas". `screen`: what
    /// is there now, once it was read; the words may be about that instead.
    static func writing(
        _ request: String, after exchanges: [Exchange], with engine: FastPathEngine, on screen: AccessibilitySnapshot? = nil
    ) -> (asked: WritingRequest, text: Text?)? {
        let done = exchanges.filter { $0.outcome != .notDone }, texts = done.filter { $0.text != nil }
        // What the app only asked, or could not answer, comes between nothing.
        let last = done.last { $0.text != nil || !$0.isAnswer && !$0.asks }
        if let asked = texts.isEmpty ? nil : engine.writing(in: request, afterText: true) {
            // "Faz um poema maior", or "escreve nas notas", with a line dictated after the poem.
            let named = WritingRequest.sort(of: asked.pointed ?? asked.noun).flatMap { sort in texts.last { WritingRequest.sort(of: $0.text?.noun) == sort } }
            // One they dictated is where they wanted it, unless it only got to the pill.
            let written = asked.kind == .put ? texts.last { $0.text?.isDictated == false || $0.text?.app == nil } : nil
            if let left = named ?? written ?? texts.last, let text = left.text, asked.fits(text.whole, askedAs: left.said), !WritingPlan.isOfTheScreen(asked, about: text, on: screen),
               last?.text != nil || asked.namesText || asked.kind == .put && !asked.isLoose,
               // "Mais" and "menos" are of the sum and of the time.
               left.thread == nil || asked.kind == .put || asked.kind == .compose { return (asked, text) }
        }
        return engine.writing(in: request, afterText: false).map { ($0, nil) }
    }

    /// "Escreve isso nas notas", said when the app was waiting for an answer to `question` about `asked`: a request of its own, about
    /// what was told before. Not after a question about a text to write, nor about where; and "põe aqui" may answer any.
    static func isAnotherRequest(_ request: String, than asked: String, question: String, with engine: FastPathEngine) -> Bool {
        guard let put = engine.writing(in: request, afterText: true), put.kind == .put, !put.isLoose || put.mayBeOf == nil && put.place != .here,
              engine.writing(in: asked, afterText: true) == nil, NewItemKind.requested(in: asked) == nil else { return false }
        return placesAsked.isDisjoint(with: TextNormalizer.words(TextNormalizer.normalize(question)))
    }

    /// "Aumenta o volume", "abre o Notas", said when the app was waiting to hear which of the videos in `offer` to play: what the grammar
    /// settles by itself is an order of its own, and so are "mais alto", "pra baixo" and something else to play. "Play" and "o próximo" may
    /// still be about them, and what this Mac says orders nothing.
    static func isAnotherOrder(_ transcript: Transcript, than offer: ShownByName.Offer, with engine: FastPathEngine) -> Bool {
        guard transcript.measured != .loudspeaker, !offer.isNamed(by: transcript.text) else { return false }
        if ShownByName.Offer.isAnAmountOrAWay(transcript.text) || offer.lacks(whatIsAskedIn: transcript) { return true }
        let order = engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard order.route == .local, !order.stop, order.clarification == nil else { return false }
        switch order.intent {
        case nil: return !order.actions.isEmpty
        case .media(.play): return false
        case .media(.next), .media(.previous): return engine.namesTheMedia(transcript)
        default: return true
        }
    }

    private static let placesAsked: Set<String> = [
        "onde", "aonde", "lugar", "app", "aplicativo", "nota", "notas", "documento", "campo", "where", "place", "note", "notes", "document", "field",
    ]

    /// "Mais curto" and "escreve mais" leave a poem too, when that is what there was.
    private static func noun(of text: Text, asked request: String, after exchanges: [Exchange]) -> String? {
        let writing = writing(request, after: exchanges, with: FastPathEngine())
        if let asked = writing?.asked, asked.kind == .compose { return asked.noun }
        return writing?.text?.noun ?? WritingRequest.noun(leftBy: request, isOfTheScreen: text.isFromScreen)
    }

    // MARK: - With no name, in a silent room

    /// Whether words heard with no name go on with the last exchange. A sum and a place pass for being only that; any other
    /// short question, only right after an answer, and when nothing in it is about somebody or something of the room.
    ///
    /// False: they look like it and are for somebody there ("e no trabalho?", after the time). Nil: this has nothing to say,
    /// and they are judged as any others.
    public func goesOn(_ request: String, locale: String, now: ContinuousClock.Instant = .now) -> Bool? {
        let last = exchanges(now: now).last
        func isWithin(_ window: Duration) -> Bool { box.with { Self.isRecent($0.at, now, window) } }
        func isTalking(_ window: Duration) -> Bool { isWithin(window) || box.with { Self.isRecent($0.talkedAt, now, window) } }
        // Said to it, and only for a moment after it did or said something. A greeting needs its name: anybody may come in.
        if let talk = SmallTalk.read(request)?.kind {
            if talk.isCourtesy, isTalking(Self.courtesyWindow) { return true }
            if talk.isAboutIt, isTalking(Self.questionWindow) { return true }
        }
        if isTalking(Self.questionWindow), SmallTalk.asksToTalk(request) { return true }
        guard let last else { return nil }
        let engine = FastPathEngine()
        if isWithin(Self.questionWindow), !changes(now: now).isEmpty, !box.with({ $0.didMore }), engine.goingBack(in: request, saysOfWhat: true) != nil { return true }
        if let (asked, text) = Self.writing(request, after: exchanges(now: now), with: engine), let text, asked.kind != .compose,
           Self.reaches(text, asked, in: request, now: now, with: engine), !OpenMicrophoneFilter.isSaidToSomebody(request) { return true }
        // "E café também", right after something went in the list. "E a Bia também" and "põe a mesa também" may be for somebody there.
        if last.text != nil, isWithin(Self.questionWindow) {
            if engine.addition(in: request, after: last.said) != nil, !request.dropFirst().contains(where: \.isUppercase),
               CalledByName.reading(of: request, paused: true) != .request, !OpenMicrophoneFilter.isSaidToSomebody(request) { return true }
            // "E as crianças também vêm": they are talking.
            if engine.isTalk(request, after: last.said) { return false }
        }
        if case let .sum(value, step)? = Self.thread(after: exchanges(now: now), locale: locale) {
            // Of a number the model told, only a sum or a price goes on: "mais 10 minutos", after "são 20 minutos", is said to somebody there.
            // What can be read two ways is for the assistant too, and the model tells which.
            if last.thread != nil || SpokenArithmetic.isASumOrAPrice(last.said, answered: value, locale: locale),
               SpokenArithmetic.next(request, from: value, after: step, locale: locale) != nil { return !SpokenArithmetic.isOffered(request) }
        } else if mayAnswer(request, locale: locale, now: now) {
            return !SpokenArithmetic.isOffered(request)
        }
        if case let .clock(question, _)? = last.thread, let place = question.goOn(request)?.place, StandaloneQuestion.isAroundHere(place) { return false }
        // "Lá venta amanhã", "e no sábado": of what was just answered or searched for. A sum has neither place nor day, and the clock has its own.
        // With no "?" and nothing of that in what was asked, they are in doubt (`mayGoOn`).
        if last.thread == nil, last.isAnswer || last.searchedFor != nil, isWithin(Self.questionWindow),
           StandaloneQuestion.goesOnWithThePlaceOrTheDay(request, after: UncertainAnswer.askedAbout(exchanges(now: now))) { return true }
        guard last.isAnswer, isWithin(Self.questionWindow),
              StandaloneQuestion.goesOnWithAnAnswer(request, needsQuestionWord: last.thread != nil) else { return nil }
        return true
    }

    /// Whether words with no name still go on with `text`. People say "continua", "faz de novo" and "menor" of anything, so they are of the
    /// text only right after it. Later the words have to say which text they are of, or where it goes.
    private static func reaches(_ text: Text, _ asked: WritingRequest, in request: String, now: ContinuousClock.Instant, with engine: FastPathEngine) -> Bool {
        isRecent(text.at, now, questionWindow) || !asked.isLoose && saysWhich(asked, in: request, with: engine)
    }

    /// Whether `request`, which the model plans ("traduz e deixa em maiúsculas"), may have `text` changed with nobody asked: right after it,
    /// and later only with words that say it is of that one (`reaches`). Never when they name another: "a lista", of a poem.
    static func mayChange(_ text: Text, _ request: String, now: ContinuousClock.Instant, with engine: FastPathEngine) -> Bool {
        guard let asked = engine.writing(in: request, afterText: true) else { return isRecent(text.at, now, questionWindow) }
        return WritingRequest.isSame(asked.pointed ?? asked.noun, as: text.noun) != false && reaches(text, asked, in: request, now: now, with: engine)
    }

    /// Whether `request` is of a text with another name: "traduz a lista", of a poem.
    static func namesAnother(_ text: Text, _ request: String, with engine: FastPathEngine) -> Bool {
        engine.writing(in: request, afterText: true).map { WritingRequest.isSame($0.pointed ?? $0.noun, as: text.noun) == false } == true
    }

    /// "Continua o poema", "troca mar por lua", "escreve mais nas notas". "Continua escrevendo" says neither.
    private static func saysWhich(_ asked: WritingRequest, in request: String, with engine: FastPathEngine) -> Bool {
        if asked.noun != nil || asked.pointed != nil || asked.swapped != nil { return true }
        let words = TextNormalizer.words(TextNormalizer.normalize(request))
        switch asked.place {
        case .named?: return true
        // "Escreve isso" is done where the person is too, and nobody said so.
        case .here?: return engine.writing(in: words.filter { !["isso", "isto", "it", "this", "that"].contains($0) }.joined(separator: " "), afterText: true)?.place != nil
        // What was answered is a text as well.
        case nil: return words.contains("resposta") || words.contains("answer")
        }
    }

    // MARK: - With no name, for the model to tell

    /// Whether an exchange ended a moment ago: words with no name are then told to the model with it, whatever they say.
    func isRightAfter(now: ContinuousClock.Instant) -> Bool {
        !exchanges(now: now).isEmpty && box.with { Self.isRecent($0.at, now, Self.goingOnWindow) }
    }

    /// Whether words that this Mac took for nobody's request ("alinha à direita", "qual é o mais novo?") may still go on with the last
    /// exchange. If so they go to the model, with it and with the screen, and the model may answer that they are not for it
    /// (`GoingOn.perhaps`).
    ///
    /// What is clearly for somebody in the room does not leave this Mac, and neither do secrets, a stop said alone, nor a sound, a yes
    /// or a no that answers nothing. People who go on also say why first ("it's getting late, so move the alarm to seven"): a longer
    /// sentence goes when it asks for something, and it is whom that part is for that counts (`LongerSentence`).
    public func mayGoOn(_ request: String, locale: String, now: ContinuousClock.Instant = .now) -> Bool {
        let exchanges = exchanges(now: now)
        guard let last = exchanges.last, isRightAfter(now: now), box.with({ $0.notForIt < Self.notForItLimit }) else { return false }
        let words = TextNormalizer.words(TextNormalizer.normalize(request)), length = request.split(whereSeparator: \.isWhitespace).count
        guard !words.isEmpty, !StopPhrases.onlyStops(request), length <= Self.longestGoingOn,
              last.asks || !(words.allSatisfy(Self.saysNothingAlone.contains) || words == ["isso"]) else { return false }
        // "Valeu, muito bom", "ah, oi!". After a question, "ok, valeu" may be its answer.
        let isOnlyTalk = request.split(separator: ",").allSatisfy { SmallTalk.read(String($0)) != nil } || !last.asks && SmallTalk.read(request) != nil
        guard !isOnlyTalk, !Self.readsACode(request, afterAQuestion: last.asks), goesOn(request, locale: locale, now: now) != false, !Self.isSensitive([request]),
              !Self.mayNameAPaper(words) else { return false }
        // A longer one leaves for what it asks or lists, and never with a code in the middle.
        guard length <= Self.goingOnWords || !Self.hasACode(request) else { return false }
        // "Pão, leite e café": of the house, and what was just asked to be written down.
        if Self.asksForAList(last.said), LongerSentence.listsThings(request) { return true }
        let subject = OpenMicrophoneFilter.Subject(of: exchanges.flatMap { [$0.said] + $0.told })
        if length > Self.goingOnWords { return LongerSentence.asks(request, after: subject) }
        return !OpenMicrophoneFilter.isForTheRoom(request, after: subject) || LongerSentence.asksPastARemark(request, after: subject)
    }

    /// "Cria uma lista de compras", "anota aí": what comes next may be only the things to put in it.
    private static func asksForAList(_ request: String) -> Bool {
        !Set(TextNormalizer.words(TextNormalizer.normalize(request)))
            .isDisjoint(with: ["lista", "list", "checklist", "itens", "items", "anota", "anote", "anotar", "nota", "note", "jot"])
    }

    /// A code read aloud in the middle of a longer sentence: many digits, written or said one by one, or a few beside the word for it.
    private static func hasACode(_ request: String) -> Bool {
        let words = request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var inARow = 0, most = 0
        // "Quatro um oito meia", "quarenta e um, vinte e oito".
        for word in words where inARow == 0 || !["e", "and"].contains(word) {
            let isOne = word.count == 1 ? word.first?.isNumber == true
                : ["um", "uma", "meia", "one"].contains(word) || TextNormalizer.normalizeNumberWords(TextNormalizer.normalize(word)).allSatisfy(\.isNumber)
            inARow = isOne ? inARow + 1 : 0
            most = max(most, inARow)
        }
        // "482 913", "48, 29, 13". A date and an amount have signs of their own inside.
        var together = 0, digits = 0
        for piece in request.split(whereSeparator: \.isWhitespace).map({ $0.trimmingCharacters(in: .punctuationCharacters) }) {
            together = !piece.isEmpty && piece.allSatisfy(\.isNumber) ? together + piece.count : 0
            digits = max(digits, together)
        }
        let longest = words.filter { $0.allSatisfy(\.isNumber) }.map(\.count).max() ?? 0
        return max(longest, digits) >= 6 || most >= 4 || namesACode(request) && (longest >= 3 || most >= 3)
    }

    private static func namesACode(_ text: String) -> Bool {
        !Set(TextNormalizer.words(TextNormalizer.normalize(text))).isDisjoint(with: ["codigo", "code", "pin", "protocolo"])
    }

    /// A code read aloud to somebody: nothing but digits, written or said one by one, or three and more that end what "é" says; and the words
    /// said only of one. "E menos 200", "são 200 pessoas" and "abre a página 12" are none, nor a year or an amount that answers a question.
    private static func readsACode(_ request: String, afterAQuestion: Bool) -> Bool {
        let words = request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if !Set(words).isDisjoint(with: ["token", "dígito", "dígitos", "digit", "digits", "combinação", "combination"]) { return true }
        func isNumber(_ word: String) -> Bool {
            word.allSatisfy(\.isNumber) || ["um", "uma", "meia", "one"].contains(word)
                || TextNormalizer.normalizeNumberWords(TextNormalizer.normalize(word)).allSatisfy(\.isNumber)
        }
        let isSaid: Set<String> = ["é", "são", "is", "are", "s"], numbers = words.filter(isNumber)
        let digits = numbers.reduce(0) { $0 + ($1.allSatisfy(\.isNumber) ? $1.count : 1) }
        if words.allSatisfy({ isNumber($0) || isSaid.contains($0) || $0 == "it" }) { return digits >= 4 && !(afterAQuestion && numbers.count == 1 && digits == 4) }
        guard digits >= 3, let verb = words.indices.dropLast().first(where: { isSaid.contains(words[$0]) && isNumber(words[$0 + 1]) }) else { return false }
        return words[(verb + 1)...].allSatisfy { isNumber($0) || ["viu", "tá", "ok", "hein", "né", "ouviu", "traço", "barra", "ponto", "dash"].contains($0) }
    }

    private static let saysNothingAlone: Set<String> = [
        "ah", "ha", "e", "eh", "ih", "oh", "uh", "hum", "hm", "hmm", "uhum", "aham", "ahn", "mm", "mhm", "uhm", "umm", "er", "huh", "ue", "uai", "ai", "opa", "eita",
        "nossa", "poxa", "puxa", "caramba", "wow", "oops", "ouch", "gosh", "ei", "hey", "sim", "nao", "yes", "yeah", "yep", "no", "nope", "claro", "sure", "right",
        "ta", "ok", "okay", "certo", "beleza", "ja", "bom", "bem", "legal", "ne", "hein", "entao", "well", "so", "all", "alright", "good", "my",
        "eu", "tambem", "me", "too", "either", "neither",
    ]

    // MARK: - What is not kept

    static func isSensitive(_ exchange: Exchange) -> Bool {
        func types(_ step: String) -> Bool { step.hasPrefix("type ") || step.hasPrefix("set-value ") }
        // What was typed is told by its values: a list may say "dinheiro ou cartão".
        let typed: [String] = if case let .did(steps) = exchange.outcome { steps.filter(types) } else { [] }
        return isSensitive([exchange.said] + exchange.told.filter { !typed.contains($0) })
            || (typed + [exchange.text?.whole].compactMap { $0 }).contains { !WritingPlan.isFreeToLeave($0) || hides($0) }
    }

    private static func isSensitive(_ texts: [String]) -> Bool {
        // Naming a password or a document is enough, whatever is asked about it, and in the answer as much as in the request.
        for text in texts {
            let said = TextNormalizer.normalize(text)
            if WithheldRequestData.isNamed(in: Set(TextNormalizer.words(said))) || said.range(of: documents, options: .regularExpression) != nil { return true }
        }
        let redactor = PrivacyRedactor()
        return texts.contains { redactor.redactText($0).report.replacements > 0 || AnswerText.withoutPasswords($0) != $0 || hides($0) }
    }

    /// Whether something of it was already taken out.
    private static func hides(_ text: String) -> Bool { text.contains(AnswerText.hidden) || text.contains("<redacted:") }

    /// The names of a document or of an account at a bank, as they are normalized. The number may be said in words, which nothing hides.
    private static let documents = #"\b(?:rg|cnh|cnpj|ssn|social security|passaporte|passport|carteira de (?:motorista|habilitacao|identidade)"#
        + #"|driv(?:er|ers|er s|ing) licen[cs]e|(?:documento de|numero da|minha|sua) identidade|(?:id|identity) (?:card|number)"#
        + #"|agencia e (?:a )?conta|conta (?:corrente|bancaria)|numero da (?:conta|agencia)|bank account|(?:account|routing) number|sort code)\b"#

    /// In a few words nobody said are for the assistant, what in a longer text may be anything: "a identidade", "a agência … e a conta …".
    private static func mayNameAPaper(_ words: [String]) -> Bool {
        words.contains("identidade") || words.contains("id") || words.contains("agencia") && words.contains("conta")
    }

    private static func isRecent(_ at: ContinuousClock.Instant?, _ now: ContinuousClock.Instant, _ window: Duration) -> Bool {
        guard let elapsed = at?.duration(to: now) else { return false }
        return elapsed >= .zero && elapsed <= window
    }
}
