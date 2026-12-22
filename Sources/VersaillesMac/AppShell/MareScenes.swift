import SwiftUI
import VersaillesRuntime

/// The entire scene is local artwork. No event reaches Calendar.
struct CalendarDemo: View {
    let playing: Bool
    let scene: SetupPresentation
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var pressed = false
    @State private var flipped = false
    @State private var finished = false

    var body: some View {
        ZStack {
            calendar.offset(x: -4, y: -18)
            clock.rotationEffect(.degrees(9)).offset(x: 98, y: 58)
            HStack(spacing: 8) {
                DobraRibbon()
                Text(SceneText.request).font(.system(size: 15, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(.leading, 12).padding(.trailing, 19).padding(.vertical, 9)
            .background(LinearGradient(colors: [Color(dobra: 0x303640), Color(dobra: 0x111720)],
                                       startPoint: .top, endPoint: .bottom), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.2)))
            .shadow(color: .black.opacity(0.2), radius: 8, y: 7).offset(x: -82, y: 134)
            DobraPointer().scaleEffect(pressed ? 0.82 : 1.13)
                .offset(x: pressed ? -50 : -139, y: pressed ? 10 : 55)
        }
        .frame(width: 391, height: 348)
        .rotation3DEffect(.degrees(reduced ? 0 : (scene.pointer.x / 864 - 0.5) * 13), axis: (0, 1, 0))
        .rotation3DEffect(.degrees(reduced ? 0 : (0.5 - scene.pointer.y / 554) * 11), axis: (1, 0, 0))
        .accessibilityElement().accessibilityLabel(SceneText.dateMoved)
        .task(id: playing) {
            guard playing && !finished && !reduced else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                withAnimation(.easeInOut(duration: 0.61)) { pressed = true }
                try await Task.sleep(for: .milliseconds(655))
                withAnimation(.easeInOut(duration: 0.62)) { flipped = true }
                withAnimation(.spring(response: 0.81, dampingFraction: 0.74)) { pressed = false }
                finished = true
            } catch { pressed = false }
        }
    }

    private var calendar: some View {
        ZStack {
            ForEach(1...3, id: \.self) { i in
                RoundedRectangle(cornerRadius: 31).fill(.white)
                    .overlay(RoundedRectangle(cornerRadius: 31).strokeBorder(.gray.opacity(0.35)))
                    .offset(x: CGFloat(4 - i), y: CGFloat(4 - i) * 3.5)
            }
            sheet(SceneText.friday, 19)
            sheet(SceneText.thursday, 18)
                .rotation3DEffect(.degrees(flipped || reduced ? -112 : 0), axis: (1, 0, 0), anchor: .top)
                .opacity(flipped || reduced ? 0 : 1)
            HStack(spacing: 94) {
                ForEach(0..<2) { _ in
                    Capsule().fill(LinearGradient(colors: [.gray, .white, Color(dobra: 0xc6d6dc), .gray],
                                                   startPoint: .leading, endPoint: .trailing))
                        .frame(width: 14, height: 36).shadow(color: .black.opacity(0.68), radius: 1.5, y: 4)
                }
            }.offset(y: -113)
        }
        .frame(width: 218, height: 237)
        .rotationEffect(.degrees(7))
        .rotation3DEffect(.degrees(10), axis: (1, 0, 0), perspective: 0.32)
        .rotation3DEffect(.degrees(-14), axis: (0, 1, 0), perspective: 0.32)
        .compositingGroup()
        .shadow(color: .black.opacity(0.19), radius: 15, x: 8, y: 18)
    }

    private func sheet(_ day: String, _ number: Int) -> some View {
        VStack(spacing: 0) {
            Text(day).font(.system(size: 21, weight: .semibold)).tracking(1.6)
                .foregroundStyle(.white).frame(width: 218, height: 62)
                .background(Color(dobra: 0x142449).gradient)
            Text(String(number)).font(.system(size: 144, weight: .medium)).tracking(-9)
                .foregroundStyle(Color(dobra: 0x141b23)).frame(width: 218, height: 175)
        }
        .background(Color(dobra: 0xf7fafc)).clipShape(RoundedRectangle(cornerRadius: 31))
    }

    private var clock: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.white, Color(dobra: 0xd6e8ea)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                .shadow(color: .black.opacity(0.2), radius: 1, y: 4)
            ForEach(0..<60) { i in
                let hour = i.isMultiple(of: 5)
                Capsule().frame(width: hour ? 2 : 1, height: hour ? 9 : 5)
                    .opacity(hour ? 1 : 0.52).offset(y: -56).rotationEffect(.degrees(Double(i * 6)))
            }
            Capsule().frame(width: 5, height: 33).offset(y: -16).rotationEffect(.degrees(flipped || reduced ? -60 : -80))
            Capsule().frame(width: 4, height: 46).offset(y: -23).rotationEffect(.degrees(flipped || reduced ? 360 : 0))
            Circle().fill(.red).frame(width: 9, height: 9).overlay(Circle().stroke(.white, lineWidth: 2))
        }
        .foregroundStyle(Color(dobra: 0x151d26)).frame(width: 133, height: 133)
        .compositingGroup()
        .shadow(color: .black.opacity(0.19), radius: 9, y: 13)
    }
}

/// A successful FastPath open triggers the illustration. It never types into the user's app.
struct CalculatorDemo: View {
    let success: Bool
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var count = 0
    @State private var target = -1
    @State private var pressed = -1
    private let keys = Array("789÷456×123−0,=+")
    private let sequence = [6, 7, 0, 14]
    private let display = ["0", "6", "6 ×", "7", "42"]

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .trailing, spacing: 8) {
                Text(display[reduced && success ? 4 : count])
                    .font(.system(size: 50, weight: .light)).padding(.trailing, 6).frame(height: 65)
                Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(0..<4) { row in
                        GridRow {
                            ForEach(0..<4) { column in
                                let i = row * 4 + column
                                Text(String(keys[i])).font(.system(size: 21, weight: .medium))
                                    .frame(width: 44, height: 44)
                                    .background(column == 3 ? Color.orange : .white.opacity(0.16), in: Circle())
                                    .scaleEffect(pressed == i ? 0.75 : 1)
                            }
                        }
                    }
                }
            }
            .foregroundStyle(.white).padding(20)
            .background(Color(dobra: 0x202a34).gradient, in: RoundedRectangle(cornerRadius: 32))
            .overlay(RoundedRectangle(cornerRadius: 32).strokeBorder(.white.opacity(0.22)))
            .shadow(color: .black.opacity(0.24), radius: 11, y: 16)
            .opacity(success ? 1 : 0.53)
            DobraPointer().scaleEffect(1.1)
                .offset(x: target < 0 ? -28 : 39 + CGFloat(target % 4) * 52,
                        y: target < 0 ? 239 : 112 + CGFloat(target / 4) * 52)
        }
        .rotationEffect(.degrees(-5)).frame(maxWidth: .infinity, minHeight: 354)
        .accessibilityElement().accessibilityLabel(success ? SceneText.calculatorOpen : SceneText.calculator)
        .task(id: success && playing) {
            guard success, playing, !reduced, count < 4 else { return }
            do {
                for i in count..<4 {
                    withAnimation(.easeInOut(duration: 0.31)) { target = sequence[i] }
                    try await Task.sleep(for: .milliseconds(320))
                    withAnimation(.easeIn(duration: 0.09)) { pressed = sequence[i]; count = i + 1 }
                    try await Task.sleep(for: .milliseconds(98))
                    withAnimation(.spring(response: 0.22)) { pressed = -1 }
                    try await Task.sleep(for: .milliseconds(150))
                }
            } catch { pressed = -1 }
        }
    }
}

struct CompletionDemo: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var shown = false
    var body: some View {
        DobraRibbon().scaleEffect(118.0 / 32).frame(width: 118, height: 118)
            .frame(width: 165, height: 165)
            .background(Color(dobra: 0x151619).gradient, in: RoundedRectangle(cornerRadius: 40))
            .overlay(RoundedRectangle(cornerRadius: 40).strokeBorder(prism))
            .scaleEffect(shown || reduced ? 1 : 0.35).rotationEffect(.degrees(shown || reduced ? 0 : -54))
            .task(id: playing) {
                guard playing else { return }
                withAnimation(reduced ? nil : .spring(response: 0.59, dampingFraction: 0.72)) { shown = true }
            }.accessibilityHidden(true)
    }
}

/// Read once: the scenes redraw while they move.
private enum SceneText {
    static let request = appText("Mude para sexta, às 10h", "Move it to Friday at 10")
    static let dateMoved = appText("O cursor muda a data de quinta para sexta, às dez horas.", "The pointer moves the date from Thursday to Friday at ten o'clock.")
    static let friday = appText("SEX", "FRI")
    static let thursday = appText("QUI", "THU")
    static let calculatorOpen = appText("Calculadora aberta. Seis vezes sete é quarenta e dois.", "Calculator open. Six times seven is forty-two.")
    static let calculator = appText("Calculadora", "Calculator")
}
