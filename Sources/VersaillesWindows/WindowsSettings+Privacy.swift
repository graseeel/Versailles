import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the Privacy page remembers about the local error log.
struct PrivacyPageState {
    var logEnabled = false
    var busy = false
    var failed = false
    var erased = false
    var revision = 0
}

/// Privacy and failures: matches `FailureSettingsView` in `FailureReportingViews.swift`.
extension WindowsSettings {
    func lookAtPrivacy() async {
        let optedIn = defaults.bool(forKey: FailureLogStore.defaultsKey)
        privacy.logEnabled = optedIn
        if let log = outside.failureLog {
            let currentlyEnabled = await log.isEnabled
            if currentlyEnabled != optedIn {
                try? await log.setEnabled(optedIn)
            }
        }
    }

    func takePrivacy(_ id: String, _ value: String) async -> Taken {
        switch id {
        case "privacy.history":
            PrivacySettings(useBrowserHistory: value == "1").save(to: defaults)
            return .shown
        case "privacy.log":
            await updateFailureLog(enabled: value == "1")
            return .shown
        case "privacy.log.delete":
            await updateFailureLog(enabled: nil)
            return .shown
        case "privacy.report":
            await showReport()
            return .quiet
        default:
            return .elsewhere
        }
    }

    /// Turning the toggle off or clicking Delete removes `errors.*` AND `trace.log` / `trace.1.log`.
    private func updateFailureLog(enabled value: Bool?) async {
        guard !privacy.busy else { return }
        privacy.busy = true
        privacy.failed = false
        privacy.erased = false
        defer { privacy.busy = false }
        do {
            if let value {
                if let log: FailureLogStore = outside.failureLog {
                    try await log.setEnabled(value)
                }
                // Off before it is erased: a line written in between would bring the file back.
                defaults.set(value, forKey: FailureLogStore.defaultsKey)
                if !value {
                    await outside.removeTraceLogs()
                }
                privacy.logEnabled = value
            } else {
                if let log: FailureLogStore = outside.failureLog {
                    try await log.removeAllFiles()
                }
                await outside.removeTraceLogs()
                privacy.erased = true
            }
            privacy.revision += 1
            await loadReport()
        } catch {
            privacy.failed = true
        }
    }

    var privacyPage: [SettingsLine] {
        var lines: [SettingsLine] = [
            .page(.privacy, title: text("Privacidade", "Privacy")),
            .group(text("Privacidade e falhas", "Privacy and failures")),
            .row(text("Guardar registro de erros neste computador", "Keep an error log on this computer"),
                 text("Guarda data, versão e detalhes técnicos dos erros. Nada sai do computador sozinho. Desligar apaga o registro.",
                      "Keeps dates, versions and technical error details. Nothing leaves this computer automatically. Turning this off deletes the log.")),
            .toggle("privacy.log", privacy.logEnabled, enabled: !privacy.busy),
            .button("privacy.log.delete", text("Apagar registro", "Delete log"), enabled: privacy.logEnabled && !privacy.busy),
        ]
        if privacy.failed {
            lines.append(.status(.bad, text("Não foi possível concluir a operação. Tente novamente.", "Could not complete the operation. Try again.")))
        } else if privacy.erased {
            lines.append(.status(.ok, text("Registro apagado.", "Log deleted.")))
        }
        lines += [
            .row(FailureReportStrings.reportAction(preferredLanguages: languages),
                 outside.reportSender == nil
                     ? text("Veja tudo antes de copiar ou salvar.", "Review everything before copying or saving.")
                     : text("Veja tudo antes de copiar, salvar ou enviar.", "Review everything before copying, saving or sending.")),
            .button("privacy.report", text("Abrir", "Open")),
            .group(text("O que ele pode ler", "What it may read")),
            .row(text("Usar o histórico do navegador", "Use browser history"),
                 text("Para abrir sites pelo nome. A leitura é só neste computador e nada sai dele.",
                      "To open sites by name. It is read only on this computer, and nothing leaves it.")),
            .toggle("privacy.history", PrivacySettings.isUsingBrowserHistory(in: defaults)),
        ]
        return lines
    }
}
