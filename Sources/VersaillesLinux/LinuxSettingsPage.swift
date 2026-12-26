import Foundation
import VersaillesCore
import VersaillesPlatform

extension WindowsSettings {
    /// The words of the pages shared with Windows and the Mac, as things are called here.
    nonisolated func onLinux(_ text: String) -> String {
        [
            ("no Gerenciador de Credenciais do Windows", "no chaveiro do sistema"), ("in the Windows Credential Manager", "in the system keyring"),
            ("O Windows não guardou a chave, e nada foi alterado.", "O chaveiro do sistema não guardou a chave, e nada foi alterado. Salve de novo e, se ele pedir uma senha, digite-a."),
            ("Windows did not store the key, and nothing was changed.", "The system keyring did not store the key, and nothing was changed. Save again and, if it asks for a password, type it."),
            ("é do Windows ou dos programas", "é do sistema ou dos programas"), ("belongs to Windows or to", "belongs to the system or to"),
            ("Como o Windows", "Como o sistema"), ("Same as Windows", "Same as the system"),
            ("Vidro claro ou escuro, conforme o tema do Windows.", "Clara ou escura, conforme o estilo do sistema."),
            ("Light or dark glass, following the Windows theme.", "Light or dark, following the style of the system."),
            ("Vidro escuro, sempre.", "Sempre escura."), ("Always dark glass.", "Always dark."),
            ("Vidro claro, sempre.", "Sempre clara."), ("Always light glass.", "Always light."),
            ("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.", "O estilo do sistema fica em Configurações › Aparência."),
            ("With transparency effects off in Windows, the bar has a solid background.", "The style of the system is in Settings › Appearance."),
            ("Cmd+W", "Ctrl+W"), ("Cmd+Q", "Alt+F4"), ("Ajustes do Sistema", "Configurações do sistema"),
            ("o app Senhas", "um gerenciador de senhas"), ("opening Passwords", "opening a password manager"),
        ].reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Nothing here is allowed one by one: the extension is on or it is not.
    func linuxPermissionsPage(_ microphone: PermissionStatus, test: [SettingsLine] = [], reads: Bool = GnomeShell().answersNow()) -> [SettingsLine] {
        let allowed = SettingsLine.status(.ok, text("Liberado", "Allowed"))
        return [
            .page(.permissions, title: text("Permissões", "Permissions")),
            .group(text("O que o sistema libera", "What the system allows")),
            .row(text("Microfone", "Microphone"), text("Para ouvir seus pedidos.", "To hear your requests.")),
            microphone == .granted ? allowed : .status(.plain, text("Nenhum microfone encontrado", "No microphone found")),
            .button("permission.microphone", text("Abrir no sistema", "Open in the system")),
        ] + test + [
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("Pela extensão do GNOME que vem com o Versailles.", "Through the GNOME extension that comes with Versailles.")),
            reads ? allowed : .status(.bad, text("Desligada", "Off")),
        ] + (reads ? [] : [
            .note(text("Saia da sua conta e entre de novo para o GNOME ligar a extensão. Se continuar desligada, ligue-a no app Extensões.",
                       "Log out and in again for GNOME to turn the extension on. If it stays off, turn it on in the Extensions app.")),
        ])
    }
}
