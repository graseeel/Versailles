import Foundation
import Testing
@testable import VersaillesRuntime

/// The catalog only holds apps the person opens (L1): "abre o System" must not ask about SystemIntents or
/// SystemUIServer.
@Suite("InstalledAppEligibility")
struct InstalledAppEligibilityTests {
    private func plist(_ xml: String) throws -> [String: Any] {
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(xml)</dict></plist>
        """.utf8)
        return try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
    }

    @Test("A flag written as a string is on, as the system's own helpers write it")
    func stringFlagsAreRead() throws {
        // SystemUIServer: `<key>LSUIElement</key><string>1</string>`; `as? Bool` read this as off.
        let helper = try plist("<key>LSUIElement</key><string>1</string>")
        #expect(helper["LSUIElement"] as? Bool == nil)
        #expect(InstalledAppEligibility.isOn(helper["LSUIElement"]))
        #expect(InstalledAppEligibility.isOn("YES"))
        #expect(InstalledAppEligibility.isOn(" true "))
        #expect(InstalledAppEligibility.isOn(NSNumber(value: 1)))
        #expect(InstalledAppEligibility.isOn(true))
    }

    @Test("Off, absent and unreadable flags are off")
    func offFlags() throws {
        let off = try plist("<key>LSBackgroundOnly</key><string>0</string><key>LSUIElement</key><false/>")
        #expect(!InstalledAppEligibility.isOn(off["LSBackgroundOnly"]))
        #expect(!InstalledAppEligibility.isOn(off["LSUIElement"]))
        #expect(!InstalledAppEligibility.isOn(nil))
        #expect(!InstalledAppEligibility.isOn("no"))
        #expect(!InstalledAppEligibility.isOn(["1"]))
    }

    @Test("A string-flagged helper is not user-facing")
    func systemUIServerIsNotUserFacing() throws {
        let info = try plist("""
        <key>CFBundleName</key><string>SystemUIServer</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleIconFile</key><string>SystemUIServer</string>
        <key>LSUIElement</key><string>1</string>
        """)
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: info))
    }

    @Test("A helper with no flag and no icon is not user-facing")
    func systemIntentsIsNotUserFacing() throws {
        // SystemIntents: an app-intents host, no LSUIElement, no icon.
        let info = try plist("""
        <key>CFBundleName</key><string>SystemIntents</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>UILaunchScreen</key><dict/>
        """)
        #expect(!InstalledAppEligibility.declaresIcon(info))
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: info))
    }

    @Test("A missing icon counts only inside the system helper folders")
    func missingIconCountsOnlyInSystemFolders() throws {
        let iconless = try plist("<key>CFBundleName</key><string>Orbital</string><key>CFBundlePackageType</key><string>APPL</string>")
        let withIcon = try plist("<key>CFBundleName</key><string>Finder</string><key>CFBundleIconFile</key><string>Finder</string>")
        let uiElement = try plist("<key>CFBundleName</key><string>Agent</string><key>CFBundleIconFile</key><string>x</string><key>LSUIElement</key><string>1</string>")
        let background = try plist("<key>CFBundleName</key><string>Agent</string><key>LSBackgroundOnly</key><true/>")
        // Third-party and ordinary folders: no icon is fine.
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/Applications/Orbital.app"))
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/Users/x/Applications/Orbital.app"))
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/System/Library/CoreServicesX/Orbital.app"))
        // System helper folders and their subfolders: no icon, not an app.
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/System/Library/CoreServices/SystemIntents.app"))
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/System/Library/CoreServices/Sub/Deep.app"))
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: iconless, path: "/System/Library/PrivateFrameworks/X.framework/Helper.app"))
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: withIcon, path: "/System/Library/CoreServices/Finder.app"))
        // The flags filter everywhere.
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: uiElement, path: "/Applications/Agent.app"))
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: background, path: "/Applications/Agent.app"))
    }

    @Test("requiresIcon matches whole path components and honours injected roots")
    func requiresIconMatchesComponents() {
        #expect(InstalledAppEligibility.requiresIcon(atPath: "/System/Library/CoreServices"))
        #expect(!InstalledAppEligibility.requiresIcon(atPath: "/System/Library/CoreServicesX/A.app"))
        #expect(!InstalledAppEligibility.requiresIcon(atPath: "/Applications/A.app"))
        #expect(InstalledAppEligibility.requiresIcon(atPath: "/tmp/fake/CoreServices/A.app", roots: ["/tmp/fake/CoreServices/"]))
    }

    @Test("Apps the person opens stay, whichever way they name their icon")
    func ordinaryAppsStay() throws {
        let named = try plist("<key>CFBundleName</key><string>System Settings</string><key>CFBundleIconName</key><string>AppIcon</string>")
        let file = try plist("<key>CFBundleName</key><string>TextEdit</string><key>CFBundleIconFile</key><string>Edit.icns</string><key>LSUIElement</key><false/>")
        let files = try plist("<key>CFBundleName</key><string>Old</string><key>CFBundleIconFiles</key><array><string>icon.png</string></array>")
        let background = try plist("<key>CFBundleIconFile</key><string>x</string><key>LSBackgroundOnly</key><true/>")
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: named))
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: file))
        #expect(InstalledAppEligibility.isUserFacing(infoPlist: files))
        #expect(!InstalledAppEligibility.isUserFacing(infoPlist: background))
    }

    @Test("With only user-facing apps in the catalog, 'System' is not a question about processes")
    func tiedNamesNeverListHelpers() {
        func app(_ name: String, _ bundle: String) -> InstalledApp {
            InstalledApp(displayName: name, bundleID: bundle, path: "/System/Applications/\(name).app")
        }
        let helpers = [app("SystemIntents", "com.apple.SystemIntents"), app("SystemUIServer", "com.apple.systemuiserver")]
        let visible = [app("System Settings", "com.apple.systempreferences"), app("System Information", "com.apple.SystemProfiler")]
        let withHelpers = InstalledAppResolver(apps: (helpers + visible).sortedForCatalog())
        let without = InstalledAppResolver(apps: visible.sortedForCatalog())
        let tiedWithout = without.tiedApplications(for: "system").map(\.displayName)
        #expect(!tiedWithout.contains("SystemIntents"))
        #expect(!tiedWithout.contains("SystemUIServer"))
        // The premise: with the helpers in, the question offered them (the field log, 1.7).
        let tiedWith = withHelpers.tiedApplications(for: "system").map(\.displayName)
        #expect(tiedWith.contains("SystemIntents") || tiedWith.contains("SystemUIServer"))
    }
}
