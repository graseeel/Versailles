import Foundation
import Testing
@testable import VersaillesCore

/// One of the system's own programs, by where it lives: Apple's there, the Windows folder here — never by name.
@Suite("System programs, by their folder")
struct SystemAppTests {
    @Test("Apple's own on the Mac, as before", arguments: [
        "com.apple.calculator", "com.apple.finder", "COM.APPLE.SAFARI",
    ])
    func macSystem(_ identifier: String) {
        #expect(KnownApplications.isSystemApp(identifier), "\(identifier)")
    }

    @Test("A program of the Windows folder is the system's own, whatever its name", arguments: [
        #"C:\Windows\System32\calc.exe"#, #"C:\Windows\explorer.exe"#, #"c:\windows\system32\notepad.exe"#,
        #"%WINDIR%\System32\taskmgr.exe"#, #"%SYSTEMROOT%\System32\consent.exe"#, #"D:\Windows\foo.exe"#,
    ])
    func windowsSystem(_ identifier: String) {
        #expect(KnownApplications.isSystemApp(identifier), "\(identifier)")
        #expect(KnownApplications.comesWithWindows(identifier), "\(identifier)")
    }

    /// WindowsApps holds every Store app, so it is not the system's folder: only Calculator and Notepad of the
    /// Store are, by their closed list with Microsoft's publisher suffix.
    @Test("Store packages of the system, and no other Store app", arguments: [
        (#"C:\Program Files\WindowsApps\Microsoft.WindowsCalculator_11.0_x64__8wekyb3d8bbwe\CalculatorApp.exe"#, true),
        (#"C:\Program Files\WindowsApps\Microsoft.WindowsNotepad_11.0_x64__8wekyb3d8bbwe\Notepad.exe"#, true),
        (#"C:\Program Files\WindowsApps\5319275A.WhatsApp_2.0_x64__8wekyb3d8bbwe\WhatsApp.exe"#, false),
        (#"C:\Program Files\WindowsApps\MSTeams_1.0_x64__8wekyb3d8bbwe\ms-teams.exe"#, false),
        (#"C:\Program Files\WindowsApps\Microsoft.OutlookForWindows_1.0_x64__8wekyb3d8bbwe\olk.exe"#, false),
        (#"C:\Program Files\WindowsApps\Microsoft.WindowsCalculator_11.0_x64__otherpub\CalculatorApp.exe"#, false),
        (#"C:\Program Files\WindowsApps\Microsoft.WindowsCalculator_11.0\CalculatorApp.exe"#, false),
        // The same folder name anywhere else is anyone's to create, and deeper inside WindowsApps is not the package itself.
        (#"C:\Users\Ana\Downloads\Microsoft.WindowsCalculator_1__8wekyb3d8bbwe\cmd.exe"#, false),
        (#"C:\Program Files\WindowsApps\Outro_1.0_x64__8wekyb3d8bbwe\Microsoft.WindowsCalculator_11.0_x64__8wekyb3d8bbwe\CalculatorApp.exe"#, false),
    ])
    func storePackages(_ identifier: String, _ isSystem: Bool) {
        #expect(KnownApplications.isSystemStoreProgram(identifier) == isSystem, "\(identifier)")
        #expect(!KnownApplications.isSystemApp(identifier), "\(identifier): WindowsApps is not the Windows folder")
        #expect(!KnownApplications.comesWithWindows(identifier), "\(identifier)")
    }

    @Test("A copy outside the folder is not, whatever it is called", arguments: [
        #"C:\Users\Ana\Downloads\calc.exe"#, #"C:\Users\Ana\Downloads\notepad.exe"#,
        #"C:\Program Files\Vendor\calc.exe"#, "calc.exe", "calculator", "com.example.calculator", nil,
    ])
    func notSystem(_ identifier: String?) {
        #expect(!KnownApplications.isSystemApp(identifier), "\(identifier ?? "-")")
    }

    @Test("A look-alike folder is not the Windows folder", arguments: [
        #"C:\WindowsAppsFake\calc.exe"#, #"C:\MyWindows\calc.exe"#, #"C:\Users\Ana\windows\calc.exe"#,
    ])
    func nearMiss(_ identifier: String) {
        // A person's own folder may be called windows; only the drive-root Windows folder is the system's.
        #expect(!KnownApplications.isSystemApp(identifier), "\(identifier)")
    }
}
