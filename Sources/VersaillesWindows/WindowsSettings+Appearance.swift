import Foundation
import VersaillesCore
import VersaillesRuntime

/// Appearance: the theme of the bar.
extension WindowsSettings {
    func takeAppearance(_ id: String, _ value: String) -> Taken {
        guard id == "theme" else { return .elsewhere }
        guard let theme = PillTheme(rawValue: value) else { return .quiet }
        PillThemeSettings(theme: theme).save(to: defaults)
        outside.setTheme(theme)
        return .shown
    }

    var appearancePage: [SettingsLine] {
        let theme = PillThemeSettings.load(from: defaults).theme, factory = PillThemeSettings.defaultTheme
        return [
            .page(.appearance, title: text("Aparência", "Appearance"),
                  detail: text("A barra que aparece quando o Versailles está ativo. A mudança é imediata.",
                               "The bar that appears while Versailles is active. The change takes effect right away.")),
            .group(text("Tema da barra", "Bar theme")),
            option("theme", PillTheme.liquidGlass, now: theme, factory: factory, text("Como o Windows", "Same as Windows"),
                   text("Vidro claro ou escuro, conforme o tema do Windows.", "Light or dark glass, following the Windows theme."), sample: .both),
            option("theme", PillTheme.dark, now: theme, factory: factory, text("Escuro", "Dark"),
                   text("Vidro escuro, sempre.", "Always dark glass."), sample: .dark),
            option("theme", PillTheme.light, now: theme, factory: factory, text("Claro", "Light"),
                   text("Vidro claro, sempre.", "Always light glass."), sample: .light),
            .note(text("Com os efeitos de transparência desligados no Windows, a barra usa fundo sólido.",
                       "With transparency effects off in Windows, the bar has a solid background.")),
        ]
    }
}
