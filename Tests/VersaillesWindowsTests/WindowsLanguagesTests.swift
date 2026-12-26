import Foundation
import Testing
import VersaillesCore
import VersaillesWindows

@Test("The portable modules read the person's Windows languages, not Foundation's fixed answer")
func theCoreGetsTheWindowsLanguages() {
    let before = Locale.windowsLanguages
    defer { Locale.windowsLanguages = before }
    Locale.windowsLanguages = ["x-unset"]
    adoptWindowsLanguages()
    #expect(!Locale.windowsLanguages.isEmpty)
    #expect(Locale.windowsLanguages != ["x-unset"])
}
