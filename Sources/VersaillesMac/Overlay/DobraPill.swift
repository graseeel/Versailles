import SwiftUI
import VersaillesCore

@Observable @MainActor
final class PillSignals {
    var level = 0.0
    var pointing = false
    var settled = false
}

enum PillControls {
    case none, stop, dismiss, retry
    case confirmation(String)

    var width: CGFloat {
        switch self {
        case .none: 0
        case .stop, .dismiss: 36
        case .retry: 170
        case .confirmation: 200
        }
    }
}

struct DobraSurface<S: Shape>: View {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        ZStack {
            if opaque {
                shape.fill(Color(dobra: 0x060b1c))
            } else if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            LinearGradient(colors: [Color(dobra: 0x142449).opacity(0.9),
                                    Color(dobra: 0x060b1c).opacity(0.96),
                                    Color(dobra: 0x141335).opacity(0.91)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(dobra: 0x639eff).opacity(0.35), .clear],
                           center: UnitPoint(x: 0.07, y: 0), startRadius: 0, endRadius: 115)
        }
    }
}

struct DobraPill: View {
    let state: AgentState
    let detail: String?
    let controls: PillControls
    let motion: DobraMotion
    let signals: PillSignals

    var body: some View {
        if needsTimeline {
            TimelineView(.animation(minimumInterval: signals.settled ? 1 / 30 : 1 / 60)) { _ in
                pill(at: CACurrentMediaTime())
            }
        } else {
            // Listening redraws only when a new level arrives through Observation.
            pill(at: CACurrentMediaTime())
        }
    }

    var needsTimeline: Bool {
        !signals.settled || (state == .thinking && !motion.reduced)
    }

    private func pill(at now: TimeInterval) -> some View {
        let frame = motion.frame(at: now)
        return ZStack(alignment: .top) {
            if let t = frame.dropTime {
                GlassDrop(time: t)
                    .opacity((1 - frame.opacity) * DobraMotion.ease(t / 0.09))
            }
            ZStack {
                DobraSurface(shape: Capsule())
                face(time: now - motion.start)
                    .frame(width: motion.closing ? motion.fromWidth : motion.toWidth)
                    .opacity(frame.contentOpacity)
            }
            .frame(width: frame.width, height: 56)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.6), .clear, Color.action.opacity(0.6)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: Color(dobra: 0x03153d).opacity(0.31), radius: 16, y: 12)
            .shadow(color: Color(dobra: 0x04194a).opacity(0.21), radius: 4, y: 4)
            .opacity(frame.opacity)
            .padding(.top, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func face(time: Double) -> some View {
        HStack(spacing: 0) {
            mark(time: time)
                .shadow(color: Color(dobra: 0x398aff).opacity(0.6), radius: 6)
                .accessibilityHidden(true)
                .padding(.trailing, 12)
            if case .confirmation = controls {
                // The summary scrolls with the interactive controls on a separate, inset panel.
                Spacer(minLength: 0)
            } else if state == .error, let detail {
                Text(verbatim: detail)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.dobraTitle).font(.system(size: 15, weight: .semibold))
                    if let detail {
                        Text(verbatim: detail).font(.system(size: 13)).foregroundStyle(Color.action)
                    }
                }
                .foregroundStyle(.white)
                .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, controls.width + 10)
    }

    @ViewBuilder private func mark(time: Double) -> some View {
        switch state {
        case .idle:
            DobraRibbon()
        case .listening:
            let pulse = motion.reduced ? 0 : signals.level * (0.5 + 0.5 * sin(time * 16))
            HStack(spacing: 6) {
                DobraRibbon().scaleEffect(x: 1 - 0.09 * pulse, y: 1 + 0.14 * pulse, anchor: .bottom)
                HStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { i in
                        Capsule().fill(LinearGradient(colors: [.white, .reflection, Color(dobra: 0x7096ff)],
                                                      startPoint: .top, endPoint: .bottom))
                            .frame(width: 3, height: VoiceMeter.height(bar: i, level: signals.level,
                                                                      time: time, reduced: motion.reduced))
                    }
                }
                .opacity(motion.reduced ? 0.25 + 0.75 * signals.level : 1)
            }
        case .thinking:
            Circle()
                .stroke(AngularGradient(colors: [.action, Color(dobra: 0x228bff), .clear,
                        Color(dobra: 0xb7b6ff), Color(dobra: 0x6760ff), .clear, .action], center: .center),
                        lineWidth: 5)
                .frame(width: 23, height: 23)
                .rotationEffect(.degrees(motion.reduced ? 30 : time * 360 / 1.45 + 30))
                .frame(width: 32, height: 32)
        case .acting:
            DobraRibbon(showTip: motion.reduced || !signals.pointing)
                .animation(.easeInOut(duration: 0.135), value: signals.pointing)
        case .awaitingConfirmation:
            symbol("checkmark.shield", color: .action)
        case .interrupted:
            symbol("pause.fill", color: Color(dobra: 0xb9cbff))
        case .error:
            symbol("exclamationmark.circle", color: Color(dobra: 0xff9caf))
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.system(size: 24, weight: .medium))
            .foregroundStyle(color).frame(width: 32, height: 32)
    }
}

struct DobraButtons: View {
    let controls: PillControls
    let respond: (Bool) -> Void
    @State private var visible = false

    var body: some View {
        HStack(spacing: 10) {
            switch controls {
            case .none:
                EmptyView()
            case .stop:
                Button { respond(false) } label: {
                    RoundedRectangle(cornerRadius: 3).frame(width: 12, height: 12).frame(width: 36)
                }.accessibilityLabel("Parar")
            case .dismiss:
                Button { respond(false) } label: {
                    Image(systemName: "xmark").frame(width: 36)
                }.accessibilityLabel("Fechar")
            case .retry:
                Button("Tentar de novo") { respond(true) }
                    .buttonStyle(PillButton(width: 124))
                Button { respond(false) } label: {
                    Image(systemName: "xmark").frame(width: 36)
                }
                .buttonStyle(PillButton(width: 36))
                .accessibilityLabel("Fechar")
            case .confirmation(let summary):
                ScrollView {
                    Text(verbatim: summary)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .scrollBounceBehavior(.basedOnSize)
                Text("Cancelar")
                    .modifier(PillLabel(width: 90))
                    .overlay { ConfirmationClick { respond(false) } }
                Text("Confirmar")
                    .modifier(PillLabel(width: 100, primary: true))
                    .overlay { ConfirmationClick { respond(true) } }
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(PillButton(width: controls.width))
        .opacity(visible ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.16)) { visible = true } }
    }
}

private struct PillButton: ButtonStyle {
    let width: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PillLabel(width: width))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct PillLabel: ViewModifier {
    let width: CGFloat
    var primary = false
    @State private var hover = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(primary ? Color(dobra: 0x061432) : .white)
            .frame(width: width, height: 36)
            .background(primary ? (hover ? .white : Color.action) : .white.opacity(hover ? 0.27 : 0.13),
                        in: Capsule())
            .contentShape(Capsule())
            .onHover { hover = $0 }
    }
}
