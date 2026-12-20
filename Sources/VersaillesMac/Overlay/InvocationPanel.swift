import SwiftUI
import VersaillesCore
import VersaillesRuntime

private let editorWidth: CGFloat = 420

/// Shortcut content hosted by the keyboard-enabled panel at the notch.
@MainActor
public struct InvocationPanel: View {
    private let model: InvocationPanelModel

    public init(model: InvocationPanelModel) {
        self.model = model
    }

    public var body: some View {
        switch model.phase {
        case .hidden:
            EmptyView()
        case .submitting:
            SubmittedPill(cancel: model.cancel)
        case .ready, .listening, .typing:
            InvocationEditor(model: model)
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
    @FocusState private var editing: Bool
    @State private var start = CACurrentMediaTime()
    @State private var settled = false

    private var theme: PillTheme {
        themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
    }

    private var palette: DobraPalette {
        DobraPalette(theme: theme, colorScheme: colorScheme,
                     opaque: opaqueOverride ?? systemOpaque,
                     increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    private var title: String {
        if model.phase == .typing || model.mode == .textOnly { return "Digite seu pedido" }
        if model.phase == .listening { return "Ouvindo" }
        return "Pronto. Fale ou digite."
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
                editor(palette: palette)
                    .opacity(reduced ? 1 : frame.contentOpacity)
                    .clipShape(shape)
                    .background(DobraSurface(shape: shape, theme: theme))
                    .overlay(shape.strokeBorder(palette.borderGradient, lineWidth: palette.borderWidth))
                    .shadow(color: palette.primaryShadowColor, radius: 16, y: 12)
                    .shadow(color: palette.secondaryShadowColor, radius: 4, y: 4)
                    .scaleEffect(x: frame.width / motion.toWidth, y: reduced ? 1 : 0.6 + 0.4 * frame.contentOpacity)
                    .opacity(frame.opacity)
                    .padding(.top, 36)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { editing = true }
        .onChange(of: title, initial: true) { _, title in
            let message = model.phase == .ready && model.mode == .unified ? model.announcement ?? title : title
            AccessibilityNotification.Announcement(message).post()
        }
        .task {
            try? await Task.sleep(for: .seconds(motion.duration))
            settled = true
        }
    }

    private let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    private func editor(palette: DobraPalette) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                DobraRibbon().accessibilityHidden(true)
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                if model.phase == .listening && model.mode != .textOnly {
                    levelMeter(palette: palette)
                }
                Button(action: model.cancel) {
                    Image(systemName: "xmark").frame(width: 28, height: 28)
                        .foregroundStyle(palette.secondaryButtonForeground)
                        .background(palette.secondaryButtonFill(hovered: false), in: Circle())
                        .overlay(Circle().strokeBorder(palette.secondaryButtonBorder,
                                                       lineWidth: palette.buttonBorderWidth))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Fechar")
                .keyboardShortcut(.cancelAction)
            }
            TextField("Pedido", text: $model.draft,
                      prompt: Text("Digite aqui…").foregroundColor(palette.promptText),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .lineLimit(1...5)
                .focused($editing)
                .onSubmit { model.submit() }
                .onExitCommand { model.cancel() }
                .accessibilityLabel("Pedido")
                .accessibilityHint("Enter envia. Escape fecha.")
                .padding(12)
                .background(palette.fieldBackground, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.fieldBorder,
                                                                         lineWidth: palette.fieldBorderWidth))
        }
        .foregroundStyle(palette.primaryText)
        .tint(palette.accentTint)
        .padding(14)
        .frame(maxWidth: editorWidth)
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
    let cancel: () -> Void

    private var palette: DobraPalette {
        let theme = themeOverride ?? PillThemeSettings.resolve(storedRawValue: storedTheme)
        return DobraPalette(theme: theme, colorScheme: colorScheme,
                            opaque: opaqueOverride ?? systemOpaque,
                            increasedContrast: contrastOverride ?? (contrast == .increased))
    }

    var body: some View {
        let state = AgentState.thinking
        let motion = DobraMotion(start: start, fromWidth: editorWidth, toWidth: state.pillWidth,
                                 opening: false, closing: false, reduced: reduced)
        let palette = palette
        DobraPill(state: state, detail: nil, controls: .stop, motion: motion, signals: signals)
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
                .accessibilityLabel("Parar")
                .keyboardShortcut(.cancelAction)
                .offset(x: state.pillWidth / 2 - 28, y: 46)
                .opacity(signals.settled ? 1 : 0)
            }
            .onExitCommand(perform: cancel)
            .task {
                AccessibilityNotification.Announcement(state.dobraTitle).post()
                try? await Task.sleep(for: .seconds(motion.duration))
                signals.settled = true
            }
    }
}
