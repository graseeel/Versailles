import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

/// Every state in which the app says whether it hears, drawn in a window as the app draws it, light and dark, in the
/// language of the process. Only when images are asked for: drawing holds the main thread, which the timing tests need.
@Suite("Wake: images of what the voice shows", .serialized, .timeLimit(.minutes(5)),
       .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] != nil))
@MainActor
struct VoiceStatesGalleryTests {
    private let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] ?? "/")
    private let isPortuguese = Locale.preferredLanguages.first?.hasPrefix("pt") ?? true

    private func say(_ pt: String, _ en: String) -> String { isPortuguese ? pt : en }

    /// `act` moves the state once the view is in its window, as the listener does; `after`, the time it takes to settle.
    private func draw(_ name: String, _ view: some View, size: CGSize? = nil, after: Duration = .milliseconds(700),
                      act: () async -> Void = {}) async throws {
        _ = NSApplication.shared
        let windows = [ColorScheme.light, .dark].map { scheme in
            let host = NSHostingView(rootView: view
                .buttonStyle(SetupButtonStyle()).toggleStyle(SetupSwitch()).textFieldStyle(SetupFieldStyle())
                .tint(Color.setupAccent)
                .environment(\.pillReduceTransparencyOverride, true)
                .environment(\.colorScheme, scheme)
                .frame(width: size?.width, height: size?.height, alignment: .top)
                .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xe9edf4)))
            let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.setContentSize(size ?? host.fittingSize)
            // Off the screen: a view that is in no window on it follows no change.
            window.setFrameOrigin(NSPoint(x: -4_000, y: -4_000))
            window.orderFrontRegardless()
            return (scheme, host, window)
        }
        try await Task.sleep(for: .milliseconds(150))
        await act()
        try await Task.sleep(for: after)
        for (scheme, host, window) in windows {
            let fitting = size ?? host.fittingSize
            window.setContentSize(fitting)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(fitting.width) * 2, pixelsHigh: Int(fitting.height) * 2, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            rep.size = fitting
            host.cacheDisplay(in: host.bounds, to: rep)
            let file = "\(name)-\(say("pt", "en"))-\(scheme == .dark ? "escuro" : "claro").png"
            try #require(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(file))
        }
        // Only now: the views share their state, and one that leaves ends the test for the other.
        for (_, _, window) in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
    }

    @Test func theTypingField() async throws {
        let hint = TalkHint.line(shortcut: "⌥V", defaults: UserDefaults())
        let size = CGSize(width: 510, height: 190)
        for (name, line, draft, question) in [
            ("1-caixa-ensina", hint, "", nil), ("1-caixa-aprendida", nil, "", nil),
            ("1-caixa-escrevendo", hint, say("abre o Safari", "open Safari"), nil),
            ("1-caixa-pergunta", hint, "", say("Qual das duas pastas?", "Which of the two folders?")),
        ] as [(String, String?, String, String?)] {
            let model = InvocationPanelModel()
            model.offerTalk(hint: line, talk: {})
            model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
            model.showQuestion(question)
            model.draft = draft
            try await draw(name, InvocationPanel(model: model, initiallySettled: true), size: size)
        }
    }

    @Test func theSwallowedPress() async throws {
        let model = InvocationPanelModel()
        model.update(phase: .submitting, mode: .voiceOnly, announcement: nil, audioLevel: 0)
        try await draw("2-aperto-pensando", InvocationPanel(model: model), size: CGSize(width: 510, height: 150), after: .seconds(1))
        try await draw("2-aperto-ainda-transcrevendo", InvocationPanel(model: model), size: CGSize(width: 510, height: 150),
                       after: .milliseconds(1_500)) {
            try? await Task.sleep(for: .milliseconds(700))
            model.stillTranscribing(true)
        }
    }

    @Test func theOpenWindow() async throws {
        let long = say("me fala quais são os compromissos de amanhã de manhã", "tell me what is on my calendar for tomorrow morning")
        let steps: [(String, [WakeHearing])] = [
            ("3-janela-silencio", []), ("3-janela-voz", [.voice(level: 0.12)]),
            ("3-janela-palavras", [.words(say("que horas são", "what time is it"))]), ("3-janela-palavras-longas", [.words(long)]),
            ("3-janela-nao-e-pedido", [.setAside("a b", .notARequest)]), ("3-janela-som-tocando", [.setAside("a b", .soundPlaying)]),
        ]
        for (name, heard) in steps {
            let shown = OpenMicrophoneIndicator.Shown(), until = ContinuousClock.now + .seconds(47)
            shown.hearing.windowOpened(until: until)
            let view = OpenMicrophoneIndicator.Countdown(until: until, total: 60, pointer: .init(), shown: shown)
            try await draw(name, view, size: CGSize(width: 460, height: 112)) {
                for hearing in heard { _ = shown.hearing.hear(hearing, name: "Versailles") }
            }
        }
    }

    @Test func theNoticeThatItIsNotListening() async throws {
        for (name, reason) in [("4-aviso-modelo", WakeUnavailability.speechModelNotInstalled), ("4-aviso-microfone", .microphonePermission)] {
            let words = WakeSettingsText.notListeningDetail(reason)
            let width = DobraLayout.messageWidth(words, controls: .none, least: 396)
            let motion = DobraMotion(start: CACurrentMediaTime() - 10, fromWidth: width, toWidth: width, opening: false,
                                     closing: false, reduced: true)
            try await draw(name, DobraPill(state: .idle, detail: words, title: WakeSettingsText.notListeningTitle(), controls: .none,
                                           motion: motion, signals: PillSignals()), size: CGSize(width: width + 96, height: 148))
        }
    }

    @Test func theCardInAjustes() async throws {
        let steps: [(String, Duration, (WakeStatusModel) -> [WakeHearing])] = [
            ("5-teste-parado", .milliseconds(300), { _ in [] }),
            ("5-teste-esperando", .milliseconds(500), { $0.isTesting = true; return [] }),
            ("5-teste-voz-baixa", .milliseconds(5_400), { $0.isTesting = true; return [.voice(level: 0.003)] }),
            ("5-teste-completo", .milliseconds(700), { [self] in
                $0.isTesting = true
                return [.voice(level: 0.06), .words(say("Versailles, que horas são?", "Versailles, what time is it?"))]
            }),
            ("5-teste-outra-forma", .milliseconds(700), { [self] in
                $0.isTesting = true
                let heard = WakeHearing.setAside(say("Versurras que horas são", "Versurras what time is it"), .nameNotRecognized)
                return [.voice(level: 0.06), heard, .voice(level: 0.05), heard]
            }),
            ("5-teste-sem-voz", .milliseconds(5_400), { $0.isTesting = true; return [] }),
            ("5-teste-atalho", .milliseconds(500), { $0.isTesting = true; _ = $0.takesTheShortcut(); return [] }),
            ("5-teste-sem-nome", .milliseconds(700), { [self] in
                $0.isTesting = true
                return [.voice(level: 0.06), .setAside(say("que horas são", "what time is it"), .nameNotRecognized)]
            }),
            ("6-baixando", .milliseconds(300), { $0.unavailability = .speechModelNotInstalled; $0.downloadProgress = 0.42; return [] }),
            ("6-sem-internet", .milliseconds(300), { $0.unavailability = .speechModelNotInstalled; $0.downloadProblem = .offline; return [] }),
            ("6-sem-espaco", .milliseconds(300), { $0.unavailability = .speechModelNotInstalled; $0.downloadProblem = .noSpace; return [] }),
            ("6-falhou", .milliseconds(300), { $0.unavailability = .speechModelNotInstalled; $0.downloadProblem = .failed; return [] }),
        ]
        for (name, after, act) in steps {
            let suite = "Versailles.VoiceStatesGallery." + UUID().uuidString
            let store = try #require(UserDefaults(suiteName: suite))
            defer { store.removePersistentDomain(forName: suite) }
            var editor = WakeSettingsEditor(store: store)
            editor.settings.isEnabled = true
            let status = WakeStatusModel()
            status.minimumLevel = 0.01
            let view = WakeSettingsView(editor: editor, status: status).frame(width: 548).padding(24)
            try await draw(name, view, after: after) {
                for hearing in act(status) {
                    try? await Task.sleep(for: .milliseconds(120))
                    status.hearing = hearing
                }
            }
        }
    }
}
