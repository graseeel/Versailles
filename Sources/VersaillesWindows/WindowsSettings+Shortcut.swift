import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the Shortcut page remembers: the one in force, and why the last one recorded is not.
struct ShortcutPageState {
    var inForce: WindowsShortcut?, problem: String?
    /// The request that opens Calculator, while it runs, and how the last one ended.
    var test: Task<Void, Never>?, tested: CalculatorDemoResult?
}

/// Shortcut: the keys that call it.
extension WindowsSettings {
    func takeShortcut(_ id: String, _ value: String) -> Taken {
        switch id {
        case "shortcut.test": testCalculator()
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

    func closeShortcut() {
        shortcut.test?.cancel()
        (shortcut.problem, shortcut.test, shortcut.tested) = (nil, nil, nil)
    }

    /// As on the Mac: a shortcut in force, and then the whole way of a request, up to Calculator open.
    private func testCalculator() {
        guard shortcut.inForce != nil, shortcut.test == nil else { return }
        shortcut.tested = nil
        shortcut.test = Task {
            let result = await outside.openCalculator()
            guard !Task.isCancelled else { return }
            (shortcut.test, shortcut.tested) = (nil, result)
            showChanges()
        }
    }

    /// The keys that listen while held, as the bar says them; nil when none is in force.
    public var talkShortcut: String? { shortcut.inForce.map(name(of:)) }

    /// The one the person knows opens the bar. False when another program took it since.
    var shortcutWorks: Bool { shortcut.inForce != nil && (savedShortcut ?? shortcut.inForce) == shortcut.inForce }

    private var savedShortcut: WindowsShortcut? { defaults.string(forKey: WindowsShortcut.defaultsKey).flatMap(WindowsShortcut.init) }

    private func isMine(_ shortcut: WindowsShortcut) -> Bool { outside.setShortcut(shortcut, name(of: shortcut)) }
    private func name(of shortcut: WindowsShortcut) -> String {
        guard let physical = shortcut.physicalModifiers else { return shortcut.names(languages).joined(separator: "+") }
        return physical.names(preferredLanguages: languages).joined(separator: "+")
    }

    private func record(_ value: String) {
        // It has only begun: until the keys come the page stays as it is, or the window would make it again and give up on them.
        guard let pressed = WindowsShortcut(value) else { return }
        (shortcut.problem, shortcut.tested) = (nil, nil)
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
        case .altGr:
            text("\(name) é o AltGr do seu teclado e serve para escrever caracteres. Ele não pode abrir o Versailles.",
                 "\(name) is your keyboard's AltGr and types characters. It cannot open Versailles.")
        case .changesKeyboardLanguage:
            text("\(name) também troca o idioma do teclado no Windows. Para não abrir o app sem querer, escolha outra combinação.",
                 "\(name) also changes the keyboard language in Windows. So it does not open the app by accident, choose another combination.")
        case .taken where refused.key == 0:
            text("Outro programa já usa essa combinação com \(name). Tente outra.", "Another program already uses that combination with \(name). Try another.")
        case .taken:
            text("Outro programa já usa \(name). Tente outra combinação.", "Another program already uses \(name). Try another combination.")
        }
    }

    var shortcutPage: [SettingsLine] {
        [
            .page(.shortcut, title: text("Atalho", "Shortcut"),
                  detail: text("Segure o atalho para falar; um toque rápido abre o campo para digitar.",
                               "Hold the shortcut to speak; a quick tap opens the field to type.")),
        ] + shortcutEditorLines + testLines
    }

    /// Shared between the Shortcut tab and step 5 of the welcome guide.
    var shortcutEditorLines: [SettingsLine] {
        var lines: [SettingsLine] = [
            .group(text("Atalho atual", "Current shortcut")),
            shortcut.inForce.map { .keys(name(of: $0).split(separator: "+").map(String.init)) }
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

    private var testLines: [SettingsLine] {
        let lines: [SettingsLine] = [
            .row(text("Testar", "Try it"), text("Faz um pedido de verdade: abrir a Calculadora.", "Makes a real request: to open Calculator.")),
            // On while it runs too, when it does nothing: off, the keyboard would have to leave it.
            .button("shortcut.test", text("Testar abertura da Calculadora", "Test Opening Calculator"), enabled: shortcut.inForce != nil),
        ]
        if shortcut.test != nil { return lines + [.row(""), .status(.plain, text("Abrindo a Calculadora…", "Opening Calculator…"))] }
        guard let tested = shortcut.tested else { return lines }
        let problem = DemoFailurePresentation.message(for: tested, inSetup: false, preferredLanguages: languages)
        return lines + [.row(""), problem.map { .status(.bad, $0) }
            ?? .status(.ok, text("A Calculadora foi aberta pelo Versailles.", "Versailles opened Calculator."))]
    }
}
