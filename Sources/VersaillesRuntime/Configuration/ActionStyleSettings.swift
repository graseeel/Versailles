import Foundation

/// How text the agent writes reaches the target field: the model behind "Como escrever" in Ajustes.
public enum TypingMode: String, CaseIterable, Hashable, Codable, Sendable {
    /// Real keystrokes, fast and visible: the text appears on screen as it is written.
    case fastTyping
    /// The whole text is inserted at once ("só colar o texto").
    case paste
}

/// Whether the agent acts in front of the person or tries to stay out of the way: the model behind
/// "Onde agir" in Ajustes.
public enum ActionVisibility: String, CaseIterable, Hashable, Codable, Sendable {
    /// The target app is brought to the front and the pointer is shown going to where it clicks.
    case foreground
    /// Accessibility actions first, without moving the cursor or bringing the window forward, whenever
    /// that is possible.
    case background
}

/// The saved "Como escrever" choice.
///
/// The value lives in `UserDefaults` under ``typingModeKey`` as its raw string, so Ajustes can read and
/// write it with ``load(from:)`` / ``save(to:)`` or bind it with
/// `@AppStorage(TypingSettings.typingModeKey)`. The executor reads it at every step, so a change applies
/// to the next action without restarting anything.
public struct TypingSettings: Hashable, Sendable {
    /// `UserDefaults` key of "Como escrever". The stored value is `"fastTyping"` or `"paste"`.
    public static let typingModeKey = "Versailles.typingMode"

    /// What "Como escrever" is until the person chooses: real, fast, visible typing.
    public static let defaultMode = TypingMode.fastTyping

    public var mode: TypingMode

    public init(mode: TypingMode = TypingSettings.defaultMode) {
        self.mode = mode
    }

    /// Reads the saved choice, or the default when nothing usable was saved (missing key, a value of
    /// another type, or a string no longer known).
    public static func load(from defaults: UserDefaults = .standard) -> TypingSettings {
        guard let raw = defaults.object(forKey: typingModeKey) as? String,
              let mode = TypingMode(rawValue: raw) else {
            return TypingSettings()
        }
        return TypingSettings(mode: mode)
    }

    /// Saves the choice so the next action, and the next launch, see it.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: Self.typingModeKey)
    }
}

/// The saved "Onde agir" choice. Same storage rules as ``TypingSettings``.
public struct ActionVisibilitySettings: Hashable, Sendable {
    /// `UserDefaults` key of "Onde agir". The stored value is `"foreground"` or `"background"`.
    public static let actionVisibilityKey = "Versailles.actionVisibility"

    /// What "Onde agir" is until the person chooses: in front of the screen, so the person sees it.
    public static let defaultVisibility = ActionVisibility.foreground

    public var visibility: ActionVisibility

    public init(visibility: ActionVisibility = ActionVisibilitySettings.defaultVisibility) {
        self.visibility = visibility
    }

    public static func load(from defaults: UserDefaults = .standard) -> ActionVisibilitySettings {
        guard let raw = defaults.object(forKey: actionVisibilityKey) as? String,
              let visibility = ActionVisibility(rawValue: raw) else {
            return ActionVisibilitySettings()
        }
        return ActionVisibilitySettings(visibility: visibility)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(visibility.rawValue, forKey: Self.actionVisibilityKey)
    }
}

/// Both choices as the executor reads them at the start of a step.
public struct ActionStyle: Hashable, Sendable {
    public var typingMode: TypingMode
    public var visibility: ActionVisibility

    public init(
        typingMode: TypingMode = TypingSettings.defaultMode,
        visibility: ActionVisibility = ActionVisibilitySettings.defaultVisibility
    ) {
        self.typingMode = typingMode
        self.visibility = visibility
    }

    public static func load(from defaults: UserDefaults = .standard) -> ActionStyle {
        ActionStyle(
            typingMode: TypingSettings.load(from: defaults).mode,
            visibility: ActionVisibilitySettings.load(from: defaults).visibility
        )
    }
}
