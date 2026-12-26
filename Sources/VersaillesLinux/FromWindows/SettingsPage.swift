// PORT: an older form of `VersaillesWindows/SettingsPage.swift`, until Linux has what that one asks of the system.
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
    enum Tone: String, Sendable { case plain, ok, bad }
    /// The bar with a theme, drawn beside its option.
    enum Sample: String, Sendable { case none = "", both, dark, light }

    case window(title: String)
    case page(SettingsSection, title: String, detail: String = "")
    case group(String)
    case row(String, String = "")
    case toggle(String, Bool)
    case option(String, value: String, on: Bool, title: String, detail: String, badge: String = "", sample: Sample = .none, word: String = "")
    case list(String, value: String, width: Int, [Choice])
    case text(String, value: String, width: Int, hint: String = "")
    /// `typed`: something was typed in it and is not saved. What it was is never said back to the window.
    case secret(String, typed: Bool, hint: String)
    case button(String, String, Look = .plain)
    case recorder(String, String, recording: String)
    case status(Tone, String)
    /// The percentage under the words of its row.
    case progress(Int)
    case keys([String])
    case note(String)

    private var lines: [[String]] {
        switch self {
        case let .window(title): [["window", title]]
        case let .page(section, title, detail): [["page", section.rawValue, title, detail]]
        case let .group(title): [["group", title]]
        case let .row(title, detail): [["row", title, detail]]
        case let .toggle(id, on): [["switch", id, on ? "1" : "0"]]
        case let .option(id, value, on, title, detail, badge, sample, word):
            [["option", id, value, on ? "1" : "0", title, detail, badge, sample.rawValue, word]]
        case let .list(id, value, width, choices): [["list", id, value, String(width)]] + choices.map { ["item", $0.value, $0.title] }
        case let .text(id, value, width, hint): [["text", id, value, String(width), hint]]
        case let .secret(id, typed, hint): [["secret", id, typed ? "1" : "0", hint]]
        case let .button(id, title, look): [["button", id, title, look.rawValue]]
        case let .recorder(id, title, recording): [["recorder", id, title, recording]]
        case let .status(tone, text): [["status", tone.rawValue, text]]
        case let .progress(percent): [["progress", String(percent)]]
        case let .keys(names): [["keys"] + names]
        case let .note(text): [["note", text]]
        }
    }

    /// One line each, its fields apart by a tab. Inside a field, what would end it becomes a space.
    static func encode(_ page: [SettingsLine]) -> String {
        page.flatMap(\.lines)
            .map { $0.map { String($0.map { $0.isNewline || $0 == "\t" || $0 == "\0" ? " " : $0 }) }.joined(separator: "\t") }
            .joined(separator: "\n")
    }
}
