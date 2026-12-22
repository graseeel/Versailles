import Foundation
import VersaillesCore

/// How a `ScreenIntent` closes on the screen in front, without asking a model.
public enum ScreenIntentResolution: Hashable, Sendable {
    /// Ordinary steps, run by the executor behind the safety gate like any FastPath step.
    case actions([Action])
    /// Press the first enabled item of the front app's menu bar whose title is one of `titles` (in the system's
    /// language); when no such item is found, run `fallback` instead.
    case menu(titles: [String], fallback: [Action])
    /// The screen already shows the asked state (asked to pause, and the player offers Play): nothing to do.
    case alreadyDone
    /// More than one control fits as well as the other, or none fits where guessing would be wrong (a seek with no
    /// progress slider): the decision model chooses. `candidates` are the controls that fit, in snapshot order.
    case needsDecision(candidates: [ElementID])
    /// The screen does not settle it and a choice among its controls would not either: the planner looks and acts.
    case needsPlanner
    /// Not a one-shot screen command (continuous scrolling has its own runner).
    case notScreenResolvable
}

/// What pressing a menu item by title came to.
public enum MenuCommandOutcome: String, Hashable, Sendable {
    /// The item was found enabled and pressed.
    case pressed
    /// The press was sent and the app's answer does not prove it was refused: it may have happened, so it is never
    /// followed by a fallback key that could undo it.
    case unconfirmed
    /// Nothing was pressed: no such item, the item is disabled, no menu bar, no permission or no time left.
    case notPressed
}

/// Presses an item of an app's menu bar by its title, in the system's language (`AXMenuCommand` on the Mac).
public protocol MenuCommandPressing: Sendable {
    /// Presses the first enabled direct item of the app's top menus (never the Apple menu) whose title is one of
    /// `titles`, compared without case, accents or a trailing ellipsis. Returns within `timeout`.
    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome
}

/// Resolves a screen command ("tela cheia", "pausa o vídeo", "pula pra metade") on an accessibility snapshot.
///
/// Pure: no accessibility call, no clock. Generic mechanisms only, never a site or an app by name:
/// 1. the player's own button, by its accessible name in Portuguese or English ("Tela cheia (f)", "Pause");
/// 2. the front app's menu item, by title ("Entrar em Tela Cheia" / "Enter Full Screen"), pressed by the caller;
/// 3. a fallback key: Control-Command-F, Escape, or the system's play/pause media key.
///
/// A seek clicks the progress slider at the asked fraction of its width: the only slider named like a progress
/// bar, or else the clearly widest horizontal one. Two that fit alike go to the decision model: never a guess.
public struct ScreenIntentResolver: Sendable {
    public init() {}

    /// `namesWhatIsHeard`: the request said "música" or "som", so what sounds is meant, not what is on screen.
    /// `audioPlaying`: whether another process is sending sound out right now; nil when that cannot be known.
    public func resolve(
        _ intent: ScreenIntent, on snapshot: AccessibilitySnapshot?, audioPlaying: Bool? = nil,
        namesWhatIsHeard: Bool = false
    ) -> ScreenIntentResolution {
        let elements = snapshot?.elements ?? []
        switch intent {
        case let .fullScreen(enter):
            return fullScreen(enter: enter, elements: elements)
        case let .media(command):
            // A Pause button on screen may belong to a muted video of a feed: the key reaches what is sounding.
            if command == .pause, namesWhatIsHeard, audioPlaying == true { return .actions([Self.mediaKey]) }
            return media(command, elements: elements, audioPlaying: audioPlaying)
        case let .seek(fraction):
            return seek(fraction: fraction, elements: elements)
        case .leaveMedia:
            var actions = [Self.escape]
            let back = Self.buttons(in: elements, named: ScreenControlVocabulary.back)
            if back.count == 1 { actions.append(Self.press(back[0])) }
            return .actions(actions)
        case .scrollContinuously:
            return .notScreenResolvable
        case let .tab(target):
            return selectTab(target, on: snapshot)
        case let .closeTab(name):
            return closeTab(named: name, on: snapshot)
        }
    }

    /// The click that puts a horizontal slider at `fraction` of its width, on its vertical centre, kept one point
    /// inside its ends. Nil without a frame or with a fraction that is not a number.
    public static func seekClick(on element: ScreenElement, fraction: Double) -> Action? {
        guard fraction.isFinite, let frame = element.frame, frame.size.width > 2 else { return nil }
        let clamped = min(max(fraction, 0), 1)
        let x = min(max(frame.minX + clamped * frame.size.width, frame.minX + 1), frame.maxX - 1)
        let y = frame.minY + frame.size.height / 2
        return .click(target: .point(Point(x: x, y: y)), button: .left, count: 1)
    }

    /// A control or menu title as the resolver compares it: lower case, no accents, no trailing shortcut hint
    /// ("Pausar (k)") or ellipsis, single spaces.
    public static func normalizedName(_ text: String) -> String {
        ScreenControlVocabulary.normalize(text)
    }

    /// Menu titles tried for full screen, as macOS and common apps write them in Portuguese and English.
    public static func fullScreenMenuTitles(enter: Bool) -> [String] {
        enter ? ["Enter Full Screen", "Entrar em Tela Cheia", "Usar Tela Cheia"]
            : ["Exit Full Screen", "Sair da Tela Cheia", "Sair do Modo Tela Cheia"]
    }

    // MARK: - Intents

    private func fullScreen(enter: Bool, elements: [ScreenElement]) -> ScreenIntentResolution {
        let wanted = Self.buttons(in: elements, named: enter ? ScreenControlVocabulary.enterFullScreen : ScreenControlVocabulary.exitFullScreen)
        if wanted.count == 1 { return .actions([Self.press(wanted[0])]) }
        if wanted.count > 1 { return .needsDecision(candidates: wanted.map(\.id)) }
        // The player offers only the way out: the video is already full screen.
        if enter, !Self.buttons(in: elements, named: ScreenControlVocabulary.exitFullScreen).isEmpty { return .alreadyDone }
        let fallback: Action = enter ? Self.fullScreenKey : Self.escape
        return .menu(titles: Self.fullScreenMenuTitles(enter: enter), fallback: [fallback])
    }

    /// Whether something is playing that a bare "pausa" may pause: the screen offers Pause, a tab other than
    /// the one in front says it is sounding, or the system says some app is sending sound out.
    public static func somethingIsPlaying(on snapshot: AccessibilitySnapshot?, audioPlaying: Bool?) -> Bool {
        let elements = snapshot?.elements ?? []
        return audioPlaying == true || !buttons(in: elements, named: ScreenControlVocabulary.pause).isEmpty
            || anotherTabIsSounding(elements)
    }

    /// Which player: what is sounding wins over what is muted or plays by itself in a feed. When the one on
    /// screen is muted, or a tab behind is the one sounding, the system's media key goes to the active media
    /// session. The key toggles, so it is only pressed with a sign that something is playing (or, with no
    /// player on screen at all, when that cannot be known).
    private func media(
        _ command: ScreenIntent.MediaCommand, elements: [ScreenElement], audioPlaying: Bool?
    ) -> ScreenIntentResolution {
        let pause = Self.buttons(in: elements, named: ScreenControlVocabulary.pause)
        let play = Self.buttons(in: elements, named: ScreenControlVocabulary.play)
        func pressOne(_ buttons: [ScreenElement]) -> ScreenIntentResolution? {
            if buttons.count == 1 { return .actions([Self.press(buttons[0])]) }
            if buttons.count > 1 { return .needsDecision(candidates: buttons.map(\.id)) }
            return nil
        }
        let tabBehind = Self.anotherTabIsSounding(elements)
        let muted = !Self.buttons(in: elements, named: ScreenControlVocabulary.unmute).isEmpty
        switch command {
        case .pause:
            // The one on screen is not what is heard: a tab behind, a muted video, or two that offer Pause.
            if tabBehind || (audioPlaying == true && (muted || pause.count > 1)) { return .actions([Self.mediaKey]) }
            if let resolved = pressOne(pause) { return resolved }
            if !play.isEmpty || audioPlaying == false { return .alreadyDone }
        case .play:
            // Something is heard already: the key would pause it.
            if tabBehind { return .alreadyDone }
            if muted, let audioPlaying { return audioPlaying ? .alreadyDone : .actions([Self.mediaKey]) }
            if let resolved = pressOne(play) { return resolved }
            if !pause.isEmpty { return .alreadyDone }
        case .playPause:
            if let resolved = pressOne(pause) ?? pressOne(play) { return resolved }
        }
        return .actions([Self.mediaKey])
    }

    private func seek(fraction: Double, elements: [ScreenElement]) -> ScreenIntentResolution {
        guard fraction.isFinite else { return .needsDecision(candidates: []) }
        let horizontal = elements.filter { element in
            guard element.role == .slider, element.isEnabled, let frame = element.frame else { return false }
            return frame.size.width >= Self.minimumSeekWidth && frame.size.width >= 2 * frame.size.height
        }
        let notVolume = horizontal.filter { !ScreenControlVocabulary.mentions(ScreenControlVocabulary.volumeWords, in: Self.names(of: $0)) }
        let labelled = notVolume.filter { ScreenControlVocabulary.mentions(ScreenControlVocabulary.progressWords, in: Self.names(of: $0)) }
        let chosen: ScreenElement
        if labelled.count == 1 {
            chosen = labelled[0]
        } else if labelled.count > 1 {
            return .needsDecision(candidates: labelled.map(\.id))
        } else {
            // No slider is named like a progress bar: only the clearly widest unnamed one counts.
            let unnamed = notVolume.filter { Self.names(of: $0).isEmpty }
            guard let widest = unnamed.map({ $0.frame?.size.width ?? 0 }).max(), widest > 0 else {
                return .needsDecision(candidates: [])
            }
            let alike = unnamed.filter { ($0.frame?.size.width ?? 0) >= widest * Self.similarWidthRatio }
            guard alike.count == 1 else { return .needsDecision(candidates: alike.map(\.id)) }
            chosen = alike[0]
        }
        guard let click = Self.seekClick(on: chosen, fraction: fraction) else { return .needsDecision(candidates: []) }
        return .actions([click])
    }

    // MARK: - Matching

    /// A progress bar is wide; anything narrower is a volume knob or a small control.
    static let minimumSeekWidth: Double = 80
    /// A second slider at least this fraction as wide as the widest one makes the choice a guess.
    static let similarWidthRatio: Double = 0.7

    /// Window buttons of macOS itself (the green full-screen button acts on the window, not the video).
    private static let windowButtonSubroles: Set<String> = [
        "AXFullScreenButton", "AXZoomButton", "AXCloseButton", "AXMinimizeButton"
    ]

    /// A browser marks a sounding tab in the tab's accessible name. One that is not the selected tab means
    /// what is heard is behind the page in front.
    static func anotherTabIsSounding(_ elements: [ScreenElement]) -> Bool {
        elements.contains { element in
            (element.role == .tab || element.role == .radio) && !element.isSelected && element.value != "1"
                && ScreenControlVocabulary.mentions(ScreenControlVocabulary.soundingTabWords, in: names(of: element))
        }
    }

    /// Enabled buttons whose accessible name, once normalized, is exactly one of `names`.
    static func buttons(in elements: [ScreenElement], named vocabulary: Set<String>) -> [ScreenElement] {
        elements.filter { element in
            guard element.role == .button || element.role == .checkbox, element.isEnabled,
                  !windowButtonSubroles.contains(element.subrole ?? "") else { return false }
            return names(of: element).contains { vocabulary.contains($0) }
        }
    }

    /// The element's accessible names, normalized: label and title, or its help text when both are empty.
    static func names(of element: ScreenElement) -> [String] {
        let primary = [element.label, element.title].compactMap { $0.map(ScreenControlVocabulary.normalize) }.filter { !$0.isEmpty }
        if !primary.isEmpty { return primary }
        return [element.help].compactMap { $0.map(ScreenControlVocabulary.normalize) }.filter { !$0.isEmpty }
    }

    private static func press(_ element: ScreenElement) -> Action {
        .performElementAction(element.id, name: "AXPress")
    }

    // Valid canonical keys; the force-unwrap-free fallbacks below never run.
    static let escape: Action = Action(line: "press escape") ?? .wait(milliseconds: 0)
    static let fullScreenKey: Action = Action(line: "press ctrl+cmd+f") ?? .wait(milliseconds: 0)
    static let mediaKey: Action = Action(line: "press media-play-pause") ?? .wait(milliseconds: 0)
}

/// Accessible names of player controls in Portuguese and English, compared after `normalize`.
enum ScreenControlVocabulary {
    static let enterFullScreen: Set<String> = [
        "tela cheia", "modo tela cheia", "entrar em tela cheia", "ativar tela cheia",
        "tela inteira", "modo tela inteira", "entrar em tela inteira",
        "full screen", "fullscreen", "enter full screen", "enter fullscreen", "full screen mode"
    ]
    static let exitFullScreen: Set<String> = [
        "sair da tela cheia", "sair do modo tela cheia", "desativar tela cheia",
        "sair da tela inteira", "sair do modo tela inteira",
        "exit full screen", "exit fullscreen", "exit full screen mode", "leave full screen"
    ]
    static let pause: Set<String> = ["pausar", "pausa", "pause"]
    static let play: Set<String> = ["reproduzir", "tocar", "play"]
    static let back: Set<String> = ["voltar", "back", "go back"]
    /// The button a muted player offers.
    static let unmute: Set<String> = [
        "ativar som", "ativar o som", "ativar audio", "ativar o audio", "reativar som", "reativar o som",
        "unmute", "turn on sound", "turn sound on"
    ]
    static let soundingTabWords: [String] = [
        "audio playing", "playing audio", "reproduzindo audio", "reproducao de audio", "audio em reproducao",
        "tocando audio"
    ]
    static let progressWords: [String] = [
        "progresso", "progress", "seek", "posicao", "position", "timeline", "linha do tempo", "reproducao",
        "playback", "scrubber", "tempo", "time", "duracao", "duration",
        // "Controle deslizante de busca": the Portuguese for a seek slider.
        "busca"
    ]
    static let volumeWords: [String] = ["volume", "som", "sound", "mudo", "mute"]

    /// Lower case, no accents, no trailing shortcut hint ("Pausar (k)" → "pausar"), single spaces.
    static func normalize(_ text: String) -> String {
        var folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        // A trailing hint in parentheses names the keyboard shortcut, not the control.
        while let open = folded.lastIndex(of: "("), folded.hasSuffix(")") {
            folded = String(folded[..<open])
        }
        let words = folded.split { !$0.isLetter && !$0.isNumber }
        return words.joined(separator: " ")
    }

    /// Whether any of `words` appears in one of `names` as a whole word or phrase.
    static func mentions(_ words: [String], in names: [String]) -> Bool {
        names.contains { name in
            let padded = " \(name) "
            return words.contains { padded.contains(" \($0) ") }
        }
    }
}
