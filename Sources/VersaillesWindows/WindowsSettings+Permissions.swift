import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the Permissions page knows of Windows, as last looked at.
struct PermissionsPageState {
    var microphone = PermissionStatus.unknown
}

/// Permissions: what Windows lets it do.
extension WindowsSettings {
    func takePermissions(_ id: String, _ value: String) async -> Taken {
        guard id == "permission.microphone" else { return .elsewhere }
        await outside.openMicrophoneSettings()
        return .quiet
    }

    func lookAtPermissions() async { permissions.microphone = await outside.microphone() }

    var permissionsPage: [SettingsLine] {
        let allowed = SettingsLine.status(.ok, text("Liberado", "Allowed"))
        let hears: SettingsLine = switch permissions.microphone {
        case .granted: allowed
        case .denied, .restricted: .status(.bad, text("Bloqueado", "Blocked"))
        case .notDetermined, .unknown: .status(.plain, text("Nenhum microfone encontrado", "No microphone found"))
        }
        return [
            .page(.permissions, title: text("Permissões", "Permissions")),
            .group(text("O que o Windows libera", "What Windows allows")),
            .row(text("Microfone", "Microphone"), text("Para ouvir seus pedidos.", "To hear your requests.")),
            hears,
            .button("permission.microphone", text("Abrir no Windows", "Open in Windows")),
            .row(text("Ler a tela, clicar e digitar", "Read the screen, click and type"),
                 text("O Windows não pede permissão para isto.", "Windows asks for no permission for this.")),
            allowed,
            .note(text("O Windows não deixa o Versailles mexer em programas abertos como administrador.",
                       "Windows does not let Versailles act on programs opened as administrator.")),
        ]
    }
}
