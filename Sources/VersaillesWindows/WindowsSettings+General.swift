import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the General page knows of the computer. It does not change while the app is open.
struct GeneralPageState {
    var computer: HardwareInfo?
}

/// General: the app and the computer.
extension WindowsSettings {
    func takeGeneral(_ id: String, _ value: String) async -> Taken {
        guard id == "general.welcome" else { return .elsewhere }
        await show(welcome: true)
        return .quiet
    }

    func lookAtComputer() async { if general.computer == nil { general.computer = await outside.computer() } }

    var generalPage: [SettingsLine] {
        let about = general.computer.map { computer in
            let memory = (Double(computer.physicalMemoryBytes) / 1_073_741_824).rounded()
            return "\(computer.chip), \(Int(memory)) GB, Windows \(computer.osVersion.patch >= 22_000 ? 11 : 10)"
        }
        return [
            .page(.general, title: text("Geral", "General")),
            .group(text("Sobre", "About")),
            .row("Versailles", outside.version.map { text("Versão \($0)", "Version \($0)") } ?? text("Versão de desenvolvimento", "Development version")),
            .row(text("Este computador", "This computer"), about ?? ""),
            .row(text("Assistente inicial", "Welcome guide"), text("Refaz a primeira configuração.", "Goes through the first setup again.")),
            .button("general.welcome", text("Abrir", "Open")),
        ]
    }
}
