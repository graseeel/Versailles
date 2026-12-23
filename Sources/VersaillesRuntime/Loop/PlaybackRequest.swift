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
    static let pollInterval: Duration = .milliseconds(200)
    static let note = "Nothing is playing yet. Start what was asked from this screen, then done."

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

    /// Whether what was asked is playing. With silence before the request, sound is the proof. With something
    /// already sounding it proves nothing: then a pause button, or an address of one track that was not there.
    static func isPlaying(
        soundBefore: Bool, soundNow: Bool?, acted: Bool,
        screenBefore: AccessibilitySnapshot?, screen: AccessibilitySnapshot?
    ) -> Bool {
        guard soundBefore else { return soundNow == true }
        guard acted, let screen else { return false }
        return !ScreenIntentResolver.buttons(in: screen.elements, named: ScreenControlVocabulary.pause).isEmpty
            || !trackAddresses(screen).subtracting(screenBefore.map(trackAddresses) ?? []).isEmpty
    }

    /// How many results of the page opened for `url` are on screen: links and buttons with a name, inside the web
    /// content when the screen says where it is, that were not there `before` it was opened. Zero until one of
    /// them holds two of the words searched (one, when only one was), so the header of a page still loading does
    /// not pass for its results. Fields, texts, tabs, the window title and the address never count.
    static func newResults(
        in snapshot: AccessibilitySnapshot, before: AccessibilitySnapshot?, openedFor url: URL
    ) -> Int {
        func name(_ element: ScreenElement) -> String? {
            guard element.role == .link || element.role == .button else { return nil }
            return [element.title, element.label].compactMap { $0 }.first { !$0.isEmpty }
        }
        let earlier = Set(before?.elements.compactMap(name) ?? [])
        let page = snapshot.elements.first { $0.rawRole == "AXWebArea" }?.frame
        let new = snapshot.elements.compactMap { element -> String? in
            guard let shown = name(element), !earlier.contains(shown) else { return nil }
            if let page, element.frame.map({ page.contains($0.center) }) != true { return nil }
            return shown
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.compactMap(\.value) ?? []
        let searched = query.isEmpty ? [url.lastPathComponent] : query
        let terms = Set(searched.flatMap { words($0.replacingOccurrences(of: "+", with: " ")) }.filter { $0.count >= 3 })
        let needed = min(2, terms.count)
        guard terms.isEmpty || new.contains(where: { terms.intersection(words($0)).count >= needed }) else { return 0 }
        return new.count
    }

    static func notPlayingMessage(opened: Bool, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if SpokenMessages.isPortuguese(preferredLanguages) {
            return opened ? "Abri, mas não consegui fazer tocar." : "Não consegui fazer tocar."
        }
        return opened ? "I opened it, but I could not get it to play." : "I could not get it to play."
    }

    private enum Verb { case play, put }

    private static let mediaWords: Set<String> = [
        "musica", "musicas", "cancao", "video", "videos", "clipe", "clip", "playlist", "album", "podcast",
        "episodio", "filme", "trailer", "song", "songs", "music", "movie", "episode",
    ]
    /// Words that make the request a change to a player or a list, not something to play; "como", a question.
    private static let otherRequests: Set<String> = [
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
