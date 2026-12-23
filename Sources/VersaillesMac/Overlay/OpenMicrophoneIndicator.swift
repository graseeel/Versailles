import AppKit
import SwiftUI
import VersaillesRuntime

/// The microphone of the open window, drawn like the ribbon: two folded pieces of the same glass, not a symbol.
struct DobraMicrophone: View {
    var body: some View {
        let rim = LinearGradient(colors: [.white, .reflection, Color(dobra: 0x669cff), .white],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)
        // Drawn on the ribbon's 400-point canvas.
        let cradle = Path { p in
            p.move(to: CGPoint(x: 88, y: 178))
            p.addCurve(to: CGPoint(x: 200, y: 300), control1: CGPoint(x: 88, y: 254), control2: CGPoint(x: 134, y: 300))
            p.addCurve(to: CGPoint(x: 312, y: 178), control1: CGPoint(x: 266, y: 300), control2: CGPoint(x: 312, y: 254))
        }
        let stem = Path { p in
            p.move(to: CGPoint(x: 200, y: 300))
            p.addCurve(to: CGPoint(x: 246, y: 368), control1: CGPoint(x: 200, y: 340), control2: CGPoint(x: 214, y: 364))
        }
        // Two arcs, not `Path(roundedRect:)`: under a shadow and scaled down, macOS 27 filled the whole canvas of a
        // rounded rectangle with its gradient, a blue square over the drawing.
        let head = Path { p in
            p.addArc(center: CGPoint(x: 200, y: 86), radius: 62, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addArc(center: CGPoint(x: 200, y: 180), radius: 62, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            p.closeSubpath()
        }
        // The fold: the light runs down one side of the head, as on the ribbon's tail.
        let fold = Path { p in
            p.move(to: CGPoint(x: 172, y: 190))
            p.addCurve(to: CGPoint(x: 226, y: 58), control1: CGPoint(x: 158, y: 116), control2: CGPoint(x: 184, y: 62))
        }
        ZStack {
            cradle.stroke(prism, style: StrokeStyle(lineWidth: 38, lineCap: .round))
            stem.stroke(prism, style: StrokeStyle(lineWidth: 38, lineCap: .round))
            head.fill(LinearGradient(colors: [.white, .reflection, Color(dobra: 0x309fff), Color(dobra: 0x305bff), .action],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            head.stroke(rim, lineWidth: 12)
            fold.stroke(.white.opacity(0.92), style: StrokeStyle(lineWidth: 13, lineCap: .round))
        }
        .frame(width: 400, height: 400)
        .scaleEffect(0.05)
        .frame(width: 20, height: 20)
        // A shadow put on it falls from the whole drawing, not from each of its pieces.
        .compositingGroup()
    }
}

/// The capsule while the microphone stays open after a request: how long it still listens, and that a click ends it.
struct OpenMicrophonePill: View {
    static let size = CGSize(width: 246, height: 48)

    let remaining: Int
    let total: Int
    var hovered = false
    var preferredLanguages = Locale.preferredLanguages

    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    var body: some View {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        let palette = DobraPalette(theme: theme, colorScheme: colorScheme, opaque: opaqueOverride ?? systemOpaque,
                                   increasedContrast: contrastOverride ?? (contrast == .increased))
        ZStack {
            DobraSurface(shape: Capsule(), theme: theme)
            HStack(spacing: 0) {
                ZStack {
                    Circle().stroke(palette.primaryText.opacity(0.14), lineWidth: 2.5)
                    Circle().trim(from: 0, to: min(1, Double(remaining) / Double(max(1, total))))
                        .stroke(palette.meterGradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    DobraMicrophone()
                        .shadow(color: palette.markShadowColor, radius: palette.markShadowRadius / 2)
                }
                .frame(width: 32, height: 32)
                .padding(.trailing, 11)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: WakeSettingsText.followUpTitle(preferredLanguages: preferredLanguages))
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.primaryText)
                    Text(verbatim: WakeSettingsText.followUpDetail(seconds: remaining, preferredLanguages: preferredLanguages))
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(palette.detailText)
                }
                .lineLimit(1)
                Spacer(minLength: 6)
                RoundedRectangle(cornerRadius: 3).fill(palette.primaryText).frame(width: 10, height: 10)
                    .frame(width: 32, height: 32)
                    .background(palette.secondaryButtonFill(hovered: hovered), in: Circle())
                    .overlay(Circle().strokeBorder(palette.secondaryButtonBorder, lineWidth: palette.buttonBorderWidth))
            }
            .padding(.horizontal, 8)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
        .shadow(color: palette.primaryShadowColor, radius: 14, y: 9)
        .shadow(color: palette.secondaryShadowColor, radius: 4, y: 3)
    }
}

/// Shows ``OpenMicrophonePill`` under the notch for as long as the window is open. Nothing exists while it is not:
/// no panel content, and the once-a-second redraw goes with it.
@MainActor
public final class OpenMicrophoneIndicator {
    @Observable @MainActor
    final class Pointer { var over = false }

    private struct Countdown: View {
        let until: ContinuousClock.Instant
        let total: Int
        let pointer: Pointer
        @State private var visible = false

        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                OpenMicrophonePill(remaining: OpenMicrophoneIndicator.seconds(until: until), total: total,
                                   hovered: pointer.over)
            }
            .opacity(visible ? 1 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { withAnimation(.easeOut(duration: 0.2)) { visible = true } }
        }
    }

    /// Takes the click. Apart from the drawing, whose shadow would also catch clicks meant for the window below.
    private struct ClickArea: View {
        let pointer: Pointer
        let end: () -> Void

        var body: some View {
            Button(action: end) { Color.clear.contentShape(Capsule()) }
                .buttonStyle(.plain)
                .onHover { pointer.over = $0 }
                .accessibilityLabel(WakeSettingsText.followUpIndicator())
        }
    }

    private static let shadowMargin: CGFloat = 32
    /// Where the session's pill sits under the notch, and how much lower this one goes while that pill still shows
    /// its last words.
    private static let top: CGFloat = 36
    private static let gapUnderPill: CGFloat = 12

    private let drawing = OverlayPanel()
    private let clicks = OverlayPanel(interactive: true)
    private let end: () -> Void
    private var shown: (until: ContinuousClock.Instant, total: Int)?

    public init(end: @escaping () -> Void) { self.end = end }

    public var isVisible: Bool { shown != nil }

    /// `total`: the whole window in seconds, for the ring.
    public func show(until: ContinuousClock.Instant, total: Int, belowPill: Bool, pillHeight: CGFloat = 56) {
        shown = (until, total)
        guard let layout = DobraLayout.current else { return }
        let pointer = Pointer()
        let frame = Self.frame(in: layout, belowPill: belowPill, pillHeight: pillHeight)
        drawing.display(Countdown(until: until, total: total, pointer: pointer),
                        in: frame.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin))
        clicks.display(ClickArea(pointer: pointer) { [weak self] in
            self?.hide()
            self?.end()
        }, in: frame)
    }

    /// The window opened, or came back: under the session's pill or an error that shows now.
    public func windowOpened(until: ContinuousClock.Instant, total: Int, overlay: NotchOverlay, window: InvocationPanelWindow) {
        show(until: until, total: total, belowPill: overlay.isPresenting || window.showsFailure, pillHeight: overlay.presentedHeight)
    }

    /// A pill shows up in its place: out of sight until ``pillDismissed()``, and still open.
    public func stepAside() {
        drawing.dismiss()
        clicks.dismiss()
    }

    /// The session's pill took its place: goes under it.
    public func pillAppeared(height: CGFloat) {
        guard let shown else { return }
        show(until: shown.until, total: shown.total, belowPill: true, pillHeight: height)
    }

    /// The session's pill left: takes its place.
    public func pillDismissed() {
        guard let shown else { return }
        show(until: shown.until, total: shown.total, belowPill: false)
    }

    public func hide() {
        shown = nil
        drawing.dismiss()
        clicks.dismiss()
    }

    /// Where it is drawn now; nil out of sight (tests).
    var frameOnScreen: CGRect? { clicks.isVisible ? clicks.frame : nil }

    static func frame(in layout: DobraLayout, belowPill: Bool, pillHeight: CGFloat = 56) -> CGRect {
        let size = OpenMicrophonePill.size
        return CGRect(x: layout.anchor.x - size.width / 2,
                      y: layout.anchor.y - (belowPill ? top + pillHeight + gapUnderPill : top) - size.height,
                      width: size.width, height: size.height)
    }

    /// Whole seconds left, rounded up: "60 s" when it opens, and 0 only once it is over.
    nonisolated static func seconds(until: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Int {
        max(0, Int(((until - now) / .seconds(1)).rounded(.up)))
    }
}
