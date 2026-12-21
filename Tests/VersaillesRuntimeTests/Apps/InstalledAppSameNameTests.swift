import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// "identity is unresolved or ambiguous: <app>" on the real Mac (20/12/2026, build 22:05).
///
/// The catalog held two entries that answered to the same spoken name: the installed app, and a development
/// copy outside the application folders whose Info.plist says "<name> Dev" but whose FILE is also called
/// "<name>.app" (the file name joins the names the matcher accepts). Two matches meant no match, so neither
/// the fast path nor the executor could open the app the person named.
///
/// The names below are the real ones, taken from the catalog the probe read on that Mac.
@Suite("Installed apps with the same name")
struct InstalledAppSameNameTests {
    private static let installed = InstalledApp(
        displayName: "Ardia", bundleID: "com.ardia.browser", path: "/Applications/Ardia.app"
    )
    private static let developmentCopy = InstalledApp(
        displayName: "Ardia Dev", bundleID: "dev.ardia.browser",
        path: "/Users/test/ardia-scratch/app/Ardia.app", alternateNames: ["Ardia"]
    )
    private static let apps = [installed, developmentCopy]

    @Test(arguments: ["Ardia", "ardia", "ARDIA", "  Árdia  "])
    func theExactNameOfTheInstalledAppResolvesDespiteTheCopyWhoseFileNameMatches(_ spoken: String) {
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: "/Users/test")
        #expect(matcher.match(spoken)?.bundleID == "com.ardia.browser", "match \(spoken)")
        // Execution compares written names (the catalog's own), not spoken ones: no accent folding there.
        if spoken.trimmingCharacters(in: .whitespaces).lowercased() == "ardia" {
            #expect(matcher.matchExact(spoken)?.bundleID == "com.ardia.browser", "matchExact \(spoken)")
        }
    }

    @Test func theCopyStillAnswersToItsOwnDisplayName() {
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: "/Users/test")
        #expect(matcher.match("Ardia Dev")?.bundleID == "dev.ardia.browser")
        #expect(matcher.matchExact("Ardia Dev")?.bundleID == "dev.ardia.browser")
    }

    @Test func theSpokenCommandOpensTheInstalledApp() {
        let resolver = InstalledAppResolver(apps: Self.apps)
        #expect(resolver.resolve(command: "abre o Ardia")?.bundleID == "com.ardia.browser")
        #expect(resolver.resolve(command: "open Ardia")?.bundleID == "com.ardia.browser")
        #expect(resolver.resolveApplication(named: "Ardia")?.bundleID == "com.ardia.browser")
        #expect(resolver.resolveExactApplication(named: "Ardia")?.bundleID == "com.ardia.browser")
    }

    @Test func theFastPathOpensItLocallyInsteadOfAskingWhichOne() {
        let engine = FastPathEngine(appResolver: InstalledAppResolver(apps: Self.apps))
        let now = Date()
        for text in ["abre o Ardia", "Abre o Ardia.", "abre o Ardia pra mim", "open Ardia"] {
            let decision = engine.evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                       startedAt: now, updatedAt: now, providerID: "parakeet-local"),
                sessionOpen: true, snapshot: nil, lastActionLine: nil
            )
            #expect(decision.clarification == nil, "\(text)")
            #expect(decision.route == .local, "\(text)")
            #expect(decision.actions == [.openApplication(name: "Ardia")], "\(text)")
        }
    }

    // MARK: - The name that goes on

    @Test func aCopyInABuildFolderDoesNotMakeTheInstalledNameWait() {
        // While the person speaks, "Ardia" is complete: nobody means the copy by the short name.
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: "/Users/test")
        #expect(!matcher.isNameContinued("Ardia"))
        #expect(InstalledAppResolver(apps: Self.apps).isApplicationNameContinued("Ardia") == false)
        #expect(InstalledAppsCatalog(initialApps: Self.apps).isApplicationNameContinued("Ardia") == false)
    }

    @Test func anInstalledAppWhoseNameGoesOnMakesTheShortNameWait() {
        let apps = [
            InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
            InstalledApp(displayName: "Safari Technology Preview", bundleID: "com.apple.SafariTechnologyPreview",
                         path: "/Applications/Safari Technology Preview.app"),
        ]
        let matcher = AppNameMatcher(apps: apps, homeDirectory: "/Users/test")
        #expect(matcher.isNameContinued("Safari"))
        #expect(matcher.isNameContinued("safari technology") )
        #expect(!matcher.isNameContinued("Safari Technology Preview"))
        #expect(InstalledAppsCatalog(initialApps: apps).isApplicationNameContinued("Safari") == true)
    }

    @Test func aNameThatNoInstalledAppStartsWithIsNeverContinued() {
        let matcher = AppNameMatcher(apps: Self.apps, homeDirectory: "/Users/test")
        #expect(!matcher.isNameContinued("Notas"))
        #expect(!matcher.isNameContinued(""))
    }

    @Test func whenOnlyTheCopyExistsItsLongerNameStillMakesTheShortOneWait() {
        // Nothing installed answers to "Ardia" exactly here, so the person may still be saying the copy's name.
        let matcher = AppNameMatcher(apps: [Self.developmentCopy.withoutAlternates], homeDirectory: "/Users/test")
        #expect(matcher.isNameContinued("Ardia"))
    }
}

private extension InstalledApp {
    var withoutAlternates: InstalledApp {
        InstalledApp(displayName: displayName, bundleID: bundleID, path: path)
    }
}
