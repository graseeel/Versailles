import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("InstalledAppResolver")
struct InstalledAppResolverTests {
    private let resolver = InstalledAppResolver(apps: [
        InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculadora.app"),
        InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app"),
    ])

    @Test func resolvesOpenCommandsLocally() {
        #expect(resolver.resolve(command: "abre o chrome")?.bundleID == "com.google.Chrome")
        #expect(resolver.resolve(command: "Versailles, pode abrir a Calculadora")?.bundleID == "com.apple.calculator")
        #expect(resolver.resolve(command: "open Arc")?.bundleID == "company.browser.Arc")
        #expect(resolver.resolve(command: "vai para o chrome")?.bundleID == "com.google.Chrome")
    }

    @Test func resolvesBareApplicationNames() {
        #expect(resolver.resolve(name: "chrome")?.displayName == "Google Chrome")
        #expect(resolver.resolve(name: "com.apple.calculator")?.displayName == "Calculadora")
    }

    @Test func rejectsUnknownNamesAndOtherCommands() {
        #expect(resolver.resolve(command: "abre o aplicativo inexistente") == nil)
        #expect(resolver.resolve(command: "digita chrome") == nil)
        #expect(resolver.resolve(command: "não abre o chrome") == nil)
        #expect(resolver.resolve(command: "abre") == nil)
    }
}
