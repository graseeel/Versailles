import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The glance that settles a request without reading the screen: never trusted over one of the system's own
/// programs — Apple's there, Windows' own here (by the folder it lives in).
@Suite("Screenless requests over system programs")
struct ScreenlessWindowsTests {
    private func glance(_ bundleID: String?, focused: Bool = true) -> AccessibilitySnapshot {
        var elements: [ScreenElement] = []
        if focused {
            elements.append(ScreenElement(id: ElementID(rawValue: "f"), role: .other, rawRole: "AXWindow",
                                          frame: Rect(x: 0, y: 0, width: 800, height: 600), isFocused: true, depth: 0,
                                          app: AppRef(bundleID: bundleID, name: "App", pid: 1)))
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: bundleID, name: "App", pid: 1), elements: elements,
                                     capturedAt: Date(timeIntervalSince1970: 0))
    }

    @Test("A program of the Windows folder is refused the glance, for every need that trusts one", arguments: [
        #"C:\Windows\System32\SystemSettings.exe"#, #"C:\Windows\explorer.exe"#, #"C:\Windows\System32\consent.exe"#,
    ])
    func systemProgramRefused(_ identifier: String) {
        let glance = glance(identifier)
        #expect(!ScreenlessRequest.allows(.pageEnd, on: glance), "\(identifier)")
        #expect(!ScreenlessRequest.allows(.nextTab, on: glance), "\(identifier)")
        #expect(!ScreenlessRequest.showsABrowser(glance), "\(identifier)")
        #expect(!ScreenlessRequest.isEnoughUnanswered(glance, for: .newTab), "\(identifier)")
    }

    @Test("A browser outside the folder is still trusted with its glance")
    func browserStillTrusted() {
        let edge = glance(#"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"#)
        #expect(ScreenlessRequest.showsABrowser(edge))
        #expect(ScreenlessRequest.isEnoughUnanswered(edge, for: .newTab))
        #expect(ScreenlessRequest.allows(.pageEnd, on: edge))
    }

    @Test("Apple's own are refused as before, and a copied system program outside the folder is judged like any other")
    func macAndCopy() {
        #expect(!ScreenlessRequest.allows(.pageEnd, on: glance("com.apple.Safari")))
        #expect(!ScreenlessRequest.showsABrowser(glance("com.apple.Safari")))
        let copy = glance(#"C:\Users\Ana\Downloads\calc.exe"#)
        #expect(ScreenlessRequest.allows(.pageEnd, on: copy))
        let unknown = glance("com.example.editor")
        #expect(ScreenlessRequest.allows(.pageEnd, on: unknown))
    }
}
