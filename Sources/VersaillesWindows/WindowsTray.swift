import CWinNative
import Foundation
import VersaillesCore
import VersaillesRuntime

/// The icon by the clock and its menu: the menu bar item of the Mac app, with the same names and in the same order.
/// `win_tray.cpp` only draws it.
public final class WindowsTray: @unchecked Sendable {
    /// The number is what Windows gives back. The one of the settings is also what a second launch of the app says to the first.
    enum Choice: Int32, CaseIterable, Sendable {
        case type = 1001, listen, settings, welcome, stop, quit, update, updated, report

        var action: WindowsUIAction {
            switch self {
            case .type: .typeRequested
            case .listen: .listenRequested
            case .settings: .openSettings
            case .welcome: .openOnboarding
            case .report: .openReport
            case .stop: .stopRequested
            case .quit: .quitRequested
            case .update: .updateRequested
            case .updated: .updateSeen
            }
        }
    }

    enum Line: Equatable, Sendable {
        case choice(Choice, String)
        /// It only says something.
        case text(String)
        case divider
    }

    private let lock = NSLock()
    private let host: WindowsUIHost
    private let languages: [String]
    private let version: String?
    private var state = AgentState.idle
    private var updateTitle: String?
    private var updatedTitle: String?

    /// The icon comes with the first state it is told, and that is this one.
    public convenience init(host: WindowsUIHost) {
        self.init(host: host, version: WindowsSettings.installedVersion(), languages: Locale.preferredLanguages)
    }

    init(host: WindowsUIHost, version: String?, languages: [String]) {
        (self.host, self.version, self.languages) = (host, version, languages)
        tell()
    }

    /// What the assistant is doing now.
    public func show(_ state: AgentState) {
        guard lock.withLock({ defer { self.state = state }; return self.state != state }) else { return }
        tell()
    }

    /// The line of a new version, and the one that says this copy was just updated.
    public func show(update title: String?, updated: String?) {
        lock.withLock { updateTitle = title; updatedTitle = updated }
        tell()
    }

    private func tell() {
        let (state, updateTitle, updatedTitle) = lock.withLock { (state, updateTitle, updatedTitle) }
        host.setTray(look: WindowsOverlay.stateCode(for: state), tip: "Versailles · \(state.dobraTitle)",
                     menu: Self.encode(Self.menu(state, version: version, languages, update: updateTitle, updated: updatedTitle)))
    }

    static func menu(_ state: AgentState, version: String?, _ languages: [String],
                     update: String? = nil, updated: String? = nil) -> [Line] {
        func say(_ portuguese: String, _ english: String) -> String { appText(portuguese, english, preferredLanguages: languages) }
        return [
            // One or the other: there is nothing to stop while it waits.
            state == .idle ? .choice(.listen, say("Ativar escuta", "Start Listening")) : .choice(.stop, say("Parar", "Stop")),
            .choice(.type, say("Digitar comando…", "Type a Command…")),
            .divider,
            .choice(.settings, say("Configurações…", "Settings…")),
            .choice(.report, FailureReportStrings.reportAction(preferredLanguages: languages) + "…"),
            .choice(.welcome, say("Assistente inicial…", "Welcome Guide…")),
            .divider,
        ] + (version.map { [.text("Versailles \($0)")] } ?? [])
            + (updated.map { [.choice(.updated, $0)] } ?? [])
            + [.choice(.update, update ?? say("Procurar atualização…", "Check for Updates…")), .divider]
            + [.choice(.quit, say("Sair do Versailles", "Quit Versailles"))]
    }

    /// As `versailles_win_ui_set_tray` reads it. The click on the icon types a command, as the bar does.
    static func encode(_ menu: [Line]) -> String {
        menu.map { line in
            switch line {
            case let .choice(choice, title): "\(choice.rawValue)\t\(choice == .type ? "main" : "")\t\(title)"
            case let .text(title): "1\toff\t\(title)"
            case .divider: ""
            }
        }.joined(separator: "\n")
    }
}
