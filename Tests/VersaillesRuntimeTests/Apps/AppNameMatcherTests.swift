import Foundation
import Testing
@testable import VersaillesRuntime

private let apps = [
    InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculadora.app"),
    InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
    InstalledApp(displayName: "Safari", bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
    InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app"),
    InstalledApp(displayName: "Figma", bundleID: "com.figma.Desktop", path: "/Applications/Figma.app"),
    InstalledApp(displayName: "Microsoft Word", bundleID: "com.microsoft.Word", path: "/Applications/Microsoft Word.app"),
    InstalledApp(displayName: "Microsoft Excel", bundleID: "com.microsoft.Excel", path: "/Applications/Microsoft Excel.app"),
    InstalledApp(displayName: "WhatsApp", bundleID: "net.whatsapp.WhatsApp", path: "/Applications/WhatsApp.app"),
    InstalledApp(displayName: "Mail", bundleID: "com.apple.mail", path: "/System/Applications/Mail.app"),
    InstalledApp(displayName: "System Settings", bundleID: "com.apple.systempreferences", path: "/System/Applications/System Settings.app"),
]

@Suite("AppNameMatcher")
struct AppNameMatcherTests {
    @Test func ignoresCaseAndAccents() {
        let matcher = AppNameMatcher(apps: apps)
        #expect(matcher.match("CALCULADORA")?.bundleID == "com.apple.calculator")
        #expect(matcher.match("calculadora")?.bundleID == "com.apple.calculator")
        #expect(matcher.match("  fÍgMa  ")?.bundleID == "com.figma.Desktop")
    }

    @Test func acceptsUnambiguousPrefixes() {
        let extendedApps = apps + [
            InstalledApp(displayName: "Xcode", bundleID: "com.apple.dt.Xcode", path: "/Applications/Xcode.app"),
        ]
        let matcher = AppNameMatcher(apps: extendedApps)
        #expect(matcher.match("calc")?.bundleID == "com.apple.calculator")
        #expect(matcher.match("goog")?.bundleID == "com.google.Chrome")
        #expect(matcher.match("arc")?.bundleID == "company.browser.Arc")
        // Minimum prefix length is 2 characters even when the initial letter is unique.
        #expect(matcher.match("f") == nil)
        #expect(matcher.match("fi")?.bundleID == "com.figma.Desktop")
        #expect(matcher.match("x") == nil)
        #expect(matcher.match("xc")?.bundleID == "com.apple.dt.Xcode")
    }

    @Test func acceptsOnlySmallEditErrors() {
        let extendedApps = apps + [
            InstalledApp(displayName: "Xcode", bundleID: "com.apple.dt.Xcode", path: "/Applications/Xcode.app"),
            InstalledApp(displayName: "Spotify", bundleID: "com.spotify.client", path: "/Applications/Spotify.app"),
            InstalledApp(displayName: "Terminal", bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app"),
        ]
        let matcher = AppNameMatcher(apps: extendedApps)
        #expect(matcher.match("safri")?.bundleID == "com.apple.Safari")
        #expect(matcher.match("googel chrome")?.bundleID == "com.google.Chrome")
        #expect(matcher.match("figmma")?.bundleID == "com.figma.Desktop")
        #expect(matcher.match("xyzz") == nil)
        #expect(matcher.match("s") == nil)

        // Queries of length 4...7 allow at most edit distance 1 (reject distance 2).
        #expect(matcher.match("figz") == nil) // len 4, distance 2 to "figma"
        #expect(matcher.match("fxgmz") == nil) // len 5, distance 2 to "figma"
        #expect(matcher.match("safxxi") == nil) // len 6, distance 2 to "safari"
        #expect(matcher.match("spxtifz") == nil) // len 7, distance 2 to "spotify"
        #expect(matcher.match("xxode")?.bundleID == "com.apple.dt.Xcode") // len 5, distance 1

        // Queries of length 8+ allow edit distance 2.
        #expect(matcher.match("txrminzl")?.bundleID == "com.apple.Terminal") // len 8, distance 2
    }

    @Test func resolvesShortAliasTable() {
        let matcher = AppNameMatcher(apps: apps)
        #expect(AppNameMatcher.defaultAliases["chrome"] == "Google Chrome")
        #expect(AppNameMatcher.defaultAliases["zap"] == "WhatsApp")
        #expect(matcher.match("chrome")?.bundleID == "com.google.Chrome")
        #expect(matcher.match("zap")?.bundleID == "net.whatsapp.WhatsApp")
        #expect(matcher.match("ajustes")?.bundleID == "com.apple.systempreferences")
        #expect(matcher.match("correio")?.bundleID == "com.apple.mail")
    }

    @Test func acceptsBundleIdentifier() {
        let matcher = AppNameMatcher(apps: apps)
        #expect(matcher.match("com.apple.Safari")?.displayName == "Safari")
    }

    @Test func explicitAliasNeverFallsBackToAnotherApplication() {
        let work = InstalledApp(displayName: "Work", bundleID: "test.work", path: "/Applications/Work.app")
        let matcher = AppNameMatcher(apps: [work], aliases: ["work": "Microsoft Word"])
        #expect(matcher.match("work") == nil)
    }

    @Test func normalizedBundleIdentifierMatches() {
        let matcher = AppNameMatcher(apps: apps)
        #expect(matcher.match("com apple safari")?.bundleID == "com.apple.Safari")
    }

    @Test func refusesAmbiguousOrMissingMatches() {
        let matcher = AppNameMatcher(apps: apps)
        #expect(matcher.match("microsoft") == nil)
        #expect(matcher.match("not installed") == nil)
        #expect(matcher.match("") == nil)

        let tied = AppNameMatcher(apps: [
            InstalledApp(displayName: "Safari", bundleID: "test.safari", path: "/tmp/Safari.app"),
            InstalledApp(displayName: "Safira", bundleID: "test.safira", path: "/tmp/Safira.app"),
        ])
        #expect(tied.match("safari")?.bundleID == "test.safari")
        #expect(tied.match("safiri") == nil)
    }

    /// product decision (20/12/2026): an installed app is opened without asking. When several answer to one
    /// name the likeliest is taken and the answer says which one it is, instead of refusing every one of them.
    @Test func severalAppsOfOneNameOpenTheLikeliestAndSayWhich() {
        // The same display name in two system folders: a real tie. The fixed order takes the shallower path,
        // and the answer carries the folder, which `matchExact` takes back.
        let exactTie = AppNameMatcher(apps: [
            InstalledApp(displayName: "Notes", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
            InstalledApp(displayName: "Notes", bundleID: "com.example.Notes", path: "/Applications/Notes.app"),
        ], homeDirectory: "/Users/test")
        #expect(exactTie.match("Notes")?.bundleID == "com.example.Notes")
        #expect(exactTie.match("notes")?.displayName == "Notes (/Applications)")
        #expect(exactTie.matchExact("Notes")?.displayName == "Notes (/Applications)")
        #expect(exactTie.matchExact("Notes (/System/Applications)")?.bundleID == "com.apple.Notes")
        #expect(exactTie.matchExact("notes (/applications)")?.bundleID == "com.example.Notes")

        // Accent-folded exact display names are the same name: the same rule.
        let accentTie = AppNameMatcher(apps: [
            InstalledApp(displayName: "Café", bundleID: "com.example.cafe.accent", path: "/Applications/CafeAccent.app"),
            InstalledApp(displayName: "Cafe", bundleID: "com.example.cafe.plain", path: "/Applications/CafePlain.app"),
        ], homeDirectory: "/Users/test")
        #expect(accentTie.match("cafe")?.bundleID == "com.example.cafe.accent")
        // Same folder: the whole path tells them apart.
        #expect(accentTie.match("Café")?.displayName == "Café (/Applications/CafeAccent.app)")
        #expect(accentTie.matchExact("Cafe (/Applications/CafePlain.app)")?.bundleID == "com.example.cafe.plain")

        // One bundle identifier in two places: the one installed properly, with no label (nothing was guessed).
        let bundleTie = AppNameMatcher(apps: [
            InstalledApp(displayName: "Dup", bundleID: "com.example.dup", path: "/Applications/DupA.app"),
            InstalledApp(displayName: "Dup", bundleID: "com.example.dup", path: "/Users/test/Applications/DupB.app"),
        ], homeDirectory: "/Users/test")
        #expect(bundleTie.match("com.example.dup")?.path == "/Applications/DupA.app")
        #expect(bundleTie.matchExact("com.example.dup")?.displayName == "Dup")
    }

    @Test func theInstalledCopyBeatsALooseOneAndNothingIsGuessed() {
        let matcher = AppNameMatcher(apps: [
            InstalledApp(displayName: "Orbit", bundleID: "dev.orbit", path: "/Users/test/Downloads/Orbit.app"),
            InstalledApp(displayName: "Orbit", bundleID: "com.orbit", path: "/Applications/Orbit.app"),
            InstalledApp(displayName: "Orbit", bundleID: "me.orbit", path: "/Users/test/Applications/Orbit.app"),
        ], homeDirectory: "/Users/test")
        // /Applications > ~/Applications > anywhere else, and the answer keeps the plain name.
        #expect(matcher.match("orbit")?.bundleID == "com.orbit")
        #expect(matcher.match("orbit")?.displayName == "Orbit")
        #expect(matcher.matchExact("Orbit")?.bundleID == "com.orbit")
        let withoutSystemCopy = AppNameMatcher(apps: [
            InstalledApp(displayName: "Orbit", bundleID: "dev.orbit", path: "/Users/test/Downloads/Orbit.app"),
            InstalledApp(displayName: "Orbit", bundleID: "me.orbit", path: "/Users/test/Applications/Orbit.app"),
        ], homeDirectory: "/Users/test")
        #expect(withoutSystemCopy.match("orbit")?.bundleID == "me.orbit")
    }

    @Test func tolerantTiersStillRefuseWhatTheyCannotTellApart() {
        // Neither the prefix nor the spelling decides between two different names: the caller (the fast
        // path's similar-sounding list) picks, `match` does not.
        let matcher = AppNameMatcher(apps: [
            InstalledApp(displayName: "Safari", bundleID: "test.safari", path: "/tmp/Safari.app"),
            InstalledApp(displayName: "Safira", bundleID: "test.safira", path: "/tmp/Safira.app"),
        ], homeDirectory: "/Users/test")
        #expect(matcher.match("safiri") == nil)
        #expect(matcher.match("saf") == nil)
    }
}
