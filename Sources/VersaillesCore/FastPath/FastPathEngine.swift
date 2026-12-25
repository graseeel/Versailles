import Foundation

/// Pure synchronous local router (fastpath.md §5, §7): stop -> addressing ->
/// grammar -> planner/decision/ignore. No I/O; safe on partials and finals (§6).
public struct FastPathEngine: Sendable {
    /// `Transcript.providerID` of text typed into the invocation panel.
    public static let typedProviderID = "keyboard"

    /// Tunables.
    public var config: FastPathConfig
    public let appResolver: (any FastPathApplicationResolving)?
    /// Whose keyboard the person says the keys of.
    let system: HostSystem

    var grammar: CommandGrammar {
        CommandGrammar(config: config, appResolver: appResolver, system: system)
    }

    public init(
        config: FastPathConfig = .default,
        appResolver: (any FastPathApplicationResolving)? = nil,
        system: HostSystem = .current
    ) {
        self.config = config
        self.appResolver = appResolver
        self.system = system
    }

    /// Exact installed-app identity for conservative partial-speech execution.
    public func resolveApplicationForLiveSpeech(named name: String) -> FastPathApplication? {
        appResolver?.resolveExactApplication(named: name)
    }

    /// Whether another installed app's name goes on from `name`, as far as the resolver can tell (nil: it cannot).
    public func isApplicationNameContinued(_ name: String) -> Bool? {
        appResolver?.isApplicationNameContinued(name)
    }

    /// The request without the wake word and the lead-ins ("por favor", "pode"), normalized and as it was written.
    func body(of transcript: Transcript) -> (words: [String], original: String?) {
        let normalized = TextNormalizer.normalize(transcript.text)
        let stripped = Addressing.stripWake(normalized: normalized, original: transcript.text, config: config)
        let body = Self.stripRequestLeadIns(stripped.words.joined(separator: " "))
        return (TextNormalizer.words(body),
                originalRemainderAfterWake(original: transcript.text, stripped: stripped, bodyNormalized: body))
    }

    /// What `transcript` asks of one of the videos in sight (`VideoRequest`).
    public func videoRequest(in transcript: Transcript) -> VideoRequest? { body(of: transcript).original.flatMap(VideoRequest.read) }

    /// What a request with no site asks to search on the web, in the person's own words; nil for any other request, and
    /// when its end names an installed app or a site the browser knows ("… no Slack"): that is where to search. `onSite`:
    /// see `SearchSites.webSearchQuery`.
    public func webSearchQuery(in transcript: Transcript, onSite: Bool = false) -> String? {
        let (words, original) = body(of: transcript)
        guard let query = SearchSites.webSearchQuery(words: words, original: original, onSite: onSite) else { return nil }
        let asked = TextNormalizer.words(TextNormalizer.normalize(query))
        for index in asked.indices.dropLast() where SearchSites.sitePrepositions.contains(asked[index]) && asked.count - index <= 4 {
            if isApplicationOrSite(TextNormalizer.stripLeadingArticle(asked[(index + 1)...].joined(separator: " "))) { return nil }
        }
        return query
    }

    /// Whether `name` is the whole name of an installed app or of a site the browser knows.
    func isApplicationOrSite(_ name: String) -> Bool {
        appResolver?.resolveExactApplication(named: name) != nil || appResolver?.knownSite(named: name) != nil
    }

    /// "Abriu um X.", "Abreu o Google.", "Abriu x.com", when the person called the assistant for these words: the verb is
    /// "abre" when all that follows is an address, or the whole name of an installed app, of a site of the table or of one
    /// the browser's history knows. "Abriu a loja ontem" is none, and goes on as any other sentence; so is "abriu a loja":
    /// "abriu" and "abri" also tell the past, so what follows must be written as a name or an address.
    private func misheardOpening(
        _ transcript: Transcript, sessionOpen: Bool, snapshot: AccessibilitySnapshot?, lastActionLine: String?
    ) -> FastPathDecision? {
        guard transcript.isDeliberate else { return nil }
        let words = body(of: transcript).words
        // "Abriu o X?" may ask whether it did; no other of these verbs asks anything.
        guard let verb = words.first, SpokenImperatives.soundsLikeOpen(verb),
              !(["abriu", "abri"].contains(verb) && transcript.text.contains("?")),
              !["abriu", "abri"].contains(verb) || Self.namesSomething(transcript.text, after: verb) else { return nil }
        if let action = grammar.wholeNameOpening(Array(words.dropFirst())) {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [action])
        }
        guard let heard = LiveSpeechTokens(transcript.text).tokens.first(where: { $0.word == verb }) else { return nil }
        var asked = transcript
        asked.text = transcript.text.replacingCharacters(in: heard.range, with: "abre")
        let decision = evaluate(transcript: asked, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
        guard decision.route == .local, decision.clarification == nil, decision.remainder == nil,
              decision.actions.count == 1, case .openURL = decision.actions[0] else { return nil }
        return decision
    }

    /// Whether a word after `verb` has a capital or is an address: "um X", "o Safari", "example.com".
    private static func namesSomething(_ text: String, after verb: String) -> Bool {
        let words = text.split(whereSeparator: \.isWhitespace).drop { TextNormalizer.words(TextNormalizer.normalize(String($0))) != [verb] }
        return words.dropFirst().contains { word in
            word.first?.isUppercase == true || word.dropLast().contains(".")
        }
    }

    /// `evaluate`, except right after the app opened, while the browser's history is being read for the first time: an
    /// opening whose name is no installed app and no known site waits for it, a moment at most, and is read again.
    /// Any other request is answered at once.
    public func evaluateKnowingSites(
        transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) async -> FastPathDecision {
        let decision = evaluate(transcript: transcript, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
        guard let appResolver, decision.actions.isEmpty, !decision.stop, asksForUnknownName(transcript),
              await appResolver.firstKnownSitesArrived() else { return decision }
        return evaluate(transcript: transcript, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
    }

    /// "Abre o X", with an X that could be a site's name and is nothing known yet.
    private func asksForUnknownName(_ transcript: Transcript) -> Bool {
        let words = body(of: transcript).words
        guard let verb = words.first else { return false }
        let isMisheard = SpokenImperatives.soundsLikeOpen(verb) && transcript.isDeliberate
            && (!["abriu", "abri"].contains(verb) || Self.namesSomething(transcript.text, after: verb))
        guard isMisheard || ["abre", "abra", "abrir", "open"].contains(verb) else { return false }
        return grammar.wholeNameOpening(Array(words.dropFirst())) == nil
            && grammar.couldNameASite(Array(words.dropFirst()))
    }

    /// Evaluates one transcript against the local grammar. An order that is denied ("não rola pra baixo", "acho que não rola
    /// pra baixo") is never done here, whatever part of the grammar read it.
    ///
    /// Words the person only starts talking with ("agora vai", "okay so") are taken away when what is left is a whole local
    /// order, and only then (`LeadWords`). When nothing at all matches, a verb the recognizer heard wrong is put back
    /// (`MisheardVerb`) and read again by all of this.
    ///
    /// `lastActionLine`: the action just done, in this request or in the one right before it (`FollowUpRequest`).
    public func evaluate(
        transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> FastPathDecision {
        // "Próxima aba, se puder", "pausa, por gentileza".
        let said = restored(transcript), asked = withoutCourtesy(said, isWhole: true)
        let decision = evaluateRestored(asked, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
        guard asked.text != said.text, decision.holdsTheirWords else { return decision }
        // What is written, and what is left for the model, is as it was said: "abre o Notas e pede pra Ana me ligar quando puder".
        return evaluateRestored(withoutCourtesy(said, isWhole: true, keepsTheEnd: true), sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
    }

    private func evaluateRestored(
        _ transcript: Transcript, sessionOpen: Bool, snapshot: AccessibilitySnapshot?, lastActionLine: String?
    ) -> FastPathDecision {
        let lastActionLine = FollowUpRequest.isOffered(body(of: transcript).words, by: transcript) ? nil : lastActionLine
        if let whole = wholeRequest(transcript, after: lastActionLine) {
            let isCalled = Addressing.stripWake(
                normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config).hasWakeWord
            return evaluate(transcript: whole, sessionOpen: sessionOpen || isCalled, snapshot: snapshot, lastActionLine: nil)
        }
        let decision = evaluateAsSaid(transcript: transcript, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
        // Without its "chega", nothing would deny the rest of "chega de tela cheia".
        guard !decision.stop, !Self.isWholeOrder(decision), decision.reason != .deniedOrder else { return decision }
        let rests = withoutLeadWords(transcript)
        let isOpen = sessionOpen || Addressing.stripWake(
            normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config).hasWakeWord
        var readings = [(transcript, decision)]
        for rest in rests {
            // "Só mais 10 segundos", "tá, mais 10 segundos": in a room, that is asking somebody to wait.
            if transcript.origin == .openMicrophone, MediaCommands.length(body(of: rest).words) != nil { continue }
            let order = evaluateAsSaid(transcript: rest, sessionOpen: isOpen, snapshot: snapshot, lastActionLine: lastActionLine)
            if !order.stop, Self.isWholeOrder(order) { return order }
            readings.append((rest, order))
        }
        // "Minimize a janela", "Agora atualize a página". What a loudspeaker may have said is read only as it was said.
        for (said, _) in readings where transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker {
            guard let plain = FormalOrder.plain(startsWithTheName(said.text) ? body(of: said).original ?? said.text : said.text) else { continue }
            var asked = said
            asked.text = plain
            let order = evaluateAsSaid(transcript: asked, sessionOpen: isOpen, snapshot: snapshot, lastActionLine: lastActionLine)
            if !order.stop, Self.isWholeOrder(order) { return order }
        }
        // "Olhe a página para baixo", "Agora olhe a página para baixo".
        for (said, reading) in readings {
            let repaired = MisheardVerb.repaired(reading, of: said, words: body(of: said).words) {
                evaluateAsSaid(transcript: $0, sessionOpen: isOpen, snapshot: snapshot, lastActionLine: lastActionLine)
            }
            if !repaired.stop, Self.isWholeOrder(repaired) { return repaired }
        }
        return decision
    }

    /// The same words with the request as it was said (`SaidRequest`), or as they are when nothing shows one. What goes on
    /// to the model and to the safety gate is this. Words nobody called for are touched only when they were said in silence,
    /// and known to be; what the loudspeaker may have said never is.
    ///
    /// The assistant's name is written as it is where the words are about it ("enviado do Versalhes"): they may be typed, or
    /// be read by the model.
    ///
    /// `inABrowser`: whether a browser is in front, for whoever knows it better than the platform's own answer.
    public func restored(_ transcript: Transcript, inABrowser: Bool? = nil) -> Transcript {
        var asked = asRequested(transcript, inABrowser: inABrowser)
        guard asked.origin != .typed, asked.origin.isDeliberate || !asked.mayBeTheLoudspeaker else { return asked }
        asked.text = SpokenName.written(in: asked.text)
        return asked
    }

    /// The same request without what is said only to be polite (`Courtesy`): "toca o segundo vídeo, por gentileza". As with `restored`, words
    /// nobody called for are touched only when they were said in silence, and what the loudspeaker may have said never is.
    /// `isWhole`: also when one word is left ("pausa, por gentileza"), for the grammar, which knows an order when it reads one. `keepsTheEnd`:
    /// only what opens it goes, where the last words may be of a text.
    public func withoutCourtesy(_ transcript: Transcript, isWhole: Bool = false, keepsTheEnd: Bool = false) -> Transcript {
        let words = TextNormalizer.words(TextNormalizer.normalize(transcript.text)), name = Addressing.lengthOfTheName(words, config: config)
        guard transcript.isDeliberate || name > 0 || transcript.wasSaidInSilence else { return transcript }
        var asked = transcript
        asked.text = Courtesy.without(transcript.text, name: name, isWhole: isWhole, keepsTheEnd: keepsTheEnd)
        return asked
    }

    /// The scroll of "para baixo" and "pra cima, por favor": with no verb, only as the whole of what was said, and never of what a loudspeaker
    /// may have said.
    public func wayAlone(in transcript: Transcript) -> Action? {
        guard transcript.isFinal, transcript.measured != .loudspeaker else { return nil }
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        guard transcript.origin.isDeliberate
            || !transcript.mayBeTheLoudspeaker && (stripped.hasWakeWord || transcript.isDeliberate || transcript.wasSaidInSilence) else { return nil }
        return CommandGrammar.wayAlone(stripped.words)
    }

    /// Whether this Mac writes words of the request by itself, or leaves some of them for the model: the last ones may be of the text.
    public func takesTheirWords(_ transcript: Transcript) -> Bool {
        var said = transcript
        said.isFinal = true
        return NoteRequest.reading(transcript.text) != nil || longDictation(in: transcript) != nil || textPlace(in: transcript.text) != nil || addition(in: transcript.text) != nil
            || fieldTyping(in: transcript) != nil || evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil).holdsTheirWords
    }

    private func asRequested(_ transcript: Transcript, inABrowser: Bool?) -> Transcript {
        if let denied = withTheNoFirst(transcript) { return denied }
        func heardOrder(_ transcript: Transcript) -> Transcript { self.heardOrder(transcript, inABrowser: inABrowser) }
        guard transcript.origin != .typed, transcript.origin.isDeliberate || !transcript.mayBeTheLoudspeaker else { return transcript }
        guard SaidRequest.mayOpen(transcript.text) || startsWithTheName(transcript.text) else { return heardOrder(transcript) }
        let stripped = Addressing.stripWake(
            normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        let called = transcript.isDeliberate || stripped.hasWakeWord
        guard called || transcript.wasSaidInSilence else { return transcript }
        let said = stripped.hasWakeWord ? stripped.originalRemainder ?? "" : transcript.text
        guard let reading = SaidRequest.reading(
            said, called: called, pastToo: transcript.isDeliberate && transcript.origin != .wakePhrase && !stripped.hasWakeWord)
        else { return heardOrder(transcript) }
        // "Abro o X", called for: `misheardOpening` reads it, and knows more names.
        if called, !reading.isCertain, stripped.words.first.map(SpokenImperatives.soundsLikeOpen) == true { return heardOrder(transcript) }
        var asked = transcript
        asked.text = reading.text
        guard reading.isCertain || isWholeOrder(asked, called: called) else { return heardOrder(transcript) }
        // The name stays in front: it says that the assistant was called.
        if stripped.hasWakeWord, transcript.text.hasSuffix(said) { asked.text = transcript.text.dropLast(said.count) + reading.text }
        // "Ó, abre o Safari não".
        return withTheNoFirst(asked) ?? asked
    }

    /// The same words with the order they were heard for (`HeardOrder`), when this Mac can do the whole of it.
    private func heardOrder(_ transcript: Transcript, inABrowser: Bool?) -> Transcript {
        guard transcript.isFinal else { return transcript }
        let hasName = startsWithTheName(transcript.text)
        let stripped = hasName ? Addressing.stripWake(
            normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config) : nil
        let called = transcript.isDeliberate || stripped?.hasWakeWord == true
        guard called || transcript.wasSaidInSilence else { return transcript }
        let said = stripped?.hasWakeWord == true ? stripped?.originalRemainder ?? "" : transcript.text
        guard let reading = HeardOrder.reading(said, inABrowser: { inABrowser ?? isBrowserInFront }) else { return transcript }
        var asked = transcript
        asked.text = reading.text
        switch reading.condition {
        case let .names(name):
            // What `misheardOpening` reads by itself is left to it: it opens that name and nothing that resembles it.
            guard grammar.wholeNameOpening(name) != nil,
                  misheardOpening(transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil) == nil else { return transcript }
        case let .namesAnOpenApp(name):
            guard case let .openApplication(application)? = grammar.wholeNameOpening(name),
                  let bundle = appResolver?.resolveExactApplication(named: application)?.bundleID,
                  appResolver?.isApplicationRunning(bundleID: bundle) == true else { return transcript }
        case .isACommand: guard isACommand(asked) else { return transcript }
        case .isACommandCalledFor:
            guard transcript.origin != .openMicrophone || stripped?.hasWakeWord == true, isACommand(asked) else { return transcript }
        case .isACommandOnScreen:
            let words = body(of: asked).words
            guard called ? isACommand(asked) : isWholeOrder(asked, called: false) || words == ["copia", "isso"] && isACommand(asked) else { return transcript }
        }
        if transcript.text != said, transcript.text.hasSuffix(said) { asked.text = transcript.text.dropLast(said.count) + reading.text }
        return asked
    }

    /// "Rola para baixo não" with the "não" before the verb, so that whoever reads the request finds the denial where it always
    /// is; nil when the last word is none. It is one after an order that is done at once and takes none of the person's words, or
    /// that only points. "Escreve que hoje não" and "vai para a aba agora não" end in what is written and in a name.
    func withTheNoFirst(_ transcript: Transcript) -> Transcript? {
        guard DeniedOrder.endsInNo(transcript.text) else { return nil }
        let stripped = Addressing.stripWake(
            normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        let said = stripped.hasWakeWord ? stripped.originalRemainder ?? "" : transcript.text
        guard let last = DeniedOrder.saidLast(said), transcript.text.hasSuffix(said) else { return nil }
        func asked(_ words: String) -> Transcript {
            var asked = transcript
            asked.text = transcript.text.dropLast(said.count) + words
            return asked
        }
        // An app of the person's may be called so: "abre o Talvez Não".
        let words = stripped.words
        if DeniedOrder.opensOrCloses(last.verb), words.indices.dropFirst().contains(where: { grammar.wholeNameOpening(Array(words[$0...])) != nil }) { return nil }
        if DeniedOrder.namesNothing(last.order) { return asked(last.denied) }
        let order = evaluate(transcript: asked(last.order), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard !order.stop, Self.isWholeOrder(order), !takesWords(order, in: asked(last.order)) else { return nil }
        return asked(last.denied)
    }

    /// The same for words heard by the open microphone.
    func withTheNoFirst(_ text: String) -> String? {
        let now = Date()
        return withTheNoFirst(Transcript(id: UUID(), text: text, isFinal: true, locale: "", startedAt: now, updatedAt: now, providerID: "",
                                         origin: .openMicrophone, soundWhileSaid: false))?.text
    }

    /// Whether what `order` does holds words of the person's: to write, to look for, or a name that only the screen knows. An app
    /// or a site is known by its whole name, and one that only resembles what was heard, by a name that does not end so.
    private func takesWords(_ order: FastPathDecision, in asked: Transcript) -> Bool {
        func isKnown(_ name: String) -> Bool { grammar.wholeNameOpening(TextNormalizer.words(name)) != nil }
        switch order.intent {
        case let .tab(.named(name, _)), let .closeTab(name): return !isKnown(name)
        case let .close(close): return !isKnown(close.name)
        case let .item(item):
            // "Comenta nesse post não" may say what to write.
            guard item.action != .comment else { return true }
            switch item.which {
            case .this, .position, .place: return false
            case .of, .about: return true
            }
        default: break
        }
        return order.actions.contains { action in
            switch action {
            case .typeText, .setValue: true
            case let .openApplication(name):
                !opensOrClosesByName(order, in: asked)
                    && (appResolver?.resolveExactApplication(named: name) == nil || TextNormalizer.words(name).last == "nao")
            // A search has them in the address.
            case let .openURL(url): url.query != nil || !["", "/"].contains(url.path)
            default: false
            }
        }
    }

    private var isBrowserInFront: Bool { appResolver?.isBrowserInFront() == true }

    private func isACommand(_ asked: Transcript) -> Bool {
        let decision = evaluateAsSaid(transcript: asked, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        // "Pausa" alone is a stop.
        return decision.stop || Self.isWholeOrder(decision)
    }

    /// Whether `words`, heard after the assistant's name, are an order though they do not open as one: written wrong or said with
    /// a sound before it ("abriu notas", with an app called so, "a nota comprar leite", "ó, abre o Safari"), or done here to the
    /// last word ("página anterior"). For telling a call from talk about the name. A comma or another mark before them says that
    /// there was a pause after the name.
    public func isAnOrderHeardWrong(_ words: String) -> Bool {
        let request = String(words.drop { !$0.isLetter && !$0.isNumber }), isPaused = request.count < words.count, now = Date()
        func said(_ text: String) -> Transcript {
            Transcript(id: UUID(), text: text, isFinal: true, locale: "", startedAt: now, updatedAt: now, providerID: "",
                       origin: .wakePhrase, soundWhileSaid: false)
        }
        if misheardOpening(said(request), sessionOpen: true, snapshot: nil, lastActionLine: nil) != nil
            || asRequested(said(request), inABrowser: nil).text != request { return true }
        // "Versailles, leu a página": with no pause, the name did it.
        if isPaused, SaidRequest.reading(request, called: true, pastToo: true)?.isCertain == true { return true }
        let tokens = LiveSpeechTokens(request).tokens
        func from(_ index: Int) -> Transcript { said(String(request[tokens[index].range.lowerBound...])) }
        // "É abre o Safari": the sound with no pause after it.
        if tokens.count > 1, request[tokens[0].range].lowercased() == "é", CalledByName.imperatives.contains(tokens[1].word) { return isACommand(from(1)) }
        // "Página anterior", "dez segundos para frente", "tá, rola para baixo": all of it is an order, with no word left over. Of
        // the name, "abre às nove" was read already.
        guard CalledByName.reading(of: request, paused: isPaused) == .unclear, !DeniedOrder.deniesAnOrder(request) else { return false }
        return ([0] + LeadWords.cuts(tokens.map(\.word))).contains { start in
            start < tokens.count && isWholeByItself(from(start), without: start + 1 < tokens.count ? from(start + 1) : nil)
        }
    }

    /// Whether the grammar does all of `asked` now, and its first word says what: the last words of some sentences are done
    /// whatever comes before them. What is only written down, or opened by its name, may be anything.
    private func isWholeByItself(_ asked: Transcript, without rest: Transcript?) -> Bool {
        func order(_ transcript: Transcript) -> FastPathDecision { evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil) }
        let whole = order(asked)
        guard !whole.stop, Self.isWholeOrder(whole), !whole.actions.contains(where: Self.writesOrOpens) else { return false }
        // `CalledByName` read what is asked of an item of the screen, and left out what may be news: "se inscreve na Copa do Mundo".
        if case .item? = whole.intent { return false }
        // "Para baixo" is an order only when it is all that was said: in "rola para baixo", the verb counts.
        guard let rest, wayAlone(in: rest) == nil else { return true }
        let last = order(rest)
        return last.actions != whole.actions || last.intent != whole.intent
    }

    private static func writesOrOpens(_ action: Action) -> Bool {
        switch action {
        case .typeText, .openApplication, .openURL: true
        default: false
        }
    }

    /// Quick, and it may say yes to what is not the name: `Addressing` decides.
    private func startsWithTheName(_ text: String) -> Bool {
        let opening = text.prefix(32).lowercased()
        return config.wakeWordVariants.contains(where: opening.contains)
    }

    /// Whether the grammar reads the whole of it as one order. With no call, an opening and a closing need the whole name of
    /// an app or of a site, and never one that only resembles it; a tab is also closed.
    private func isWholeOrder(_ asked: Transcript, called: Bool) -> Bool {
        if !called {
            let words = body(of: asked).words, rest = Array(words.dropFirst())
            let verb = words.first ?? "", closes = SaidRequest.closes(verb)
            guard rest.contains(where: closes ? SaidRequest.tabs.contains : OpenMicrophoneFilter.screenThings.contains)
                || (closes || ["abre", "abra", "open"].contains(verb)) && grammar.wholeNameOpening(rest) != nil else { return false }
        }
        let decision = evaluateAsSaid(transcript: asked, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        return !decision.stop && Self.isWholeOrder(decision)
    }

    /// What is left of the request without each of the lead words it opens with, the fewest taken away first.
    private func withoutLeadWords(_ transcript: Transcript) -> [Transcript] {
        let normalized = TextNormalizer.normalize(transcript.text)
        let stripped = Addressing.stripWake(normalized: normalized, original: transcript.text, config: config)
        let cuts = LeadWords.cuts(stripped.words, alsoDropping: LeadWords.enough)
        guard !cuts.isEmpty else { return [] }
        let tokens = LiveSpeechTokens(transcript.text).tokens
        let before = TextNormalizer.words(normalized).count - stripped.words.count
        return cuts.compactMap { cut in
            guard before + cut < tokens.count,
                  tokens[before..<(before + cut)].map(\.word) == Array(stripped.words[..<cut]) else { return nil }
            var rest = transcript
            rest.text = String(transcript.text[tokens[before + cut].range.lowerBound...])
            return rest
        }
    }

    private static func isWholeOrder(_ decision: FastPathDecision) -> Bool {
        decision.route == .local && decision.clarification == nil && decision.remainder == nil
            && (!decision.actions.isEmpty || decision.intent != nil)
    }

    private func evaluateAsSaid(
        transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> FastPathDecision {
        let decision = read(transcript, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine)
        guard !decision.stop else { return decision }
        let stripped = Addressing.stripWake(normalized: TextNormalizer.normalize(transcript.text), original: transcript.text, config: config)
        // "Acho que não rola para baixo", "chega de tela cheia": whoever called has it read by the model, whole, once it is all
        // said. In the room it is talk.
        let called = transcript.isDeliberate || stripped.hasWakeWord
        let denied = FastPathDecision(addressed: called, stop: false, route: called && transcript.isFinal ? .planner : .ignore, reason: .deniedOrder)
        if DeniedOrder.isEnoughOf(stripped.words) { return denied }
        guard !decision.actions.isEmpty || decision.intent != nil,
              let said = originalRemainderAfterWake(original: transcript.text, stripped: stripped, bodyNormalized: stripped.words.joined(separator: " "))
        else { return decision }
        guard let opening = DeniedOrder.reading(said) else {
            func order(_ words: String) -> FastPathDecision? {
                var piece = transcript
                (piece.text, piece.origin, piece.isFinal) = (words, .shortcut, true)
                let order = read(piece, sessionOpen: true, snapshot: snapshot, lastActionLine: lastActionLine)
                return order.stop || order.actions.isEmpty && order.intent == nil ? nil : order
            }
            return DeniedOrder.isDeniedFurtherOn(said, isDone: { order($0) != nil }, doesTheSame: {
                order($0).map { $0.actions == decision.actions && $0.intent == decision.intent } == true
            }) ? denied : decision
        }
        switch opening {
        case .alone: return FastPathDecision(addressed: decision.addressed, stop: false, route: .ignore, reason: .trivialFragment)
        // "não rola pra baixo, rola pra cima": the rest is for the model, which reads the two.
        case .withMoreAfter: return FastPathDecision(addressed: decision.addressed, stop: false, route: .planner, reason: .compositeCommand)
        }
    }

    /// The follow that "para de seguir a Ana Luz" takes back (`ItemRequest.stopsFollowing`), said with the name before it or without.
    /// `isTyped`: written by hand with nothing to stop, when the capitals of the name may be missing.
    public func stopsFollowing(_ text: String, isTyped: Bool = false) -> ItemRequest? {
        Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: config).originalRemainder
            .flatMap { ItemRequest.stopsFollowing($0, isTyped: isTyped) }
    }

    private func read(
        _ transcript: Transcript,
        sessionOpen: Bool,
        snapshot: AccessibilitySnapshot?,
        lastActionLine: String?
    ) -> FastPathDecision {
        if let opening = misheardOpening(transcript, sessionOpen: sessionOpen, snapshot: snapshot, lastActionLine: lastActionLine) {
            return opening
        }
        let original = transcript.text
        let normalized = TextNormalizer.normalize(original)
        let words = TextNormalizer.words(normalized)
        guard !words.isEmpty else {
            return FastPathDecision(addressed: false, stop: false, route: .ignore, reason: .trivialFragment)
        }

        // Bare wake word alone ("Versailles.", "Versailles,") opens the session
        // and waits for the command (fastpath.md §1.1).
        let stripped = Addressing.stripWake(normalized: normalized, original: original, config: config)

        // 1) Stop is pre-grammar (fastpath.md §2), including on partials (§6).
        //    Checked on the full normalized text (stop after a wake word counts).
        //    "Para de seguir a Ana Luz" stops nothing here: it is asked of an item, below.
        let stopProbe = stripped.words.isEmpty ? normalized : stripped.words.joined(separator: " ")
        let isQuestion = StopPhrases.endsAsAQuestion(original)
        if StopPhrases.isStop(normalized: stopProbe, config: config, isQuestion: isQuestion),
           stopsFollowing(original, isTyped: transcript.origin == .typed) == nil {
            return FastPathDecision(addressed: true, stop: true, route: .local, actions: [], reason: .stopPhrase)
        }
        if stripped.hasWakeWord, StopPhrases.isStop(normalized: normalized, config: config, isQuestion: isQuestion) {
            return FastPathDecision(addressed: true, stop: true, route: .local, actions: [], reason: .stopPhrase)
        }

        // 2) Addressing (§1): wake word, or open session + command-shaped.
        let afterWake = stripped.words
        let joinedAfter = afterWake.joined(separator: " ")
        let matchedNewItem = NewItemRequest.match(ArraySlice(afterWake))
        // Words the person called the assistant for (shortcut or keyboard) are for the assistant, whatever their
        // first word: the side-conversation filter below is only for speech overheard by an open microphone.
        // A partial is not a request yet: read as one, every growing fragment would start a planner draft.
        let called = transcript.origin == .typed || (transcript.isDeliberate && transcript.isFinal)
        // In an open voice session without a wake word, a bare non-tab new-item phrase without a verb
        // (such as "nova mensagem" or "another window") may be side conversation and must not press Cmd+N.
        // "Nova janela" and nothing else, in silence, is the command.
        let isANewWindow = transcript.wasSaidInSilence && ["nova janela", "janela nova", "new window"].contains(joinedAfter)
        let bareSpokenNewItem = !stripped.hasWakeWord && !called && !isANewWindow
            && matchedNewItem.map { !$0.hasVerb && $0.kind != .tab } == true
        // "Para baixo", "pra cima, por favor": with no verb, only as the whole of what was said, and never what a loudspeaker may have said.
        let wayAlone = wayAlone(in: transcript)
        let noteReading = NoteRequest.reading(original), note = noteReading == .forSomebody ? nil : noteReading
        // "Curte esse post", "comenta nesse post: …": the item and its button are found on the screen by the caller.
        let itemRequest = ItemRequest.read(stripped.originalRemainder ?? joinedAfter)
        let commandShaped = !bareSpokenNewItem && (
            Addressing.isCommandShaped(words: afterWake) || wayAlone != nil
            || matchedNewItem?.hasVerb == true
            || note != nil
            || itemRequest != nil
            // "Clica no vídeo da Ana", "deixa o de cima em tela cheia": which player is found on the screen, too.
            || VideoRequest.read(stripped.originalRemainder ?? joinedAfter) != nil
            || isPlannerShaped(joinedAfter)
            || isAddressedQuestion(joinedAfter)
            || isQuestionShaped(joinedAfter)
            || joinedAfter.hasPrefix("e ") || joinedAfter.hasPrefix("and ")
            // "tela cheia", "keep scrolling down…": a screen command, alone or first of several.
            || MediaCommands.startsWithIntent(words: TextNormalizer.words(Self.stripRequestLeadIns(joinedAfter)))
            // "mais" right after a scroll scrolls again.
            || (lastActionLine?.hasPrefix("scroll ") == true && FollowUpRequest.repeats(afterWake))
            // "aba anterior", "a quarta aba", "passa pra próxima aba"; "anterior" or "mais uma" right after a change
            // of tab. With no last action known, or only what an earlier request left, "anterior" alone is let through.
            || tabCommand(joinedAfter).map { command in
                TabCommands.startsAsRequest(words: TextNormalizer.words(Self.stripRequestLeadIns(joinedAfter)), command: command)
            } == true
            || TabCommands.reopens(words: afterWake) || isANewWindow
            || (TabCommands.isSwitchLine(lastActionLine)
                && TabCommands.isFollowUp(words: TextNormalizer.words(Self.stripRequestLeadIns(joinedAfter))))
            || (lastActionLine.map { FollowUpRequest.isKept($0, on: system) } ?? true && (joinedAfter == "anterior" || joinedAfter == "a anterior"))
        )
        let addressed = stripped.hasWakeWord || called || (sessionOpen && commandShaped)
        // A bare wake word followed by a long declarative is not a command to
        // the assistant (corpus #169 "Versailles is really crowded today").
        if stripped.hasWakeWord, !called, !commandShaped, afterWake.count >= 4,
           !isPlannerShaped(joinedAfter) {
            return FastPathDecision(addressed: false, stop: false, route: .ignore, reason: .notAddressed)
        }

        // Trivial fragments in an open session: ignore at zero cost (§1.2).
        if joinedAfter.isEmpty {
            return FastPathDecision(addressed: stripped.hasWakeWord, stop: false, route: .ignore, reason: .trivialFragment)
        }
        if isTrivialFragment(joinedAfter) && !stripped.hasWakeWord {
            return FastPathDecision(addressed: false, stop: false, route: .ignore, reason: .trivialFragment)
        }
        if isConversational(joinedAfter), sessionOpen || stripped.hasWakeWord || called {
            return FastPathDecision(addressed: true, stop: false, route: .ignore, reason: .trivialFragment)
        }
        if isBareWakeOnly(joinedAfter) {
            return FastPathDecision(addressed: true, stop: false, route: .ignore, reason: .trivialFragment)
        }

        // Incomplete imperatives ("abre o", "Versailles, rola") -> ignore (§3/§6).
        if joinedAfter == "abre o" || joinedAfter == "rola" || joinedAfter == "abre" || joinedAfter == "open" {
            return FastPathDecision(addressed: true, stop: false, route: .ignore, reason: .incompleteUtterance)
        }

        // Not addressed: parallel conversation / TV / citation -> ignore.
        // Exceptions: stop already handled above; clearly-command-shaped speech
        // outside a session goes to decision only when it starts with an
        // imperative verb and reads as an agent command (§1.3). Corpus: such
        // cases carry sessionOpen=true, so here we keep ignore.
        if !addressed {
            return FastPathDecision(addressed: false, stop: false, route: .ignore, reason: .notAddressed)
        }

        // 3) Grammar (§3). Composite -> planner (multiple dependent steps).
        let bodyNormalized = Self.stripRequestLeadIns(joinedAfter)
        if TabCommands.reopens(words: TextNormalizer.words(bodyNormalized)), let action = TabCommands.reopening {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [action],
                                    reason: stripped.hasWakeWord ? .wakeWord : .openSessionCommand)
        }
        // "Próxima", "a anterior", alone, with nothing playing and after no request of the media or of a tab: of what, only the
        // screen can tell. Called, it is for the model; in the room, for nobody.
        if transcript.wasSaidInSilence, Self.isABareStep(bodyNormalized), !FollowUpRequest.isOfMediaOrTab(lastActionLine) {
            // "Aba anterior" with its first word lost: in a browser, what was before and is feminine is a tab.
            if bodyNormalized == "a anterior", isBrowserInFront, let tab = tabDecision("aba anterior", wake: stripped.hasWakeWord, lastActionLine: nil) {
                return tab
            }
            return FastPathDecision(addressed: called || stripped.hasWakeWord, stop: false, route: called || stripped.hasWakeWord ? .planner : .ignore,
                                    reason: called || stripped.hasWakeWord ? .noMatch : .notAddressed)
        }
        if let wayAlone {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [wayAlone],
                                    reason: stripped.hasWakeWord ? .wakeWord : .openSessionCommand)
        }
        if let step = PageHistory.step(TextNormalizer.words(bodyNormalized)),
           PageHistory.isKept(by: snapshot?.app.bundleID ?? appResolver?.frontBundleID(), showing: snapshot) {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [step],
                                    reason: stripped.hasWakeWord ? .wakeWord : .openSessionCommand)
        }
        // "próxima aba" is keys alone; "aba 4" and "a aba do X" are resolved on the tab strip by the caller.
        if let decision = tabDecision(bodyNormalized, wake: stripped.hasWakeWord, lastActionLine: lastActionLine) {
            return decision
        }
        if let itemRequest {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [],
                                    reason: stripped.hasWakeWord ? .wakeWord : .openSessionCommand, intent: .item(itemRequest))
        }
        // "cria uma nota", "nota nova", "nova aba", "create a document": one new, empty item in the app in front.
        // With a title the request also writes, which is not this instant step.
        if let item = NewItemRequest.match(ArraySlice(TextNormalizer.words(bodyNormalized))), item.title == nil,
           let combo = item.shortcut {
            let reason = stripped.hasWakeWord ? FastPathReason.wakeWord : FastPathReason.openSessionCommand
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [.press(combo)],
                                    reason: reason, actionItemKinds: [item.kind])
        }
        let itemWords = TextNormalizer.words(bodyNormalized)
        let itemOriginal = originalRemainderAfterWake(original: original, stripped: stripped, bodyNormalized: bodyNormalized)
        let item = CompoundRequest.sayingTheWriting(words: itemWords, original: itemOriginal) ?? (itemWords, itemOriginal)
        // "cria uma nota chamada Tarefas para mim": the shortcut at once, then the title written straight into the
        // new item, whole, as after an opening (`CompoundRequest.titledNewItem`).
        if let titled = CompoundRequest.titledNewItem(words: item.words, original: item.original, maker: maker) {
            return FastPathDecision(addressed: true, stop: false, route: .planner, actions: [titled.action],
                                    reason: .compositeCommand, remainder: titled.remainder,
                                    directWriteTitle: titled.directWriteTitle, actionItemKinds: [titled.kind])
        }
        // "no TextEdit, cria um documento novo e escreve …" (M8): the app named as a place comes forward, the new
        // item is made at once, and only the rest goes on, so the text never lands in the document already open.
        if let split = CompoundRequest.newItemThenRest(
            words: item.words,
            original: item.original,
            system: system,
            maker: maker,
            parse: { prefix, originalPrefix in
                grammar.parse(normalized: prefix, originalRemainder: originalPrefix, snapshot: snapshot, lastActionLine: lastActionLine)
            }
        ) {
            guard let remainder = split.remainder else {
                return FastPathDecision(addressed: true, stop: false, route: .local, actions: split.actions,
                                        reason: .compositeCommand, actionItemKinds: split.itemKinds)
            }
            return FastPathDecision(addressed: true, stop: false, route: .planner, actions: split.actions,
                                    reason: .compositeCommand, remainder: remainder,
                                    directWriteTitle: split.directWriteTitle, actionItemKinds: split.itemKinds)
        }
        // "escreve num documento novo um poema" (N1): the new item is made at once in the app in front, and only
        // the writing goes on ("escreve um poema"), so nothing is typed into the item already open.
        if let split = CompoundRequest.writeIntoNewItem(
            words: TextNormalizer.words(bodyNormalized),
            original: originalRemainderAfterWake(original: original, stripped: stripped, bodyNormalized: bodyNormalized)
        ) {
            return FastPathDecision(addressed: true, stop: false, route: .planner, actions: split.actions,
                                    reason: .compositeCommand, remainder: split.remainder,
                                    actionItemKinds: split.itemKinds)
        }
        // "write this down: call the bank" is never typed as it was said.
        if noteReading != nil {
            return FastPathDecision(addressed: true, stop: false, route: .planner, reason: .openEndedTask)
        }
        // Explicit @-mentioned application on a simple open/go command resolves directly
        // by bundle ID without relying on fuzzy app-name recognition.
        if let mentionedOpen = directMentionedOpenAction(
            bodyNormalized: bodyNormalized,
            mentions: transcript.mentionedApplications
        ) {
            let reason = stripped.hasWakeWord ? FastPathReason.wakeWord : FastPathReason.openSessionCommand
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [mentionedOpen], reason: reason)
        }
        let bodyOriginal = originalRemainderAfterWake(original: original, stripped: stripped, bodyNormalized: bodyNormalized)
        // "volta para o Notas e pausa a música": the app comes forward and a system key does the rest, no model.
        if let both = CompoundRequest.openingAndSystemKey(
            words: TextNormalizer.words(bodyNormalized),
            original: bodyOriginal,
            parse: { part, originalPart in
                grammar.parse(normalized: part, originalRemainder: originalPart, snapshot: snapshot, lastActionLine: lastActionLine)
            }
        ) {
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [both.opening],
                                    reason: .compositeCommand, intent: both.intent)
        }
        switch grammar.parse(
            normalized: bodyNormalized,
            originalRemainder: bodyOriginal,
            snapshot: snapshot,
            lastActionLine: lastActionLine
        ) {
        case let .local(actions):
            let reason = stripped.hasWakeWord ? FastPathReason.wakeWord : FastPathReason.openSessionCommand
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: actions, reason: reason,
                                    textPlacement: grammar.placement(of: actions, dictatedIn: bodyOriginal))
        case let .intent(intent):
            // Resolved on the screen by the caller: no canonical line here. A volume command says so in its reason.
            let reason: FastPathReason = switch intent {
            case let .volume(steps): steps > 0 ? .volumeUp : .volumeDown
            case .mute: .volumeMute
            default: stripped.hasWakeWord ? .wakeWord : .openSessionCommand
            }
            return FastPathDecision(addressed: true, stop: false, route: .local, actions: [], reason: reason,
                                    intent: intent)
        case let .clarify(clarification):
            // Answered with a sentence: route stays `.local` with no actions, so nothing downstream clicks or
            // asks a model.
            return FastPathDecision(
                addressed: true, stop: false, route: .local, actions: [], reason: .unresolvedTarget,
                clarification: clarification
            )
        case let .decision(reason):
            return FastPathDecision(addressed: true, stop: false, route: .decision, actions: [], reason: reason)
        case let .noMatch(reason):
            let bodyWords = TextNormalizer.words(bodyNormalized)
            // A compound request that starts by opening an app: the opening and the instant "new item"
            // shortcuts right after it run now, in order; the rest goes to the model with the screen they
            // leave. Nothing of the request is dropped.
            if reason == .compositeCommand, let split = CompoundRequest.leadingLocalSteps(
                words: item.words,
                original: item.original,
                parse: { prefix, originalPrefix in
                    grammar.parse(
                        normalized: prefix, originalRemainder: originalPrefix,
                        snapshot: snapshot, lastActionLine: lastActionLine
                    )
                }
            ) {
                guard let remainder = split.remainder else {
                    return FastPathDecision(
                        addressed: true, stop: false, route: .local,
                        actions: split.actions, reason: .compositeCommand,
                        actionItemKinds: split.itemKinds
                    )
                }
                return FastPathDecision(
                    addressed: true, stop: false, route: .planner,
                    actions: split.actions, reason: .compositeCommand, remainder: remainder,
                    directWriteTitle: split.directWriteTitle,
                    actionItemKinds: split.itemKinds
                )
            }
            // "entra no <site> e coloca X", "pesquisa X no <site>" with no browser named: the page opens locally
            // in the default browser, as after "abre o <navegador>"; only the choice of what to play is left
            // to the model. Which sites there are is `SearchSites.standard`.
            if reason != .incompleteUtterance, let site = SearchSites.request(words: bodyWords, original: bodyOriginal) {
                let local = stripped.hasWakeWord ? FastPathReason.wakeWord : FastPathReason.openSessionCommand
                guard let remainder = site.remainder else {
                    return FastPathDecision(addressed: true, stop: false, route: .local, actions: [site.action], reason: local)
                }
                return FastPathDecision(
                    addressed: true, stop: false, route: .planner, actions: [site.action],
                    reason: .compositeCommand, remainder: remainder
                )
            }
            if reason == .compositeCommand || reason == .openEndedTask {
                return FastPathDecision(addressed: true, stop: false, route: .planner, actions: [], reason: reason)
            }
            if reason == .incompleteUtterance {
                return FastPathDecision(addressed: true, stop: false, route: .ignore, actions: [], reason: reason)
            }
            // No grammar match on addressed speech: planner for open tasks/questions,
            // ignore for conversational fragments that are not commands (§5).
            if isPlannerShaped(joinedAfter) || isQuestionShaped(joinedAfter) || isAddressedQuestion(joinedAfter) {
                return FastPathDecision(addressed: true, stop: false, route: .planner, actions: [], reason: .openEndedTask)
            }
            if isConversational(joinedAfter) {
                return FastPathDecision(addressed: true, stop: false, route: .ignore, actions: [], reason: .trivialFragment)
            }
            return FastPathDecision(addressed: true, stop: false, route: .planner, actions: [], reason: reason)
        }
    }

    /// Records a finished turn for session management by the caller (§1.2);
    /// the engine itself is stateless, this keeps the API stable for Phase 2.
    public func noteTurnEnded(addressed: Bool, at date: Date) {
        _ = addressed; _ = date
    }

    // MARK: - tabs

    private func tabCommand(_ joined: String) -> TabCommands.Command? {
        TabCommands.parse(words: TextNormalizer.words(Self.stripRequestLeadIns(joined)), site: grammar.tabSite)
    }

    private func tabDecision(_ body: String, wake: Bool, lastActionLine: String?) -> FastPathDecision? {
        let local = wake ? FastPathReason.wakeWord : FastPathReason.openSessionCommand
        func decision(_ actions: [Action], intent: ScreenIntent? = nil) -> FastPathDecision {
            FastPathDecision(addressed: true, stop: false, route: .local, actions: actions, reason: local, intent: intent)
        }
        if let offset = TabCommands.followUp(words: TextNormalizer.words(body), lastActionLine: lastActionLine) {
            return decision(TabCommands.actions(offset: offset))
        }
        switch tabCommand(body) {
        case let .step(offset): return decision(TabCommands.actions(offset: offset))
        case let .select(target): return decision([], intent: .tab(target))
        case let .close(name): return decision([], intent: .closeTab(name: name))
        case nil: return nil
        }
    }

    private static func isABareStep(_ body: String) -> Bool {
        ["proxima", "proximo", "anterior", "a proxima", "o proximo", "a anterior", "o anterior", "next", "previous"].contains(body)
    }

    // MARK: - heuristics

    private func isTrivialFragment(_ joined: String) -> Bool {
        let trivial: Set<String> = [
            "um", "e", "eh", "hmm", "ah", "uh", "mm",
            // Sounds and leftovers of speech, whole utterance only. They were set aside for not starting with a
            // command verb; a request made with the shortcut skips that filter, so they are named here.
            "hum", "hm", "hmmm", "uhum", "aham", "ahn", "ha", "oh", "uhm", "umm", "er", "huh", "mhm", "uh huh",
            "ta", "ta bom", "ta certo", "ta ok", "ok", "okay", "certo", "all right", "alright", "got it",
            "obrigado", "obrigada", "muito obrigado", "muito obrigada", "thanks", "thank you",
        ]
        return trivial.contains(joined)
    }

    private func isBareWakeOnly(_ joined: String) -> Bool {
        joined.isEmpty
    }

    private func isQuestionShaped(_ joined: String) -> Bool {
        let openers = ["que horas", "onde fica", "o que voce sabe", "what time", "onde"]
        return openers.contains { joined.hasPrefix($0) }
    }

    private func isPlannerShaped(_ joined: String) -> Bool {
        let markers = [
            "organiza", "resume", "conta uma", "tell me", "summarize", "arrasta", "drag",
            "escreve um e-mail", "write an email", "manda um e-mail", "send an email", "manda um email", "send an email",
            "manda ", "lembra", "remind", "cria um lembrete", "create a reminder", "cria um",
            "procura por", "search for", "fecha tudo", "close everything", "reinicia", "reinicia o app",
            "desliga o bluetooth", "desliga o", "ativa o modo", "ativa o",
            "quero que voce", "nao quero que voce abra nada",
            "fala para", "onde fica o botao", "acha o botao", "liga para", "liga para o", "call ",
            "forca o fechamento", "cola o texto", "copia isso", "copia o", "cola "
        ]
        return markers.contains { joined.contains($0) }
    }

    private func isConversational(_ joined: String) -> Bool {
        let markers = [
            "ta bom valeu", "tá bom, valeu", "valeu", "obrigado, pode parar"
        ]
        if markers.contains(joined) { return true }
        // Short acknowledgments without an imperative verb.
        let acks: Set<String> = ["ta bom valeu", "beleza", "ok valeu", "entendi"]
        return acks.contains(joined)
    }

    /// Addressed-to-me conversational openers that are questions/tasks for the
    /// planner rather than a grammar command (corpus #106-#109, #175).
    private func isAddressedQuestion(_ joined: String) -> Bool {
        let openers = [
            "que horas", "onde fica", "o que voce sabe", "what time", "conta uma piada",
            "tell me a joke", "quem e", "quanto custa", "como funciona"
        ]
        return openers.contains { joined.hasPrefix($0) }
    }

    /// Strips polite/request lead-ins so the grammar sees the command verb:
    /// "por favor abre o terminal", "pode abrir o Safari",
    /// "voce consegue abrir o terminal", "please scroll down", "can you open...".
    private static let politeModals: Set<String> = ["pode", "poderia", "podia", "consegue"]

    static func stripRequestLeadIns(_ joined: String) -> String {
        var words = TextNormalizer.words(joined)
        func drop(prefix: [String]) {
            if Array(words.prefix(prefix.count)) == prefix { words.removeFirst(prefix.count) }
        }
        drop(prefix: ["por", "favor"])
        // "Você pode fechar o X?" asks for it, as "pode fechar" does.
        if words.count > 2, ["voce", "vc"].contains(words[0]), Self.politeModals.contains(words[1]) { words.removeFirst(2) }
        if words.count > 2, ["could", "would", "will"].contains(words[0]), words[1] == "you" { words.removeFirst(2) }
        if words.count > 1, ["poderia", "podia"].contains(words[0]) { words.removeFirst() }
        drop(prefix: ["pode"])
        drop(prefix: ["consegue"])
        drop(prefix: ["can", "you"])
        drop(prefix: ["please"])
        drop(prefix: ["rapido"])
        drop(prefix: ["agora"])
        drop(prefix: ["e"])
        drop(prefix: ["and"])
        // "para mim abre o Safari": drop the benefactive preposition phrase.
        if words.count >= 3, words[0] == "para",
           ["mim", "ele", "ela", "voce", "nos", "eles", "elas", "ti"].contains(words[1]) {
            words.removeFirst(2)
        }
        // After lead-ins, "abrir/fechar" infinitives act as imperatives.
        if let first = words.first {
            switch first {
            case "abrir": words[0] = "abre"
            case "fechar": words[0] = "fecha"
            case "voltar": break // bare "voltar" is itself a nav command
            default: break
            }
        }
        return words.joined(separator: " ")
    }

    private func originalRemainderAfterWake(
        original: String,
        stripped: Addressing.Stripped,
        bodyNormalized: String
    ) -> String? {
        guard let remainder = stripped.originalRemainder else { return nil }
        // When lead-ins were stripped, the original tail is approximate
        // (word-count alignment); literal `type` tails survive because the
        // type verb is first and no lead-in applies. For safety, when the
        // normalized body differs from the stripped words, recompute tail by
        // dropping (strippedWords - bodyWords) leading tokens.
        let strippedWords = TextNormalizer.words(TextNormalizer.normalize(remainder))
        let bodyWords = TextNormalizer.words(bodyNormalized)
        let dropCount = max(0, strippedWords.count - bodyWords.count)
        guard dropCount > 0 else { return remainder }
        let tokens = remainder.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard dropCount < tokens.count else { return remainder }
        return tokens.dropFirst(dropCount).joined(separator: " ")
    }

    /// Resolves a single-intent open/go command targeting an explicitly `@`-mentioned application
    /// directly to its bundle identifier without relying on name recognition.
    private func directMentionedOpenAction(
        bodyNormalized: String,
        mentions: [MentionedApplication]
    ) -> Action? {
        guard mentions.count == 1 else { return nil }
        let mention = mentions[0]
        let bundleID = mention.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return nil }

        let words = TextNormalizer.words(bodyNormalized)
        guard let verb = words.first else { return nil }
        let isOpen = ["abre", "abra", "abrir", "open"].contains(verb)
        let isGo = ["vai", "go"].contains(verb)
        guard isOpen || isGo else { return nil }

        var rest = Array(words.dropFirst())
        if isGo, let first = rest.first, ["para", "to", "for"].contains(first) {
            rest.removeFirst()
        }
        if let first = rest.first, ["o", "a", "os", "as", "um", "uma", "the", "an"].contains(first) {
            rest.removeFirst()
        }
        while !rest.isEmpty {
            if rest.suffix(2) == ["por", "favor"]
                || rest.suffix(2) == ["pra", "mim"]
                || rest.suffix(2) == ["para", "mim"]
                || rest.suffix(2) == ["for", "me"] {
                rest.removeLast(2)
            } else if let last = rest.last, last == "please" {
                rest.removeLast()
            } else {
                break
            }
        }
        guard !rest.isEmpty else { return nil }

        let target = rest.joined(separator: " ")
        let normalizedDisplay = TextNormalizer.normalize(mention.displayName)
        let normalizedBundle = TextNormalizer.normalize(bundleID)
        guard (!normalizedDisplay.isEmpty && target == normalizedDisplay)
            || (!normalizedBundle.isEmpty && target == normalizedBundle) else {
            return nil
        }
        return .openApplication(name: bundleID)
    }
}
