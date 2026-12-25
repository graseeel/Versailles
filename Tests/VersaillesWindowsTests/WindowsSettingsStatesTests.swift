import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

/// The pages while something passes on them: a question, a reason, a result. How they are the rest of the time is in `WindowsSettingsPagesTests`.
extension WindowsPillTests {
    private typealias Passing = (name: String, section: SettingsSection, lines: [SettingsLine], level: Int?)

    private func passing(_ language: String) async throws -> [Passing] {
        func state(_ name: String, _ section: SettingsSection, microphone: PermissionStatus = .granted, trouble: Bool = false, damaged: Bool = false,
                   calculator: CalculatorDemoResult = .succeeded, wakeTest: WindowsWakeTestSnapshot? = nil,
                   micTesting: Bool = false, level: Int? = nil, focus: String? = nil,
                   updates: (status: String, action: String, actionId: String, automatic: Bool, canReplace: Bool)? = nil,
                   _ clicks: String...) async throws -> Passing {
            let why = trouble ? VoiceTrouble.known(hasVoice: true, online: nil, hasItsKey: false, microphone: microphone, languages: [language]) : nil
            let bench = try Bench(languages: [language]) {
                $0.microphone = { microphone }
                $0.voiceTrouble = { why }
                $0.openCalculator = { calculator }
                if updates != nil {
                    $0.version = "0.1.0"
                    $0.computer = {
                        HardwareInfo(chip: "Intel Core i5", architecture: "x86_64", physicalMemoryBytes: 16 * 1_073_741_824,
                                     hasNeuralEngine: false, osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100))
                    }
                }
                if let wakeTest { $0.wakeTest = { wakeTest } }
                if micTesting { $0.beginMicrophoneTest = { _, _ in .started } }
            }
            defer { bench.end() }
            for model in WindowsVoiceModel.all { try bench.voice.pretendToHave(model) }
            if damaged { await bench.voice.markDamaged("parakeet-v3") }
            await bench.settings.start()
            await bench.settings.show()
            if let updates {
                await bench.settings.applyUpdates(
                    status: updates.status, action: updates.action, actionId: updates.actionId,
                    automatic: updates.automatic, canReplace: updates.canReplace
                )
            }
            for click in clicks { await bench.take(click) }
            await bench.settings.shortcut.test?.value
            var lines = await bench.settings.lines
            if let focus, case let .window(title, _) = lines.first {
                lines[0] = .window(title: title, at: focus)
            }
            await bench.take("window.closed\t")
            return (name, section, lines, level)
        }
        let wakeSettings = WakeSettings(isEnabled: true, phrases: WakeSettings.suggestedPhrases(preferredLanguages: [language]), preferredLanguages: [language])
        var missed = WakeVoiceTest()
        missed.hear(.words("Versurras"), minimum: 0.2, settings: wakeSettings, isCommonWord: { _ in false })
        missed.hear(.quiet, minimum: 0.2, settings: wakeSettings, isCommonWord: { _ in false })
        missed.hear(.words("Versurras"), minimum: 0.2, settings: wakeSettings, isCommonWord: { _ in false })
        missed.hear(.quiet, minimum: 0.2, settings: wakeSettings, isCommonWord: { _ in false })
        var faint = WakeVoiceTest()
        faint.hear(.voice(level: 0.01), minimum: 0.2, settings: wakeSettings, isCommonWord: { _ in false })
        faint.patienceEnded()

        let words = UpdateText(preferredLanguages: [language])
        let nextVersion = try #require(AppVersionNumber("0.2.0"))

        return [
            try await state("remove", .voice, "voice.off", "voice.ask:fluid-speech-pro"),
            try await state("damaged", .voice, damaged: true, "voice.ask:parakeet-v3"),
            try await state("trouble", .voice, microphone: .denied, trouble: true),
            try await state("wake-phrases", .voice, focus: "wake.enabled", "wake.phrase.add\t", "wake.phrase:3\toi"),
            try await state("wake-test", .voice, wakeTest: WindowsWakeTestSnapshot(isTesting: true, canTest: true, test: missed), level: 68, focus: "wake.test"),
            try await state("wake-low", .voice, wakeTest: WindowsWakeTestSnapshot(isTesting: true, canTest: true, test: faint), level: 18, focus: "wake.test"),
            try await state("mic-test", .voice, micTesting: true, level: 64, focus: "voice.micTest", "voice.micTest\t"),
            try await state("words", .voice, focus: "words", "words\tGitHub, Supabase", "words\tgithub, ---"),
            try await state("none", .permissions, microphone: .unknown),
            try await state("blocked", .permissions, microphone: .denied),
            try await state("held", .confirmations, "confirm.sendOrPublish\t1"),
            try await state("opened", .shortcut, "shortcut.record\t3,75", "shortcut.test"),
            try await state("failed", .shortcut, calculator: .actionFailed, "shortcut.record\t3,75", "shortcut.test"),
            try await state("updates-notify", .general, updates: (
                status: words.status(.available(nextVersion), restartsWhenFree: false, lastCheck: nil),
                action: words.openPage, actionId: "general.updates.page", automatic: true, canReplace: false
            )),
            try await state("updates-auto", .general, updates: (
                status: words.status(.upToDate, restartsWhenFree: false, lastCheck: .now),
                action: words.lookNow, actionId: "general.updates.look", automatic: true, canReplace: true
            )),
        ]
    }

    @Test(arguments: ["pt-BR", "en-US"]) func whatPassesFitsTheSmallestWindow(_ language: String) async throws {
        let settings = HiddenSettings([.page(.voice, title: "")])
        defer { settings.host.stop() }
        for (name, section, lines, _) in try await passing(language) {
            settings.open(lines, section)
            for scale in [96, 120, 144] {
                settings.size(760, 520, scale: scale)
                #expect(settings.misplaced(scale: scale) == [], "\(name) at \(scale)")
            }
        }
    }

    /// For the eye, as in `pictures`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"] != nil), arguments: ["pt-BR", "en-US"])
    func picturesOfWhatPasses(_ language: String) async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = try await passing(language)
        for light in [true, false] {
            try withWindows(light: light) {
                let settings = HiddenSettings(all[0].lines)
                defer { settings.host.stop() }
                settings.size(860, 680, scale: 96)
                for (name, section, lines, level) in all {
                    settings.open(lines, section)
                    if let level {
                        versailles_win_settings_level(Int32(level))
                        settings.settle()
                    }
                    let file = "passing-\(language)-\(light ? "light" : "dark")-\(section.rawValue)-\(name).png"
                    try picture(of: #require(settings.window)).write(to: folder.appendingPathComponent(file))
                }
            }
        }
    }
}
