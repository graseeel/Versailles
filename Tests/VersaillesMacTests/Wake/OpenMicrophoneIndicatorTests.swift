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

    /// macOS 27 drew the head of the microphone as a filled 20-point square when a shadow was put on it: a rounded
    /// rectangle with a gradient, scaled down, under a shadow. The corners around the drawing must stay empty.
    @Test(arguments: [1, 2]) func theMicrophoneUnderAShadowIsNoFilledSquare(scale: Int) throws {
        let bitmap = try drawn(DobraMicrophone().shadow(color: .black.opacity(0.3), radius: 1), scale: scale)
        func alpha(_ x: Double, _ y: Double) -> Double {
            bitmap.colorAt(x: Int(x * Double(scale)), y: Int(y * Double(scale))).map { Double($0.alphaComponent) } ?? 1
        }
        #expect(alpha(18.5, 18.5) < 0.2, "bottom right")
        #expect(alpha(1.5, 18.5) < 0.2, "bottom left")
        #expect(alpha(18.5, 1.5) < 0.2, "top right")
        #expect(alpha(1.5, 1.5) < 0.2, "top left")
        #expect(alpha(10, 7) > 0.9, "the head")
    }

    /// As AppKit draws it in a window, not as `ImageRenderer` does.
    private func drawn(_ view: some View, scale: Int) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let size = host.bounds.size
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    /// The icon in its ring, in the three themes, light and dark, at the size of a normal and of a Retina screen.
    @Test func theIconInItsRing() throws {
        guard let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] else { return }
        for scheme in [ColorScheme.light, .dark] {
            for scale in [1, 2] {
                let view = HStack(spacing: 8) {
                    ForEach([PillTheme.dark, .light, .liquidGlass], id: \.self) { theme in
                        OpenMicrophonePill(remaining: 50, total: 60, preferredLanguages: ["pt-BR"])
                            .environment(\.pillThemeOverride, theme)
                    }
                }
                .padding(12).background(Color(dobra: scheme == .dark ? 0x15181f : 0xe9edf4)).environment(\.colorScheme, scheme)
                let png = try #require(try drawn(view, scale: scale).representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: folder)
                    .appendingPathComponent("icone-\(scheme == .dark ? "escuro" : "claro")-\(scale)x.png"))
            }
        }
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
