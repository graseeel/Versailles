import Foundation
import Testing
@testable import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
@testable import VersaillesWindows

/// What the pages asked of the rest of the app, in order.
private final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func note(_ what: String) { lock.withLock { all.append(what) } }
    func take() -> [String] { lock.withLock { defer { all = [] }; return all } }
}

/// Settings that save apart from the person's.
private struct Bench {
    let suite = "ajustes-\(UUID().uuidString)"
    let asked = Asked()
    let settings: WindowsSettings
    var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    init(languages: [String] = ["pt-BR"], _ change: (inout WindowsSettings.Outside) -> Void = { _ in }) {
        var outside = WindowsSettings.Outside()
        outside.open = { [asked] description, section in asked.note("open \(section?.rawValue ?? "-") \(description.contains("\nnote\tBoas-vindas"))") }
        outside.setTheme = { [asked] in asked.note("theme \($0.rawValue)") }
        change(&outside)
        settings = WindowsSettings(outside: outside, settings: suite, languages: languages)
    }

    func end() { defaults.removePersistentDomain(forName: suite) }
}

private extension SettingsLine {
    var id: String? {
        switch self {
        case let .toggle(id, _), let .option(id, _, _, _, _, _, _, _), let .list(id, _, _, _), let .text(id, _, _, _), let .secret(id, _, _),
             let .button(id, _, _), let .recorder(id, _, _): id
        default: nil
        }
    }

    /// What the person could change it to.
    var another: String? {
        switch self {
        case let .toggle(_, on): on ? "0" : "1"
        case let .option(_, value, on, _, _, _, _, _): on ? nil : value
        case let .list(_, value, _, choices): choices.first { $0.value != value }?.value
        case .text: "Exemplo"
        default: nil
        }
    }
}

@Suite struct WindowsSettingsTests {
    @Test(arguments: ["pt-BR", "en-US"]) func theSectionsAreTheOnesOfTheMacWithTheTextsOfWindows(_ language: String) async {
        let bench = Bench(languages: [language])
        defer { bench.end() }
        let lines = await bench.settings.lines
        #expect(lines.compactMap { if case let .page(section, _, _) = $0 { section } else { nil } } == SettingsSection.allCases)
        let texts = SettingsLine.encode(lines).replacingOccurrences(of: "Português", with: "")
        for word in ["Mac", "Cmd", "Safari", "Finder", "Ajustes", "System Settings", "Trash", "app Senhas"] { #expect(!texts.contains(word), "\(word)") }
        #expect(texts.contains { "ãçéêíóõú".contains($0) } == (language == "pt-BR"), "a text is in one language only")
    }

    /// What the app reads, by the control that changes it. A new control has to come in here.
    private static let read: [String: @Sendable (UserDefaults) -> String] = {
        var read: [String: @Sendable (UserDefaults) -> String] = [
            "typing": { TypingSettings.load(from: $0).mode.rawValue },
            "visibility": { ActionVisibilitySettings.load(from: $0).visibility.rawValue },
            "theme": { PillThemeSettings.load(from: $0).theme.rawValue },
            "privacy.history": { PrivacySettings.isUsingBrowserHistory(in: $0) ? "1" : "0" },
        ]
        for category in ConfirmationCategory.allCases {
            read["confirm.\(category.rawValue)"] = { UserDefaultsConfirmationPreferencesStore(defaults: $0).load().asks(before: category) ? "1" : "0" }
        }
        return read
    }()

    @Test func eachControlChangesWhatTheAppReadsAndNothingElse() async throws {
        let bench = Bench()
        defer { bench.end() }
        for line in await bench.settings.lines {
            guard let id = line.id, let value = line.another else { continue }
            #expect(Self.read[id] != nil, "\(id) is not in the table")
            let (before, had) = (await bench.settings.lines, Self.read.mapValues { $0(bench.defaults) })
            await bench.settings.take("\(id)\t\(value)")
            let (after, has) = (await bench.settings.lines, Self.read.mapValues { $0(bench.defaults) })
            #expect(has == had.merging([id: value]) { $1 }, "\(id)")
            #expect(before.count == after.count && zip(before, after).allSatisfy { $0 == $1 || $0.id == id }, "\(id)")
        }
    }

    @Test func restoringPutsTheQuestionsBack() async {
        let bench = Bench()
        defer { bench.end() }
        let factory = await bench.settings.lines
        await bench.settings.take("confirm.payOrBuy\t1")
        await bench.settings.take("confirm.deletePermanently\t0")
        #expect(await bench.settings.lines != factory)
        await bench.settings.take("confirm.restore\t")
        #expect(await bench.settings.lines == factory)
    }

    @Test func whatTheWindowDoesNotKnowChangesNothing() async {
        let bench = Bench()
        defer { bench.end() }
        let before = await bench.settings.lines
        for change in ["", "typing", "typing\tslow", "theme\tblue", "confirm.everything\t1", "nothing\t1"] { await bench.settings.take(change) }
        #expect(await bench.settings.lines == before)
    }

    @Test func whatThisComputerSaysIsReadWhenTheWindowComesBack() async {
        let microphone = Asked()
        let bench = Bench {
            $0.microphone = { microphone.take().isEmpty ? .granted : .denied }
            $0.computer = { HardwareInfo(chip: "Chip de exemplo", architecture: "x86_64", physicalMemoryBytes: 34_250_000_000, hasNeuralEngine: false,
                                         osName: "Windows", osVersion: OSVersion(major: 10, minor: 0, patch: 26_100)) }
            $0.version = "9.8.7"
        }
        defer { bench.end() }
        #expect(await bench.settings.lines.contains(.status(.plain, "Nenhum microfone encontrado")))
        await bench.settings.show(welcome: false)
        let lines = await bench.settings.lines
        #expect(lines.filter { $0 == .status(.ok, "Liberado") }.count == 2)
        #expect(lines.contains(.row("Este computador", "Chip de exemplo, 32 GB, Windows 11")))
        #expect(lines.contains(.row("Versailles", "Versão 9.8.7")))
        microphone.note("the person blocked it")
        await bench.settings.take("window.activated\t")
        #expect(await bench.settings.lines.contains(.status(.bad, "Bloqueado")))
    }

    @Test func theVersionIsTheOneBesideTheProgram() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versão-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("Versailles.exe")
        #expect(WindowsSettings.installedVersion(beside: program) == nil)
        try Data("9.8.7\r\n".utf8).write(to: folder.appendingPathComponent("version.txt"))
        #expect(WindowsSettings.installedVersion(beside: program) == "9.8.7")
    }

    @Test func theWelcomeIsThereUntilTheWindowCloses() async {
        let bench = Bench()
        defer { bench.end() }
        await bench.settings.show(welcome: false)
        await bench.settings.take("general.welcome\t")
        await bench.settings.show(welcome: false)
        await bench.settings.take("window.closed\t")
        await bench.settings.show(welcome: false)
        #expect(bench.asked.take() == ["open - false", "open providers true", "open - true", "open - false"])
    }

    @Test func changesAreHeardInTheOrderOfTheClicks() async {
        let (updates, update) = AsyncStream<Void>.makeStream()
        let bench = Bench { $0.update = { _ in update.yield() } }
        defer { bench.end() }
        let clicks = (0..<30).map { PillTheme.allCases[$0 % PillTheme.allCases.count].rawValue }
        for theme in clicks { bench.settings.heard("theme\t\(theme)") }
        var left = clicks.count
        for await _ in updates { left -= 1; if left == 0 { break } }
        #expect(bench.asked.take() == clicks.map { "theme \($0)" })
    }
}
