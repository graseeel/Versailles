import Foundation

extension FastPathDecision {
    /// Whether the whole request is one the open microphone obeys even when this Mac is playing sound: media, volume,
    /// scrolling, stopping, going back or forward, a new tab or window. Closed here, by the grammar: nothing of it reads
    /// the screen's content, reaches a model, opens an app or types. Closing a tab or a window is left out: a page that
    /// goes takes what was written in it.
    ///
    /// `request` tells Command-N for a window from Command-N for a note. `line` is what the request before it left
    /// (`FollowUpRequest`): doing that once more passes too, zoom and undo included.
    public func onlyMovesTheScreen(saying request: String, after line: String? = nil) -> Bool {
        guard route == .local, clarification == nil, remainder == nil else { return false }
        if FollowUpRequest.goesOn(request, after: line) { return true }
        switch intent {
        // By the name of the page or of the tab, it is still closing.
        case .close, .closeTab: return false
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
