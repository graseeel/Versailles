import AppKit
import SwiftUI
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesRuntime

private struct SRGB {
    let r: Double
    let g: Double
    let b: Double
    let a: Double

    init(_ hex: Int, alpha: Double = 1) {
        r = Double((hex >> 16) & 0xff) / 255.0
        g = Double((hex >> 8) & 0xff) / 255.0
        b = Double(hex & 0xff) / 255.0
        a = alpha
    }

    init(_ color: Color, scheme: ColorScheme) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var out = (0.0, 0.0, 0.0, 1.0)
        appearance?.performAsCurrentDrawingAppearance {
            let resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
            out = (Double(r), Double(g), Double(b), Double(a))
        }
        (r, g, b, a) = out
    }

    func blended(over backdrop: SRGB) -> SRGB {
        SRGB(
            r: r * a + backdrop.r * (1 - a),
            g: g * a + backdrop.g * (1 - a),
            b: b * a + backdrop.b * (1 - a),
            a: 1
        )
    }

    private init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    private static func linearize(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    var relativeLuminance: Double {
        0.2126 * Self.linearize(r) + 0.7152 * Self.linearize(g) + 0.0722 * Self.linearize(b)
    }

    func contrastRatio(against other: SRGB) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }
}

private extension SRGB {
}

@Suite("DobraTheme palette and readability")
@MainActor
struct DobraThemeTests {
    @Test(arguments: PillTheme.allCases, [ColorScheme.light, ColorScheme.dark])
    func paletteMeetsWCAGAAContrastOnExpectedSurface(
        theme: PillTheme,
        scheme: ColorScheme
    ) {
        for opaque in [false, true] {
        let palette = DobraPalette(theme: theme, colorScheme: scheme, opaque: opaque, increasedContrast: false)

        // Worst-case effective surface background color behind text for each theme.
        let surfaceBackgrounds: [SRGB]
        switch theme {
        case .dark:
            // Even over pure white, dark pill's 90% navy gradient stays very dark.
            surfaceBackgrounds = [
                SRGB(0x142449, alpha: opaque ? 1.0 : 0.90).blended(over: SRGB(0xffffff)),
                SRGB(0x060b1c, alpha: opaque ? 1.0 : 0.96).blended(over: SRGB(0x000000)),
            ]
        case .light:
            // Even over pure black, light pill's 84% soft porcelain fill stays light.
            surfaceBackgrounds = [
                SRGB(0xe3e9f3, alpha: opaque ? 1.0 : 0.84).blended(over: SRGB(0x000000)),
                SRGB(0xf4f7fb, alpha: opaque ? 1.0 : 0.84).blended(over: SRGB(0xffffff)),
            ]
        case .liquidGlass:
            if opaque {
                surfaceBackgrounds = [SRGB(scheme == .dark ? 0x1b202b : 0xf0f2f7)]
            } else {
                // The system's glass as measured on screen (macOS 27.3, 22/12/2026), over a black and over a white page,
                // with the veil the pill puts on it. The glass alone gave 1.6:1 to 4.5:1 on its bad side.
                let veil = SRGB(DobraPalette.glassVeil(for: scheme), scheme: scheme)
                surfaceBackgrounds = (scheme == .dark ? [0x3c3c3c, 0xbdbdbd] : [0x747678, 0xdedede]).map { veil.blended(over: SRGB($0)) }
            }
        }

        let primaryText = SRGB(palette.primaryText, scheme: scheme)
        let detailText = SRGB(palette.detailText, scheme: scheme)
        let promptText = SRGB(palette.promptText, scheme: scheme)
        let errorIcon = SRGB(palette.errorIcon, scheme: scheme)
        let interruptedIcon = SRGB(palette.interruptedIcon, scheme: scheme)
        let confirmationIcon = SRGB(palette.confirmationIcon, scheme: scheme)
        let secondaryBtnFG = SRGB(palette.secondaryButtonForeground, scheme: scheme)
        let secondaryBtnBG = SRGB(palette.secondaryButtonFill(hovered: false), scheme: scheme)
        let primaryBtnFG = SRGB(palette.primaryButtonForeground, scheme: scheme)
        let primaryBtnBG = SRGB(palette.primaryButtonFill(hovered: false), scheme: scheme)

        for bg in surfaceBackgrounds {
            #expect(primaryText.blended(over: bg).contrastRatio(against: bg) >= 4.5,
                    "primaryText contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
            #expect(detailText.blended(over: bg).contrastRatio(against: bg) >= 4.5,
                    "detailText contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
            #expect(promptText.blended(over: bg).contrastRatio(against: bg) >= 4.5,
                    "promptText contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
            #expect(errorIcon.blended(over: bg).contrastRatio(against: bg) >= 3.0,
                    "errorIcon contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
            #expect(interruptedIcon.blended(over: bg).contrastRatio(against: bg) >= 3.0,
                    "interruptedIcon contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
            #expect(confirmationIcon.blended(over: bg).contrastRatio(against: bg) >= 3.0,
                    "confirmationIcon contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")

            let effectiveSecondaryBG = secondaryBtnBG.blended(over: bg)
            #expect(secondaryBtnFG.blended(over: effectiveSecondaryBG).contrastRatio(against: effectiveSecondaryBG) >= 4.5,
                    "secondaryButton contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")

            let effectivePrimaryBG = primaryBtnBG.blended(over: bg)
            #expect(primaryBtnFG.blended(over: effectivePrimaryBG).contrastRatio(against: effectivePrimaryBG) >= 4.5,
                    "primaryButton contrast too low for \(theme)/\(scheme)/opaque=\(opaque)")
        }
        }
    }

    @Test(arguments: PillTheme.allCases, [ColorScheme.light, ColorScheme.dark])
    func increaseContrastStrengthensBorders(theme: PillTheme, scheme: ColorScheme) {
        let standard = DobraPalette(theme: theme, colorScheme: scheme, opaque: false, increasedContrast: false)
        let high = DobraPalette(theme: theme, colorScheme: scheme, opaque: false, increasedContrast: true)

        #expect(high.borderWidth > standard.borderWidth)
        #expect(high.buttonBorderWidth > standard.buttonBorderWidth)
        #expect(high.fieldBorderWidth > standard.fieldBorderWidth)
    }

    @Test func readableDelayMatchesWhenTextReachesFullOpacity() {
        let opening = DobraMotion(start: 0, fromWidth: 56, toWidth: 350, opening: true, closing: false, reduced: false)
        let morphing = DobraMotion(start: 0, fromWidth: 230, toWidth: 350, opening: false, closing: false, reduced: false)
        let reduced = DobraMotion(start: 0, fromWidth: 56, toWidth: 350, opening: true, closing: false, reduced: true)
        let closing = DobraMotion(start: 0, fromWidth: 350, toWidth: 56, opening: false, closing: true, reduced: false)

        #expect(opening.readableDelay == 0.62)
        #expect(opening.frame(at: opening.readableDelay).contentOpacity == 1)
        #expect(opening.frame(at: opening.readableDelay).opacity == 1)

        #expect(morphing.readableDelay == 0.16)
        #expect(morphing.frame(at: morphing.readableDelay).contentOpacity == 1)

        #expect(reduced.readableDelay == 0.16)
        #expect(reduced.frame(at: reduced.readableDelay).opacity == 1)
        #expect(reduced.frame(at: reduced.readableDelay).dropTime == nil)

        #expect(closing.readableDelay == 0)
    }
}

extension DobraPanelTests {
    private var visibleOverlayPanels: [OverlayPanel] {
        NSApp.windows.compactMap { $0 as? OverlayPanel }.filter(\.isVisible)
    }

    private var currentPill: DobraPill? {
        visibleOverlayPanels.compactMap { ($0.contentView as? NSHostingView<DobraPill>)?.rootView }.first
    }

    private func waitUntil(_ ready: () -> Bool, maxTurns: Int = 250, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        var turns = 0
        while !ready(), turns < maxTurns {
            try await Task.sleep(for: .milliseconds(20))
            turns += 1
        }
        try #require(ready(), sourceLocation: sourceLocation)
    }

    /// Shows the real pill window.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func actionTextStaysVisibleBeforeRetractingWithMotion() async throws {
        let overlay = NotchOverlay(actionHoldDuration: .milliseconds(700), reduceMotion: { false })
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Calculadora…")
        // Simulate fast action completion right after starting.
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        // After 500ms, the action text must still be visible (not retracted yet).
        try await Task.sleep(for: .milliseconds(500))
        #expect(currentPill?.state == .acting)
        #expect(currentPill?.detail == "Abrindo Calculadora…")
        #expect(currentPill?.motion.closing == false)

        // Wait until it enters closing (with the drop retraction animation) and disappears.
        try await waitUntil { currentPill?.motion.closing == true }
        let elapsedUntilClose = ContinuousClock.now - began
        // Opening readable delay (0.62s) + hold (0.70s) = 1.32s minimum before retraction starts.
        #expect(elapsedUntilClose >= .milliseconds(1200))
        try await waitUntil { visibleOverlayPanels.isEmpty }
    }

    /// Shows the real pill window.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func secondActionReplacesTextWithoutRetractingAndExtendsHold() async throws {
        let overlay = NotchOverlay(actionHoldDuration: .milliseconds(600), reduceMotion: { true })
        await overlay.show(state: .acting, detail: "Abrindo Calculadora…")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        try await Task.sleep(for: .milliseconds(300))
        #expect(currentPill?.detail == "Abrindo Calculadora…")
        #expect(currentPill?.motion.closing == false)

        // A second action arrives before retraction: it must swap text in place without closing.
        let secondStarted = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Clicando em 7…")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        #expect(currentPill?.state == .acting)
        #expect(currentPill?.detail == "Clicando em 7…")
        #expect(currentPill?.motion.closing == false)

        try await Task.sleep(for: .milliseconds(450))
        #expect(currentPill?.detail == "Clicando em 7…")
        #expect(currentPill?.motion.closing == false)

        try await waitUntil { visibleOverlayPanels.isEmpty }
        #expect(ContinuousClock.now - secondStarted >= .milliseconds(700))
    }

    /// Shows the real pill window.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func reducedMotionHoldsSameDurationWithoutDropAnimation() async throws {
        let overlay = NotchOverlay(actionHoldDuration: .milliseconds(600), reduceMotion: { true })
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Safari…")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        #expect(currentPill?.motion.reduced == true)
        #expect(currentPill?.motion.frame(at: currentPill?.motion.start ?? 0).dropTime == nil)

        try await Task.sleep(for: .milliseconds(400))
        #expect(currentPill?.detail == "Abrindo Safari…")
        #expect(currentPill?.motion.closing == false)

        try await waitUntil { visibleOverlayPanels.isEmpty }
        #expect(ContinuousClock.now - began >= .milliseconds(700))
    }

    /// Shows the real pill window.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func urgentStateInterruptsActionHoldImmediately() async throws {
        let overlay = NotchOverlay(actionHoldDuration: .seconds(5), reduceMotion: { true })
        await overlay.show(state: .acting, detail: "Abrindo Mail…")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        try await Task.sleep(for: .milliseconds(100))
        #expect(currentPill?.state == .acting)

        await overlay.show(state: .interrupted, detail: "Interrompido")
        #expect(currentPill?.state == .interrupted)
        await overlay.hide()
        try await waitUntil { visibleOverlayPanels.isEmpty }
    }

    /// Shows the real pill window.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func themeChangeInUserDefaultsUpdatesLivePillWithoutRestart() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: PillThemeSettings.themeKey)
        defer {
            if let previous { defaults.set(previous, forKey: PillThemeSettings.themeKey) }
            else { defaults.removeObject(forKey: PillThemeSettings.themeKey) }
        }

        PillThemeSettings(theme: .dark).save(to: defaults)
        let overlay = NotchOverlay(reduceMotion: { true })
        await overlay.show(state: .idle, detail: nil)
        try await waitUntil { currentPill?.signals.settled == true }

        // Switch through all 3 themes while the pill remains on screen without recreating NotchOverlay.
        for theme in PillTheme.allCases {
            PillThemeSettings(theme: theme).save(to: defaults)
            try await Task.sleep(for: .milliseconds(40))
            #expect(PillThemeSettings.load(from: defaults).theme == theme)
            #expect(visibleOverlayPanels.count == 1)
        }

        await overlay.hide()
        try await waitUntil { visibleOverlayPanels.isEmpty }
    }
}
