import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("WindowsApplicationController name validation")
struct WindowsApplicationNameTests {
    @Test("plain display names are accepted")
    func acceptsPlainNames() {
        #expect(WindowsApplicationController.isPlainApplicationName("Notepad"))
        #expect(WindowsApplicationController.isPlainApplicationName("Visual Studio Code"))
    }

    @Test("quotes, separators, metacharacters and control chars are rejected")
    func rejectsUnsafeNames() {
        let rejected = [
            "a\"b", "a/b", "a\\b", "a|b", "a&b", "a;b", "a%b", "a^b", "a<b", "a>b", "a`b",
            "a\nb", "a\rb", "a\0b", "", "   ",
        ]
        for name in rejected {
            #expect(!WindowsApplicationController.isPlainApplicationName(name), "expected rejection: \(name.debugDescription)")
        }
        #expect(!WindowsApplicationController.isPlainApplicationName(String(repeating: "a", count: 257)))
    }
}

@Suite("WindowsApplicationController URL opening")
struct WindowsApplicationURLOpenTests {
    @Test("non-browser schemes are rejected before any launch")
    func rejectsUnsafeSchemes() async {
        let controller = WindowsApplicationController()
        for raw in ["file:///C:/Windows/win.ini", "ms-msdt:id", "javascript:alert(1)"] {
            let url = URL(string: raw)!
            do {
                try await controller.open(url: url)
                Issue.record("expected invalidInput for \(raw)")
            } catch let error as VersaillesError {
                guard case .invalidInput = error else {
                    Issue.record("expected invalidInput for \(raw), got \(error)")
                    continue
                }
            } catch {
                Issue.record("expected VersaillesError for \(raw), got \(error)")
            }
        }
    }
}

@Suite("WindowsApplicationController installed applications")
struct WindowsInstalledApplicationsTests {
    @Test("catalog is non-empty with unique paths and resolves system apps")
    func installedApplications() {
        let controller = WindowsApplicationController()
        let apps = controller.installedApplications()
        #expect(!apps.isEmpty)
        #expect(Set(apps.map(\.path)).count == apps.count)

        let catalog = InstalledAppsCatalog(initialApps: apps)
        let windir = ProcessInfo.processInfo.environment["WINDIR"] ?? "C:\\Windows"
        let system32 = windir + "\\System32"
        if FileManager.default.fileExists(atPath: system32 + "\\notepad.exe") {
            #expect(catalog.resolve(name: "notepad") != nil || catalog.resolve(name: "bloco de notas") != nil)
        }
        if FileManager.default.fileExists(atPath: system32 + "\\calc.exe") {
            // "calculator"/"calculadora" are shadowed by AppNameMatcher's
            // macOS defaultAliases (-> com.apple.calculator) in `match`, so
            // the exact tier is what proves the Windows alternate names
            // reached the catalog.
            #expect(catalog.resolveExact(name: "calculator") != nil)
            #expect(catalog.resolveExact(name: "calculadora") != nil)
        }
    }
}
