import Foundation

/// "Dá play no vídeo da Ana", "pausa o de baixo", "coloca o vídeo de cima em tela cheia", "clica no vídeo": one act on one of the
/// videos in sight. A name says which one, and never opens whoever has that name.
///
/// These are only the words. Whether a post in sight has such a video is for whoever has the screen: where none has, the sentence means
/// what it always did.
public struct VideoRequest: Hashable, Sendable {
    public enum Act: String, Hashable, Sendable, CaseIterable { case play, pause, fullScreen, mute, unmute, click }

    public var act: Act
    public var which: ItemRequest.Which
    /// `which` is of the post ("o vídeo do post de baixo") and not of the video among the others.
    public var isOfThePost = false
    /// "O vídeo", with neither "esse" nor which: nobody pointed at it, so where the mouse was left says nothing.
    public var isUnpointed = false

    public init(_ act: Act, _ which: ItemRequest.Which = .this, isOfThePost: Bool = false, isUnpointed: Bool = false) {
        self.act = act
        self.which = which
        self.isOfThePost = isOfThePost
        self.isUnpointed = isUnpointed
    }

    /// The request `text` makes, in Portuguese or English, or nil when it makes none or something more.
    public static func read(_ text: String) -> VideoRequest? {
        let said = LiveSpeechTokens(writtenForPost: text), words = said.words
        guard (2...20).contains(words.count) else { return nil }
        let start = ItemRequest.afterLeadIns(words), end = ItemRequest.beforeCourtesy(words, from: start)
        guard start < end, !said.tokens[start..<(end - 1)].contains(where: { token in
            // Two sentences are two requests.
            token.punctuationAfter && text[token.range.upperBound...].first.map { ".;!?:".contains($0) } == true
        }) else { return nil }
        for (act, object) in acts(in: Array(words[start..<end])) where !object.isEmpty && !startsOver(object) {
            if let which = video(object, for: act) { return VideoRequest(act, which.which, isOfThePost: which.isOfThePost, isUnpointed: which.isUnpointed) }
        }
        return nil
    }

    // MARK: - What is asked

    /// The words of an order: before the video, and after it when it goes in the middle ("deixa o vídeo da Ana sem som").
    private struct Opening {
        var act: Act
        var before: [Set<String>]
        var after: [Set<String>] = []
        /// Anything is put somewhere: only a video that is named, and with nothing but which one it is, is put on.
        var onlyAVideo = false

        func object(of words: [String]) -> [String]? {
            guard words.count > before.count + after.count, zip(before, words).allSatisfy({ $0.contains($1) }),
                  zip(after, words.suffix(after.count)).allSatisfy({ $0.contains($1) }) else { return nil }
            let object = Array(words[before.count..<(words.count - after.count)])
            return onlyAVideo && !VideoRequest.saysWhichVideo(object) ? nil : object
        }
    }

    private static let article: Set<String> = ["o", "a", "um", "uma", "1", "the"]
    private static let giving: Set<String> = ["da", "de", "dar", "aperta", "aperte", "apertar", "press", "hit", "give"]
    private static let putting = MediaCommands.putVerbs.union(ActionVerbs.forms(["deixar", "passar", "jogar"])).union(["por", "put", "make", "set", "leave"])
    private static let taking = ActionVerbs.forms(["tirar", "desligar", "cortar", "remover", "desativar"]).union(["remove", "cut"])
    private static let giveBack = ActionVerbs.forms(["ligar", "ativar", "devolver", "colocar", "botar", "voltar"]).union(["poe", "ponha"])
    private static let sound: Set<String> = ["som", "audio", "volume", "sound"]
    private static let openings: [Opening] = [
        Opening(act: .play, before: [giving, ["play"]]), Opening(act: .play, before: [giving, article, ["play"]]),
        Opening(act: .play, before: [putting, ["pra", "para"], ["tocar", "rodar", "passar"]]),
        Opening(act: .play, before: [putting], after: [["pra", "para"], ["tocar", "rodar", "passar"]]),
        Opening(act: .play, before: [ActionVerbs.forms(["tocar", "rodar", "continuar", "retomar", "despausar", "iniciar", "soltar"])
            .union(["reproduz", "reproduza", "reproduzir", "play", "resume", "unpause", "start", "toque"])]),
        Opening(act: .pause, before: [giving, ["pause", "pausa"]]), Opening(act: .pause, before: [giving, article, ["pause", "pausa"]]),
        Opening(act: .pause, before: [MediaCommands.pauseVerbs]),
        Opening(act: .mute, before: [taking, article, sound]), Opening(act: .mute, before: [["turn"], ["off"], article, sound]),
        Opening(act: .mute, before: [ActionVerbs.forms(["mutar", "silenciar"]).union(["mute", "silence"])]),
        Opening(act: .mute, before: [putting], after: [["sem"], sound]), Opening(act: .mute, before: [putting], after: [["no", "on"], ["mudo", "mute"]]),
        Opening(act: .mute, before: [putting], after: [["mudo"]]), Opening(act: .mute, before: [putting, ["mudo"]]),
        Opening(act: .unmute, before: [taking], after: [["do"], ["mudo"]]), Opening(act: .unmute, before: [["desmuta", "desmute", "desmutar", "unmute"]]),
        Opening(act: .unmute, before: [giveBack, article, sound]), Opening(act: .unmute, before: [["turn"], ["on"], article, sound]),
        Opening(act: .unmute, before: [putting], after: [["com"], sound]),
        Opening(act: .click, before: [["clica", "clique", "clicar", "click"]]),
        Opening(act: .click, before: [giving, ["clique", "click", "clic"]]), Opening(act: .click, before: [giving, article, ["clique", "click", "clic"]]),
        // Last: "coloca o vídeo da Ana sem som" is one of those above.
        Opening(act: .play, before: [ActionVerbs.forms(["colocar", "botar"]).union(["poe", "ponha", "por"])], onlyAVideo: true),
        Opening(act: .play, before: [["put"], ["on"]], onlyAVideo: true), Opening(act: .play, before: [["put"]], after: [["on"]], onlyAVideo: true),
    ]

    /// "O vídeo da Ana", "esse vídeo", "o vídeo 2", "the video by Ana". "O vídeo no meio", "o vídeo lá em cima" and "o vídeo com legenda" say
    /// where it goes, or how.
    private static func saysWhichVideo(_ words: [String]) -> Bool {
        guard let noun = words.firstIndex(where: videos.contains) else { return false }
        guard let next = words.dropFirst(noun + 1).first else { return true }
        return ["de", "do", "da", "dos", "das", "desse", "deste", "daquele", "dessa", "desta", "daquela", "que", "sobre", "by", "from", "of", "about", "that", "in", "at", "below", "above",
                "numero", "number"].contains(next) || Int(next) != nil
    }

    /// "O vídeo do começo", "o vídeo de novo", "the video from the start": from where it plays, and not whose it is.
    private static func startsOver(_ words: [String]) -> Bool {
        guard let last = words.last, words.count > 2, videos.contains(words[words.count - 3]) || words.suffix(4).first.map(videos.contains) == true else { return false }
        return ["novo", "volta", "comeco", "comecinho", "inicio", "zero", "start", "beginning"].contains(last)
    }

    private static func acts(in words: [String]) -> [(Act, [String])] {
        if let object = shownWhole(MediaCommands.expandingFullScreen(words)) { return [(.fullScreen, object)] }
        return openings.compactMap { opening in opening.object(of: words).map { (opening.act, $0) } }
    }

    /// What is to fill the screen: "coloca … em tela cheia", "tela cheia no …", "make … full screen", "bota … na tela toda". Leaving it is
    /// no choice among videos, since only one fills it.
    private static func shownWhole(_ words: [String]) -> [String]? {
        guard let phrase = MediaCommands.wholeScreen.lazy.compactMap({ phrase in
            words.indices.first { words[$0...].starts(with: phrase) }.map { $0..<($0 + phrase.count) }
        }).first else { return nil }
        var before = Array(words[..<phrase.lowerBound]), after = Array(words[phrase.upperBound...])
        while let last = before.last, ["em", "na", "no", "a", "o", "pra", "para", "modo", "in", "on", "to", "into", "the", "as"].contains(last) { before.removeLast() }
        while let first = after.first, ["mode", "modo"].contains(first) { after.removeFirst() }
        if let verb = before.first {
            guard putting.contains(verb) || MediaCommands.showingVerbs.contains(verb) else { return nil }
            before.removeFirst()
        }
        guard before.isEmpty != after.isEmpty else { return nil }
        return before.isEmpty ? after : before
    }

    // MARK: - Which video

    private static func video(_ object: [String], for act: Act) -> (which: ItemRequest.Which, isOfThePost: Bool, isUnpointed: Bool)? {
        let said = LiveSpeechTokens(object.joined(separator: " "))
        // "O vídeo do post de baixo", "o vídeo desse post", "the video in the top post".
        if let noun = object.firstIndex(where: videos.contains), object[..<noun].allSatisfy(small.contains), noun + 1 < object.count, small.contains(object[noun + 1]),
           let post = ItemRequest.item(object[(noun + 1)...], said: said, at: 0, for: .like), post.thing == .post {
            return (post.which, true, post.isUnpointed)
        }
        if let item = ItemRequest.item(object[...], said: said, at: 0, for: .like, isPlainlyAsked: true) {
            switch item.thing {
            // Louder is no place: "toca o vídeo mais alto".
            case .video where !isASize(object): return (item.which, false, item.isUnpointed)
            // "Clica no post" opens it.
            case .post where act != .click: return (item.which, true, item.isUnpointed)
            default: return nil
            }
        }
        // "Pausa o de baixo", "dá play no do Davi". By number it is of a list, and so is what is clicked.
        // "Para de falar" and "para do lado" have no article, and are about nothing that plays.
        guard act != .click, !isASize(object), object.contains("s") || ["o", "a", "no", "na", "esse", "essa", "este", "aquele", "aquela", "the", "on"].contains(object[0]),
              case let .which(which)? = ItemAnswer.read(object.joined(separator: " "), for: .like, isOpen: false) else { return nil }
        if case .position = which { return nil }
        return (which, false, false)
    }

    private static func isASize(_ words: [String]) -> Bool { words.suffix(2) == ["mais", "alto"] || words.suffix(2) == ["mais", "baixo"] }

    private static let videos: Set<String> = ["video", "clipe", "clip", "reel", "reels"]
    private static let small: Set<String> = [
        "o", "a", "do", "da", "de", "no", "na", "em", "ao", "esse", "essa", "este", "esta", "nesse", "nessa", "neste", "desse", "dessa", "deste", "aquele", "daquele", "naquele",
        "the", "this", "that", "on", "in", "of", "from", "at", "to", "s",
    ]
}
