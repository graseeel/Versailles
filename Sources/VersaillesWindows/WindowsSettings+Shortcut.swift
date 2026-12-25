import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the Shortcut page remembers: the one in force, and why the last one recorded is not.
struct ShortcutPageState {
    var inForce: WindowsShortcut?, problem: String?
}

/// Shortcut: the keys that call it.
extension WindowsSettings {
    func takeShortcut(_ id: String, _ value: String) -> Taken {
        switch id {
        case "shortcut.record": record(value)
        case "shortcut.restore":
            shortcut.problem = nil
            if let factory = WindowsShortcut.factory.first(where: isMine) {
                shortcut.inForce = factory
                defaults.removeObject(forKey: WindowsShortcut.defaultsKey)
            } else {
                shortcut.problem = why(.taken, WindowsShortcut.factory[0])
            }
        default: return .elsewhere
        }
        return .shown
    }

    func startShortcut() {
        shortcut.inForce = ([savedShortcut].compactMap { $0 }.filter { $0.refusal() == nil } + WindowsShortcut.factory).first(where: isMine)
    }

    func closeShortcut() { shortcut.problem = nil }

    private var savedShortcut: WindowsShortcut? { defaults.string(forKey: WindowsShortcut.defaultsKey).flatMap(WindowsShortcut.init) }

    private func isMine(_ shortcut: WindowsShortcut) -> Bool { outside.setShortcut(shortcut, name(of: shortcut)) }
    private func name(of shortcut: WindowsShortcut) -> String { shortcut.names(languages).joined(separator: "+") }

    private func record(_ value: String) {
        // It has only begun: until the keys come the page stays as it is, or the window would make it again and give up on them.
        guard let pressed = WindowsShortcut(value) else { return }
        shortcut.problem = nil
        if let refusal = pressed.refusal() ?? (isMine(pressed) ? nil : .taken) { return shortcut.problem = why(refusal, pressed) }
        shortcut.inForce = pressed
        if pressed == WindowsShortcut.factory[0] { defaults.removeObject(forKey: WindowsShortcut.defaultsKey) }
        else { defaults.set(pressed.text, forKey: WindowsShortcut.defaultsKey) }
    }

    private func why(_ refusal: WindowsShortcut.Refusal, _ refused: WindowsShortcut) -> String {
        let name = name(of: refused)
        return switch refusal {
        case .keys:
            text("Essa combinação é do Windows ou dos programas. Use duas entre Ctrl, Alt e Shift com outra tecla, ou só uma de F1 a F11.",
                 "That combination belongs to Windows or to the programs. Use two of Ctrl, Alt and Shift with another key, or one of F1 to F11 alone.")
        case let .types(character):
            text("No seu teclado, \(name) escreve “\(character)”. Tente outra combinação.", "On your keyboard, \(name) types “\(character)”. Try another combination.")
        case .taken where refused.key == 0:
            text("Outro programa já usa essa combinação com \(name). Tente outra.", "Another program already uses that combination with \(name). Try another.")
        case .taken:
            text("Outro programa já usa \(name). Tente outra combinação.", "Another program already uses \(name). Try another combination.")
        }
    }

    var shortcutPage: [SettingsLine] {
        var lines: [SettingsLine] = [
            .page(.shortcut, title: text("Atalho", "Shortcut"),
                  detail: text("Abre a barra do Versailles em qualquer programa. Ela já começa ouvindo, e você também pode digitar.",
                               "Opens the Versailles bar in any program. It is already listening, and you can type too.")),
            .group(text("Atalho atual", "Current shortcut")),
            shortcut.inForce.map { .keys($0.names(languages)) }
                ?? .row(text("Nenhum", "None"), text("Outros programas já usam os de fábrica. Grave um seu.", "Other programs already use the default ones. Record your own.")),
            .row(text("Trocar atalho", "Change the shortcut"),
                 text("Vale na hora. Se outro programa já usa a combinação, você é avisado aqui.",
                      "Takes effect right away. If another program already uses it, you are told here.")),
            .recorder("shortcut.record", text("Gravar outro", "Record another"), recording: text("Pressione as teclas…", "Press the keys…")),
        ]
        let saved = savedShortcut
        if saved != nil { lines.append(.button("shortcut.restore", text("Voltar ao padrão", "Restore the default"))) }
        // The saved one is not in force: another program took it since, or a new keyboard writes with it.
        let problem = shortcut.problem ?? saved.flatMap { $0 == shortcut.inForce ? nil : why($0.refusal() ?? .taken, $0) }
        return problem.map { lines + [.row(""), .status(.bad, $0)] } ?? lines
    }
}
