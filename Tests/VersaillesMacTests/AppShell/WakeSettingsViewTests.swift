import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@MainActor
struct WakeSettingsViewTests {
    private let suite = "Versailles.WakeSettingsViewTests." + UUID().uuidString

    @Test func invalidEditShowsTheProblemAndKeepsThePreviousPhraseUntilCorrected() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var editor = WakeSettingsEditor(store: store, preferredLanguages: ["pt-BR"])
        let id = try #require(editor.rows.last?.id)
        editor.edit(id, text: "Vérsailles!")
        #expect(editor.problem(for: id) == .duplicate)
        editor.commitPhrases()
        editor.settings.isEnabled = true
        #expect(WakeSettings.load(from: store).phrases == ["Versailles", "Oi Versailles"])
        editor.edit(id, text: "  Olá   Versailles ")
        #expect(editor.problem(for: id) == nil)
        editor.commitPhrases()
        #expect(WakeSettings.load(from: store).phrases == ["Versailles", "Olá Versailles"])
    }

    @Test func addingAndRemovingRowsPreservesOrderAndRestoresSystemSuggestions() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var editor = WakeSettingsEditor(store: store, preferredLanguages: ["en-US"])
        let first = try #require(editor.rows.first?.id)
        let newID = editor.add()
        let added = try #require(newID)
        #expect(editor.problem(for: added) == .empty)
        editor.edit(added, text: "Hello Versailles")
        editor.remove(first)
        editor.commitPhrases()
        #expect(WakeSettings.load(from: store).phrases == ["Hey Versailles", "Hello Versailles"])
        for _ in editor.rows.count..<WakeSettings.maximumPhrases { _ = editor.add() }
        let overflow = editor.add()
        #expect(overflow == nil)
        for row in editor.rows { editor.remove(row.id) }
        #expect(WakeSettings.load(from: store).phrases.isEmpty)
        editor.restore()
        #expect(WakeSettings.load(from: store).phrases == ["Versailles", "Hey Versailles"])
    }

    @Test func aFormOfTheNameAcceptedInTheTestIsOneMorePhrase() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var editor = WakeSettingsEditor(store: store, preferredLanguages: ["pt-BR"])
        editor.accept("Versurras")
        #expect(WakeSettings.load(from: store).phrases == ["Versailles", "Oi Versailles", "Versurras"])
        #expect(editor.rows.last?.text == "Versurras")
    }

    /// The dictionaries of the Mac, without case: "Verdade" at the start of a sentence is still a word.
    @Test func aWordOfTheLanguageIsOrdinary() {
        for word in ["Verdade", "vestido", "verses"] { #expect(OrdinaryWords.contains(word), "\(word)") }
        for word in ["Versales", "Versurras"] { #expect(!OrdinaryWords.contains(word), "\(word)") }
    }

    @Test func removingAConflictSavesTheNowValidDraft() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var editor = WakeSettingsEditor(store: store, preferredLanguages: ["en"])
        let first = try #require(editor.rows.first?.id)
        let last = try #require(editor.rows.last?.id)
        editor.edit(first, text: "Hey Versailles")
        editor.commitPhrases()
        #expect(editor.problem(for: first) == .duplicate)
        editor.remove(last)
        #expect(editor.problem(for: first) == nil)
        #expect(WakeSettings.load(from: store).phrases == ["Hey Versailles"])
    }

    @Test func secondsAreBoundedOnCommitAndInvalidInputRevertsToTheSavedValue() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        var editor = WakeSettingsEditor(store: store)
        #expect(!editor.settings.isEnabled)
        #expect(editor.settings.followUpEnabled)
        #expect(editor.seconds == "60")
        #expect(editor.settings.sensitivity == .balanced)
        #expect(store.object(forKey: WakeSettings.enabledKey) == nil)
        for (input, expected) in [("5", 10), ("330", 300), (" 42 ", 42), ("", 42), ("abc", 42)] {
            editor.seconds = input
            editor.commitSeconds()
            #expect(editor.seconds == String(expected))
            #expect(WakeSettings.load(from: store).followUpSeconds == expected)
        }
        editor.settings.followUpEnabled = false
        editor.settings.sensitivity = .lenient
        let reopened = WakeSettingsEditor(store: store)
        #expect(!reopened.settings.followUpEnabled)
        #expect(reopened.settings.sensitivity == .lenient)
    }

    @Test func rendersAtMinimumSettingsWidthInBothAppearances() throws {
        let store = try #require(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        for language in ["pt-BR", "en"] {
            store.removePersistentDomain(forName: suite)
            var editor = WakeSettingsEditor(store: store, preferredLanguages: [language])
            for state in ["off", "on", "error"] {
                editor.settings.isEnabled = state != "off"
                if state == "error" {
                    let id = try #require(editor.rows.last?.id)
                    editor.edit(id, text: "ok")
                    #expect(editor.problem(for: id) == .noNameWord)
                }
                for scheme in [ColorScheme.light, .dark] {
                    let view = WakeSettingsView(editor: editor)
                        .buttonStyle(SetupButtonStyle())
                        .toggleStyle(SetupSwitch())
                        .textFieldStyle(SetupFieldStyle())
                        .tint(Color.setupAccent)
                        .frame(width: 548)
                        .padding(24)
                        .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                    host.frame.size = host.fittingSize
                    host.layoutSubtreeIfNeeded()
                    #expect(host.bounds.width == 596)
                    #expect(host.bounds.height > 300 && host.bounds.height < 700)
                    if let path = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] {
                        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                        host.cacheDisplay(in: host.bounds, to: rep)
                        let url = URL(fileURLWithPath: path)
                            .appendingPathComponent("wake-\(language)-\(state)-\(scheme).png")
                        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
                    }
                }
            }
        }
    }
}

extension WakeSettingsViewTests {
    /// The section off, on, and on without being able to listen, with both appearances side by side.
    @Test func theReasonItCannotListenShowsOnlyWithTheSwitchOn() throws {
        let store = try #require(UserDefaults(suiteName: "Versailles.WakeSettingsReason." + UUID().uuidString))
        // Drawing holds the main thread, which the timing tests beside this one need: only when images are asked for.
        let folder = ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"]
        var heights: [String: CGFloat] = [:]
        for (name, enabled, reason) in [("ajustes-desligado", false, nil), ("ajustes-ligado", true, nil),
                                        ("ajustes-desligado-com-motivo", false, WakeUnavailability.microphonePermission),
                                        ("ajustes-sem-microfone", true, .microphonePermission)] {
            var editor = WakeSettingsEditor(store: store, preferredLanguages: ["pt-BR"])
            editor.settings.isEnabled = enabled
            let status = WakeStatusModel()
            status.unavailability = reason
            // One image per appearance: AppKit's fields take theirs from the window, not from SwiftUI.
            var images: [NSBitmapImageRep] = []
            for scheme in folder == nil ? [ColorScheme.light] : [.light, .dark] {
                let view = WakeSettingsView(editor: editor, status: status)
                    .buttonStyle(SetupButtonStyle()).toggleStyle(SetupSwitch()).textFieldStyle(SetupFieldStyle())
                    .tint(Color.setupAccent).frame(width: 548).padding(24)
                    .background(scheme == .dark ? Color(dobra: 0x222328) : Color(dobra: 0xfbf9f5))
                    .environment(\.colorScheme, scheme)
                let host = NSHostingView(rootView: view)
                host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                heights[name] = host.bounds.height
                guard folder != nil else { continue }
                let rep = try #require(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width) * 2, pixelsHigh: Int(host.bounds.height) * 2,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                rep.size = host.bounds.size
                host.cacheDisplay(in: host.bounds, to: rep)
                images.append(rep)
            }
            guard let folder else { continue }
            let pair = HStack(spacing: 0) {
                ForEach(images, id: \.self) { rep in
                    if let image = rep.cgImage { Image(decorative: image, scale: 2) }
                }
            }
            let renderer = ImageRenderer(content: pair)
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            try #require(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
        }
        let on = try #require(heights["ajustes-ligado"]), warned = try #require(heights["ajustes-sem-microfone"])
        #expect(warned > on)
        #expect(heights["ajustes-desligado"] == heights["ajustes-desligado-com-motivo"])
    }
}
