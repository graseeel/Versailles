import AppKit
import Foundation
import SwiftUI
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

private struct MentionVoiceStub: InvocationVoiceControlling {
    let events = AsyncStream<VoiceEvent> { _ in }
    let errors = AsyncStream<VersaillesError> { _ in }
    let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
}

private actor MentionCoordinatorRecorder: InvocationTurnCoordinating {
    private(set) var transcripts: [Transcript] = []
    func runTurn(transcript: Transcript) async { transcripts.append(transcript) }
    func interrupt() async {}
}

private struct ContrastSRGB {
    let r: Double
    let g: Double
    let b: Double
    let a: Double

    init(_ hex: Int, alpha: Double = 1) {
        r = Double((hex >> 16) & 0xff) / 255.0
        g = Double((hex >> 8) & 0xff) / 255.0
        b = Double(hex & 0xff) / 255.0
        a = alpha
    }

    init(_ color: Color, scheme: ColorScheme) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        var out = (0.0, 0.0, 0.0, 1.0)
        appearance?.performAsCurrentDrawingAppearance {
            let resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
            out = (Double(r), Double(g), Double(b), Double(a))
        }
        (r, g, b, a) = out
    }

    private init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    func blended(over backdrop: ContrastSRGB) -> ContrastSRGB {
        ContrastSRGB(
            r: r * a + backdrop.r * (1 - a),
            g: g * a + backdrop.g * (1 - a),
            b: b * a + backdrop.b * (1 - a),
            a: 1
        )
    }

    private static func linearize(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    var luminance: Double {
        0.2126 * Self.linearize(r) + 0.7152 * Self.linearize(g) + 0.0722 * Self.linearize(b)
    }

    func contrastRatio(against other: ContrastSRGB) -> Double {
        let l1 = max(luminance, other.luminance)
        let l2 = min(luminance, other.luminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }
}

@Suite("InvocationMention")
@MainActor
struct InvocationMentionTests {
    private func sampleCatalog() -> InstalledAppsCatalog {
        InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ajustes do Sistema", bundleID: "com.apple.systempreferences", path: "/System/Applications/System Settings.app", alternateNames: ["System Settings"]),
            InstalledApp(displayName: "Ardia", bundleID: "com.ardia.app", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app", alternateNames: ["Calculator"]),
            InstalledApp(displayName: "Calendário", bundleID: "com.apple.iCal", path: "/System/Applications/Calendar.app", alternateNames: ["Calendar"]),
            InstalledApp(displayName: "Fotos", bundleID: "com.apple.Photos", path: "/System/Applications/Photos.app", alternateNames: ["Photos"]),
            InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
            InstalledApp(displayName: "Música", bundleID: "com.apple.Music", path: "/System/Applications/Music.app", alternateNames: ["Music"]),
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
        ])
    }

    @Test func typingWithoutAtNeverTouchesCatalog() {
        let model = InvocationPanelModel(installedApplications: sampleCatalog())
        model.draft = "abre a calculadora"
        #expect(!model.isMentionPickerOpen)
        #expect(model.mentionSuggestions.isEmpty)
        #expect(model.catalogLookupCountForTesting == 0)

        // Slash is reserved for future actions and never opens the app picker.
        model.draft = "/resumo"
        #expect(!model.isMentionPickerOpen)
        #expect(model.catalogLookupCountForTesting == 0)
    }

    @Test func typingAtShowsUpToSixAppsAndFiltersCaseAndAccentInsensitively() {
        let model = InvocationPanelModel(installedApplications: sampleCatalog())

        model.draft = "abre @"
        #expect(model.isMentionPickerOpen)
        #expect(model.mentionSuggestions.count == 6)

        model.draft = "abre @calc"
        #expect(model.mentionSuggestions.map(\.displayName) == ["Calculadora"])

        model.draft = "abre @MÚS"
        #expect(model.mentionSuggestions.map(\.displayName) == ["Música"])

        model.draft = "abre @mus"
        #expect(model.mentionSuggestions.map(\.displayName) == ["Música"])
    }

    @Test func arrowsNavigateConfirmTurnsIntoMentionAndBackspaceDeletesWholeMention() {
        let model = InvocationPanelModel(installedApplications: sampleCatalog())
        model.draft = "abre @"
        #expect(model.selectedMentionIndex == 0)

        model.moveMentionSelection(delta: 1)
        #expect(model.selectedMentionIndex == 1)
        #expect(model.mentionSuggestions[1].displayName == "Ardia")

        model.moveMentionSelection(delta: -2)
        #expect(model.selectedMentionIndex == 5)

        model.moveMentionSelection(delta: 2)
        #expect(model.selectedMentionIndex == 1)

        let chosen = model.confirmSelectedMention()
        #expect(chosen?.bundleID == "com.ardia.app")
        #expect(!model.isMentionPickerOpen)
        #expect(model.draft == "abre @Ardia")
        #expect(model.mentionedApplications == [MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")])

        // Single backspace removes the entire inline mention.
        _ = model.deleteBackwardProgrammatically()
        #expect(model.draft == "abre ")
        #expect(model.mentionedApplications.isEmpty)
    }

    @Test func escapeClosesMentionListWithoutClosingPanelAndSecondEscapeClosesPanel() {
        let model = InvocationPanelModel(installedApplications: sampleCatalog())
        let coordinator = MentionCoordinatorRecorder()
        let controller = InvocationPanelController(
            model: model,
            voice: MentionVoiceStub(),
            coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {},
            dismiss: {},
            announce: { _ in }
        )

        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre @ard"
        #expect(model.isMentionPickerOpen)
        #expect(controller.isActive)

        // First Escape dismisses the list only; panel remains open.
        controller.escapePressed()
        #expect(!model.isMentionPickerOpen)
        #expect(controller.isActive)
        #expect(model.phase == .typing)

        // Continuing to type in the same dismissed @ token does not immediately reopen the list.
        model.draft = "abre @ardi"
        #expect(!model.isMentionPickerOpen)

        // Second Escape closes the panel.
        controller.escapePressed()
        #expect(!controller.isActive)
        #expect(model.phase == .hidden)
    }

    @Test func submittingWithMentionPassesStructuredApplicationToCoordinator() async {
        let model = InvocationPanelModel(installedApplications: sampleCatalog())
        let coordinator = MentionCoordinatorRecorder()
        let controller = InvocationPanelController(
            model: model,
            voice: MentionVoiceStub(),
            coordinator: coordinator,
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {},
            dismiss: {},
            announce: { _ in }
        )

        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre @ard"
        #expect(model.confirmSelectedMention()?.displayName == "Ardia")
        model.submit()

        for _ in 0..<30 { await Task.yield() }

        let transcripts = await coordinator.transcripts
        #expect(transcripts.count == 1)
        #expect(transcripts.first?.text == "abre @Ardia")
        #expect(transcripts.first?.mentionedApplications == [
            MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")
        ])
        #expect(model.phase == .hidden)
    }

    @Test(arguments: PillTheme.allCases, [ColorScheme.light, ColorScheme.dark])
    func mentionPillAndSelectedRowMeetWCAGAAContrast(theme: PillTheme, scheme: ColorScheme) {
        for opaque in [false, true] {
            let palette = DobraPalette(theme: theme, colorScheme: scheme, opaque: opaque, increasedContrast: false)
            let backgrounds: [ContrastSRGB] = switch theme {
            case .dark:
                [
                    ContrastSRGB(0x142449, alpha: opaque ? 1.0 : 0.90).blended(over: ContrastSRGB(0xffffff)),
                    ContrastSRGB(0x060b1c, alpha: opaque ? 1.0 : 0.96).blended(over: ContrastSRGB(0x000000)),
                ]
            case .light:
                [
                    ContrastSRGB(0xe3e9f3, alpha: opaque ? 1.0 : 0.84).blended(over: ContrastSRGB(0x000000)),
                    ContrastSRGB(0xf4f7fb, alpha: opaque ? 1.0 : 0.84).blended(over: ContrastSRGB(0xffffff)),
                ]
            case .liquidGlass:
                [ContrastSRGB(scheme == .dark ? (opaque ? 0x1b202b : 0x222936) : (opaque ? 0xf0f2f7 : 0xe4eaf4))]
            }

            let pillBG = ContrastSRGB(palette.mentionPillBackground, scheme: scheme)
            let pillFG = ContrastSRGB(palette.mentionPillText, scheme: scheme)
            let rowBG = ContrastSRGB(palette.mentionRowSelectedFill, scheme: scheme)
            let rowFG = ContrastSRGB(palette.primaryText, scheme: scheme)

            for bg in backgrounds {
                let effectivePillBG = pillBG.blended(over: bg)
                #expect(
                    pillFG.blended(over: effectivePillBG).contrastRatio(against: effectivePillBG) >= 4.5,
                    "mentionPill contrast too low for \(theme)/\(scheme)/opaque=\(opaque)"
                )
                let effectiveRowBG = rowBG.blended(over: bg)
                #expect(
                    rowFG.blended(over: effectiveRowBG).contrastRatio(against: effectiveRowBG) >= 4.5,
                    "mentionRowSelected contrast too low for \(theme)/\(scheme)/opaque=\(opaque)"
                )
            }
        }
    }

    @Test(arguments: [PillTheme.dark, .light])
    func mentionPillImageRendersAcrossAllThemes(theme: PillTheme) {
        let scheme: ColorScheme = theme == .light ? .light : .dark
        let palette = DobraPalette(theme: theme, colorScheme: scheme, opaque: false, increasedContrast: false)
        let mention = MentionedApplication(bundleID: "com.apple.calculator", displayName: "Calculadora")
        let icon = NSWorkspace.shared.icon(forFile: "/System/Applications/Calculator.app")
        let rendered = MentionPillImageRenderer.makeImage(
            mention: mention,
            icon: icon,
            palette: palette,
            colorScheme: scheme
        )
        #expect(rendered.size.width > 60)
        #expect(rendered.size.height == 22)
    }

    @Test func mentionStringsFollowPreferredLanguage() {
        #expect(MentionPanelStrings.applicationsHeader(preferredLanguages: ["pt-BR"]) == "Aplicativos")
        #expect(MentionPanelStrings.applicationsHeader(preferredLanguages: ["en-US"]) == "Applications")
        #expect(MentionPanelStrings.noApplicationsFound(preferredLanguages: ["pt-BR"]) == "Nenhum aplicativo encontrado")
        #expect(MentionPanelStrings.noApplicationsFound(preferredLanguages: ["en-US"]) == "No apps found")
    }

    private func findTextView(in view: NSView) -> NSTextView? {
        if let tv = view as? NSTextView { return tv }
        for sub in view.subviews {
            if let found = findTextView(in: sub) { return found }
        }
        return nil
    }

    @Test func emptyEditorFitsLocalizedPlaceholderInEveryTheme() throws {
        _ = NSApplication.shared
        let model = InvocationPanelModel()
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        for theme in [PillTheme.liquidGlass, .dark, .light] {
            let host = NSHostingView(rootView: InvocationPanel(model: model, initiallySettled: true)
                .environment(\.pillThemeOverride, theme))
            host.frame = NSRect(x: 0, y: 0, width: 510, height: 540)
            host.layoutSubtreeIfNeeded()
            let view = try #require(findTextView(in: host))
            let scroll = try #require(view.enclosingScrollView)
            let font = try #require(view.font)
            let inset = view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 0)
            for language in ["pt-BR", "en-US"] {
                let prompt = MentionPanelStrings.fieldPlaceholder(preferredLanguages: [language])
                let width = ceil((prompt as NSString).size(withAttributes: [.font: font]).width) + 2 * inset
                #expect(view.minSize.width >= width)
                #expect(min(view.bounds.width, scroll.contentSize.width) >= width)
            }
        }
    }

    @Test func liveTextViewEmbedsMentionAttachmentAndDeletesAtomicallyOnBackspace() throws {
        _ = NSApplication.shared
        let model = InvocationPanelModel(installedApplications: sampleCatalog())
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)

        let host = NSHostingView(rootView: InvocationPanel(model: model, initiallySettled: true))
        host.frame = NSRect(x: 0, y: 0, width: 510, height: 540)
        host.layoutSubtreeIfNeeded()

        let textView = try #require(findTextView(in: host))
        textView.insertText("abre @ard", replacementRange: NSRange(location: 0, length: 0))
        #expect(model.isMentionPickerOpen)
        #expect(model.mentionSuggestions.first?.displayName == "Ardia")

        // Tab confirms the highlighted app into an inline NSTextAttachment pill.
        let handledTab = textView.delegate?.textView?(textView, doCommandBy: #selector(NSResponder.insertTab(_:))) ?? false
        #expect(handledTab)
        #expect(!model.isMentionPickerOpen)
        #expect(model.draft == "abre @Ardia")
        #expect(model.mentionedApplications == [MentionedApplication(bundleID: "com.ardia.app", displayName: "Ardia")])

        // Force SwiftUI to flush the programmatic attachment update into NSTextView.
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()

        let storage = try #require(textView.textStorage)
        var attachments: [AppMentionAttachment] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length), options: []) { value, _, _ in
            if let attachment = value as? AppMentionAttachment {
                attachments.append(attachment)
            }
        }
        #expect(attachments.count == 1)
        #expect(attachments.first?.mention.bundleID == "com.ardia.app")
        #expect(textView.accessibilityValue() == "abre @Ardia")

        // Single real AppKit Backspace deletes the entire mention pill atomically.
        textView.deleteBackward(nil)
        #expect(model.mentionedApplications.isEmpty)
        #expect(model.draft == "abre ")
    }
}
