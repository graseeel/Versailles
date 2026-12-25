import Foundation
import Testing
import VersaillesCore
@testable import VersaillesWindows

@Suite("The wheel on Windows")
struct WindowsWheelTests {
    @Test("It goes about as far as was asked, the way of the Mac", arguments: [
        (-400, [-480]), (400, [480]), (-50, [-60]), (0, []), (.nan, []), (.infinity, []),
        (ScrollWay.bottom.dy, [-32_767, -32_767, -32_767, -21_699]), (ScrollWay.top.dy, [32_767, 32_767, 32_767, 21_699]),
    ] as [(Double, [Int32])])
    func wheel(_ points: Double, _ told: [Int32]) { #expect(WindowsInputDriver.wheel(points) == told) }

    @Test("However far it is told to go, it ends")
    func wheelEnds() { #expect(WindowsInputDriver.wheel(-1e300).map(Int.init).reduce(0, +) == -1_000_000) }
}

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
