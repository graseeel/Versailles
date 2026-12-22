import SwiftUI
import VersaillesRuntime

extension EnvironmentValues {
    /// Optional theme override used by previews, settings cards, and deterministic tests.
    /// When `nil`, overlay views observe `UserDefaults` via `PillThemeSettings.themeKey`.
    @Entry var pillThemeOverride: PillTheme? = nil
    /// Optional Reduce Transparency override for deterministic accessibility previews and tests.
    @Entry var pillReduceTransparencyOverride: Bool? = nil
    /// Optional Increase Contrast override for deterministic accessibility previews and tests.
    @Entry var pillIncreasedContrastOverride: Bool? = nil
}

/// Visual tokens for the Dobra pill, its interactive controls, and the shortcut invocation panel.
///
/// Colors are chosen so every state meets WCAG AA contrast (at least 4.5:1 for text and 3:1 for
/// graphical indicators) across light and dark backdrops, and adapt to Reduce Transparency and
/// Increase Contrast.
struct DobraPalette: Sendable {
    let theme: PillTheme
    let colorScheme: ColorScheme
    let opaque: Bool
    let increasedContrast: Bool

    /// Whether foreground content should use light inks on a dark surface.
    var usesDarkInks: Bool {
        switch theme {
        case .dark: false
        case .light: true
        case .liquidGlass: colorScheme == .light
        }
    }

    /// Between the system's glass and the words, in the Liquid Glass theme only. Measured on screen (macOS 27.3): the
    /// glass goes from 116 to 222 with dark words, and from 60 to 189 with light ones (sRGB, 0 to 255).
    static func glassVeil(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(dobra: 0x0b1326).opacity(0.57) : Color.white.opacity(0.36)
    }

    var primaryText: Color {
        usesDarkInks ? Color(dobra: 0x101b30) : .white
    }

    var detailText: Color {
        switch theme {
        case .dark: Color.action
        case .light: Color(dobra: 0x15468c)
        case .liquidGlass: usesDarkInks ? Color(dobra: 0x0b3270) : Color(dobra: 0xc4f2ff)
        }
    }

    var promptText: Color {
        switch theme {
        case .dark: .white.opacity(0.76)
        case .light: Color(dobra: 0x354866)
        case .liquidGlass: usesDarkInks ? Color(dobra: 0x1f2f49) : .white.opacity(0.9)
        }
    }

    var errorIcon: Color {
        guard usesDarkInks else { return Color(dobra: 0xff9caf) }
        // Darker on the glass, which turns grey over a dark page.
        return Color(dobra: theme == .liquidGlass ? 0x9e0f29 : 0xb51532)
    }

    var interruptedIcon: Color {
        usesDarkInks ? Color(dobra: 0x33486e) : Color(dobra: 0xb9cbff)
    }

    var confirmationIcon: Color {
        usesDarkInks ? Color(dobra: 0x114ea8) : Color.action
    }

    var accentTint: Color {
        usesDarkInks ? Color(dobra: 0x1152b5) : Color.action
    }

    var markShadowColor: Color {
        usesDarkInks ? Color(dobra: 0x0e2247).opacity(0.22) : Color(dobra: 0x398aff).opacity(0.6)
    }

    var markShadowRadius: CGFloat {
        usesDarkInks ? 3 : 6
    }

    var meterGradient: LinearGradient {
        let colors: [Color] = usesDarkInks
            ? [Color(dobra: 0x0e47b0), Color(dobra: 0x176ae0), Color(dobra: 0x2382eb)]
            : [.white, .reflection, Color(dobra: 0x7096ff)]
        return LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    }

    var meterAccent: Color {
        usesDarkInks ? Color(dobra: 0x1254bf) : Color.action
    }

    var spinnerGradient: AngularGradient {
        let colors: [Color] = usesDarkInks
            ? [Color(dobra: 0x0f4ec4), Color(dobra: 0x2478f0), .clear,
               Color(dobra: 0x5d62e6), Color(dobra: 0x3540b8), .clear, Color(dobra: 0x0f4ec4)]
            : [.action, Color(dobra: 0x228bff), .clear,
               Color(dobra: 0xb7b6ff), Color(dobra: 0x6760ff), .clear, .action]
        return AngularGradient(colors: colors, center: .center)
    }

    var borderWidth: CGFloat {
        if increasedContrast { return 2 }
        return theme == .liquidGlass ? 1.2 : 1
    }

    var borderGradient: LinearGradient {
        if increasedContrast {
            switch theme {
            case .dark:
                return LinearGradient(
                    colors: [.white.opacity(0.95), Color.action.opacity(0.8), Color.action.opacity(0.95)],
                    startPoint: .top, endPoint: .bottom
                )
            case .light:
                return LinearGradient(
                    colors: [Color(dobra: 0x101b30).opacity(0.72), Color(dobra: 0x101b30).opacity(0.58)],
                    startPoint: .top, endPoint: .bottom
                )
            case .liquidGlass:
                let ink = usesDarkInks ? Color(dobra: 0x0e1729).opacity(0.72) : Color.white.opacity(0.9)
                return LinearGradient(colors: [ink, ink.opacity(0.82)], startPoint: .top, endPoint: .bottom)
            }
        }
        switch theme {
        case .dark:
            return LinearGradient(
                colors: [.white.opacity(0.6), .clear, Color.action.opacity(0.6)],
                startPoint: .top, endPoint: .bottom
            )
        case .light:
            return LinearGradient(
                colors: [.white.opacity(0.92), Color(dobra: 0x162a4d).opacity(0.18),
                         Color(dobra: 0x162a4d).opacity(0.24)],
                startPoint: .top, endPoint: .bottom
            )
        case .liquidGlass:
            return LinearGradient(
                colors: [.white.opacity(0.83), .white.opacity(0.16),
                         .primary.opacity(0.16), .white.opacity(0.57)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    var primaryShadowColor: Color {
        switch theme {
        case .dark: Color(dobra: 0x03153d).opacity(0.31)
        case .light: Color(dobra: 0x0c1a36).opacity(0.18)
        case .liquidGlass: Color.black.opacity(usesDarkInks ? 0.16 : 0.30)
        }
    }

    var secondaryShadowColor: Color {
        switch theme {
        case .dark: Color(dobra: 0x04194a).opacity(0.21)
        case .light: Color(dobra: 0x0c1a36).opacity(0.10)
        case .liquidGlass: Color.black.opacity(usesDarkInks ? 0.08 : 0.18)
        }
    }

    var secondaryButtonForeground: Color {
        primaryText
    }

    func secondaryButtonFill(hovered: Bool) -> Color {
        if usesDarkInks {
            return Color(dobra: 0x101b30).opacity(hovered ? 0.16 : 0.09)
        }
        return Color.white.opacity(hovered ? 0.27 : 0.14)
    }

    var secondaryButtonBorder: Color {
        if increasedContrast {
            return usesDarkInks ? Color(dobra: 0x101b30).opacity(0.60) : Color.white.opacity(0.65)
        }
        if usesDarkInks {
            return Color(dobra: 0x101b30).opacity(0.14)
        }
        return theme == .liquidGlass ? Color.white.opacity(0.22) : .clear
    }

    var primaryButtonForeground: Color {
        usesDarkInks ? .white : Color(dobra: 0x061432)
    }

    func primaryButtonFill(hovered: Bool) -> Color {
        if usesDarkInks {
            let base = theme == .liquidGlass ? Color(dobra: 0x0865df) : Color(dobra: 0x1355b8)
            let active = theme == .liquidGlass ? Color(dobra: 0x0652b8) : Color(dobra: 0x0d4294)
            return hovered ? active : base
        }
        return hovered ? .white : Color.action
    }

    var primaryButtonBorder: Color {
        if increasedContrast {
            return usesDarkInks ? Color(dobra: 0x061f47).opacity(0.75) : Color.white.opacity(0.9)
        }
        return .clear
    }

    var buttonBorderWidth: CGFloat {
        increasedContrast ? 1.5 : 1
    }

    var fieldBackground: Color {
        usesDarkInks ? Color(dobra: 0x101b30).opacity(0.065) : Color.white.opacity(0.1)
    }

    var fieldBorder: Color {
        if increasedContrast {
            return usesDarkInks ? Color(dobra: 0x101b30).opacity(0.72) : Color.action.opacity(0.95)
        }
        return usesDarkInks ? Color(dobra: 0x1355b8).opacity(0.45) : Color.action.opacity(0.65)
    }

    var fieldBorderWidth: CGFloat {
        increasedContrast ? 1.5 : 1
    }

    var mentionPillBackground: Color {
        if usesDarkInks {
            return Color(dobra: 0x1355b8).opacity(opaque ? 0.14 : 0.11)
        }
        return Color.action.opacity(opaque ? 0.24 : 0.18)
    }

    var mentionPillBorder: Color {
        if increasedContrast {
            return usesDarkInks ? Color(dobra: 0x101b30).opacity(0.68) : Color.action.opacity(0.92)
        }
        return usesDarkInks ? Color(dobra: 0x1355b8).opacity(0.32) : Color.action.opacity(0.48)
    }

    var mentionPillBorderWidth: CGFloat {
        increasedContrast ? 1.5 : 0.75
    }

    var mentionPillText: Color {
        primaryText
    }

    var mentionRowSelectedFill: Color {
        if usesDarkInks {
            return Color(dobra: 0x1355b8).opacity(opaque ? 0.16 : 0.13)
        }
        return Color.action.opacity(opaque ? 0.24 : 0.19)
    }

    var mentionRowSelectedBorder: Color {
        if increasedContrast {
            return usesDarkInks ? Color(dobra: 0x101b30).opacity(0.65) : Color.action.opacity(0.88)
        }
        return usesDarkInks ? Color(dobra: 0x1355b8).opacity(0.28) : Color.action.opacity(0.38)
    }

    var mentionRowHoverFill: Color {
        usesDarkInks ? Color(dobra: 0x101b30).opacity(0.06) : Color.white.opacity(0.08)
    }

    var mentionSectionHeader: Color {
        promptText
    }

    var mentionListDivider: Color {
        usesDarkInks ? Color(dobra: 0x101b30).opacity(0.10) : Color.white.opacity(0.12)
    }
}
