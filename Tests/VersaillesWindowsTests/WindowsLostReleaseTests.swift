import CWinNative
import Foundation
import Testing
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

/// A shortcut made only of modifiers whose release Windows told to nobody: a permission window, or the one of an administrator,
/// was in front. The thread of the keys goes on saying that they are down, and what Windows answers is what counts.
@Suite struct WindowsLostReleaseTests {
    private static let (control, alt) = (UInt32(VK_LCONTROL), UInt32(VK_LMENU))
    /// The physical masks of the two, and the same ones let go by the agent.
    private static let (justControl, justAlt, both, bothLetGoByAgent): (UInt, UInt, UInt, UInt) = (1, 4, 5, 5 | 5 << 8)

    private final class Keyboard: @unchecked Sendable {
        private let lock = NSLock()
        private var keys: Set<UInt32> = []
        private var all: [String] = []
        private(set) var shortcut: WindowsGlobalShortcut!

        init() {
            shortcut = WindowsGlobalShortcut(isDown: { [unowned self] key in lock.withLock { keys.contains(key) } },
                                             told: { [unowned self] _, phase, moment in
                                                 lock.withLock { all.append("\(phase) \(moment)") }
                                                 return true
                                             })
            shortcut.use(chord: WindowsShortcut(chord: [.leftControl, .leftAlt]))
        }

        func windowsHas(_ down: Set<UInt32>) { lock.withLock { keys = down } }
        func told() -> [String] { lock.withLock { defer { all = [] }; return all } }
        func changed(_ key: UInt32, _ detail: UInt, at moment: UInt64) -> Int32 {
            shortcut.hear(Int32(VERSAILLES_WIN_KEYS_MODIFIER), key, detail: detail, at: moment)
        }
        func look(_ detail: UInt, at moment: UInt64) -> Int32 {
            shortcut.hear(Int32(VERSAILLES_WIN_KEYS_LOOK), 0, detail: detail, at: moment)
        }

        /// As a hand does: Windows has each key as down only after its hook was told.
        func press() {
            _ = changed(WindowsLostReleaseTests.control, WindowsLostReleaseTests.justControl, at: 1)
            windowsHas([WindowsLostReleaseTests.control])
            _ = changed(WindowsLostReleaseTests.alt, WindowsLostReleaseTests.both, at: 2)
            windowsHas([WindowsLostReleaseTests.control, WindowsLostReleaseTests.alt])
        }
    }

    @Test func aReleaseToldToNobodyClosesTheMicrophone() {
        let keyboard = Keyboard()
        keyboard.press()
        #expect(keyboard.look(Self.both, at: 3) == 1)
        #expect(keyboard.told() == ["pressed 2"], "still held")
        keyboard.windowsHas([])
        #expect(keyboard.look(Self.both, at: 4) == 1, "a release on its way is not beaten to it")
        #expect(keyboard.look(Self.both, at: 5) == 0)
        #expect(keyboard.told() == ["released 4"])
    }

    @Test func oneOfTheTwoLetGoIsARelease() {
        let keyboard = Keyboard()
        keyboard.press()
        keyboard.windowsHas([Self.alt])
        _ = keyboard.look(Self.both, at: 3)
        #expect(keyboard.look(Self.both, at: 4) == 0)
        #expect(keyboard.changed(Self.alt, Self.both, at: 5) == 0, "Alt repeats, and Control is not there")
        #expect(keyboard.told() == ["pressed 2", "released 3"])
    }

    @Test func oneKeyAloneDoesNotOpenAfterALostRelease() {
        let keyboard = Keyboard()
        _ = keyboard.changed(Self.control, Self.justControl, at: 1)
        // It came up in the window of an administrator. Alt, alone, later:
        #expect(keyboard.changed(Self.alt, Self.both, at: 2) == 0)
        #expect(keyboard.changed(Self.alt, Self.justControl, at: 3) == 0)
        #expect(keyboard.told() == [])
        keyboard.press()
        #expect(keyboard.told() == ["pressed 2"], "and the two together still do")
    }

    /// The person holds the shortcut to answer while the agent clicks, and it lets the keys go meanwhile.
    @Test func keysTheAgentLetGoAreNoRelease() {
        let keyboard = Keyboard()
        keyboard.press()
        keyboard.windowsHas([])
        for moment in UInt64(3)..<9 { #expect(keyboard.look(Self.bothLetGoByAgent, at: moment) == 1) }
        keyboard.windowsHas([Self.control, Self.alt])
        #expect(keyboard.look(Self.both, at: 9) == 1)
        #expect(keyboard.told() == ["pressed 2"])
        #expect(keyboard.changed(Self.control, Self.justAlt, at: 10) == 1)
        #expect(keyboard.changed(Self.alt, 0, at: 11) == 0)
        #expect(keyboard.told() == ["released 11"])
    }

    @Test func notEvenTheAgentKeepsItOpenForEver() {
        let keyboard = Keyboard()
        keyboard.press()
        keyboard.windowsHas([])
        var looks = 0
        while looks < 100, keyboard.look(Self.bothLetGoByAgent, at: 3) == 1 { looks += 1 }
        #expect(looks == WindowsModifierChord.patience + 1)
        #expect(keyboard.told() == ["pressed 2", "released 3"])
    }
}
