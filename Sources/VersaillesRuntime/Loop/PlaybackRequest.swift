import Foundation
import VersaillesCore

/// A request to have something played ("coloca a música …", "play …"). It is done when it plays, not when the
/// model says so: opening a search for it is half the way. The loop checks for sound before it accepts `done`,
/// and waits for what a page lists instead of pausing a fixed time.
enum PlaybackRequest {
    /// New rounds asked when the model says `done` and nothing plays; then the person is told.
    static let extraRounds = 2
    /// The longest a `done` waits for the sound to start.
    static let soundWait: Duration = .milliseconds(2_500)
    /// The longest a round waits for an opened page to list what it was opened for.
    static let pageWait: Duration = .milliseconds(4_000)
    /// The longest a click waits for the sound before the model is asked what else to do.
    static let clickWait: Duration = .milliseconds(1_500)
    static let pollInterval: Duration = .milliseconds(200)
    static let note = "Nothing is playing yet. Start what was asked from this screen, then done."
    /// New rounds for something of the screen the request was said on: only to press what a stopped video still asks for.
    static let roundsHere = 1

    /// Whether the words hold a verb that may ask for playback; `asks` decides once it is known what was opened.
    static func mightAsk(_ text: String) -> Bool {
        verb(in: words(text)) != nil
    }

    /// "toca" and "play" ask for playback by themselves. "coloca", "bota", "põe" and "put on" put anything
    /// anywhere: they count with a word for something played, or once a media site or app was opened.
    static func asks(_ text: String, opened: [Action]) -> Bool {
        let words = words(text)
        guard let verb = verb(in: words) else { return false }
        if verb == .play { return true }
        return !putsSomewhere(words) && (!mediaWords.isDisjoint(with: words) || opened.contains(where: opensMedia))
    }

    /// What is asked for after the playing, as written: "toca Queen e abre o Notas". While there is something left, sound does
    /// not end the request.
    static func orderAfterPlaying(_ text: String) -> String? {
        guard let asked = verb(in: words(text)) else { return nil }
        return NextOrder.after(text) { verb(in: words($0)) == asked }
    }

    /// Whether the request is only to play something, so that the sound is all there is to wait for: after the verb, just a name and
    /// where to play it. Anything else keeps the request going until the model says it is done: missing what was asked for after
    /// the playing is worse than taking longer. A name with "e" in it is written with capitals, or is a single word: "Simon e
    /// Garfunkel", but not "Queen e curte o vídeo".
    static func asksOnlyToPlay(_ text: String) -> Bool {
        guard orderAfterPlaying(text) == nil else { return false }
        let said = text.split(whereSeparator: \.isWhitespace).map(String.init), folded = said.map { words($0).joined() }
        func isVerb(_ index: Int, _ verbs: Set<String>) -> Bool {
            verbs.contains(folded[index]) && (index == 0 || beforeVerb.contains(folded[index - 1]) || endsAPart(said[index - 1]))
        }
        guard let verb = said.indices.first(where: { isVerb($0, ["toca", "toque", "tocar", "play"]) })
            ?? said.indices.first(where: { isVerb($0, ["coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha", "put"]) }) else { return true }
        guard Set(folded[..<verb]).isDisjoint(with: ["enquanto", "while"]) else { return false }
        var end = said.count
        while end > verb + 1, polite.contains(folded[end - 1]) { end -= 1 }
        let name = verb + 1
        for index in said.indices[name..<max(name, end)] where index > name {
            if goesOn.contains(said[index].filter { $0.isLetter }.folding(options: .diacriticInsensitive, locale: nil)) { return false }
            guard joining.contains(folded[index]) || endsAPart(said[index - 1]) else { continue }
            let rest = (joining.contains(folded[index]) ? index + 1 : index)..<end
            // After a full stop the capital says nothing.
            let startsASentence = [".", "!", "?"].contains { said[index - 1].hasSuffix($0) } && endsAPart(said[index - 1])
            // "… e dá o play" is still the playing.
            guard rest.count > 1, !folded[rest].contains("play") else { continue }
            guard !startsASentence, said[rest].allSatisfy({ word in
                let first = word.first { $0.isLetter || $0.isNumber }
                return first.map { $0.isUppercase || $0.isNumber } ?? true || inAName.contains(words(word).joined())
            }) else { return false }
        }
        return true
    }

    /// "Queen," and "Queen.", not "Mr.".
    private static func endsAPart(_ word: String) -> Bool {
        [",", ";", ".", "!", "?"].contains { word.hasSuffix($0) } && !["mr", "mrs", "ms", "dr", "st", "feat", "ft"].contains(words(word).joined())
    }

    private static let joining: Set<String> = ["e", "and", "depois", "then"]
    private static let inAName: Set<String> = [
        "o", "a", "os", "as", "do", "da", "de", "dos", "das", "e", "no", "na", "em", "com", "feat", "ft", "the", "of", "and", "by", "on", "in",
    ]
    private static let polite: Set<String> = ["por", "favor", "please", "ai", "agora", "now", "pra", "para", "mim", "for", "me", "thanks", "obrigado", "obrigada"]
    /// Written without a capital after the start of the name: when, from where or how to play, or something else to do.
    private static let goesOn: Set<String> = [
        "ja", "partir", "desde", "enquanto", "seguida", "tambem", "quero", "queria", "curte", "quando", "ate", "durante", "loop", "minuto", "minutos",
        "horas", "vezes", "aleatorio", "also", "while", "afterwards", "until", "beginning", "start", "starting", "minute", "minutes", "hours", "twice",
        "repeat", "shuffle", "like",
    ]

    /// For the round after a click planned before the media opened, which found nothing to click any more.
    static func playsNote(rest: String) -> String {
        "What was asked to play is playing. Do not start it again: do only what is left of the request (\(rest)), then done."
    }

    static func isAClick(_ action: Action) -> Bool {
        switch action {
        case .click, .performElementAction: true
        default: false
        }
    }

    /// Whether the last step only went to look: an app or a search page was opened. Nothing asked can be playing
    /// from that alone, so `done` there is not worth waiting on.
    static func onlyLooked(_ lastActed: Action?) -> Bool {
        switch lastActed {
        case .openApplication:
            return true
        case let .openURL(url):
            let path = url.path().lowercased()
            return path.contains("search") || path.contains("results")
        default:
            return false
        }
    }

    /// Whether what was asked is playing. With silence before the request, a sound is proof, and so is what the screen shows
    /// (`isSeenToPlay`): most videos of a feed make none. With something already sounding, neither tells which one it is:
    /// then a pause button, or an address of one track that was not there.
    /// `pressed`: where the press that was to start it landed. `earlier`: the reading before `screen`.
    static func isPlaying(
        soundBefore: Bool, soundNow: Bool?, acted: Bool,
        screenBefore: AccessibilitySnapshot?, screen: AccessibilitySnapshot?,
        pressed: Rect? = nil, earlier: AccessibilitySnapshot? = nil
    ) -> Bool {
        guard soundBefore else {
            return soundNow == true || acted && isSeenToPlay(on: screen, since: screenBefore, pressed: pressed, earlier: earlier)
        }
        guard acted, let screen else { return false }
        return !ScreenIntentResolver.buttons(in: screen.elements, named: ScreenControlVocabulary.pause).isEmpty
            || !trackAddresses(screen).subtracting(screenBefore.map(trackAddresses) ?? []).isEmpty
    }

    // MARK: - What the screen shows of it

    /// Whether the screen shows that it plays, whatever sounds. The first of these is enough: a pause button that was not there, the
    /// player's own words ("Tocando em 3 de 120 s"), or a bar or a time that moved since the `earlier` reading.
    static func isSeenToPlay(
        on screen: AccessibilitySnapshot?, since before: AccessibilitySnapshot?, pressed: Rect?, earlier: AccessibilitySnapshot?
    ) -> Bool {
        guard let screen else { return false }
        let isNew = before.map { isAnotherScreen(screen, than: $0) } ?? true
        let shown = controls(ScreenControlVocabulary.pause, on: screen), paused = isNew ? [] : before.map { controls(ScreenControlVocabulary.pause, on: $0) } ?? []
        // Of a page that opened, only its own video tells: an advertisement beside it plays by itself.
        let pauses = isNew ? ofTheMainVideo(shown, on: screen) : shown
        if isNew, isMainVideoStopped(on: screen) { return false }
        // Beside another video that was playing already, only the button that was pressed tells.
        if paused.isEmpty ? !pauses.isEmpty : isOne(of: pauses, at: pressed) && !isOne(of: paused, at: pressed) { return true }
        guard paused.isEmpty else { return false }
        let told = isNew ? [] : Set(before?.elements.compactMap(PlayerTimes.words) ?? [])
        if screen.elements.contains(where: { PlayerTimes.saysItPlays($0) && !told.contains(PlayerTimes.words($0) ?? "") }) { return true }
        guard let earlier, !isAnotherScreen(screen, than: earlier) else { return false }
        return PlayerTimes(screen).moved(since: PlayerTimes(earlier))
    }

    /// Whether the page that opened shows its video stopped, waiting for one more press: a button to play it, by its name or in the middle
    /// of the video, and nothing that pauses it. The button of another video of that page says nothing of this one.
    static func isSeenStopped(on screen: AccessibilitySnapshot) -> Bool {
        guard ofTheMainVideo(controls(ScreenControlVocabulary.pause, on: screen), on: screen).isEmpty else { return false }
        let plays = controls(ScreenControlVocabulary.play, on: screen)
        guard let video = PlayerOnScreen.surface(among: screen.elements)?.frame else { return !plays.isEmpty }
        return plays.contains { PlayerControls.isOnThePlayer($0, video) } || screen.elements.contains { element in
            guard element.role == .button, element.isEnabled, let frame = element.frame, frame.size.width * 2 < video.size.width else { return false }
            return abs(frame.center.x - video.center.x) <= video.size.width / 10 && abs(frame.center.y - video.center.y) <= video.size.height / 10
        }
    }

    /// The buttons on the main video of the page; all of them where nothing has the shape of one.
    private static func ofTheMainVideo(_ buttons: [ScreenElement], on screen: AccessibilitySnapshot) -> [ScreenElement] {
        guard let video = PlayerOnScreen.surface(among: screen.elements)?.frame else { return buttons }
        return buttons.filter { PlayerControls.isOnThePlayer($0, video) }
    }

    /// Whether the main video of the page has the button that plays it: what moves elsewhere is something else.
    private static func isMainVideoStopped(on screen: AccessibilitySnapshot) -> Bool {
        PlayerOnScreen.surface(among: screen.elements) != nil && ofTheMainVideo(controls(ScreenControlVocabulary.pause, on: screen), on: screen).isEmpty
            && !ofTheMainVideo(controls(ScreenControlVocabulary.play, on: screen), on: screen).isEmpty
    }

    /// Another page, another window or another application.
    static func isAnotherScreen(_ now: AccessibilitySnapshot, than before: AccessibilitySnapshot) -> Bool {
        now.isAnotherPage(than: before) || OnePressRequest.isAnotherWindow(now, than: before)
    }

    /// The buttons of the page's players. A floating video is of another tab.
    private static func controls(_ names: Set<String>, on screen: AccessibilitySnapshot) -> [ScreenElement] {
        ScreenIntentResolver.buttons(in: screen.elements, named: names).filter { $0.subrole != ScreenElement.floatingPlayerSubrole }
    }

    private static func isOne(of buttons: [ScreenElement], at place: Rect?) -> Bool {
        guard let place else { return false }
        return buttons.contains { $0.frame.map { $0.contains(place.center) || place.contains($0.center) } == true }
    }

    /// Whether the media pressed for this request is open and plays by what the screen shows, whatever sounds: a pause button that was
    /// not there before it. Over a sound that was there already, the address of one track that was not is enough too.
    static func hasOpened(soundBefore: Bool, screenBefore: AccessibilitySnapshot?, screen: AccessibilitySnapshot?) -> Bool {
        guard let screen else { return false }
        func pauses(_ screen: AccessibilitySnapshot) -> Bool {
            !ScreenIntentResolver.buttons(in: screen.elements, named: ScreenControlVocabulary.pause).isEmpty
        }
        if pauses(screen), screenBefore.map(pauses) != true { return true }
        return soundBefore && !trackAddresses(screen).subtracting(screenBefore.map(trackAddresses) ?? []).isEmpty
    }

    /// How many results of the page opened for `url` are on screen: links and buttons with a name, inside the web
    /// content when the screen says where it is, that were not there `before` it was opened. Zero until one of
    /// them holds two of the words searched (one, when only one was), so the header of a page still loading does
    /// not pass for its results. Fields, texts, tabs, the window title and the address never count.
    static func newResults(
        in snapshot: AccessibilitySnapshot, before: AccessibilitySnapshot?, openedFor url: URL
    ) -> Int {
        let new = newNames(in: snapshot, before: before, of: [.link, .button])
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.compactMap(\.value) ?? []
        let searched = query.isEmpty ? [url.lastPathComponent] : query
        let terms = Set(searched.flatMap { words($0.replacingOccurrences(of: "+", with: " ")) }.filter { $0.count >= 3 })
        let needed = min(2, terms.count)
        guard terms.isEmpty || new.contains(where: { terms.intersection(words($0)).count >= needed }) else { return 0 }
        return new.count
    }

    /// The links a page opened just now lists, whatever their titles say: a name heard wrong ("Claire Deloon") is written in
    /// none of them. Empty until there are enough of them to be a list, each with a title: the header of a page still loading
    /// has only a word or two in each link. The caller takes them once two readings in a row find the same.
    static func newList(in snapshot: AccessibilitySnapshot, before: AccessibilitySnapshot?) -> [String] {
        let links = newNames(in: snapshot, before: before, of: [.link])
        return links.count { words($0).count >= 3 } >= shortestList ? links : []
    }

    private static let shortestList = 3

    private static func newNames(
        in snapshot: AccessibilitySnapshot, before: AccessibilitySnapshot?, of roles: Set<ElementRole>
    ) -> [String] {
        func name(_ element: ScreenElement) -> String? {
            guard roles.contains(element.role) else { return nil }
            return [element.title, element.label].compactMap { $0 }.first { !$0.isEmpty }
        }
        let earlier = Set(before?.elements.compactMap(name) ?? [])
        let page = snapshot.elements.first { $0.rawRole == "AXWebArea" }?.frame
        return snapshot.elements.compactMap { element -> String? in
            guard let shown = name(element), !earlier.contains(shown) else { return nil }
            if let page, element.frame.map({ page.contains($0.center) }) != true { return nil }
            return shown
        }
    }

    static func notPlayingMessage(opened: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if SpokenMessages.isPortuguese(preferredLanguages) {
            return opened ? "Abri, mas não consegui fazer tocar." : "Não consegui fazer tocar."
        }
        return opened ? "I opened it, but I could not get it to play." : "I could not get it to play."
    }

    private enum Verb { case play, put }

    static let mediaWords: Set<String> = [
        "musica", "musicas", "cancao", "video", "videos", "clipe", "clip", "playlist", "album", "podcast",
        "episodio", "filme", "trailer", "song", "songs", "music", "movie", "episode",
    ]
    /// Words that make the request a change to a player or a list, not something to play; "como", a question.
    static let otherRequests: Set<String> = [
        "volume", "mudo", "mute", "legenda", "legendas", "caption", "captions", "subtitle", "subtitles", "cheia", "fullscreen", "velocidade", "speed",
        "fila", "queue", "como", "how",
    ]
    /// What may come before the verb: nothing, or a word that joins or softens a command.
    private static let beforeVerb: Set<String> = [
        "e", "and", "then", "depois", "entao", "ai", "la", "pra", "para", "favor", "pode", "you", "please",
        "versailles", "youtube", "spotify",
    ]

    private static func verb(in words: [String]) -> Verb? {
        guard otherRequests.isDisjoint(with: words) else { return nil }
        var put = false
        for (index, word) in words.enumerated() where index == 0 || beforeVerb.contains(words[index - 1]) {
            let next = index + 1 < words.count ? words[index + 1] : ""
            switch word {
            // "toca no botão" is a tap.
            case "toca", "toque", "tocar":
                if !isTap(words[(index + 1)...]) { return .play }
            case "play": return .play
            case "coloca", "coloque", "colocar", "bota", "bote", "botar", "poe", "ponha": put = true
            case "put" where next == "on": put = true
            default: break
            }
        }
        return put ? .put : nil
    }

    /// "toca no botão", "toque duas vezes na foto", "toca o botão enviar".
    private static func isTap(_ object: ArraySlice<String>) -> Bool {
        guard let first = object.first else { return false }
        if ["no", "na", "nos", "nas", "em"].contains(first) { return true }
        let rest = object.drop { ["o", "a", "os", "as", "esse", "essa", "uma", "duas", "tres"].contains($0) }
        return rest.first.map { ["vez", "vezes", "botao", "tecla", "icone", "link", "campo"].contains($0) } ?? false
    }

    /// "coloca o vídeo na pasta Viagem": the thing goes to a place that is not a player.
    private static func putsSomewhere(_ words: [String]) -> Bool {
        words.indices.dropLast().contains { index in
            guard ["na", "no", "nas", "nos", "em", "numa", "num", "into"].contains(words[index]) else { return false }
            let place = words[(index + 1)...].first { !["o", "a", "the", "app", "aplicativo", "site", "meu"].contains($0) }
            return place.map { !players.contains($0) } ?? false
        }
    }

    private static let players: Set<String> = [
        "youtube", "spotify", "soundcloud", "deezer", "music", "musica", "podcasts", "tv", "netflix", "vlc", "quicktime",
        "loop", "repeat",
    ]

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func opensMedia(_ action: Action) -> Bool {
        switch action {
        case let .openURL(url):
            let host = url.host()?.lowercased() ?? ""
            return ["youtube.com", "youtu.be", "spotify.com", "soundcloud.com", "deezer.com", "music.apple.com"]
                .contains { host == $0 || host.hasSuffix("." + $0) }
        case let .openApplication(name):
            return !Set(["musica", "music", "spotify", "podcasts", "tv"]).isDisjoint(with: words(name))
        default:
            return false
        }
    }

    private static func trackAddresses(_ snapshot: AccessibilitySnapshot) -> Set<String> {
        Set(snapshot.elements.compactMap { element in
            guard element.role == .textField || element.role == .comboBox, let value = element.value,
                  value.contains("watch?v=") || value.contains("/track/") else { return nil }
            return value
        })
    }
}
