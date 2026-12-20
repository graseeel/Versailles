import SwiftUI
import VersaillesCore

extension Color {
    static let mercury = LinearGradient(
        colors: [.white, Color(dobra: 0x939cae), .white, Color(dobra: 0x323743),
                 Color(dobra: 0x101115), .reflection, .white],
        startPoint: .top, endPoint: .bottomTrailing)
}

/// The two joined lobes from AppIcon.svg, cropped to the metal.
private struct Mercury: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 272, y: 472))
        let curves: [[CGFloat]] = [
            [340,400,436,404,498,432], [536,448,564,422,574,374],
            [586,316,632,272,692,278], [752,284,792,338,782,400],
            [772,460,720,496,660,494], [612,492,580,514,586,570],
            [594,650,548,732,468,768], [374,810,262,766,226,672],
            [196,594,216,528,272,472]
        ]
        for c in curves {
            path.addCurve(to: CGPoint(x: c[4], y: c[5]), control1: CGPoint(x: c[0], y: c[1]),
                          control2: CGPoint(x: c[2], y: c[3]))
        }
        path.closeSubpath()
        let scale = min(rect.width, rect.height) / 620
        return path.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: rect.midX - 500 * scale, ty: rect.midY - 532 * scale))
    }
}

struct AzougueMark: View {
    var size: CGFloat = 32
    var body: some View {
        Mercury().fill(Color.mercury)
            .overlay {
                ZStack {
                    ForEach([0.27, 0.74], id: \.self) { x in
                        Ellipse().fill(.white.gradient)
                            .frame(width: size * 0.18, height: size * 0.06)
                            .rotationEffect(.degrees(-29))
                            .position(x: size * x, y: size * (x < 0.5 ? 0.42 : 0.16))
                    }
                }.clipShape(Mercury())
            }
            .overlay(Mercury().stroke(.black, lineWidth: size * 0.045))
            .overlay(Mercury().stroke(Color.mercury, lineWidth: size * 0.026))
            .frame(width: size, height: size)
            .accessibilityLabel("Versailles")
    }
}

struct AzougueStateMark: View {
    let state: AgentState
    var level = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            Circle().fill(Color(dobra: 0x121316))
                .overlay(Circle().strokeBorder(Color.mercury, lineWidth: 1))
            switch state {
            case .idle: AzougueMark(size: 22)
            case .listening:
                HStack(spacing: 2) {
                    ForEach(0..<5) { i in
                        let gain = min(1, max(0, level))
                        let height = (reduced ? 16 : 8 + 14 * gain) * (1 - 0.31 * Double(abs(i - 2)))
                        Capsule().fill(Color.mercury).brightness(reduced ? gain * 0.45 : 0).frame(width: 2.5, height: height)
                            .animation(reduced ? nil : .easeOut(duration: 0.09), value: height)
                    }
                }
            case .thinking:
                AzougueMark(size: 15)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced)) { clock in
                    let phase = reduced ? 0 : clock.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6)
                    Circle().trim(from: 0.12, to: 0.79).stroke(Color.reflection, style: .init(lineWidth: 2, lineCap: .round))
                        .padding(5).rotationEffect(.degrees(225 * phase))
                }
            case .acting: DobraPointer().offset(x: 3, y: -3).scaleEffect(0.68)
            case .awaitingConfirmation: symbol("hand.raised.fill", .reflection)
            case .error: symbol("exclamationmark.triangle.fill", Color(dobra: 0xffaa91))
            case .interrupted: symbol("pause.fill", .white)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .idle ? "Pronto" : state.dobraTitle)
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .semibold)).foregroundStyle(color.gradient)
    }
}
