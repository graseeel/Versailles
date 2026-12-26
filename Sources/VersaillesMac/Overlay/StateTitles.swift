import VersaillesCore
import VersaillesRuntime

/// Read once: the pill redraws many times a second.
private enum DobraTitles {
    static let idle = appText("Pronto", "Ready")
    static let listening = appText("Ouvindo", "Listening")
    static let thinking = appText("Pensando", "Thinking")
    static let acting = appText("Agindo", "Working")
    static let awaitingConfirmation = appText("Confirmação", "Confirmation")
    static let interrupted = appText("Interrompido", "Interrupted")
    static let error = appText("Erro", "Error")
}

extension AgentState {
    package var dobraTitle: String {
        switch self {
        case .idle: DobraTitles.idle
        case .listening: DobraTitles.listening
        case .thinking: DobraTitles.thinking
        case .acting: DobraTitles.acting
        case .awaitingConfirmation: DobraTitles.awaitingConfirmation
        case .interrupted: DobraTitles.interrupted
        case .error: DobraTitles.error
        }
    }
}
