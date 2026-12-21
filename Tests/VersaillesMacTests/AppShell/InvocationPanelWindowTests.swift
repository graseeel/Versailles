import AppKit
import Testing
import VersaillesCore
@testable import VersaillesMac

/// Shows the real panel and makes it key.
@Suite(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly)) @MainActor
struct InvocationPanelWindowTests {
    @Test func panelBecomesKeyAndClearsMonitorsOnHide() async throws {
        let window = InvocationPanelWindow(model: InvocationPanelModel())
        window.show(onKey: {}, onCancel: {})
        #expect(window.isKeyForTesting)
        window.hide()
        #expect(!window.hasMonitorsForTesting)
    }

    /// 20/12/2026 (gravação das 17:13): a tap on the shortcut showed the typing field, but the keys beeped until a
    /// click. Held to talk, the pill must not take the keyboard; turned into the field, it takes it with the caret
    /// in the field, every time the reused panel opens.
    @Test func heldPillLeavesTheKeyboardAndTheTapPutsTheCaretInTheField() async throws {
        let model = InvocationPanelModel()
        let window = InvocationPanelWindow(model: model)
        for round in 0..<3 {
            model.update(phase: .listening, mode: .voiceOnly, announcement: nil, audioLevel: 0)
            window.show(focus: false, onKey: {}, onCancel: {})
            #expect(!window.isKeyForTesting, "round \(round): talking keeps the app in front")
            try await Task.sleep(for: .milliseconds(150))  // the hold lasts at least this before a tap ends
            model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
            window.focusForTyping()
            #expect(window.isKeyForTesting, "round \(round)")
            #expect(window.fieldIsFirstResponder, "round \(round)")
            window.hide()
            model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
            window.show(onKey: {}, onCancel: {})
            #expect(window.fieldIsFirstResponder, "round \(round): the menu's typing pill too")
            window.hide()
        }
    }

    /// 21/12/2026: right after the tap the log said `focused=false` while the field was getting the keys; the
    /// state was read before the pill had become key. The line is written once the focus is known.
    @Test func theTypingFocusLineIsWrittenOnceThePillIsKey() async throws {
        let model = InvocationPanelModel()
        let window = InvocationPanelWindow(model: model)
        model.update(phase: .listening, mode: .voiceOnly, announcement: nil, audioLevel: 0)
        window.show(focus: false, onKey: {}, onCancel: {})
        model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
        window.focusForTyping()
        for _ in 0..<100 where window.typingFocusReportForTesting == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let line = try #require(window.typingFocusReportForTesting)
        if line.hasPrefix("typing focus: focused=true") {
            #expect(line.hasPrefix("typing focus: focused=true field=true after="), "\(line)")
        } else {
            // Under the full suite another app can keep the front (the same runs where `panelBecomesKey…` fails):
            // then the line waits the whole `typingFocusWait` and says why, instead of a bare `focused=false`.
            #expect(line.contains(" reason="), "\(line)")
            let after = line.split(separator: " ").first { $0.hasPrefix("after=") }.flatMap { Int($0.dropFirst(6)) }
            #expect((after ?? 0) >= 500, "\(line)")
        }
        window.hide()
    }

    @Test func aPillThatDoesNotBecomeKeySaysWhy() {
        let line = { (visible: Bool, other: Bool, active: Bool) in
            InvocationPanelWindow.typingFocusLine(
                isKey: false, visible: visible, field: true, appActive: active, anotherWindowIsKey: other,
                front: "com.apple.Notes", milliseconds: 500
            )
        }
        #expect(line(true, false, false).text
            == "typing focus: focused=false field=true after=500 ms reason=appNotActive front=com.apple.Notes")
        #expect(line(true, true, true).text.hasSuffix("reason=anotherVersaillesWindowIsKey"))
        #expect(line(false, false, true).text.hasSuffix("reason=hidden"))
        #expect(line(true, false, true).level == .warning)
        let key = InvocationPanelWindow.typingFocusLine(
            isKey: true, visible: true, field: false, appActive: false, anotherWindowIsKey: false, front: nil,
            milliseconds: 12
        )
        #expect(key.text == "typing focus: focused=true field=false after=12 ms appActive=false")
        #expect(key.level == .warning, "key without the caret in the field: the keys miss the field")
    }

    /// Field test 1.6, 21/12/2026: after an @ chip the pill no longer got the keys. When the typing pill stops
    /// being key and still shows, the line says how long it had the keyboard, whether it got it back and who has it.
    @Test func aPillThatLosesTheKeyboardSaysWhereItWent() {
        #expect(InvocationPanelWindow.keyboardLossLine(
            heldMilliseconds: 2_140, keyAgain: false, appActive: false, anotherWindowIsKey: false,
            front: "com.apple.Notes"
        ) == "typing focus lost: after=2140 ms keyAgain=false appActive=false anotherVersaillesWindowIsKey=false "
            + "front=com.apple.Notes")
        #expect(InvocationPanelWindow.keyboardLossLine(
            heldMilliseconds: 40, keyAgain: true, appActive: true, anotherWindowIsKey: true, front: nil
        ).hasSuffix("keyAgain=true appActive=true anotherVersaillesWindowIsKey=true front=?"))
        #expect(InvocationPanelWindow.keyboardLossWait == .milliseconds(150))
    }
}
