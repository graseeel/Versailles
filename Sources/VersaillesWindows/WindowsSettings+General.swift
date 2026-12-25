import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// What the General page knows of the computer, and of the updates as last told.
struct GeneralPageState {
    var computer: HardwareInfo?
    var updateStatus = ""
    var updateAction = ""
    var updateActionId = "general.updates.look"
    var automatic = true
    var canReplace = false
    var hasUpdates = false
}

public extension Notification.Name {
    static let versaillesUpdateAutomatic = Notification.Name("Versailles.updates.automatic")
    static let versaillesUpdateLook = Notification.Name("Versailles.updates.look")
    static let versaillesUpdateRestart = Notification.Name("Versailles.updates.restart")
    static let versaillesUpdatePage = Notification.Name("Versailles.updates.page")
}

/// General: the app and the computer.
extension WindowsSettings {
    func takeGeneral(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "general.welcome":
            await show(welcome: true)
            return .quiet
        case "general.updates.automatic":
            NotificationCenter.default.post(name: .versaillesUpdateAutomatic, object: value == "1")
            general.automatic = value == "1"
            return .shown
        case "general.updates.look":
            NotificationCenter.default.post(name: .versaillesUpdateLook, object: nil)
            return .quiet
        case "general.updates.restart":
            NotificationCenter.default.post(name: .versaillesUpdateRestart, object: nil)
            return .quiet
        case "general.updates.page":
            NotificationCenter.default.post(name: .versaillesUpdatePage, object: nil)
            return .quiet
        default:
            return .elsewhere
        }
    }

    func lookAtComputer() async { if general.computer == nil { general.computer = await outside.computer() } }

    var generalPage: [SettingsLine] {
        let about = general.computer.map { computer in
            let memory = (Double(computer.physicalMemoryBytes) / 1_073_741_824).rounded()
            return "\(computer.chip), \(Int(memory)) GB, Windows \(computer.osVersion.patch >= 22_000 ? 11 : 10)"
        }
        let words = UpdateText(preferredLanguages: languages)
        var lines: [SettingsLine] = [
            .page(.general, title: text("Geral", "General")),
            .group(text("Sobre", "About")),
            .row("Versailles", outside.version.map { text("Versão \($0)", "Version \($0)") } ?? text("Versão de desenvolvimento", "Development version")),
        ]
        if general.hasUpdates {
            lines.append(.row(text("Atualização", "Update"), general.updateStatus))
            if !general.updateAction.isEmpty {
                lines.append(.button(general.updateActionId, general.updateAction,
                                     general.updateActionId == "general.updates.look" ? .plain : .main))
            }
            let automaticTitle = general.canReplace
                ? words.automatic
                : text("Avisar sobre versão nova", "Notify about new versions")
            let automaticDetail = general.canReplace
                ? words.automaticDetail
                : text("Uma vez por dia, pergunta ao GitHub se há versão nova, sem enviar nada sobre você, e avisa. Você baixa pela página. Desligado, só procura quando você pede.",
                       "Once a day, asks GitHub if there is a new version, without sending anything about you, and lets you know. You download it from the page. When off, it only checks when you ask.")
            lines.append(.row(automaticTitle, automaticDetail))
            lines.append(.toggle("general.updates.automatic", general.automatic))
        }
        lines += [
            .row(text("Este computador", "This computer"), about ?? ""),
            .row(text("Assistente inicial", "Welcome guide"), text("Refaz a primeira configuração.", "Goes through the first setup again.")),
            .button("general.welcome", text("Abrir", "Open")),
        ]
        return lines
    }
}
