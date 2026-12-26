import Foundation

extension FastPathDecision {
    /// Whether the whole request is one the open microphone obeys even when this Mac is playing sound: media, volume,
    /// scrolling, stopping, going back or forward, a new tab or window. Closed here, by the grammar: nothing of it reads
    /// the screen's content, reaches a model, opens an app or types. Closing a tab or a window is left out: a page that
    /// goes takes what was written in it.
    ///
    /// `request` tells Command-N for a window from Command-N for a note. `line` is what the request before it left
    /// (`FollowUpRequest`): doing that once more passes too, zoom and undo included.
    public func onlyMovesTheScreen(saying request: String, after line: String? = nil, on system: HostSystem = .current) -> Bool {
        guard route == .local, clarification == nil, remainder == nil else { return false }
        // "Volta uns vinte segundos", "aumenta o volume dez por cento": a video says such amounts of anything. Over sound they take a call.
        if MediaCommands.saysALooseAmount(request) { return false }
        if FollowUpRequest.goesOn(request, after: line, on: system) { return true }
        switch intent {
        // By the name of the page or of the tab, it is still closing.
        case .close, .closeTab: return false
        // A video says "curte esse vídeo" and "comenta aqui" all the time.
        case .item: return false
        case .some: return true
        case nil: if stop { return true }
        }
        if actions.isEmpty {
            return [.volumeUp, .volumeDown, .volumeMute].contains(reason)
        }
        return actions.allSatisfy { action in
            switch action {
            case .scroll: true
            case let .press(combo): Self.movesTheScreen(combo, request)
            default: false
            }
        }
    }

    private static func movesTheScreen(_ combo: KeyCombo, _ request: String) -> Bool {
        if combo.windowsCommand == .minimizeWindow { return true }
        if ["up", "down", "page-up", "page-down", "home", "end"].contains(combo.key) {
            return combo.modifiers.isEmpty || combo.modifiers == [.command]
        }
        if combo.key == "tab" { return combo.modifiers == [.control] || combo.modifiers == [.control, .shift] }
        switch combo.key {
        case "left-bracket", "right-bracket", "t", "m", "left", "right": return combo.modifiers == [.command]
        case "n":
            let words = Set(TextNormalizer.words(TextNormalizer.normalize(request)))
            return combo.modifiers == [.command] && !words.isDisjoint(with: ["janela", "window"])
        default: return false
        }
    }
}

extension FastPathEngine {
    /// Whether `decision` opens or closes, by its whole name, something that exists: an installed app, a known site, a tab.
    /// What the open microphone still obeys over sound when nobody can tell who spoke: a sentence of a video seldom names
    /// one, and nothing is lost by it, unless it comes in front of whoever is writing, which only the screen tells (`TargetHere`).
    /// "Fecha a janela" and "fecha a aba" name nothing, and a name that only sounds like one does not count.
    public func opensOrClosesByName(_ decision: FastPathDecision, in transcript: Transcript) -> Bool {
        guard decision.route == .local, !decision.stop, decision.clarification == nil, decision.remainder == nil else { return false }
        switch decision.intent {
        case .closeTab: return true
        case let .close(close): return close.isName
        case .some: return false
        case nil: break
        }
        guard let first = decision.actions.first else { return false }
        switch first {
        case .openApplication:
            // The app comes to the front to be closed.
            if decision.actions.count == 2, case let .press(combo) = decision.actions[1] {
                guard combo.key == "q", combo.modifiers == [.command] else { return false }
            } else if decision.actions.count > 1 { return false }
        case .openURL: guard decision.actions.count == 1 else { return false }
        default: return false
        }
        let words = body(of: transcript).words
        return words.indices.dropFirst().contains { grammar.wholeNameOpening(Array(words[$0...])) == first }
    }
}
