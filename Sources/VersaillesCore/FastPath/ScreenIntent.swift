public enum ScreenIntent: Hashable, Sendable, Codable {
    case fullScreen(enter: Bool)          // "tela cheia" / "sai da tela cheia"
    case media(MediaCommand)              // .playPause, .play, .pause
    case seek(fraction: Double)           // "metade" = 0.5, "30%" = 0.3
    case scrollContinuously(up: Bool)     // "continua rolando … até eu falar pare"
    case leaveMedia                       // "sai do vídeo": Escape, depois voltar
    public enum MediaCommand: String, Hashable, Sendable, Codable { case playPause, play, pause }
}
