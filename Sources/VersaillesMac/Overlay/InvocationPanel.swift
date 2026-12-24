import AppKit
import SwiftUI
import VersaillesCore
import VersaillesRuntime

private let editorWidth: CGFloat = 420
private let panelPadding: CGFloat = 14
private let fieldPadding: CGFloat = 12
private let fieldWidth = editorWidth - 2 * (panelPadding + fieldPadding)

/// User-facing strings for the invocation panel, following `Locale.preferredLanguages`.
enum MentionPanelStrings: Sendable {
    private static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        guard let first = preferredLanguages.first?.lowercased() else { return true }
        return first.hasPrefix("pt")
    }

    static func typingTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Digite seu pedido" : "Type your request"
    }

    static func listeningTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Ouvindo" : "Listening"
    }

    static func readyTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Pronto. Fale ou digite." : "Ready. Speak or type."
    }

    static func speakNow(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Pode falar" : "Go ahead"
    }

    /// Somebody called, and what they asked was not understood.
    static func sayItAgain(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Não entendi o pedido. Repita só o pedido." : "I didn't catch that. Just say the request again."
    }

    static func fallbackFailure(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Algo deu errado. Tente de novo." : "Something went wrong. Try again."
    }

    static func closeLabel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Fechar" : "Close"
    }

    static func stopLabel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Parar" : "Stop"
    }

    static func fieldLabel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Pedido" : "Request"
    }

    static func fieldPlaceholder(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Digite aqui…" : "Type here…"
    }

    static func fieldHint(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Digite @ para marcar um aplicativo. Enter envia. Escape fecha."
            : "Type @ to tag an application. Return sends. Escape closes."
    }

    static func applicationsHeader(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Aplicativos" : "Applications"
    }

    static func noApplicationsFound(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Nenhum aplicativo encontrado" : "No apps found"
    }

    static func startListening(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Ativar escuta" : "Start Listening"
    }

    static func stillTranscribing(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Ainda transcrevendo" : "Still transcribing"
    }

    static func escapeCancels(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Esc cancela" : "Esc cancels"
    }

    static func suggestionsLabel(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Aplicativos sugeridos" : "Suggested applications"
    }

    static func mentionTaggedAnnouncement(_ displayName: String, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Aplicativo \(displayName) marcado"
            : "Tagged \(displayName)"
    }
}

/// Shortcut content hosted by the keyboard-enabled panel at the notch.
@MainActor
public struct InvocationPanel: View {
    private let model: InvocationPanelModel
    private let initiallySettled: Bool
    static let width = editorWidth

    public init(model: InvocationPanelModel) {
        self.model = model
        self.initiallySettled = false
    }

    package init(model: InvocationPanelModel, initiallySettled: Bool) {
        self.model = model
        self.initiallySettled = initiallySettled
    }

    public var body: some View {
        switch model.phase {
        case .hidden:
            EmptyView()
        case .submitting:
            SubmittedPill(isStillTranscribing: model.isStillTranscribing, cancel: model.cancel)
        case .failed:
            FailedPill(message: model.announcement ?? MentionPanelStrings.fallbackFailure())
        case .ready, .listening, .typing:
            InvocationEditor(model: model, initiallySettled: initiallySettled)
        }
    }
}

private struct InvocationEditor: View {
    @Bindable var model: InvocationPanelModel
    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride
    @State private var start: TimeInterval
    @State private var settled: Bool
    @State private var editorHeight: CGFloat = 26

    init(model: InvocationPanelModel, initiallySettled: Bool = false) {
        self.model = model
        _start = State(initialValue: initiallySettled ? CACurrentMediaTime() - 2.0 : CACurrentMediaTime())
        _settled = State(initialValue: initiallySettled)
    }

    private var theme: PillTheme {
        themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
    }

    private var opaque: Bool {
        opaqueOverride ?? systemOpaque
    }

    private var increasedContrast: Bool {
        contrastOverride ?? (contrast == .increased)
    }

    private var palette: DobraPalette {
        DobraPalette(theme: theme, colorScheme: colorScheme,
                     opaque: opaque, increasedContrast: increasedContrast)
    }

    private var title: String {
        if model.phase == .typing, let question = model.question { return question }
        if model.phase == .typing || model.mode == .textOnly { return MentionPanelStrings.typingTitle() }
        if model.showsLiveWords { return model.liveNote ?? MentionPanelStrings.listeningTitle() }
        if let announcement = model.announcement { return announcement }
        if model.phase == .listening { return MentionPanelStrings.listeningTitle() }
        return MentionPanelStrings.readyTitle()
    }

    /// What VoiceOver says: nothing over the person's own words, nor before the call is certain, when the microphone that
    /// waits for the name would hear it.
    private var spokenTitle: String? {
        model.isEarlyCall || (model.showsLiveWords && model.liveNote == nil) ? nil : title
    }

    var body: some View {
        let motion = DobraMotion(start: start, fromWidth: 56, toWidth: editorWidth,
                                 opening: true, closing: false, reduced: reduced)
        let palette = palette
        TimelineView(.animation(paused: settled)) { _ in
            let frame = motion.frame(at: CACurrentMediaTime())
            ZStack(alignment: .top) {
                if let time = frame.dropTime {
                    GlassDrop(time: time, theme: theme)
                        .opacity((1 - frame.opacity) * DobraMotion.ease(time / 0.09))
                }
                VStack(spacing: 8) {
                    editor(palette: palette, talking: model.showsLiveWords)
                        .opacity(reduced ? 1 : frame.contentOpacity)
                        .clipShape(shape)
                        .background(DobraSurface(shape: shape, theme: theme))
                        .overlay(shape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
                        .shadow(color: palette.primaryShadowColor, radius: 16, y: 12)
                        .shadow(color: palette.secondaryShadowColor, radius: 4, y: 4)
                        .scaleEffect(x: frame.width / motion.toWidth, y: reduced ? 1 : 0.6 + 0.4 * frame.contentOpacity)
                        .opacity(frame.opacity)

                    if model.isMentionPickerOpen {
                        AppMentionListView(model: model, theme: theme, palette: palette)
                            .transition(
                                reduced
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .opacity
                                            .combined(with: .offset(y: -6))
                                            .combined(with: .scale(scale: 0.985, anchor: .top)),
                                        removal: .opacity
                                    )
                            )
                    }
                }
                .animation(reduced ? nil : .spring(duration: 0.18, bounce: 0.08), value: model.isMentionPickerOpen)
                .padding(.top, 36)
            }
        }
        .scaleEffect(model.isLeaving && !reduced ? 0.94 : 1, anchor: .top)
        .opacity(model.isLeaving ? 0 : 1)
        .animation(.easeInOut(duration: EarlyCallPill.leaving), value: model.isLeaving)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: spokenTitle, initial: true) { _, title in
            guard let title else { return }
            let message = model.phase == .ready && model.mode == .unified ? model.announcement ?? title : title
            AccessibilityNotification.Announcement(message).post()
        }
        .task {
            guard !settled else { return }
            try? await Task.sleep(for: .seconds(motion.duration))
            settled = true
        }
    }

    private let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)

    /// `talking`: the pill only listens, one line high. The field stays there, closed, so a key typed in an open
    /// conversation still lands in it and opens it.
    private func editor(palette: DobraPalette, talking: Bool) -> some View {
        VStack(spacing: talking ? 0 : 10) {
            HStack(spacing: talking ? 12 : 10) {
                DobraRibbon().accessibilityHidden(true)
                if talking {
                    LiveWordsLine(words: model.heard, note: model.liveNote,
                                  width: liveWidth + (noteNeedsTheWave ? waveWidth : 0), palette: palette, reduced: reduced)
                        .transition(.opacity)
                } else {
                    // A question asked back can be long: it wraps instead of being cut.
                    Text(title).font(.system(size: 15, weight: .semibold))
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                if !talking { Spacer(minLength: 0) }
                if talking ? !noteNeedsTheWave : model.phase == .listening && model.mode != .textOnly {
                    levelMeter(palette: palette).transition(LiveWordsLine.oneAfterTheOther)
                }
                if model.offersTalk { talkButton(palette: palette) }
                // Held, the hand is on the keys and letting go is what ends it.
                if !(talking && model.listening == .held) {
                    Button(action: model.cancel) {
                        Image(systemName: "xmark").frame(width: 28, height: 28)
                            .foregroundStyle(palette.secondaryButtonForeground)
                            .background(palette.secondaryButtonFill(hovered: false), in: Circle())
                            .overlay(Circle().strokeBorder(palette.secondaryButtonBorder,
                                                           lineWidth: palette.buttonBorderWidth))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(MentionPanelStrings.closeLabel())
                }
            }
            MentionTextEditor(
                model: model,
                palette: palette,
                colorScheme: colorScheme,
                measuredHeight: $editorHeight
            )
            .frame(width: fieldWidth, height: min(112, max(26, editorHeight)))
            .onExitCommand {
                if !model.handleEscape() { model.cancel() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(MentionPanelStrings.fieldLabel())
            .accessibilityHint(MentionPanelStrings.fieldHint())
            .padding(.horizontal, fieldPadding)
            .padding(.vertical, 10)
            .background(palette.fieldBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(
                palette.fieldBorder,
                lineWidth: palette.fieldBorderWidth
            ))
            .frame(height: talking ? 0 : nil, alignment: .top)
            .opacity(talking ? 0 : 1)
            .allowsHitTesting(!talking)
            .accessibilityHidden(talking)
            if model.offersTalk, let hint = model.talkHint {
                Text(verbatim: hint).font(.system(size: 12)).foregroundStyle(palette.promptText)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, fieldPadding + 2)
                    // True only with nothing written. It keeps its place: the field does not jump at the first letter.
                    .opacity(model.listensInstead ? 1 : 0)
                    .accessibilityHidden(!model.listensInstead)
            }
        }
        .foregroundStyle(palette.primaryText)
        .tint(palette.accentTint)
        .padding(.horizontal, panelPadding)
        .padding(.vertical, talking ? 12 : panelPadding)
        .frame(width: editorWidth)
        .animation(reduced ? .easeOut(duration: 0.12) : .spring(duration: 0.32, bounce: 0.1), value: talking)
        .animation(.easeOut(duration: 0.16), value: noteNeedsTheWave)
    }

    private func talkButton(palette: DobraPalette) -> some View {
        Button(action: model.talk) {
            DobraMicrophone().shadow(color: palette.markShadowColor, radius: palette.markShadowRadius / 2)
                .frame(width: 28, height: 28)
                .background(palette.secondaryButtonFill(hovered: false), in: Circle())
                .overlay(Circle().strokeBorder(palette.secondaryButtonBorder, lineWidth: palette.buttonBorderWidth))
        }
        .buttonStyle(.plain)
        .disabled(!model.listensInstead)
        .help(MentionPanelStrings.startListening())
        .accessibilityLabel(MentionPanelStrings.startListening())
    }

    /// The seven bars and the space before them.
    private let waveWidth: CGFloat = 39 + 12

    /// A notice longer than the line would be written smaller, or cut: the wave gives it its place meanwhile.
    private var noteNeedsTheWave: Bool {
        guard model.showsLiveWords, let note = model.liveNote else { return false }
        return LiveWordsLayout.noteWidth(note) > liveWidth
    }

    /// What the ribbon, the wave and the close button leave for the words.
    private var liveWidth: CGFloat {
        editorWidth - 2 * panelPadding - 32 - 12 - waveWidth - (model.listening == .held ? 0 : 28 + 12)
    }

    private func levelMeter(palette: DobraPalette) -> some View {
        let level = reduced ? 0.55 : min(1, max(0, model.audioLevel))
        return HStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { index in
                Capsule().fill(palette.meterAccent)
                    .frame(width: 3, height: 4 + level * (20 - Double(abs(index - 3)) * 5))
            }
        }
        .frame(height: 24)
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - @ Mention Suggestion List

private struct AppMentionListView: View {
    @Bindable var model: InvocationPanelModel
    let theme: PillTheme
    let palette: DobraPalette
    @State private var hoveredBundleID: String? = nil

    private let listShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text("@")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.accentTint)
                Text(MentionPanelStrings.applicationsHeader())
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.mentionSectionHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            if model.mentionSuggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.promptText)
                    Text(MentionPanelStrings.noApplicationsFound())
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(palette.promptText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
            } else {
                ForEach(Array(model.mentionSuggestions.enumerated()), id: \.element.bundleID) { index, app in
                    mentionRow(app: app, isSelected: index == model.selectedMentionIndex, index: index)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 6)
        .frame(width: editorWidth)
        .clipShape(listShape)
        .background(DobraSurface(shape: listShape, theme: theme))
        .overlay(listShape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
        .shadow(color: palette.primaryShadowColor, radius: 14, y: 10)
        .shadow(color: palette.secondaryShadowColor, radius: 3, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MentionPanelStrings.suggestionsLabel())
    }

    private func mentionRow(app: InstalledApp, isSelected: Bool, index: Int) -> some View {
        let isHovered = hoveredBundleID == app.bundleID
        let rowShape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button {
            if model.selectMention(app) {
                AccessibilityNotification.Announcement(
                    MentionPanelStrings.mentionTaggedAnnouncement(app.displayName)
                ).post()
            }
        } label: {
            HStack(spacing: 10) {
                appIconView(for: app)
                    .frame(width: 22, height: 22)
                Text(verbatim: app.displayName)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "return")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.promptText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background {
                if isSelected {
                    rowShape.fill(palette.mentionRowSelectedFill)
                } else if isHovered {
                    rowShape.fill(palette.mentionRowHoverFill)
                }
            }
            .overlay {
                if isSelected {
                    rowShape.strokeBorder(palette.mentionRowSelectedBorder, lineWidth: palette.buttonBorderWidth)
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredBundleID = hovering ? app.bundleID : (hoveredBundleID == app.bundleID ? nil : hoveredBundleID)
            if hovering { model.selectedMentionIndex = index }
        }
        .accessibilityLabel(app.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func appIconView(for app: InstalledApp) -> some View {
        if let icon = model.icon(for: app) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "app.fill")
                .font(.system(size: 16))
                .foregroundStyle(palette.accentTint)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Inline Mention Attachment & NSTextView Editor

/// Text attachment carrying a single `@`-mentioned application as an atomic inline pill.
final class AppMentionAttachment: NSTextAttachment {
    let mention: MentionedApplication

    @MainActor
    init(mention: MentionedApplication, icon: NSImage?, palette: DobraPalette, colorScheme: ColorScheme) {
        self.mention = mention
        super.init(data: nil, ofType: nil)
        applyAppearance(icon: icon, palette: palette, colorScheme: colorScheme)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @MainActor
    func applyAppearance(icon: NSImage?, palette: DobraPalette, colorScheme: ColorScheme) {
        let rendered = MentionPillImageRenderer.makeImage(
            mention: mention,
            icon: icon,
            palette: palette,
            colorScheme: colorScheme
        )
        image = rendered
        bounds = CGRect(x: 0, y: -4.5, width: rendered.size.width, height: rendered.size.height)
    }
}

/// Renders a crisp Retina capsule pill (`icon + localized display name`) for inline `NSTextAttachment` display.
@MainActor
enum MentionPillImageRenderer {
    static func makeImage(
        mention: MentionedApplication,
        icon: NSImage?,
        palette: DobraPalette,
        colorScheme: ColorScheme
    ) -> NSImage {
        let font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)

        var textColor = NSColor.labelColor
        var fillColor = NSColor.controlAccentColor.withAlphaComponent(0.18)
        var borderColor = NSColor.controlAccentColor.withAlphaComponent(0.45)
        var accentColor = NSColor.controlAccentColor

        appearance?.performAsCurrentDrawingAppearance {
            textColor = NSColor(palette.mentionPillText)
            fillColor = NSColor(palette.mentionPillBackground)
            borderColor = NSColor(palette.mentionPillBorder)
            accentColor = NSColor(palette.accentTint)
        }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor,
        ]
        let label = NSAttributedString(string: mention.displayName, attributes: attributes)
        let labelSize = label.size()

        let height: CGFloat = 22
        let iconSize: CGFloat = 15
        let leadingPad: CGFloat = 5
        let iconGap: CGFloat = 4.5
        let trailingPad: CGFloat = 8
        let maxTextWidth: CGFloat = 240
        let textWidth = min(ceil(labelSize.width), maxTextWidth)
        let totalWidth = ceil(leadingPad + iconSize + iconGap + textWidth + trailingPad)
        let borderWidth = palette.mentionPillBorderWidth

        let size = NSSize(width: totalWidth, height: height)
        let image = NSImage(size: size, flipped: false) { rect in
            let inset = borderWidth / 2
            let pillRect = rect.insetBy(dx: inset, dy: inset)
            let radius = pillRect.height / 2
            let path = NSBezierPath(roundedRect: pillRect, xRadius: radius, yRadius: radius)

            fillColor.setFill()
            path.fill()

            borderColor.setStroke()
            path.lineWidth = borderWidth
            path.stroke()

            let iconRect = NSRect(
                x: leadingPad,
                y: (height - iconSize) / 2,
                width: iconSize,
                height: iconSize
            )
            if let icon {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            } else if let symbol = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) {
                let tinted = symbol.withSymbolConfiguration(.init(pointSize: 12, weight: .medium)) ?? symbol
                accentColor.set()
                tinted.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }

            let textRect = NSRect(
                x: leadingPad + iconSize + iconGap,
                y: (height - labelSize.height) / 2 + 0.5,
                width: textWidth,
                height: labelSize.height
            )
            label.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
        image.isTemplate = false
        return image
    }
}

private final class MentionNSTextView: NSTextView {
    var placeholderText: String = "" {
        didSet { needsDisplay = true }
    }
    var placeholderColor: NSColor = .secondaryLabelColor {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholderText.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 16),
            .foregroundColor: placeholderColor,
        ]
        let origin = CGPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0),
                             y: textContainerOrigin.y)
        (placeholderText as NSString).draw(at: origin, withAttributes: attrs)
    }

    override func accessibilityValue() -> String? {
        guard let storage = textStorage else { return string }
        var output = ""
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.enumerateAttributes(in: fullRange, options: []) { attrs, range, _ in
            if let attachment = attrs[.attachment] as? AppMentionAttachment {
                output.append("@\(attachment.mention.displayName)")
            } else {
                output.append((storage.string as NSString).substring(with: range))
            }
        }
        return output
    }
}

private struct MentionTextEditor: NSViewRepresentable {
    var model: InvocationPanelModel
    let palette: DobraPalette
    let colorScheme: ColorScheme
    @Binding var measuredHeight: CGFloat

    struct StyleKey: Equatable {
        let theme: PillTheme
        let colorScheme: ColorScheme
        let opaque: Bool
        let increasedContrast: Bool
    }

    private var styleKey: StyleKey {
        StyleKey(
            theme: palette.theme,
            colorScheme: colorScheme,
            opaque: palette.opaque,
            increasedContrast: palette.increasedContrast
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        // Start at the final width so the clip view never collapses around an empty document.
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: 26))
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(size: NSSize(width: fieldWidth, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 2
        layoutManager.addTextContainer(textContainer)

        let textView = MentionNSTextView(frame: NSRect(x: 0, y: 0, width: fieldWidth, height: 24), textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: fieldWidth, height: 0)
        textView.autoresizingMask = [.width]
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = NSFont.systemFont(ofSize: 16)
        textView.placeholderText = MentionPanelStrings.fieldPlaceholder()
        textView.setAccessibilityLabel(MentionPanelStrings.fieldLabel())

        scrollView.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.applyStyle(palette: palette, colorScheme: colorScheme, styleKey: styleKey, model: model)
        context.coordinator.syncFromModelIfNeeded(model: model, palette: palette, colorScheme: colorScheme, force: true)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }

        let targetWidth = max(fieldWidth, scrollView.contentSize.width)
        if let container = textView.textContainer, abs(container.containerSize.width - targetWidth) > 0.5 {
            container.containerSize = NSSize(width: targetWidth, height: CGFloat.greatestFiniteMagnitude)
        }

        context.coordinator.applyStyle(palette: palette, colorScheme: colorScheme, styleKey: styleKey, model: model)
        context.coordinator.syncFromModelIfNeeded(model: model, palette: palette, colorScheme: colorScheme, force: false)
        context.coordinator.focusIfNeeded(textView)
        context.coordinator.updateMeasuredHeight(textView)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MentionTextEditor
        weak var textView: MentionNSTextView?
        private var lastAppliedRevision: UInt64 = .max
        private var lastStyleKey: StyleKey?
        private var isApplyingProgrammaticSync = false
        private var didInitialFocus = false

        init(parent: MentionTextEditor) {
            self.parent = parent
        }

        func focusIfNeeded(_ textView: NSTextView) {
            guard !didInitialFocus, let window = textView.window else { return }
            didInitialFocus = true
            window.makeFirstResponder(textView)
        }

        func applyStyle(palette: DobraPalette, colorScheme: ColorScheme, styleKey: StyleKey, model: InvocationPanelModel) {
            guard let textView, lastStyleKey != styleKey else { return }
            lastStyleKey = styleKey
            let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            var primary = NSColor.labelColor
            var prompt = NSColor.secondaryLabelColor
            var tint = NSColor.controlAccentColor
            appearance?.performAsCurrentDrawingAppearance {
                primary = NSColor(palette.primaryText)
                prompt = NSColor(palette.promptText)
                tint = NSColor(palette.accentTint)
            }
            textView.textColor = primary
            textView.insertionPointColor = tint
            textView.placeholderColor = prompt
            textView.placeholderText = MentionPanelStrings.fieldPlaceholder()
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: 16),
                .foregroundColor: primary,
            ]

            // Refresh existing text foreground & mention pill attachments when theme changes live.
            if let storage = textView.textStorage, storage.length > 0 {
                let fullRange = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                storage.addAttribute(.foregroundColor, value: primary, range: fullRange)
                storage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
                    if let attachment = value as? AppMentionAttachment {
                        attachment.applyAppearance(
                            icon: model.icon(for: attachment.mention),
                            palette: palette,
                            colorScheme: colorScheme
                        )
                        storage.edited(.editedAttributes, range: range, changeInLength: 0)
                    }
                }
                storage.endEditing()
                textView.layoutManager?.invalidateDisplay(forCharacterRange: fullRange)
            }
        }

        func syncFromModelIfNeeded(
            model: InvocationPanelModel,
            palette: DobraPalette,
            colorScheme: ColorScheme,
            force: Bool
        ) {
            guard let textView, let storage = textView.textStorage else { return }
            guard force || lastAppliedRevision != model.composerRevision else { return }

            lastAppliedRevision = model.composerRevision
            isApplyingProgrammaticSync = true
            defer { isApplyingProgrammaticSync = false }

            let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
            var primary = NSColor.labelColor
            appearance?.performAsCurrentDrawingAppearance {
                primary = NSColor(palette.primaryText)
            }
            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16),
                .foregroundColor: primary,
            ]

            let rebuilt = NSMutableAttributedString()
            let composer = model.composer
            var mentionIndex = 0
            for scalar in composer.rawText.unicodeScalars {
                if scalar == AppMentionComposer.attachmentScalar, mentionIndex < composer.mentions.count {
                    let mention = composer.mentions[mentionIndex]
                    mentionIndex += 1
                    let attachment = AppMentionAttachment(
                        mention: mention,
                        icon: model.icon(for: mention),
                        palette: palette,
                        colorScheme: colorScheme
                    )
                    let token = NSMutableAttributedString(attachment: attachment)
                    token.addAttributes(baseAttributes, range: NSRange(location: 0, length: token.length))
                    rebuilt.append(token)
                } else {
                    rebuilt.append(NSAttributedString(string: String(scalar), attributes: baseAttributes))
                }
            }

            storage.setAttributedString(rebuilt)
            textView.typingAttributes = baseAttributes

            let desiredOffset = model.desiredCursorUTF16Offset ?? rebuilt.length
            let clamped = min(max(desiredOffset, 0), rebuilt.length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            if let scrollView = textView.enclosingScrollView, !scrollView.hasVerticalScroller {
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            updateMeasuredHeight(textView)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingProgrammaticSync, let textView, let storage = textView.textStorage else { return }
            var mentions: [MentionedApplication] = []
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(.attachment, in: fullRange, options: []) { value, _, _ in
                if let attachment = value as? AppMentionAttachment {
                    mentions.append(attachment.mention)
                }
            }
            let cursor = textView.selectedRange().location
            parent.model.updateFromEditor(rawText: storage.string, mentions: mentions, cursorUTF16Offset: cursor)
            updateMeasuredHeight(textView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingProgrammaticSync, let textView else { return }
            let range = textView.selectedRange()
            if range.length == 0 {
                parent.model.updateCursor(utf16Offset: range.location)
            }
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            let model = parent.model
            if model.isMentionPickerOpen {
                switch commandSelector {
                case #selector(NSResponder.moveUp(_:)):
                    model.moveMentionSelection(delta: -1)
                    return true
                case #selector(NSResponder.moveDown(_:)):
                    model.moveMentionSelection(delta: 1)
                    return true
                case #selector(NSResponder.insertNewline(_:)):
                    if let chosen = model.confirmSelectedMention() {
                        AccessibilityNotification.Announcement(
                            MentionPanelStrings.mentionTaggedAnnouncement(chosen.displayName)
                        ).post()
                    } else {
                        _ = model.handleEscape()
                    }
                    return true
                case #selector(NSResponder.insertTab(_:)):
                    if let chosen = model.confirmSelectedMention() {
                        AccessibilityNotification.Announcement(
                            MentionPanelStrings.mentionTaggedAnnouncement(chosen.displayName)
                        ).post()
                    }
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    _ = model.handleEscape()
                    return true
                default:
                    return false
                }
            }

            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                if NSApp?.currentEvent?.modifierFlags.contains(.shift) == true {
                    return false
                }
                model.submit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                model.cancel()
                return true
            default:
                return false
            }
        }

        func updateMeasuredHeight(_ textView: NSTextView) {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            let contentHeight = ceil(used.height + textView.textContainerInset.height * 2 + 2)
            let target = min(112, max(26, contentHeight))
            if let scrollView = textView.enclosingScrollView {
                let needsScroll = contentHeight > 112
                if scrollView.hasVerticalScroller != needsScroll {
                    scrollView.hasVerticalScroller = needsScroll
                }
            }
            if abs(parent.measuredHeight - target) > 0.5 {
                let binding = parent.$measuredHeight
                Task { @MainActor in
                    binding.wrappedValue = target
                }
            }
        }
    }
}

private struct SubmittedPill: View {
    @AppStorage(PillThemeSettings.themeKey) private var storedTheme = PillThemeSettings.defaultTheme.rawValue
    @Environment(\.pillThemeOverride) private var themeOverride
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var systemOpaque
    @Environment(\.pillReduceTransparencyOverride) private var opaqueOverride
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pillIncreasedContrastOverride) private var contrastOverride
    @State private var signals = PillSignals()

    @State private var start = CACurrentMediaTime()
    @State private var from = editorWidth
    let isStillTranscribing: Bool
    let cancel: () -> Void

    /// Wide enough for the two lines of ``MentionPanelStrings/stillTranscribing(preferredLanguages:)``.
    private static let transcribingWidth: CGFloat = 270
    private var width: CGFloat { isStillTranscribing ? Self.transcribingWidth : AgentState.thinking.pillWidth }

    private var palette: DobraPalette {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        return DobraPalette(theme: theme, colorScheme: colorScheme,
                            opaque: opaqueOverride ?? systemOpaque,
                            increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        let state = AgentState.thinking
        let motion = DobraMotion(start: start, fromWidth: from, toWidth: width,
                                 opening: false, closing: false, reduced: reduced)
        let palette = palette
        DobraPill(state: state, detail: isStillTranscribing ? MentionPanelStrings.escapeCancels() : nil,
                  title: isStillTranscribing ? MentionPanelStrings.stillTranscribing() : nil,
                  controls: .stop, motion: motion, signals: signals)
            .overlay(alignment: .top) {
                Button(action: cancel) {
                    RoundedRectangle(cornerRadius: 3).fill(palette.secondaryButtonForeground)
                        .frame(width: 12, height: 12)
                        .frame(width: 36, height: 36)
                        .background(palette.secondaryButtonFill(hovered: false), in: Circle())
                        .overlay(Circle().strokeBorder(palette.secondaryButtonBorder,
                                                       lineWidth: palette.buttonBorderWidth))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(MentionPanelStrings.stopLabel())
                .keyboardShortcut(.cancelAction)
                .offset(x: width / 2 - 28, y: 46)
                .opacity(signals.settled ? 1 : 0)
            }
            .onExitCommand(perform: cancel)
            .onChange(of: isStillTranscribing) { was, _ in
                from = was ? Self.transcribingWidth : state.pillWidth
                start = CACurrentMediaTime()
                signals.settled = false
            }
            .task(id: isStillTranscribing) {
                let said = isStillTranscribing
                    ? MentionPanelStrings.stillTranscribing() + ". " + MentionPanelStrings.escapeCancels() : state.dobraTitle
                AccessibilityNotification.Announcement(said).post()
                do { try await Task.sleep(for: .seconds(motion.duration)) } catch { return }
                signals.settled = true
            }
    }
}

/// The error stays written in the pill until the controller closes it.
private struct FailedPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var signals = PillSignals()
    @State private var start = CACurrentMediaTime()
    let message: String

    var body: some View {
        let state = AgentState.error
        let width = DobraLayout.messageWidth(message, controls: .none, least: 350, most: editorWidth)
        let motion = DobraMotion(start: start, fromWidth: editorWidth, toWidth: width,
                                 opening: false, closing: false, reduced: reduced)
        DobraPill(state: state, detail: message, controls: .none, motion: motion, signals: signals)
            .task {
                AccessibilityNotification.Announcement(message).post()
                try? await Task.sleep(for: .seconds(motion.duration))
                signals.settled = true
            }
    }
}
