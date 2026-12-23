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

    /// The pill shows from the name on, and the person goes on working: the app to give the front back to is the one in
    /// front when the pill takes the keyboard, not when it showed up.
    @Test func aPillAlreadyShowingTakesTheKeyboardFromTheAppInFrontThen() async throws {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier != getpid() }
        let first = try #require(apps.first), second = try #require(apps.last)
        try #require(first.processIdentifier != second.processIdentifier)
        for typesByShortcut in [false, true] {
            let model = InvocationPanelModel()
            let window = InvocationPanelWindow(model: model)
            var front = first
            window.frontmost = { front }
            model.showEarlyCall("abre")
            window.show(focus: false, onKey: {}, onCancel: {})
            #expect(!window.isKeyForTesting && !window.tookKeyboard, "a mention leaves the keyboard where it is")
            front = second
            var cancelled = false
            if typesByShortcut {
                window.show(focus: false, onKey: {}, onCancel: { cancelled = true })
                #expect(!window.tookKeyboard)
                model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
                window.focusForTyping()
            } else {
                model.update(phase: .typing, mode: .textOnly, announcement: nil, audioLevel: 0)
                window.show(onKey: {}, onCancel: { cancelled = true })
            }
            #expect(window.isKeyForTesting && window.fieldIsFirstResponder)
            #expect(window.previousApp?.processIdentifier == second.processIdentifier)
            window.onCancel?()
            #expect(cancelled, "it answers to whoever shows it now")
            // The next ones change nothing: the pill itself has the front by now.
            front = first
            window.focusForTyping()
            #expect(window.previousApp?.processIdentifier == second.processIdentifier)
            window.hide()
        }
    }

    /// Called by voice, the hands are on another app: an error that lasts three seconds must not take their keys.
    @Test(arguments: [true, false], [true, false])
    func anErrorTakesTheKeyboardOnlyFromWhoPressed(calledByVoice: Bool, overTheEarlyPill: Bool) {
        let model = InvocationPanelModel()
        let window = InvocationPanelWindow(model: model)
        if overTheEarlyPill {
            model.showEarlyCall("abre")
            window.show(focus: false, onKey: {}, onCancel: {})
        }
        var closed = 0
        window.showFailure("sem microfone", calledByVoice: calledByVoice) { closed += 1 }
        #expect(window.hasMonitorsForTesting && model.phase == .failed && !model.isEarlyCall)
        #expect(window.tookKeyboard == !calledByVoice)
        #expect(window.isKeyForTesting == !calledByVoice)
        model.cancel()
        #expect(closed == 1, "its button closes it")
        window.hide()
    }

    /// The app has something to say while the name is still being heard: one place, one pill.
    @Test(arguments: [("Não ouvi a resposta a tempo", "abre"), ("I didn't hear the answer in time", "open")])
    func aNoticeOfTheAppIsNeitherCoveredNorErased(notice: String, words: String) async throws {
        let model = InvocationPanelModel()
        let window = InvocationPanelWindow(model: model)
        let overlay = NotchOverlay(reduceMotion: { true })
        let openMicrophone = OpenMicrophoneIndicator(end: {})
        overlay.dismissed = { openMicrophone.pillDismissed() }
        let pill = EarlyCallPill(model: model, window: window, overlay: overlay, openMicrophone: openMicrophone, mayOpen: { true })
        openMicrophone.show(until: .now + .seconds(60), total: 60, belowPill: false)
        let place = try #require(openMicrophone.frameOnScreen)
        for ended in [false, true] {
            pill.hear(words)
            #expect(window.hasMonitorsForTesting && openMicrophone.frameOnScreen == nil)
            // Even while it fades.
            if ended { pill.end() }
            await overlay.show(state: .interrupted, detail: notice)
            #expect(!window.hasMonitorsForTesting, "the notice has the place for itself")
            #expect(model.phase == .hidden)
            if !ended { pill.hear(words + " YouTube") }
            pill.end()
            try await Task.sleep(for: .milliseconds(400))
            #expect(!window.hasMonitorsForTesting)
            #expect(overlay.isPresenting && overlay.presentedDetail == notice)
            let below = try #require(openMicrophone.frameOnScreen)
            #expect(below.maxY < place.minY, "under the notice, not over it")
            await overlay.hide()
            await pollWhile { overlay.isPresenting }
            #expect(openMicrophone.frameOnScreen == place)
        }
        openMicrophone.hide()
    }

    /// The call failed inside the open window, which comes back at once: both have the same place.
    @Test(arguments: ["sem microfone", "no microphone"]) func theOpenMicrophoneDoesNotCoverTheError(message: String) async throws {
        let model = InvocationPanelModel()
        let window = InvocationPanelWindow(model: model)
        let overlay = NotchOverlay(reduceMotion: { true })
        let openMicrophone = OpenMicrophoneIndicator(end: {})
        openMicrophone.show(until: .now + .seconds(60), total: 60, belowPill: false)
        let place = try #require(openMicrophone.frameOnScreen)
        openMicrophone.hide()
        window.showFailure(message, calledByVoice: true) {}
        openMicrophone.windowOpened(until: .now + .seconds(60), total: 60, overlay: overlay, window: window)
        #expect(try #require(openMicrophone.frameOnScreen).maxY < place.minY)
        model.clearFailure()
        window.hide()
        openMicrophone.pillDismissed()
        #expect(openMicrophone.frameOnScreen == place)
        openMicrophone.windowOpened(until: .now + .seconds(60), total: 60, overlay: overlay, window: window)
        #expect(openMicrophone.frameOnScreen == place)
        openMicrophone.hide()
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
        await pollWhile(every: .milliseconds(10)) { window.typingFocusReportForTesting == nil }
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
