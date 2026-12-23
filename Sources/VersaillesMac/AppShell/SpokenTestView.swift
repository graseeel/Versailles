import SwiftUI
import VersaillesRuntime

/// What the page of the spoken test says, for the eyes and for VoiceOver.
@MainActor
struct SpokenTestText {
    /// The person's own shortcut, as its keys and as VoiceOver reads it.
    let shortcut: String
    var preferredLanguages = Locale.preferredLanguages

    var keys: String { shortcut.components(separatedBy: "+").map(keyLegend).joined(separator: " ") }
    var hold: String { say("Segure \(keys) e diga:", "Hold \(keys) and say:") }
    var request: String { say("Abre a Calculadora", "Open Calculator") }
    var spokenPrompt: String {
        let keys = ShortcutRules.spoken(shortcut)
        return say("Segure \(keys) e diga: \(request)", "Hold \(keys) and say: \(request)")
    }
    var itWasYou: String { say("Foi você quem pediu.", "That was you asking.") }
    var itOpened: String {
        say("A Calculadora abriu com a sua voz. É assim com qualquer pedido: segure, fale e solte.",
            "Calculator opened with your voice. Every request works like this: hold, speak and let go.")
    }
    var withoutSpeaking: String { say("Testar sem falar", "Test without speaking") }
    var openSound: String { say("Abrir Ajustes de Som", "Open Sound Settings") }

    /// The line of the card, and a second one when there is more to know.
    func line(_ phase: SpokenTest.Phase, words: String) -> (String, String?) {
        switch phase {
        case .preparing: (say("Preparando sua voz…", "Getting your voice ready…"),
                          say("Na primeira vez leva alguns segundos.", "The first time takes a few seconds."))
        case .waiting: (say("Segure o atalho para começar.", "Hold the shortcut to start."),
                        say("Solte quando terminar de falar.", "Release it when you finish speaking."))
        case .listening: (words.isEmpty ? say("Ouvindo…", "Listening…") : quoted(words),
                          say("Continue segurando até terminar.", "Keep holding until you finish."))
        case .understanding: (words.isEmpty ? say("Entendendo…", "Working it out…") : quoted(words),
                              words.isEmpty ? nil : say("Entendendo…", "Working it out…"))
        case .tapped: (say("Você tocou e soltou. Segure enquanto fala.", "You tapped and let go. Hold while you speak."), nil)
        case let .heardNothing(microphone):
            (say("Não ouvi nada.", "I didn't hear anything."),
             microphone.map { say("Microfone em uso: \($0)", "Microphone in use: \($0)") })
        case let .heardOther(heard):
            (say("Entendi \(quoted(heard)).", "I heard \(quoted(heard))."),
             say("Segure de novo e diga: \(request).", "Hold again and say: \(request)."))
        case let .problem(message): (message, nil)
        case .opened: (itWasYou, itOpened)
        }
    }

    /// Said once at each change. Nothing while the microphone is open: it would hear it, and the pill already speaks then.
    func announcement(_ phase: SpokenTest.Phase) -> String? {
        switch phase {
        case .listening, .understanding: return nil
        case .waiting: return spokenPrompt
        default:
            let (line, detail) = line(phase, words: "")
            return [line, detail].compactMap { $0 }.joined(separator: " ")
        }
    }

    private func quoted(_ words: String) -> String { "“\(words)”" }
    private func say(_ pt: String, _ en: String) -> String { appText(pt, en, preferredLanguages: preferredLanguages) }
}

/// The left of the page: what to do, large, or that it was done.
struct SpokenTestPrompt: View {
    let test: SpokenTest
    let text: SpokenTestText
    let canTest: Bool
    let testWithoutSpeaking: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if test.phase == .opened {
                Text(text.itWasYou).font(.system(size: 25, weight: .semibold)).tracking(-0.6)
                Text(text.itOpened).font(.system(size: 15)).lineSpacing(3).foregroundStyle(.primary.opacity(0.76))
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.hold).font(.system(size: 20, weight: .medium)).tracking(-0.4).foregroundStyle(.primary.opacity(0.8))
                    Text("“\(text.request)”").font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                        .foregroundStyle(Color.setupAccent)
                }
                .accessibilityElement().accessibilityLabel(text.spokenPrompt)
                Button(text.withoutSpeaking, action: testWithoutSpeaking)
                    .buttonStyle(.plain).font(.callout).foregroundStyle(Color.setupSecondary).underline()
                    .padding(.top, 4).disabled(!canTest)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The right of the page: the person's keys, lit while they are down, and what the app heard.
struct SpokenTestStage: View {
    let test: SpokenTest
    let text: SpokenTestText
    let pressed: Bool
    let optionDown: Bool
    /// Calculator opened in this setup, by voice or by the button.
    let done: Bool
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    static func showsCalculator(_ test: SpokenTest, done: Bool) -> Bool {
        test.phase == .opened || (done && test.phase == .waiting)
    }

    var body: some View {
        if Self.showsCalculator(test, done: done) {
            CalculatorDemo(success: true, playing: playing)
        } else {
            VStack(spacing: 14) {
                ShortcutKeyRow(keys: text.shortcut.components(separatedBy: "+"), pressed: pressed,
                               optionDown: optionDown, reduced: reduced)
                SpokenTestCard(test: test, text: text)
            }
        }
    }
}

struct SpokenTestCard: View {
    let test: SpokenTest
    let text: SpokenTestText
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let (line, detail) = text.line(test.phase, words: test.words)
        return HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: line).font(.system(size: 15, weight: .semibold)).lineLimit(3)
                if let detail { Text(verbatim: detail).font(.callout).foregroundStyle(Color.setupSecondary).lineLimit(2) }
                if case .heardNothing = test.phase {
                    Button(text.openSound) { if let url = DefaultMicrophone.soundSettings { openURL(url) } }
                        .buttonStyle(SetupButtonStyle()).padding(.top, 5)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 3)
            Spacer(minLength: 0)
        }
        // Tall enough for the longest of them: the keys above stay where they are.
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
        .dobraSurface()
        .accessibilityElement(children: .contain)
        .animation(reduced ? nil : .easeOut(duration: 0.18), value: test.phase)
    }

    @ViewBuilder private var icon: some View {
        switch test.phase {
        case .preparing, .understanding: MareProgress()
        case .waiting, .listening, .opened:
            DobraMicrophone().padding(3).background(Color(dobra: 0x060b1c), in: Circle())
        case .tapped: DobraIcon(systemName: "hand.tap.fill").font(.system(size: 16))
        case .heardNothing: DobraIcon(systemName: "mic.slash.fill").font(.system(size: 16))
        case .heardOther: DobraIcon(systemName: "arrow.counterclockwise").font(.system(size: 16))
        case .problem: DobraIcon(systemName: "exclamationmark.triangle.fill").font(.system(size: 16))
        }
    }
}
