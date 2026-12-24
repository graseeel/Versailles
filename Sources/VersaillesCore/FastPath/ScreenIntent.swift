public enum ScreenIntent: Hashable, Sendable, Codable {
    case fullScreen(enter: Bool)          // "tela cheia" / "sai da tela cheia"
    case captions(on: Bool)               // "coloca legenda" / "tira a legenda"
    case media(MediaCommand)              // .playPause, .play, .pause, .next, .previous
    case volume(steps: Int)               // "aumenta o volume": presses of the volume key, negative is down
    case mute                             // "muta": the system's mute key, which also unmutes
    case skip(seconds: Int)               // "pula 10 segundos"; negative goes back
    case seek(fraction: Double)           // "metade" = 0.5, "30%" = 0.3
    case seekTo(seconds: Int)             // "vai para 1:30", "o minuto 2"
    case scrollContinuously(up: Bool)     // "continua rolando … até eu falar pare"
    case leaveMedia                       // "sai do vídeo": Escape, depois voltar
    case tab(TabTarget)                   // "aba 4", "a aba do X": uma aba da janela da frente
    case closeTab(name: String)           // "fecha a aba do X"
    case close(NamedClose)                // "fecha o X": a aba ou o app desse nome, e nada além dele
    case item(ItemRequest)                // "curte esse post": the button that belongs to one item of the screen
    public enum MediaCommand: String, Hashable, Sendable, Codable { case playPause, play, pause, next, previous }

    /// Whether the system's keys do it, whatever is on screen: it can close together with opening an app. A play is
    /// not one (an app just opened may not be the one that answers the key yet).
    public var needsNoScreen: Bool {
        switch self {
        case .volume, .mute: true
        case let .media(command): command != .play && command != .playPause
        case .fullScreen, .captions, .seek, .seekTo, .skip, .scrollContinuously, .leaveMedia, .tab, .closeTab, .close, .item: false
        }
    }
}

extension ScreenIntent {
    /// Whether `text` is a scroll that goes on until told to stop ("continua rolando até eu falar pare").
    public static func isContinuousScroll(_ text: String) -> Bool {
        guard case .scrollContinuously? = MediaCommands.intent(words: TextNormalizer.words(TextNormalizer.normalize(text))) else {
            return false
        }
        return true
    }
}
