import Testing
@testable import VersaillesCore

@Suite("Keys as each keyboard writes them")
struct KeyNamesTests {
    struct Chord: Sendable {
        let key: String
        let modifiers: Set<Modifier>
        /// Nil where the Mac has no name of its own for the key and writes the one the code uses.
        let mac: String?
        let windows: String
    }

    static let chords: [Chord] = [
        Chord(key: "s", modifiers: [.command, .shift], mac: "⇧⌘S", windows: "Ctrl+Shift+S"),
        Chord(key: "v", modifiers: [.command], mac: "⌘V", windows: "Ctrl+V"),
        // Typed as another chord there, so it is told as that one.
        Chord(key: "q", modifiers: [.command], mac: "⌘Q", windows: "Alt+F4"),
        Chord(key: "delete", modifiers: [.command, .option], mac: "⌥⌘Delete", windows: "Shift+Delete"),
        // A file goes to the Trash with it, and Backspace would only go back a folder.
        Chord(key: "delete", modifiers: [.command], mac: "⌘Delete", windows: "Delete"),
        Chord(key: "delete", modifiers: [.control], mac: "⌃Delete", windows: "Ctrl+Backspace"),
        Chord(key: "up", modifiers: [.command], mac: "⌘↑", windows: "Ctrl+Home"),
        Chord(key: "left-bracket", modifiers: [.command], mac: nil, windows: "Alt+←"),
        Chord(key: "delete", modifiers: [], mac: "Delete", windows: "Backspace"),
        Chord(key: "forward-delete", modifiers: [], mac: "Delete para a frente", windows: "Delete"),
        Chord(key: "return", modifiers: [], mac: "Return", windows: "Enter"),
        Chord(key: "space", modifiers: [.command], mac: "⌘Espaço", windows: "Ctrl+Espaço"),
        Chord(key: "comma", modifiers: [.command], mac: nil, windows: "Ctrl+,"),
    ]

    @Test("Each system writes a chord its own way", arguments: chords)
    func written(chord: Chord) throws {
        let combo = try KeyCombo(key: chord.key, modifiers: chord.modifiers)
        if let mac = chord.mac { #expect(combo.written(on: .mac, english: false) == mac) }
        #expect(combo.written(on: .windows, english: false) == chord.windows)
    }

    #if os(Windows)
    /// These only exist as keys on Windows, and are the ones typed with the Windows key.
    @Test func theWindowsKey() throws {
        for (key, written) in [("print-screen", "Windows+Print Screen"), ("show-desktop", "Windows+D"), ("start-menu", "Windows")] {
            #expect(try KeyCombo(key: key).written(on: .windows, english: false) == written)
        }
    }
    #endif

    @Test func theSpaceBarInEnglish() throws {
        let combo = try KeyCombo(key: "space", modifiers: [.control])
        #expect(combo.written(on: .windows, english: true) == "Ctrl+Space")
        #expect(combo.written(on: .mac, english: true) == "⌃Space")
    }
}
