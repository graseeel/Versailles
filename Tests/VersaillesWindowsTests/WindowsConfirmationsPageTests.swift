import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

/// The rule of each line is the Mac's, and its tests run here too (`ConfirmationSettingsTests`): these are of what the page makes of it.
@Suite struct WindowsConfirmationsPageTests {
    private static func line(_ id: String, _ bench: Bench) async -> SettingsLine? { await bench.settings.confirmationsPage.first { $0.id == id } }

    /// Anybody near the computer can speak to it: what is sent without the shortcut asks, until the person says otherwise.
    @Test func theLineAboutTheShortcutIsBelowTheOneItNarrowsAndIsSaved() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let ids = await bench.settings.confirmationsPage.compactMap(\.id), place = try #require(ids.firstIndex(of: "confirm.sendOrPublish"))
        #expect(ids[place + 1] == "confirm.withoutShortcut")
        #expect(await Self.line("confirm.withoutShortcut", bench) == .toggle("confirm.withoutShortcut", true))
        await bench.take("confirm.withoutShortcut\t0")
        #expect(await Self.line("confirm.withoutShortcut", bench) == .toggle("confirm.withoutShortcut", false))
        #expect(!UserDefaultsConfirmationPreferencesStore(defaults: bench.defaults).load().asksWhenSaidWithoutShortcut, "what the gate reads")
    }

    @Test(arguments: [true, false]) func askingBeforeEverySendHoldsTheLineBelow(_ chosen: Bool) async throws {
        let bench = try Bench()
        defer { bench.end() }
        await bench.take("confirm.withoutShortcut\t\(chosen ? 1 : 0)")
        let before = await bench.settings.confirmationsPage
        await bench.take("confirm.sendOrPublish\t1")
        #expect(await Self.line("confirm.withoutShortcut", bench) == .toggle("confirm.withoutShortcut", true, enabled: false))
        let words = OnboardingLocale.ptBR
        #expect(await bench.settings.confirmationsPage.contains(
            .row(ConfirmationPreferencesStrings.withoutShortcutTitle(locale: words), ConfirmationPreferencesStrings.withoutShortcutDetails(isCovered: true, locale: words))),
            "and says why it is off")
        // A click that was already on its way.
        await bench.take("confirm.withoutShortcut\t0", "confirm.sendOrPublish\t0")
        #expect(await bench.settings.confirmationsPage == before, "what the person had chosen for it is still there")
    }

    @Test func thereIsSomethingToRestoreOnlyWhenAChoiceIsNotTheFactoryOne() async throws {
        let bench = try Bench()
        defer { bench.end() }
        func canRestore() async -> Bool { await Self.line("confirm.restore", bench) == .button("confirm.restore", "Restaurar padrão", .link) }
        #expect(await Self.line("confirm.restore", bench) == .button("confirm.restore", "Restaurar padrão", .link, enabled: false))
        for change in ["confirm.payOrBuy\t1", "confirm.deletePermanently\t0", "confirm.withoutShortcut\t0"] {
            await bench.take(change)
            #expect(await canRestore(), "\(change)")
            await bench.take("confirm.restore")
            #expect(await !canRestore(), "\(change)")
        }
        await bench.take("confirm.payOrBuy\t1", "confirm.payOrBuy\t0")
        #expect(await !canRestore(), "put back by hand")
    }
}
