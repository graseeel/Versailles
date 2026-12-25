import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Windows tab search pieces")
struct WindowsTabSearchTests {
    private let app = AppRef(bundleID: "test.browser", name: "Browser", pid: 42)

    private func item(_ title: String) -> WindowsMenuCommand.Item {
        WindowsMenuCommand.Item(title: title, enabled: true, command: 1, accelerator: nil, items: [])
    }

    @Test func openTabsFollowsTheSearchCommandInAnyLanguage() async {
        for command in TabSearch.titles {
            let menus = [WindowsMenuCommand.Menu(title: "Guia", items: [item("Duplicar"), item(command + "…"), item(""), item("Receitas"), item("Clube")])]
            let tabs = WindowsOpenTabs(read: { _ in menus })
            let titles = await tabs.openTabs(of: app, within: .seconds(1))
            #expect(titles == ["Receitas", "Clube"], "\(command)")
        }
    }

    @Test func openTabsDoesNothingWithoutTheCommandOrTime() async {
        let menus = [WindowsMenuCommand.Menu(title: "Guia", items: [item("Buscar na página"), item("Receitas")])]
        let tabs = WindowsOpenTabs(read: { _ in menus })
        #expect(await tabs.openTabs(of: app, within: .seconds(1)).isEmpty)
        #expect(await tabs.openTabs(of: app, within: .zero).isEmpty)
    }

    @Test func focusCarriesTheAXNamesAndPageMark() {
        let element = ScreenElement(id: ElementID(rawValue: "field"), role: .textField, rawRole: "AXTextField",
                                    title: "Pesquisar guias", placeholder: "Buscar", help: nil)
        let focus = WindowsTabSearchSurface.focus(element, inPage: true)
        #expect(focus.id == "field")
        #expect(focus.rawRole == "AXTextField")
        #expect(focus.names == ["Pesquisar guias", "Buscar"])
        #expect(focus.isInPage)
        #expect(focus.names.contains { $0.localizedCaseInsensitiveContains("Pesquisar") })
    }
}
