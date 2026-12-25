import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Moves the mouse and types through the shell: on Wayland no other program may.
public final class LinuxInputDriver: InputDriver, @unchecked Sendable {
    private let shell = GnomeShell()
    /// Runs before a volume key: the volume may be lowered while the person speaks.
    private let beforeVolumeKey: @Sendable () async -> Void

    public init(beforeVolumeKey: @escaping @Sendable () async -> Void = {}) { self.beforeVolumeKey = beforeVolumeKey }

    // MARK: What the person does

    public var userActivity: AsyncStream<UserInputEvent> {
        let events = userActivityWithPoint
        return AsyncStream { continuation in
            let task = Task {
                for await (event, _) in events { continuation.yield(event) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Watch: Encodable, Sendable { var on: Bool }
    /// The shell tells the program what the person does, not each stream of each driver: the end of one must not leave the
    /// others deaf to Esc. And it is only asked to while there is work, for the session keeps its stream open all the time.
    struct Watching {
        var streams = 0, isWorking = true
        private(set) var isOn = false

        /// What to tell the shell, if anything.
        mutating func change(_ body: (inout Self) -> Void) -> Bool? {
            body(&self)
            guard (streams > 0 && isWorking) != isOn else { return nil }
            isOn.toggle()
            return isOn
        }
    }

    private static let watchingLock = NSLock()
    private nonisolated(unsafe) static var watching = Watching()

    private static func watch(_ change: (inout Watching) -> Void) {
        watchingLock.withLock { if let on = watching.change(change) { GnomeShell().send("Watch", Watch(on: on)) } }
    }

    public static func setWorking(_ isWorking: Bool) { watch { $0.isWorking = isWorking } }

    /// To an extension that was away and knows nothing of it.
    static func watchAgain() {
        watchingLock.withLock { if watching.isOn { GnomeShell().send("Watch", Watch(on: true)) } }
    }

    private struct Place: Decodable { var x: Double, y: Double }

    public var userActivityWithPoint: AsyncStream<(UserInputEvent, Point?)> {
        AsyncStream { [shell] continuation in
            let subscription = shell.events { kind, details in
                let place = (try? JSONDecoder().decode(Place.self, from: details)).map { Point(x: $0.x, y: $0.y) }
                switch kind {
                case "escape": continuation.yield((.escapePressed(Date()), nil))
                case "key": continuation.yield((.keyPressed, nil))
                case "click": continuation.yield((.mouseClicked, place))
                default: break
                }
            }
            Self.watch { $0.streams += 1 }
            continuation.onTermination = { _ in
                withExtendedLifetime(subscription) {}
                Self.watch { $0.streams -= 1 }
            }
        }
    }

    public func pointerSurroundings() async -> PointerSurroundings {
        guard let state = try? await shell.state() else { return PointerSurroundings() }
        return PointerSurroundings(pointer: state.pointer.count == 2 ? Point(x: state.pointer[0], y: state.pointer[1]) : nil,
                                   screens: state.screens.map(\.rect))
    }

    // MARK: Acting

    private struct Mouse: Encodable, Sendable {
        var x: Double, y: Double
        var button = 1, count = 1, down = true
        var dx = 0.0, dy = 0.0

        init(_ point: Point) throws {
            // JSON has no way to write them, and a screen has no such place.
            guard point.x.isFinite, point.y.isFinite else { throw VersaillesError.invalidInput("Not a place on the screen") }
            (x, y) = (min(max(point.x, -100_000), 100_000), min(max(point.y, -100_000), 100_000))
        }
    }
    struct Keys: Encodable, Sendable { var symbols: [UInt32] }
    private struct Text: Encodable, Sendable { var text: String }

    private static func number(_ button: MouseButton) -> Int { button == .left ? 1 : button == .right ? 3 : 2 }

    public func execute(_ primitive: InputPrimitive) async throws {
        switch primitive {
        case let .moveMouse(to: point):
            try await shell.call("Move", Mouse(point))
        case let .mouseDown(button, at: point), let .mouseUp(button, at: point):
            var mouse = try Mouse(point)
            mouse.button = Self.number(button)
            if case .mouseUp = primitive { mouse.down = false }
            try await shell.call("Button", mouse)
        case let .click(button, at: point, count):
            var mouse = try Mouse(point)
            (mouse.button, mouse.count) = (Self.number(button), min(max(1, count), 3))
            try await shell.call("Click", mouse)
        case let .scroll(at: point, dx, dy):
            var mouse = try Mouse(point)
            (mouse.dx, mouse.dy) = (Self.wheel(dx), Self.wheel(dy))
            try await shell.call("Scroll", mouse)
        case let .press(combo):
            if combo.key.hasPrefix("volume-") { await beforeVolumeKey() }
            try await shell.call("Keys", Keys(symbols: Self.symbols(for: combo)))
        case let .typeText(text):
            let front = text.hasSuffix("=") ? try await shell.state().front?.appRef.bundleID : nil
            let (words, solves) = Self.sum(text, in: front)
            if !words.isEmpty { try await type(words) }
            if solves { try await shell.call("Keys", Keys(symbols: [0x3D])) }
        }
    }

    /// The end of a sum is a key in a calculator: as a letter, it only shows there.
    static func sum(_ text: String, in application: String?) -> (words: String, solves: Bool) {
        guard text.hasSuffix("="), WindowsTextInsertionPolicy.isCalculator(application) else { return (text, false) }
        return (String(text.dropLast()), true)
    }

    private func type(_ text: String) async throws {
        if try await shell.call("Commit", Text(text: text), as: Bool.self) { return }
        // No field told the shell that it takes text (an old program, a terminal without it): the keys of the keyboard.
        // A letter the keyboard does not have would be lost in silence, so the text is refused whole.
        guard let symbols = Self.symbols(typing: text) else {
            throw VersaillesError.unsupported("This field only takes the keys of the keyboard")
        }
        for symbol in symbols { try await shell.call("Keys", Keys(symbols: [symbol])) }
    }

    /// Points, negative towards the end, as on the Mac. For the shell positive goes there, and 10 is one click of the wheel,
    /// which moves about 100 points: from 70 in a small window of GNOME to 140 in Firefox. The way to the end of a page is
    /// asked as 100 000 points.
    static func wheel(_ points: Double) -> Double { points.isFinite && points != 0 ? -min(max(points, -100_000), 100_000) / 10 : 0 }

    // MARK: Keys

    /// Commands whose Mac chord is another one here, not the same key with Ctrl. The rest of the app, the safety gate
    /// included, speaks the Mac's; only what is typed changes.
    static func chord(for combo: KeyCombo) -> (key: String, modifiers: Set<Modifier>) {
        switch (combo.key, combo.modifiers) {
        case ("f", [.command, .control]): ("f11", [])
        case ("q", [.command]): ("f4", [.option])
        // "Minimiza a janela", "esconde o Firefox": Super+H does both here. With Ctrl they are other commands.
        case ("m", [.command]), ("h", [.command]): ("minimize", [])
        // Half of the screen: Super and an arrow.
        case ("left", [.control, .function]): ("half-left", [])
        case ("right", [.control, .function]): ("half-right", [])
        case ("f", [.control, .function]): ("maximize", [])
        case ("delete", [.command, .option]): ("forward-delete", [.shift])
        case ("up", [.command]): ("home", [.control])
        case ("down", [.command]): ("end", [.control])
        case ("left-bracket", [.command]): ("left", [.option])
        case ("right-bracket", [.command]): ("right", [.option])
        // The whole screen to a file; alone, the key opens a window to choose a part.
        case ("print-screen", []): ("print-screen", [.shift])
        default: (combo.key, combo.modifiers)
        }
    }

    /// The symbols of X11, in the order they are pressed.
    static func symbols(for combo: KeyCombo) throws -> [UInt32] {
        let chord = chord(for: combo)
        var symbols: [UInt32] = []
        if !chord.modifiers.isDisjoint(with: [.control, .command]) { symbols.append(0xFFE3) }
        if chord.modifiers.contains(.option) { symbols.append(0xFFE9) }
        if chord.modifiers.contains(.shift) { symbols.append(0xFFE1) }
        if ["show-desktop", "minimize", "maximize", "half-left", "half-right"].contains(chord.key) { symbols.append(0xFFEB) }
        return symbols + [try symbol(for: chord.key)]
    }

    static func symbol(for key: String) throws -> UInt32 {
        let named: [String: UInt32] = [
            "return": 0xFF0D, "escape": 0xFF1B, "tab": 0xFF09, "space": 0x20, "delete": 0xFF08, "forward-delete": 0xFFFF,
            "home": 0xFF50, "end": 0xFF57, "page-up": 0xFF55, "page-down": 0xFF56, "up": 0xFF52, "down": 0xFF54, "left": 0xFF51,
            "right": 0xFF53, "comma": 0x2C, "period": 0x2E, "slash": 0x2F, "backslash": 0x5C, "minus": 0x2D, "equal": 0x3D,
            "left-bracket": 0x5B, "right-bracket": 0x5D, "semicolon": 0x3B, "quote": 0x27, "grave": 0x60,
            "media-play-pause": 0x1008_FF14, "media-next": 0x1008_FF17, "media-previous": 0x1008_FF16,
            "volume-up": 0x1008_FF13, "volume-down": 0x1008_FF11, "volume-mute": 0x1008_FF12,
            "print-screen": 0xFF61, "show-desktop": 0x64, "minimize": 0x68, "maximize": 0xFF52, "half-left": 0xFF51, "half-right": 0xFF53, "start-menu": 0xFFEB,
        ]
        if let symbol = named[key] { return symbol }
        if key.count == 1, let letter = key.lowercased().first, let code = letter.asciiValue, letter.isLetter || letter.isNumber { return UInt32(code) }
        if key.hasPrefix("f"), let number = UInt32(key.dropFirst()), (1...24).contains(number) { return 0xFFBD + number }
        // Another key in its place would do something nobody asked for.
        throw VersaillesError.invalidInput("No Linux key for canonical key: \(key)")
    }

    /// The keys of a text of plain letters, or nil when one of them is on no keyboard for sure.
    static func symbols(typing text: String) -> [UInt32]? {
        var symbols: [UInt32] = []
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0D: symbols.append(0xFF0D)
            case 0x09: symbols.append(0xFF09)
            case 0x20...0x7E: symbols.append(scalar.value)
            default: return nil
            }
        }
        return symbols
    }
}

/// What the Window menu does on the Mac for the window in front: the shell does it here, for any program. As keys, F11 is a
/// switch that could enter instead of leaving, and Esc takes few programs out of full screen.
struct LinuxWindowCommand: MenuCommandPressing {
    private let shell = GnomeShell()
    private struct FullScreen: Encodable, Sendable { var id: UInt64, on: Bool, byKey: Bool }

    func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        guard let on = Self.entersFullScreen(titles), let window = try? await shell.state().front, window.pid == app.pid,
              (try? await shell.call(
                "FullScreen", FullScreen(id: window.id, on: on, byKey: KnownApplications.isBrowser(app.bundleID)), as: Bool.self)) == true
        else { return .notPressed }
        return .pressed
    }

    /// Nil when the item is another one: no program has a menu bar to look for it in.
    static func entersFullScreen(_ titles: [String]) -> Bool? {
        [true, false].first { ScreenIntentResolver.fullScreenMenuTitles(enter: $0) == titles }
    }

    func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome {
        guard let side = ["Left", "Right"].first(where: titles.contains)?.lowercased(),
              let window = try? await shell.state().front, window.pid == app.pid,
              let symbols = try? LinuxInputDriver.symbols(for: KeyCombo(key: side, modifiers: [.control, .function])),
              (try? await shell.call("Keys", LinuxInputDriver.Keys(symbols: symbols))) != nil else { return .notPressed }
        return .pressed
    }
}
