import Foundation

/// The sections of Settings, in the order of the bar at the top: the ones the Mac has.
public enum SettingsSection: String, CaseIterable, Sendable {
    case providers, voice, shortcut, actions, confirmations, appearance, permissions, privacy, general
}

/// One line of what `win_settings.cpp` draws: a page, a row of it, or a control of that row, which comes right after it.
enum SettingsLine: Equatable, Sendable {
    struct Choice: Equatable, Sendable {
        /// What is saved. Never what is shown, which follows the language.
        let value: String
        let title: String
    }
    enum Look: String, Sendable { case plain, main, link }
    /// What is drawn on a button without words: a character of the icon font of Windows.
    enum Icon: String, Sendable { case up = "\u{E74A}", down = "\u{E74B}", edit = "\u{E70F}", remove = "\u{E74D}", add = "\u{E710}" }
    enum Tone: String, Sendable { case plain, ok, bad }
    /// The bar with a theme, drawn beside its option.
    enum Sample: String, Sendable { case none = "", both, dark, light }
    /// Static illustration on a setup page (the last frame, as on the Mac with reduced motion).
    enum Scene: String, Sendable { case calendar, calculator, completion }
    /// Which side of the setup footer a button belongs to.
    enum Side: String, Sendable { case left, right }

    /// `at`: the id of a control of the page that is shown, or of the one it opens at, to take the keyboard to.
    case window(title: String, at: String = "")
    /// Turns the window into the step-by-step setup: hides the tabs and draws the header, story and fixed footer.
    case setup(step: Int, of: Int, label: String, storyWidth: Int, title: String, body: String, detail: String = "")
    case page(SettingsSection, title: String, detail: String = "")
    case group(String)
    case row(String, String = "")
    case toggle(String, Bool, enabled: Bool = true)
    case option(String, value: String, on: Bool, title: String, detail: String, badge: String = "", sample: Sample = .none, word: String = "")
    case list(String, value: String, width: Int, [Choice])
    case text(String, value: String, width: Int, hint: String = "")
    /// `typed`: something was typed in it and is not saved. What it was is never said back to the window.
    case secret(String, typed: Bool, hint: String)
    /// The `.main` one is what Enter does in a field: the one of its row, or else the first of the page.
    case button(String, String, Look = .plain, enabled: Bool = true)
    /// A button with a drawing. The words are its name, and what is shown when the mouse stops over it.
    case icon(String, String, Icon, enabled: Bool = true)
    case recorder(String, String, recording: String)
    case status(Tone, String)
    /// The percentage under the words of its row.
    case progress(Int)
    /// How loud it is now, under the words of its row. It moves by `versailles_win_settings_level`, and only for the eye: the words say if it hears.
    case level

    // These take the whole width, below the words of their row and what is beside them.
    /// Text of many lines. Enter begins another one.
    case paragraph(String, value: String, lines: Int, hint: String = "")
    /// Text to read, to select and to copy, not to change: what is about to be sent.
    case preview(String, lines: Int)
    /// A field that searches a list, and the list. The window finds by itself, and says beside the title how many there are: "3 `of` 40", or
    /// `none`. What comes back is the choice, `id`, or that Esc gave it up, `id.close`.
    case search(String, value: String, hint: String, of: String, none: String, rows: Int = 7, [Choice])

    case keys([String])
    case note(String)
    /// Static artwork on a setup page. `label`: screen reader name (empty hides it). `extra`: scene-specific detail.
    case scene(Scene, label: String, extra: String = "")
    /// Fixed in the setup footer (child of the main window, after page items so Enter in a field still prefers the page's main button).
    case footerButton(String, String, Look = .plain, side: Side = .right, enabled: Bool = true)
    case footerStatus(Tone, String)
    case footerHint([String], String)

    private var lines: [[String]] {
        switch self {
        case let .window(title, at): [["window", title, at]]
        case let .setup(step, of, label, storyWidth, title, body, detail):
            [["setup", String(step), String(of), label, String(storyWidth), title, body, detail]]
        case let .page(section, title, detail): [["page", section.rawValue, title, detail]]
        case let .group(title): [["group", title]]
        case let .row(title, detail): [["row", title, detail]]
        case let .toggle(id, on, enabled): [["switch", id, on ? "1" : "0", enabled ? "" : "off"]]
        case let .option(id, value, on, title, detail, badge, sample, word):
            [["option", id, value, on ? "1" : "0", title, detail, badge, sample.rawValue, word]]
        case let .list(id, value, width, choices): [["list", id, value, String(width)]] + choices.map { ["item", $0.value, $0.title] }
        case let .text(id, value, width, hint): [["text", id, value, String(width), hint]]
        case let .secret(id, typed, hint): [["secret", id, typed ? "1" : "0", hint]]
        case let .button(id, title, look, enabled): [["button", id, title, look.rawValue, enabled ? "" : "off"]]
        case let .icon(id, title, icon, enabled): [["button", id, title, "icon", enabled ? "" : "off", icon.rawValue]]
        case let .recorder(id, title, recording): [["recorder", id, title, recording]]
        case let .status(tone, text): [["status", tone.rawValue, text]]
        case let .progress(percent): [["progress", String(percent)]]
        case .level: [["level"]]
        case let .paragraph(id, value, lines, hint): [["paragraph", id, Self.inOneLine(value), String(lines), hint]]
        case let .preview(text, lines): [["preview", Self.inOneLine(text), String(lines)]]
        case let .search(id, value, hint, of, none, rows, choices):
            [["search", id, value, hint, of, none, String(rows)]] + choices.map { ["item", $0.value, $0.title] }
        case let .keys(names): [["keys"] + names]
        case let .note(text): [["note", text]]
        case let .scene(kind, label, extra): [["scene", kind.rawValue, label, Self.inOneLine(extra)]]
        case let .footerButton(id, title, look, side, enabled):
            [["footer_button", id, title, look.rawValue, enabled ? "" : "off", side.rawValue]]
        case let .footerStatus(tone, text): [["footer_status", tone.rawValue, text]]
        case let .footerHint(keys, text): [["footer_hint", text] + keys]
        }
    }

    /// Where a line of the text ends, for a field that may have more than one.
    private static func inOneLine(_ text: String) -> String { String(text.map { $0.isNewline ? "\u{1F}" : $0 }) }

    /// One line each, its fields apart by a tab. Inside a field, what would end it becomes a space.
    static func encode(_ page: [SettingsLine]) -> String {
        page.flatMap(\.lines)
            .map { $0.map { String($0.map { $0.isNewline || $0 == "\t" || $0 == "\0" ? " " : $0 }) }.joined(separator: "\t") }
            .joined(separator: "\n")
    }
}
