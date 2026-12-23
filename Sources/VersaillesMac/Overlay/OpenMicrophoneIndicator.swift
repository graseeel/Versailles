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

/// The capsule while the microphone stays open after a request: that it hears, how long it still listens, and that a click
/// ends it. Words and reasons need more room than "Pode falar": it widens for them.
struct OpenMicrophonePill: View {
    static let size = CGSize(width: 246, height: 48)
    static let wideSize = CGSize(width: 380, height: 48)
    /// What the paddings, the ring and the button leave.
    private static let lineWidth = wideSize.width - 16 - 32 - 11 - 32 - 6

    static func size(for face: OpenWindowHearing.Face) -> CGSize { face == .ready ? size : wideSize }

    let remaining: Int
    let total: Int
    var hovered = false
    var face = OpenWindowHearing.Face.ready
    /// How much the microphone moves with the voice, 0...1.
    var level = 0.0
    var preferredLanguages = Locale.preferredLanguages

    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    var body: some View {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        let palette = DobraPalette(theme: theme, colorScheme: colorScheme, opaque: opaqueOverride ?? systemOpaque,
                                   increasedContrast: contrastOverride ?? (contrast == .increased))
        let size = Self.size(for: face)
        ZStack {
            DobraSurface(shape: Capsule(), theme: theme)
            HStack(spacing: 0) {
                ZStack {
                    Circle().stroke(palette.primaryText.opacity(0.14), lineWidth: 2.5)
                    Circle().trim(from: 0, to: min(1, Double(remaining) / Double(max(1, total))))
                        .stroke(palette.meterGradient, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    // The voice: a light that fills the ring, and the microphone growing with it. Nothing in silence.
                    Circle().fill(palette.meterAccent.opacity(0.42 * level))
                        .scaleEffect(reduced ? 1 : 0.62 + 0.38 * level)
                    DobraMicrophone()
                        .shadow(color: palette.markShadowColor, radius: palette.markShadowRadius / 2)
                        .scaleEffect(reduced ? 1 : 1 + 0.16 * level)
                }
                .animation(.easeOut(duration: 0.12), value: level)
                .frame(width: 32, height: 32)
                .padding(.trailing, 11)
                ZStack(alignment: .leading) {
                    switch face {
                    case .ready:
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: WakeSettingsText.followUpTitle(preferredLanguages: preferredLanguages))
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.primaryText)
                            Text(verbatim: WakeSettingsText.followUpDetail(seconds: remaining, preferredLanguages: preferredLanguages))
                                .font(.system(size: 12)).monospacedDigit().foregroundStyle(palette.detailText)
                        }
                        .lineLimit(1)
                        .transition(LiveWordsLine.oneAfterTheOther)
                    case .words, .explanation:
                        LiveWordsLine(words: words, note: explanation, width: Self.lineWidth, palette: palette, reduced: reduced)
                            .transition(LiveWordsLine.oneAfterTheOther)
                    }
                }
                Spacer(minLength: 6)
                RoundedRectangle(cornerRadius: 3).fill(palette.primaryText).frame(width: 10, height: 10)
                    .frame(width: 32, height: 32)
                    .background(palette.secondaryButtonFill(hovered: hovered), in: Circle())
                    .overlay(Circle().strokeBorder(palette.secondaryButtonBorder, lineWidth: palette.buttonBorderWidth))
            }
            .padding(.horizontal, 8)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
        .shadow(color: palette.primaryShadowColor, radius: 14, y: 9)
        .shadow(color: palette.secondaryShadowColor, radius: 4, y: 3)
        .animation(reduced ? nil : .spring(duration: 0.32, bounce: 0.1), value: size)
    }

    private var words: String { if case .words(let words) = face { words } else { "" } }
    private var explanation: String? { if case .explanation(let line) = face { line } else { nil } }
}

/// Shows ``OpenMicrophonePill`` under the notch for as long as the window is open. Nothing exists while it is not:
/// no panel content, and the once-a-second redraw goes with it. In silence nothing else redraws: the rest waits for
/// `WakeStatusModel.hearing` to change.
@MainActor
public final class OpenMicrophoneIndicator {
    @Observable @MainActor
    final class Pointer { var over = false }

    @Observable @MainActor
    final class Shown {
        var hearing = OpenWindowHearing()
    }

    struct Countdown: View {
        let until: ContinuousClock.Instant
        let total: Int
        let pointer: Pointer
        let shown: Shown
        /// Told of each redraw, to measure what the pill costs in silence.
        var redrawn: () -> Void = {}
        @State private var visible = false

        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let _ = redrawn()
                OpenMicrophonePill(remaining: OpenMicrophoneIndicator.seconds(until: until), total: total,
                                   hovered: pointer.over, face: shown.hearing.face, level: shown.hearing.level)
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
    private let status: WakeStatusModel
    /// The phrase that calls, said in the reason that asks for it.
    private let name: () -> String?
    private let sleep: @Sendable (Duration) async throws -> Void
    private(set) var content = Shown()
    private var isFollowing = false
    private var reading: Task<Void, Never>?
    private var isBelowPill = false, pillHeight: CGFloat = 56

    /// `status`: what the microphone hears.
    public init(status: WakeStatusModel = WakeStatusModel(), name: @escaping () -> String? = { nil },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                end: @escaping () -> Void) {
        self.status = status
        self.name = name
        self.sleep = sleep
        self.end = end
    }

    public var isVisible: Bool { shown != nil }

    /// `total`: the whole window in seconds, for the ring.
    public func show(until: ContinuousClock.Instant, total: Int, belowPill: Bool, pillHeight: CGFloat = 56) {
        shown = (until, total)
        (isBelowPill, self.pillHeight) = (belowPill, pillHeight)
        content.hearing.windowOpened(until: until)
        follow()
        guard let layout = DobraLayout.current else { return }
        let pointer = Pointer()
        // The drawing has room for the wide pill from the start: only the pill itself moves.
        let room = Self.frame(in: layout, belowPill: belowPill, pillHeight: pillHeight, size: OpenMicrophonePill.wideSize)
        drawing.display(Countdown(until: until, total: total, pointer: pointer, shown: content),
                        in: room.insetBy(dx: -Self.shadowMargin, dy: -Self.shadowMargin))
        clicks.display(ClickArea(pointer: pointer) { [weak self] in
            self?.hide()
            self?.end()
        }, in: Self.frame(in: layout, belowPill: belowPill, pillHeight: pillHeight, size: OpenMicrophonePill.size(for: content.hearing.face)))
    }

    /// Follows what is heard, from the first window on. It costs nothing at rest: nothing is said with no window open. Words
    /// may be judged, and refused, with the pill out of sight, so hiding does not end it.
    private func follow() {
        guard !isFollowing else { return }
        isFollowing = true
        withObservationTracking { _ = status.hearing } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isFollowing = false
                self.follow()
                self.heard(self.status.hearing)
            }
        }
    }

    private func heard(_ hearing: WakeHearing) {
        // The test of Ajustes says what it hears itself.
        guard !status.isTesting else { return }
        let before = content.hearing.face
        let explains = content.hearing.hear(hearing, name: name())
        faceChanged(from: before)
        guard explains, case .explanation(let line) = content.hearing.face else { return }
        AccessibilityNotification.Announcement(line).post()
        reading?.cancel()
        reading = Task { [weak self, sleep] in
            do { try await sleep(OpenWindowHearing.readingTime) } catch { return }
            guard let self, !Task.isCancelled else { return }
            let before = content.hearing.face
            content.hearing.explanationRead()
            faceChanged(from: before)
        }
    }

    /// The click takes the pill as it is drawn now, and nothing beside it.
    private func faceChanged(from before: OpenWindowHearing.Face) {
        let size = OpenMicrophonePill.size(for: content.hearing.face)
        guard clicks.isVisible, OpenMicrophonePill.size(for: before) != size, let layout = DobraLayout.current else { return }
        clicks.setFrame(Self.frame(in: layout, belowPill: isBelowPill, pillHeight: pillHeight, size: size), display: true)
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

    static func frame(in layout: DobraLayout, belowPill: Bool, pillHeight: CGFloat = 56,
                      size: CGSize = OpenMicrophonePill.size) -> CGRect {
        CGRect(x: layout.anchor.x - size.width / 2,
                      y: layout.anchor.y - (belowPill ? top + pillHeight + gapUnderPill : top) - size.height,
                      width: size.width, height: size.height)
    }

    /// Whole seconds left, rounded up: "60 s" when it opens, and 0 only once it is over.
    nonisolated static func seconds(until: ContinuousClock.Instant, now: ContinuousClock.Instant = .now) -> Int {
        max(0, Int(((until - now) / .seconds(1)).rounded(.up)))
    }
}
