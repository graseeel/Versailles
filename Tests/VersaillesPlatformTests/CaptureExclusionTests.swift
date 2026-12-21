import Testing
import VersaillesCore
import VersaillesPlatform

@Suite("Whose windows a picture leaves out")
struct CaptureExclusionTests {
    @Test(arguments: [
        ("com.1password.1password", "1Password", true, true), ("com.apple.Passwords", "Senhas", true, true),
        (nil, "Bitwarden", true, true), ("com.example.agent", "Agent", true, false), ("com.apple.Safari", "Safari", false, false),
    ] as [(String?, String, Bool, Bool)])
    func passwordManagersAlwaysAndOwnWindowsWhenAsked(bundle: String?, name: String, out: Bool, outWhenOwnAreKept: Bool) {
        func leavesOut(_ excludeOwn: Bool) -> Bool {
            CaptureExclusion.leavesOut(processID: 20, bundleIdentifier: bundle, name: name, ownProcessID: 1,
                                       ownBundleIdentifier: "com.example.agent", excludeOwnWindows: excludeOwn)
        }
        #expect(leavesOut(true) == out)
        #expect(leavesOut(false) == outWhenOwnAreKept)
    }

    @Test func anotherCopyOfTheSameProcessIsOwn() {
        #expect(CaptureExclusion.leavesOut(processID: 1, bundleIdentifier: nil, name: nil, ownProcessID: 1,
                                           ownBundleIdentifier: nil, excludeOwnWindows: true))
        #expect(!CaptureExclusion.leavesOut(processID: 2, bundleIdentifier: nil, name: nil, ownProcessID: 1,
                                            ownBundleIdentifier: nil, excludeOwnWindows: true))
    }
}
