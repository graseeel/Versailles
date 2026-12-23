import AppKit
import SwiftUI
import VersaillesRuntime

/// "Testar a voz", in the card of the name: three lines that light up as the voice goes through, and where it stops.
struct WakeTestView: View {
    private typealias Copy = WakeSettingsText

    let status: WakeStatusModel
    let settings: WakeSettings
    let preferredLanguages: [String]
    let accept: (String) -> Void
    @State private var test: WakeVoiceTest
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(status: WakeStatusModel, settings: WakeSettings, preferredLanguages: [String],
         test: WakeVoiceTest = WakeVoiceTest(), accept: @escaping (String) -> Void) {
        self.status = status
        self.settings = settings
        self.preferredLanguages = preferredLanguages
        self.accept = accept
        _test = State(initialValue: test)
    }

    private var name: String { settings.phrases.first ?? "Versailles" }
    /// Off, or not able to listen, there is nothing to test: the card already says what is missing.
    private var canTest: Bool { settings.isActive && status.unavailability == nil && status.downloadProgress == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(Copy.testTitle(preferredLanguages: preferredLanguages)).font(.headline)
                    Text(status.isTesting && test.saysNoShortcut
                        ? Copy.noShortcutInTheTest(preferredLanguages: preferredLanguages)
                        : Copy.testHint(isTesting: status.isTesting, name: name, preferredLanguages: preferredLanguages))
                        .font(.callout).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(Copy.testButton(isTesting: status.isTesting, preferredLanguages: preferredLanguages)) {
                    test = WakeVoiceTest()
                    status.isTesting.toggle()
                }
                .disabled(!canTest && !status.isTesting)
            }
            if status.isTesting {
                microphone
                words
                called
            }
        }
        .onChange(of: status.hearing) { _, hearing in
            guard status.isTesting else { return }
            test.hear(hearing, minimum: status.minimumLevel, settings: settings) { OrdinaryWords.contains($0) }
        }
        .onChange(of: status.shortcutPresses) { _, presses in
            guard presses > 0 else { return }
            test.shortcutPressed()
            AccessibilityNotification.Announcement(Copy.noShortcutInTheTest(preferredLanguages: preferredLanguages)).post()
        }
        .onChange(of: settings) { _, settings in
            test.settingsChanged(settings) { OrdinaryWords.contains($0) }
            if !settings.isActive { status.isTesting = false }
        }
        .onChange(of: test.name) { _, name in
            guard status.isTesting, name != .waiting else { return }
            AccessibilityNotification.Announcement(Copy.testNameState(name, preferredLanguages: preferredLanguages)).post()
        }
        .task(id: status.isTesting) {
            guard status.isTesting else { return }
            do {
                try await Task.sleep(for: WakeVoiceTest.patience)
                test.patienceEnded()
                try await Task.sleep(for: WakeVoiceTest.limit - WakeVoiceTest.patience)
                status.isTesting = false
            } catch {}
        }
    }

    private var microphone: some View {
        row(isLit: test.isHeard, Copy.testMicrophone(preferredLanguages: preferredLanguages)) {
            if test.isTooLow {
                SetupWarning(message: Copy.voiceTooLow(preferredLanguages: preferredLanguages))
                Button(Copy.openSound(preferredLanguages: preferredLanguages)) { SoundInput.openSettings() }
            } else if test.isStillWaiting {
                detail(Copy.noVoiceYet(preferredLanguages: preferredLanguages))
            } else {
                detail(Copy.testMicrophoneState(isHeard: test.isHeard, preferredLanguages: preferredLanguages))
            }
            SetupBar(value: test.level, mark: test.minimum)
                .animation(reduced ? nil : .easeOut(duration: 0.12), value: test.level)
                .padding(.vertical, 4)
        }
    }

    private var words: some View {
        row(isLit: !test.words.isEmpty, Copy.testWords(preferredLanguages: preferredLanguages)) {
            detail(test.words.isEmpty ? Copy.testNoWords(preferredLanguages: preferredLanguages) : test.words)
                .lineLimit(3)
        }
    }

    private var called: some View {
        row(isLit: test.name == .recognized, Copy.testName(preferredLanguages: preferredLanguages)) {
            detail(Copy.testNameState(test.name, preferredLanguages: preferredLanguages))
            if let form = test.formToAccept {
                Button(Copy.countAs(name, preferredLanguages: preferredLanguages)) { accept(form) }
            }
        }
    }

    /// An empty circle until it is there.
    private func row(isLit: Bool, _ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isLit ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 19)).foregroundStyle(isLit ? Color.setupAccent : .primary.opacity(0.35))
                .contentTransition(reduced ? .opacity : .symbolEffect(.replace))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                content()
            }
            .padding(.top, 2)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true)
    }
}

/// Whether a word is one of the language, by the Mac's own spelling dictionaries, on this Mac. In lowercase: a proper name
/// is none.
@MainActor
enum OrdinaryWords {
    static func contains(_ word: String) -> Bool {
        let checker = NSSpellChecker.shared
        let word = word.lowercased()
        return checker.availableLanguages.filter { $0.hasPrefix("pt") || $0 == "en" }.contains { language in
            checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0,
                                  wordCount: nil).location == NSNotFound
        }
    }
}

/// Ajustes do Sistema › Som, on the input.
@MainActor
enum SoundInput {
    static let settings = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension?input")
    static func openSettings() { if let settings { NSWorkspace.shared.open(settings) } }
}
