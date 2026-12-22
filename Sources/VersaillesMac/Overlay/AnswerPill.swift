import AppKit
import SwiftUI
import VersaillesCore
import VersaillesRuntime

/// What the answer pill draws, and when each part of it started. Everything on screen is a function of the time, so the
/// pill changes shape from the state it came from without being made again at each piece of text.
@MainActor @Observable
final class AnswerPresentation {
    /// The small mark at the left: where the pill came from, then the ribbon; the pointer over it offers the copy.
    enum Mark: Equatable { case state(AgentState), ribbon, copy, copied }

    private(set) var text = ""
    private(set) var isComplete = false
    private(set) var layout = AnswerLayout("", isComplete: false)
    private(set) var mark: Mark
    /// Nothing moves: the timeline stops.
    var settled = false
    var scroll: CGFloat = 0 {
        didSet { if scroll != min(max(0, scroll), scrollLimit) { scroll = min(max(0, scroll), scrollLimit) } }
    }

    let cameFrom: AgentState
    let reduced: Bool
    let topExtension: CGFloat
    @ObservationIgnored private let begin: TimeInterval
    @ObservationIgnored private let fadesIn: Bool
    @ObservationIgnored private var width: DobraSpring
    @ObservationIgnored private var height: DobraSpring
    /// Up to which character the text had come, and when: the new words fade in, the old ones stay as they are.
    @ObservationIgnored private var arrivals: [(end: Int, at: TimeInterval)] = []
    @ObservationIgnored private var previousMark: Mark
    @ObservationIgnored private var markChanged: TimeInterval
    @ObservationIgnored private var leaving: DobraMotion?
    /// Another panel is taking this place: no way back up to the notch, only a fade.
    @ObservationIgnored private var steppingAside: TimeInterval?
    /// When the last movement asked for so far ends.
    @ObservationIgnored private(set) var movingUntil: TimeInterval

    static let wordFade: TimeInterval = 0.2
    static let titleFade: TimeInterval = 0.09
    static let markFade: TimeInterval = 0.18
    static let stepAside: TimeInterval = 0.12

    /// `size`: the pill on screen now. `fadesIn`: there is none (or it is only appearing), so this one appears in place.
    init(from state: AgentState, size: CGSize, fadesIn: Bool, reduced: Bool, topExtension: CGFloat = 0,
         at now: TimeInterval) {
        cameFrom = state
        begin = now
        self.fadesIn = fadesIn || reduced
        self.reduced = reduced
        self.topExtension = topExtension
        width = DobraSpring(size.width, at: now)
        height = DobraSpring(size.height, at: now)
        mark = .state(state)
        previousMark = .state(state)
        markChanged = now - 1
        movingUntil = now
        setMark(.ribbon, at: now)
    }

    var scrollLimit: CGFloat { max(0, layout.textHeight - layout.visibleHeight) }
    /// What the pill is becoming; its size on screen now is `frame(at:)`.
    var targetSize: CGSize { layout.size }

    func write(_ text: String, isComplete: Bool, at now: TimeInterval) {
        let grew = !text.isEmpty && text != self.text
        if grew {
            // Words the model did not repeat (redacted on the way) start over; the usual case only adds.
            let kept = text.hasPrefix(self.text) ? self.text.count : 0
            arrivals.removeAll { $0.end > kept }
            // The first ones wait until "Pensando" is gone: two texts are never one over the other.
            arrivals.append((text.count, arrivals.isEmpty && !fadesIn ? max(now, begin + Self.titleFade * 0.8) : now))
        }
        self.text = text
        self.isComplete = isComplete
        layout = AnswerLayout(text, isComplete: isComplete)
        if reduced || (fadesIn && arrivals.count <= 1) {
            width = DobraSpring(layout.size.width, at: now)
            height = DobraSpring(layout.size.height, at: now)
        } else {
            width.move(to: layout.size.width, at: now)
            height.move(to: layout.size.height, at: now)
        }
        moves(for: DobraSpring.duration, from: now)
    }

    func setMark(_ mark: Mark, at now: TimeInterval) {
        guard mark != self.mark else { return }
        previousMark = self.mark
        self.mark = mark
        markChanged = now
        moves(for: Self.markFade, from: now)
    }

    /// The way out: back up to the notch, as every other state.
    func leave(at now: TimeInterval) -> DobraMotion {
        let motion = DobraMotion(start: now, fromWidth: frame(at: now).width, toWidth: 56, opening: false, closing: true,
                                 reduced: reduced, fromHeight: frame(at: now).height)
        leaving = motion
        moves(for: motion.duration, from: now)
        return motion
    }

    func stepAside(at now: TimeInterval) {
        steppingAside = now
        moves(for: Self.stepAside, from: now)
    }

    private func moves(for duration: TimeInterval, from now: TimeInterval) {
        movingUntil = max(movingUntil, now + duration)
        settled = false
    }

    struct Frame {
        var width: CGFloat
        var height: CGFloat
        var dropTime: Double?
        var verticalOffset: CGFloat = 0
        var opacity: Double
        var textOpacity: Double = 1
        /// The words of the state the pill came from, on their way out.
        var titleOpacity: Double
    }

    func frame(at now: TimeInterval) -> Frame {
        let age = max(0, now - begin)
        var frame = Frame(width: width.value(at: now), height: height.value(at: now),
                          opacity: fadesIn ? DobraMotion.ease(age / 0.16) : 1,
                          titleOpacity: fadesIn ? 0 : 1 - DobraMotion.ease(age / Self.titleFade))
        if let leaving {
            let out = leaving.frame(at: now)
            frame.width = out.width
            frame.height = leaving.height(at: now)
            frame.dropTime = out.dropTime
            frame.verticalOffset = out.verticalOffset
            frame.opacity = min(frame.opacity, out.opacity)
            frame.textOpacity = out.contentOpacity
        }
        if let steppingAside { frame.opacity *= 1 - DobraMotion.ease((now - steppingAside) / Self.stepAside) }
        return frame
    }

    /// How visible the characters from the end of the piece before to `end` are.
    func pieces(at now: TimeInterval) -> [(range: Range<Int>, opacity: Double)] {
        var start = 0
        return arrivals.map { arrival in
            defer { start = arrival.end }
            // Reduced motion: the whole pill fades, never its words.
            return (start..<arrival.end, reduced ? 1 : DobraMotion.ease((now - arrival.at) / Self.wordFade))
        }
    }

    /// The mark going and the mark coming, with how far the change went.
    func marks(at now: TimeInterval) -> (old: Mark, new: Mark, progress: Double) {
        (previousMark, mark, DobraMotion.ease((now - markChanged) / Self.markFade))
    }
}

/// The answer to a question, written in the same glass the pill thought in.
struct AnswerPill: View {
    let answer: AnswerPresentation
    /// A fixed instant, to draw one frame outside the screen. Nil: now.
    var instant: TimeInterval?

    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride

    var body: some View {
        if let instant {
            pill(at: instant)
        } else {
            TimelineView(.animation(minimumInterval: 1 / 120, paused: answer.settled)) { _ in
                pill(at: CACurrentMediaTime())
            }
        }
    }

    private func pill(at now: TimeInterval) -> some View {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        let palette = DobraPalette(theme: theme, colorScheme: colorScheme, opaque: opaqueOverride ?? systemOpaque,
                                   increasedContrast: contrastOverride ?? (contrast == .increased))
        let frame = answer.frame(at: now)
        let shape = RoundedRectangle(cornerRadius: AnswerLayout.singleLineHeight / 2)
        return ZStack(alignment: .top) {
            if let time = frame.dropTime {
                GlassDrop(time: time, theme: theme).padding(.top, answer.topExtension)
                    .opacity((1 - frame.opacity) * DobraMotion.ease(time / 0.09))
            }
            ZStack(alignment: .topLeading) {
                DobraSurface(shape: shape, theme: theme)
                marks(at: now, palette: palette)
                    .padding(.leading, 14).padding(.top, 12)
                    .opacity(frame.textOpacity)
                Text(answer.cameFrom.dobraTitle).font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                    .fixedSize()
                    .frame(height: AnswerLayout.singleLineHeight)
                    .padding(.leading, AnswerLayout.leading)
                    .opacity(frame.titleOpacity)
                words(at: now, palette: palette)
                    .padding(.leading, AnswerLayout.leading)
                    .padding(.top, (AnswerLayout.singleLineHeight - AnswerLayout.lineHeight) / 2)
                    .mask(alignment: .leading) { reach(of: frame.width) }
                    .opacity(frame.textOpacity)
            }
            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .clipShape(shape)
            .overlay(shape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
            .shadow(color: palette.primaryShadowColor, radius: 16, y: 12)
            .shadow(color: palette.secondaryShadowColor, radius: 4, y: 4)
            .opacity(frame.opacity)
            .offset(y: frame.verticalOffset)
            .padding(.top, 36 + answer.topExtension)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    private func words(at now: TimeInterval, palette: DobraPalette) -> some View {
        let layout = answer.layout
        let pieces = answer.pieces(at: now)
        // The scan goes line by line over the same characters the arrivals count.
        var cursor = answer.text.startIndex
        let lines = layout.lines.map { line -> AttributedString in
            var styled = AttributedString(line)
            guard let found = answer.text.range(of: line, range: cursor..<answer.text.endIndex) else { return styled }
            let first = answer.text.distance(from: answer.text.startIndex, to: found.lowerBound)
            cursor = found.upperBound
            for piece in pieces where piece.opacity < 1 {
                let range = piece.range.clamped(to: first..<(first + line.count))
                guard !range.isEmpty else { continue }
                let from = styled.index(styled.startIndex, offsetByCharacters: range.lowerBound - first)
                let to = styled.index(from, offsetByCharacters: range.count)
                styled[from..<to].foregroundColor = palette.primaryText.opacity(piece.opacity)
            }
            return styled
        }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: AnswerLayout.fontSize, weight: .medium))
                    .lineLimit(1).fixedSize()
                    .frame(height: AnswerLayout.lineHeight)
            }
        }
        .foregroundStyle(palette.primaryText)
        .offset(y: -answer.scroll)
        .frame(width: AnswerLayout.maximumTextWidth + 4, height: layout.visibleHeight, alignment: .topLeading)
        .clipped()
        .mask(edges)
    }

    /// While the pill is narrower than its text, the words fade out before its edge instead of being cut by it.
    private func reach(of width: CGFloat) -> some View {
        let missing = min(1, max(0, (answer.targetSize.width - width) / 24))
        return HStack(spacing: 0) {
            Color.black.frame(width: max(0, width - 44))
            LinearGradient(colors: [.black, .black.opacity(1 - missing)], startPoint: .leading, endPoint: .trailing).frame(width: 34)
            Color.black.opacity(1 - missing)
        }
    }

    /// More text above or below fades out instead of being cut in the middle of a letter.
    private var edges: some View {
        let above = answer.scroll > 0.5, below = answer.scroll < answer.scrollLimit - 0.5
        return VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(above ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(below ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 16)
        }
    }

    private func marks(at now: TimeInterval, palette: DobraPalette) -> some View {
        let change = answer.marks(at: now)
        return ZStack {
            if change.progress < 1 {
                mark(change.old, palette: palette, at: now).opacity(1 - change.progress).scaleEffect(1 - 0.25 * change.progress)
            }
            mark(change.new, palette: palette, at: now).opacity(change.progress).scaleEffect(0.75 + 0.25 * change.progress)
        }
        .frame(width: 32, height: 32)
        .shadow(color: palette.markShadowColor, radius: palette.markShadowRadius)
    }

    @ViewBuilder private func mark(_ mark: AnswerPresentation.Mark, palette: DobraPalette, at now: TimeInterval) -> some View {
        switch mark {
        case .state(.thinking):
            DobraThinkingRing().rotationEffect(.degrees(answer.reduced ? 0 : 360 * (now / 1.45).truncatingRemainder(dividingBy: 1)))
        case .state, .ribbon:
            DobraRibbon()
        case .copy:
            symbol("doc.on.doc", palette: palette)
        case .copied:
            symbol("checkmark.circle.fill", palette: palette)
        }
    }

    private func symbol(_ name: String, palette: DobraPalette) -> some View {
        Image(systemName: name).font(.system(size: 19, weight: .medium)).foregroundStyle(palette.accentTint)
            .frame(width: 32, height: 32)
    }
}

/// Lies over the drawn pill, the size of it, and takes the pointer: over it the reading time waits, a click copies, and
/// the wheel moves a long answer. The drawing itself lets every click through, with its shadow.
final class AnswerPointerView: NSView {
    var hovered: (Bool) -> Void = { _ in }
    var clicked: () -> Void = {}
    var scrolled: (CGFloat) -> Void = { _ in }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered(true) }
    override func mouseExited(with event: NSEvent) { hovered(false) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { clicked() }
    }
    override func scrollWheel(with event: NSEvent) {
        scrolled(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * AnswerLayout.lineHeight)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { clicked(); return true }
}

/// Words of the answer pill, in the system's language.
enum AnswerStrings {
    private static func portuguese(_ languages: [String]) -> Bool { SpokenMessages.isPortuguese(languages) }

    static func copyHint(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        portuguese(preferredLanguages) ? "Clique para copiar" : "Click to copy"
    }

    static func copied(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        portuguese(preferredLanguages) ? "Copiado" : "Copied"
    }
}
