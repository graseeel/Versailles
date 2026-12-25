import Foundation
import VersaillesCore
import VersaillesRuntime

/// Privacy: what it may read.
extension WindowsSettings {
    func takePrivacy(_ id: String, _ value: String) -> Taken {
        guard id == "privacy.history" else { return .elsewhere }
        PrivacySettings(useBrowserHistory: value == "1").save(to: defaults)
        return .shown
    }

    var privacyPage: [SettingsLine] {
        [
            .page(.privacy, title: text("Privacidade", "Privacy")),
            .group(text("O que ele pode ler", "What it may read")),
            .row(text("Usar o histórico do navegador", "Use browser history"),
                 text("Para abrir sites pelo nome. A leitura é só neste computador e nada sai dele.",
                      "To open sites by name. It is read only on this computer, and nothing leaves it.")),
            .toggle("privacy.history", PrivacySettings.isUsingBrowserHistory(in: defaults)),
        ]
    }
}
