import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("Wake: open microphone indicator")
@MainActor
struct OpenMicrophoneIndicatorTests {
    @Test func countsWholeSecondsDownToZero() {
        let now = ContinuousClock.now
        #expect(OpenMicrophoneIndicator.seconds(until: now + .seconds(60), now: now) == 60)
        #expect(OpenMicrophoneIndicator.seconds(until: now + .milliseconds(200), now: now) == 1)
        #expect(OpenMicrophoneIndicator.seconds(until: now - .seconds(1), now: now) == 0)
    }

    @Test func sitsUnderTheNotchAndBelowThePillThatStillTalks() {
        let layout = DobraLayout(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), topInset: 32, menuHeight: 24,
                                 left: nil, right: nil)
        let alone = OpenMicrophoneIndicator.frame(in: layout, belowPill: false)
        let under = OpenMicrophoneIndicator.frame(in: layout, belowPill: true)
        #expect(alone.midX == 756)
        #expect(abs(alone.maxY - 914) < 0.001)
        // The session's pill takes 36...92 points under the notch.
        #expect(under.maxY <= 950 - 92)
    }

    /// Three images for the person who decides how it looks, each with both appearances side by side.
    @Test func rendersInBothAppearances() throws {
        let backgrounds = [ColorScheme.light: Color(dobra: 0xe9edf4), .dark: Color(dobra: 0x15181f)]
        let view = HStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                VStack(spacing: 22) {
                    ForEach([PillTheme.dark, .light, .liquidGlass], id: \.self) { theme in
                        OpenMicrophonePill(remaining: theme == .light ? 17 : 46, total: 60, hovered: theme == .light,
                                           preferredLanguages: ["pt-BR"])
                            .environment(\.pillThemeOverride, theme)
                    }
                }
                .padding(36).background(backgrounds[scheme]).environment(\.colorScheme, scheme)
            }
        }.environment(\.pillReduceTransparencyOverride, true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        #expect(bitmap.pixelsWide == 2 * 2 * (246 + 72))
        if let path = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] {
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent("capsula-microfone-aberto.png"))
        }
    }
}
