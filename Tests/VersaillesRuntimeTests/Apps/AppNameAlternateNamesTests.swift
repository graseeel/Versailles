import Foundation
import Testing
@testable import VersaillesRuntime

@Suite("AppNameMatcher alternate names")
struct AppNameAlternateNamesTests {
    private static let apps = [
        InstalledApp(
            displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app",
            alternateNames: ["Notes"]
        ),
        InstalledApp(
            displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculator.app",
            alternateNames: ["Calculator"]
        ),
        InstalledApp(
            displayName: "Fotos", bundleID: "com.apple.Photos", path: "/System/Applications/Photos.app",
            alternateNames: ["Photos"]
        ),
    ]

    @Test func matchesTheSystemLanguageNameAndTheBaseName() {
        let matcher = AppNameMatcher(apps: Self.apps)
        #expect(matcher.match("calculadora")?.bundleID == "com.apple.calculator")
        #expect(matcher.match("Calculator")?.bundleID == "com.apple.calculator")
        #expect(matcher.match("notes")?.bundleID == "com.apple.Notes")
        #expect(matcher.match("notas")?.bundleID == "com.apple.Notes")
        #expect(matcher.match("photos")?.bundleID == "com.apple.Photos")
        #expect(matcher.match("fotos")?.bundleID == "com.apple.Photos")
    }

    @Test func spokenCommandsWorkInBothLanguages() {
        let resolver = InstalledAppResolver(apps: Self.apps)
        #expect(resolver.resolve(command: "abre a Calculadora")?.displayName == "Calculadora")
        #expect(resolver.resolve(command: "open Calculator")?.displayName == "Calculadora")
        #expect(resolver.resolve(command: "open the Photos")?.displayName == "Fotos")
    }

    @Test func resolvedAppAlwaysCarriesTheSystemLanguageName() {
        let resolver = InstalledAppResolver(apps: Self.apps)
        #expect(resolver.resolveApplication(named: "Calculator")?.displayName == "Calculadora")
    }

    @Test func exactLookupAcceptsAnAlternateNameButNotAPrefix() {
        let matcher = AppNameMatcher(apps: Self.apps)
        #expect(matcher.matchExact("Calculator")?.bundleID == "com.apple.calculator")
        #expect(matcher.matchExact("Calc") == nil)
    }

    @Test func aSharedAlternateNameOpensTheFirstInFixedOrder() {
        let apps = [
            InstalledApp(displayName: "Um", bundleID: "a.one", path: "/a/One.app", alternateNames: ["Editor"]),
            InstalledApp(displayName: "Dois", bundleID: "a.two", path: "/a/Two.app", alternateNames: ["Editor"]),
        ]
        let matcher = AppNameMatcher(apps: apps, homeDirectory: "/Users/test")
        // Nothing tells them apart, so the fixed order decides; the apps have different names, so the pill
        // already says which one it was ("Abrindo Um").
        #expect(matcher.match("Editor")?.bundleID == "a.one")
        #expect(matcher.matchExact("Editor")?.bundleID == "a.one")
        #expect(matcher.match("Editor")?.displayName == "Um")
    }

    @Test func aDisplayNameBeatsTheSameWordUsedAsAnAlternateName() {
        let apps = [
            InstalledApp(displayName: "Editor", bundleID: "a.editor", path: "/Users/test/tools/Editor.app"),
            InstalledApp(displayName: "Um", bundleID: "a.one", path: "/Applications/One.app", alternateNames: ["Editor"]),
        ]
        let matcher = AppNameMatcher(apps: apps, homeDirectory: "/Users/test")
        // The name quality is looked at before where the app lives.
        #expect(matcher.match("Editor")?.bundleID == "a.editor")
        #expect(matcher.matchExact("Editor")?.bundleID == "a.editor")
    }

    @Test func catalogEntriesWithoutAlternateNamesStillDecode() throws {
        let legacy = Data(#"{"displayName":"Safari","bundleID":"com.apple.Safari","path":"/Applications/Safari.app"}"#.utf8)
        let app = try JSONDecoder().decode(InstalledApp.self, from: legacy)
        #expect(app.alternateNames.isEmpty)
        let round = try JSONDecoder().decode(InstalledApp.self, from: JSONEncoder().encode(Self.apps[0]))
        #expect(round == Self.apps[0])
    }
}
