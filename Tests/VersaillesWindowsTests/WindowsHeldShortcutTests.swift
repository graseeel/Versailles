import CWinNative
import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

/// The keys of the shortcut while it is held. No key of the computer is pressed here, nor heard.
@Suite("the shortcut, held") struct WindowsHeldShortcutTests {
    private static let shortcut = WindowsShortcut(modifiers: WindowsShortcut.control | WindowsShortcut.alt, key: UInt32(VK_SPACE))
    private static let space = UInt32(VK_SPACE), letter: UInt32 = 0x4B

    @Test func itsOwnKeyComingUpIsTheRelease() {
        var held = HeldShortcut(Self.shortcut)
        #expect(held.wentDown(Self.space, byAgent: false) == .init(isKept: true), "Windows repeats the key that is held")
        #expect(held.cameUp(UInt32(VK_LCONTROL), byAgent: false) == nil)
        #expect(held.cameUp(UInt32(VK_RMENU), byAgent: false) == nil)
        #expect(held.wentDown(Self.space, byAgent: false) == .init(isKept: true), "no program gets a row of spaces")
        #expect(!held.isOver)
        #expect(held.cameUp(Self.space, byAgent: false) == .released)
        #expect(held.isOver)
        #expect(held.wentDown(Self.space, byAgent: false) == .init(), "the next one is somebody else's")
    }

    /// Ctrl+Alt+Space, K is of another program, and so is Ctrl+Alt+Shift+Space.
    @Test(arguments: [UInt32(0x4B), UInt32(VK_ESCAPE), UInt32(VK_LSHIFT), UInt32(VK_RWIN)]) func anotherKeyCancelsOnce(_ key: UInt32) {
        var held = HeldShortcut(Self.shortcut)
        #expect(held.wentDown(key, byAgent: false) == .init(phase: .cancelled), "and that program gets it")
        #expect(held.wentDown(key, byAgent: false) == .init())
        #expect(held.wentDown(Self.space, byAgent: false) == .init(isKept: true), "the space bar is still down")
        #expect(!held.isOver)
        #expect(held.cameUp(Self.space, byAgent: false) == nil)
        #expect(held.isOver)
    }

    /// A modifier it has, on the other side, the keys for sound and a laptop's own signal.
    @Test(arguments: [UInt32(VK_RCONTROL), UInt32(VK_VOLUME_DOWN), UInt32(VK_MEDIA_PLAY_PAUSE), 0xFF]) func whatIsNoOtherShortcutCancelsNothing(_ key: UInt32) {
        var held = HeldShortcut(Self.shortcut)
        #expect(held.wentDown(key, byAgent: false) == .init())
        #expect(held.cameUp(Self.space, byAgent: false) == .released)
    }

    /// The person answers with the shortcut held while the agent types.
    @Test func theKeysOfTheAgentDoNothing() {
        var held = HeldShortcut(Self.shortcut)
        for key in [UInt32(VK_LCONTROL), Self.letter, Self.space] {
            #expect(held.wentDown(key, byAgent: true) == .init())
            #expect(held.cameUp(key, byAgent: true) == nil)
        }
        #expect(held.look(isDown: false, at: 1).phase == nil)
        #expect(held.look(isDown: false, at: 2).phase == nil, "it is the space of the agent that came up")
        #expect(held.wentDown(Self.space, byAgent: false) == .init(isKept: true))
        #expect(held.cameUp(Self.space, byAgent: false) == .released)
    }

    @Test func anArtificialReleaseCannotLeaveTheHookOnForever() {
        var held = HeldShortcut(Self.shortcut)
        #expect(held.cameUp(Self.space, byAgent: true) == nil)
        for moment in 1...3 { #expect(held.look(isDown: false, at: UInt64(moment)).phase == nil) }
        #expect(held.look(isDown: false, at: 4).phase == .released)
        #expect(held.isOver)
    }

    /// Windows takes away the ear of who is late to answer, and tells nobody.
    @Test func aReleaseNobodyToldOfIsSeenTwice() {
        var held = HeldShortcut(Self.shortcut)
        #expect(held.look(isDown: false, at: 10).phase == nil, "it may be on its way")
        #expect(held.look(isDown: true, at: 20).phase == nil)
        #expect(held.look(isDown: false, at: 30).phase == nil)
        let seen = held.look(isDown: false, at: 40)
        #expect(seen.phase == .released && seen.at == 30, "it came up when it was first seen up")
        #expect(held.isOver)

        var cancelled = HeldShortcut(Self.shortcut)
        _ = cancelled.wentDown(Self.letter, byAgent: false)
        _ = cancelled.look(isDown: false, at: 10)
        #expect(cancelled.look(isDown: false, at: 20).phase == nil)
        #expect(cancelled.isOver)
    }

    // MARK: - What the thread of the keys is answered

    private final class Phases: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var follows = true
        func note(_ phase: ShortcutPhase, _ moment: UInt64) -> Bool { lock.withLock { all.append("\(phase) \(moment)"); return follows } }
        func told() -> [String] { lock.withLock { defer { all = [] }; return all } }
    }

    private static func shortcut(_ phases: Phases) -> WindowsGlobalShortcut {
        WindowsGlobalShortcut(isDown: { _ in false }, told: { _, phase, moment in phases.note(phase, moment) })
    }

    private static let (went, down, up, look) = (Int32(VERSAILLES_WIN_KEYS_SHORTCUT), Int32(VERSAILLES_WIN_KEYS_DOWN), Int32(VERSAILLES_WIN_KEYS_UP), Int32(VERSAILLES_WIN_KEYS_LOOK))

    @Test func theKeysAreHeardOnlyWhileItIsHeld() {
        let phases = Phases(), shortcut = Self.shortcut(phases)
        #expect(shortcut.hear(Self.down, Self.letter, detail: 0, at: 1) == 0, "nobody listens to the keys of the person")
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 2) == 1)
        #expect(shortcut.hear(Self.down, Self.space, detail: 0, at: 3) == 2, "kept from every program")
        #expect(shortcut.hear(Self.up, UInt32(VK_LMENU), detail: 0, at: 4) == 1)
        #expect(shortcut.hear(Self.up, Self.space, detail: 0, at: 5) == 0)
        #expect(phases.told() == ["pressed 2", "released 5"])
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 6) == 1)
        #expect(shortcut.hear(Self.down, Self.letter, detail: WindowsInputDriver.defaultAgentTag, at: 7) == 1)
        #expect(shortcut.hear(Self.down, Self.letter, detail: 0, at: 8) == 1, "its key is still down")
        #expect(shortcut.hear(Self.up, Self.space, detail: 0, at: 9) == 0)
        #expect(phases.told() == ["pressed 6", "cancelled 8"])
    }

    /// As when the Settings window records another shortcut.
    @Test func aPressThatIsNoCallIsNotFollowed() {
        let phases = Phases(), shortcut = Self.shortcut(phases)
        phases.follows = false
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 1) == 0)
        #expect(shortcut.hear(Self.up, Self.space, detail: 0, at: 2) == 0)
        #expect(phases.told() == ["pressed 1"])
    }

    @Test func aLostReleaseEndsTheHoldAndTheNextPressIsNew() {
        let phases = Phases(), shortcut = Self.shortcut(phases)
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 1) == 1)
        #expect(shortcut.hear(Self.look, 0, detail: 0, at: 2) == 1)
        #expect(shortcut.hear(Self.look, 0, detail: 0, at: 3) == 0)
        #expect(phases.told() == ["pressed 1", "released 2"])
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 4) == 1)
        #expect(shortcut.hear(Self.went, Self.space, detail: 3, at: 5) == 1, "down again, so it had come up")
        #expect(phases.told() == ["pressed 4", "released 5", "pressed 5"])
    }

    // MARK: - Modifier-only chord

    private static let modifier = Int32(VERSAILLES_WIN_KEYS_MODIFIER)

    /// Windows says what the thread of the keys was told: `WindowsLostReleaseTests` has the ones where it does not.
    private static func chord(_ phases: Phases, _ flags: WindowsModifierFlags = [.leftControl, .leftAlt]) -> WindowsGlobalShortcut {
        let shortcut = WindowsGlobalShortcut(isDown: { _ in true }, told: { _, phase, moment in phases.note(phase, moment) })
        shortcut.use(chord: WindowsShortcut(chord: flags))
        return shortcut
    }

    @Test func aModifierChordReachesTheSameShortcutPhases() {
        let phases = Phases(), shortcut = Self.chord(phases)
        let leftControl = UInt32(VK_LCONTROL), leftAlt = UInt32(VK_LMENU)
        #expect(shortcut.hear(Self.modifier, leftControl, detail: 1, at: 1) == 0)
        #expect(shortcut.hear(Self.modifier, leftAlt, detail: 5, at: 2) == 1)
        #expect(shortcut.hear(Self.modifier, leftControl, detail: 4, at: 3) == 1)
        #expect(shortcut.hear(Self.modifier, leftAlt, detail: 0, at: 4) == 0)
        #expect(phases.told() == ["pressed 2", "released 4"])
    }

    @Test func anotherKeyCancelsAModifierChord() {
        let phases = Phases(), shortcut = Self.chord(phases)
        _ = shortcut.hear(Self.modifier, UInt32(VK_LCONTROL), detail: 1, at: 1)
        _ = shortcut.hear(Self.modifier, UInt32(VK_LMENU), detail: 5, at: 2)
        #expect(shortcut.hear(Self.down, Self.letter, detail: 0, at: 3) == 0)
        #expect(phases.told() == ["pressed 2", "cancelled 3"])
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LMENU), detail: 0, at: 4) == 0)
        #expect(phases.told() == [])
    }

    @Test func altGrDoesNotArmAModifierChord() {
        let phases = Phases(), shortcut = Self.chord(phases, [.leftControl, .rightAlt])
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LCONTROL), detail: 1, at: 1) == 0)
        #expect(shortcut.hear(Self.modifier, UInt32(VK_RMENU), detail: 9, at: 2) == 0)
        #expect(phases.told().isEmpty)
    }

    @Test func anotherKeyCancelsEvenAnIncompleteChord() {
        let phases = Phases(), shortcut = Self.chord(phases)
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LCONTROL), detail: 1, at: 1) == 0)
        #expect(shortcut.hear(Self.down, Self.letter, detail: 0, at: 2) == 0)
        #expect(phases.told().isEmpty, "an incomplete chord never opened the app")
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LCONTROL), detail: 0, at: 3) == 0)
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LCONTROL), detail: 1, at: 4) == 0)
        #expect(shortcut.hear(Self.modifier, UInt32(VK_LMENU), detail: 5, at: 5) == 1, "a later complete chord still works")
        #expect(phases.told() == ["pressed 5"])
    }
}

/// With a key no keyboard has, pressed as another program would: what is held is what Windows tells of it.
extension WindowsPillTests {
    private func press(_ key: Int32, isDown: Bool, mark: UInt = 0) {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        input.ki.wVk = WORD(key)
        input.ki.dwFlags = isDown ? 0 : DWORD(KEYEVENTF_KEYUP)
        input.ki.dwExtraInfo = ULONG_PTR(mark)
        SendInput(1, &input, Int32(MemoryLayout<INPUT>.size))
    }

    @Test(.timeLimit(.minutes(1))) func theShortcutIsFollowedUntilItComesUp() async throws {
        let host = WindowsUIHost(), (phases, phase) = AsyncStream<ShortcutPhase>.makeStream()
        defer {
            press(VK_F24, isDown: false)
            press(VK_F23, isDown: false)
            host.stop()
        }
        host.onShortcut = { told, _ in phase.yield(told) }
        try #require(host.setShortcut(WindowsShortcut(modifiers: 0, key: UInt32(VK_F24)), name: "F24"))
        var told = phases.makeAsyncIterator()

        press(VK_F24, isDown: true)
        #expect(await told.next() == .pressed)
        press(VK_F24, isDown: true)
        press(VK_F23, isDown: true, mark: WindowsInputDriver.defaultAgentTag)
        press(VK_F23, isDown: false, mark: WindowsInputDriver.defaultAgentTag)
        press(VK_F24, isDown: false)
        #expect(await told.next() == .released, "neither its repeats nor the keys of the agent end it")

        press(VK_F24, isDown: true)
        #expect(await told.next() == .pressed)
        press(VK_F23, isDown: true)
        #expect(await told.next() == .cancelled)
        press(VK_F23, isDown: false)
        press(VK_F24, isDown: false)
        press(VK_F24, isDown: true)
        #expect(await told.next() == .pressed, "the one cancelled said nothing as it came up")
    }
}
