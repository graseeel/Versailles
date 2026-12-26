import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("WindowsInputDriver.virtualKey")
struct WindowsVirtualKeyTests {
    @Test("letters map to VK_A...VK_Z")
    func letters() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "a").0 == 0x41)
        #expect(try WindowsInputDriver.virtualKey(for: "z").0 == 0x5A)
        #expect(try WindowsInputDriver.virtualKey(for: "Z").0 == 0x5A)
    }

    @Test("digits map to VK_0...VK_9")
    func digits() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "0").0 == 0x30)
        #expect(try WindowsInputDriver.virtualKey(for: "9").0 == 0x39)
    }

    @Test("function keys map to VK_F1...VK_F24")
    func functionKeys() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "f1").0 == 0x70)
        #expect(try WindowsInputDriver.virtualKey(for: "f12").0 == 0x7B)
        #expect(try WindowsInputDriver.virtualKey(for: "f24").0 == 0x87)
    }

    @Test("named and navigation keys resolve with correct extended flags")
    func namedKeys() throws {
        #expect(try WindowsInputDriver.virtualKey(for: "return") == (0x0D, false))
        #expect(try WindowsInputDriver.virtualKey(for: "escape") == (0x1B, false))
        #expect(try WindowsInputDriver.virtualKey(for: "up") == (0x26, true))
        #expect(try WindowsInputDriver.virtualKey(for: "forward-delete") == (0x2E, true))
    }

    @Test("unknown keys throw invalidInput")
    func unknownKeys() {
        for key in ["f25", "unknown-key", "f0", ""] {
            do {
                _ = try WindowsInputDriver.virtualKey(for: key)
                Issue.record("expected invalidInput for '\(key)'")
            } catch let error as VersaillesError {
                guard case .invalidInput = error else {
                    Issue.record("expected invalidInput, got \(error)")
                    continue
                }
            } catch {
                Issue.record("expected VersaillesError, got \(error)")
            }
        }
    }

    @Test("punctuation is the key of this keyboard, with the shift it needs")
    func punctuationOfThisKeyboard() {
        let plain = WindowsInputDriver.decodePunctuation(0xBF, fallback: 0xBA)
        #expect(plain.key == 0xBF && !plain.shift)
        let shifted = WindowsInputDriver.decodePunctuation(0x100 | 0xBF, fallback: 0xBA)
        #expect(shifted.key == 0xBF && shifted.shift, "a sign that sits shifted on its key must be pressed with Shift")
        let unknown = WindowsInputDriver.decodePunctuation(-1, fallback: 0xBA)
        #expect(unknown.key == 0xBA && !unknown.shift)
        let stroke = try? WindowsInputDriver.keyStroke(for: "slash")
        #expect(stroke != nil)
        if let stroke { #expect(stroke.key == WindowsInputDriver.punctuation("/", fallback: 0xBF).0) }
    }

    @Test("an administrator window is refused, one our own height is not")
    func reach() {
        #expect(WindowsInputDriver.reachRefusal(program: "consent", frontElevated: false, selfElevated: false) != nil)
        #expect(WindowsInputDriver.reachRefusal(program: "CredentialUIBroker", frontElevated: false, selfElevated: false) != nil)
        #expect(WindowsInputDriver.reachRefusal(program: "logonui", frontElevated: false, selfElevated: false) != nil)
        #expect(WindowsInputDriver.reachRefusal(program: "taskmgr", frontElevated: true, selfElevated: false) != nil)
        #expect(WindowsInputDriver.reachRefusal(program: "taskmgr", frontElevated: true, selfElevated: true) == nil)
        #expect(WindowsInputDriver.reachRefusal(program: "notepad", frontElevated: false, selfElevated: false) == nil)
        #expect(WindowsInputDriver.reachRefusal(program: "consent", frontElevated: false, selfElevated: false,
                                                preferredLanguages: ["pt-BR"]) == InputFailureText.windowsAsksForPassword(preferredLanguages: ["pt-BR"]))
        #expect(WindowsInputDriver.reachRefusal(program: "taskmgr", frontElevated: true, selfElevated: false,
                                                preferredLanguages: ["en-US"]) == InputFailureText.administratorWindow(preferredLanguages: ["en-US"]))
    }

    /// The process of Windows itself: it says that it is above, or to an ordinary account it says nothing.
    @Test("a program that does not answer counts as one of an administrator")
    func reachOfWhatDoesNotAnswer() {
        #expect(WindowsInputDriver.isElevated(4))
        #expect(!WindowsInputDriver.isElevated(0) && !WindowsInputDriver.isElevated(Int32.max - 3))
    }

    @Test("agentTag is non-zero so injected input is identifiable")
    func agentTag() {
        #expect(WindowsInputDriver().agentTag != 0)
    }
}

@Suite("WindowsTextInsertionPolicy")
struct WindowsTextInsertionPolicyTests {
    @Test("secure fields are always refused")
    func secureField() {
        #expect(WindowsTextInsertionPolicy.refusal(appName: "Notepad", bundleID: nil, subrole: "AXSecureTextField") == .secureField)
    }

    @Test("terminal apps are unsuitable for UIA value writes")
    func terminals() {
        for name in ["powershell", "cmd", "WindowsTerminal", "pwsh"] {
            if case .unsuitable = WindowsTextInsertionPolicy.refusal(appName: name, bundleID: nil, subrole: nil) {
                continue
            }
            Issue.record("expected .unsuitable for '\(name)'")
        }
        if case .unsuitable = WindowsTextInsertionPolicy.refusal(
            appName: nil, bundleID: "C:\\Windows\\System32\\cmd.exe", subrole: nil
        ) {} else {
            Issue.record("expected .unsuitable for cmd.exe bundle id")
        }
    }

    @Test("ordinary apps are not refused")
    func ordinaryApps() {
        #expect(WindowsTextInsertionPolicy.refusal(appName: "notepad", bundleID: nil, subrole: nil) == nil)
        #expect(WindowsTextInsertionPolicy.refusal(appName: "chrome", bundleID: nil, subrole: nil) == nil)
        #expect(WindowsTextInsertionPolicy.refusal(appName: nil, bundleID: nil, subrole: nil) == nil)
    }
}
