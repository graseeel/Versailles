import Foundation
import VersaillesCore
import VersaillesRuntime

/// One thing the extension tells this program: what the person did, whether they are at the computer, which window came to the
/// front. The table for who writes them is in `docs/arquitetura/linux.md`, and `channel.js` sends them.
struct ShellMessage: Equatable, Sendable {
    /// GNOME keeps the extension it loaded at the last login. One that speaks another version is not talked to until the next.
    static let version = 1

    enum Input: String, Decodable, Sendable { case key, click, escape }

    enum Gesture: String, Decodable, Sendable {
        case pressed, repeated, released, cancelled

        /// For the Mac's rule (`ShortcutHold`), which knows no repetition.
        var phase: ShortcutPhase? {
            switch self {
            case .pressed: .pressed
            case .released: .released
            case .cancelled: .cancelled
            case .repeated: nil
            }
        }
    }

    enum WindowChange: String, Decodable, Sendable { case opened, changed, closed }

    /// Why nobody is at the computer: the screen is locked, or the extension was turned off.
    enum Absence: String, Decodable, Sendable { case locked, off }

    enum Event: Equatable, Sendable {
        /// The keys of the shortcut, as they move. The ones after the press are about it.
        case gesture(Gesture)
        /// Nil when the person is there.
        case presence(Absence?)
        /// `window` is nil once it closed.
        case window(WindowChange, id: UInt64, window: ShellWindow?)
        /// The window that has the keyboard, and whether a field in it takes text.
        case focus(window: UInt64?, takesText: Bool)
        case input(Input, at: Point?)
        case action(WindowsUIAction)
        /// What the message it is about said does not hold any more.
        case takenBack
    }

    /// Counts up, one at a time.
    var id: UInt64
    /// When it happened, in nanoseconds of the clock of `DispatchTime` and `MicrophoneTail`.
    var at: UInt64
    /// Too old to act on from then on. Nil for what stops, refuses or takes back, which always counts, whatever the message says.
    var until: UInt64?
    /// The message it goes on from.
    var about: UInt64?
    var event: Event

    func isCurrent(at now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Bool { until.map { (at..<$0).contains(now) } ?? true }
}

private extension ShellMessage.Event {
    /// It starts or approves something, or says how things are now.
    var growsOld: Bool {
        switch self {
        case .gesture(.pressed), .window, .focus, .action(.hotkeyPressed), .action(.invocationVoiceToggle), .action(.invocationTextSubmitted),
             .action(.confirmationResolved(_, approved: true)): true
        default: false
        }
    }
}

extension ShellMessage: Decodable {
    private enum Key: CodingKey { case version, id, at, until, about, kind, details }
    private enum Detail: CodingKey { case phase, here, why, change, id, window, takesText, x, y, text }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        func broken(_ key: Key) -> DecodingError { .dataCorruptedError(forKey: key, in: values, debugDescription: "Not a message of version \(Self.version)") }
        guard try values.decode(Int.self, forKey: .version) == Self.version else { throw broken(.version) }
        func moment(_ key: Key) throws -> UInt64? {
            guard let microseconds = try values.decodeIfPresent(UInt64.self, forKey: key) else { return nil }
            let (nanoseconds, isTooLarge) = microseconds.multipliedReportingOverflow(by: 1000)
            guard !isTooLarge else { throw broken(key) }
            return nanoseconds
        }
        id = try values.decode(UInt64.self, forKey: .id)
        guard let at = try moment(.at) else { throw broken(.at) }
        self.at = at
        let until = try moment(.until)
        about = try values.decodeIfPresent(UInt64.self, forKey: .about)
        let details = try values.nestedContainer(keyedBy: Detail.self, forKey: .details)
        let kind = try values.decode(String.self, forKey: .kind)
        switch kind {
        case "gesture": event = .gesture(try details.decode(Gesture.self, forKey: .phase))
        case "presence": event = .presence(try details.decode(Bool.self, forKey: .here) ? nil : try details.decode(Absence.self, forKey: .why))
        case "window":
            event = .window(try details.decode(WindowChange.self, forKey: .change), id: try details.decode(UInt64.self, forKey: .id),
                            window: try details.decodeIfPresent(ShellWindow.self, forKey: .window))
        case "focus": event = .focus(window: try details.decodeIfPresent(UInt64.self, forKey: .id), takesText: try details.decode(Bool.self, forKey: .takesText))
        case "takenBack": event = .takenBack
        case "stop": event = .action(.stopRequested)
        case "approved", "denied": event = .action(.confirmationResolved(requestID: try details.decode(String.self, forKey: .id), approved: kind == "approved"))
        case "shortcut": event = .action(.hotkeyPressed)
        case "text": event = .action(.invocationTextSubmitted(try details.decode(String.self, forKey: .text)))
        case "voice": event = .action(.invocationVoiceToggle)
        case "settings": event = .action(.openSettings)
        case "welcome": event = .action(.openOnboarding)
        case "quit": event = .action(.quitRequested)
        case "cancelled": event = .action(.invocationCancelled)
        case "quiet": event = .action(.invocationListeningStopped)
        case "opened": event = .action(.invocationOpened)
        default:
            guard let input = Input(rawValue: kind) else { throw broken(.kind) }
            let x = try details.decodeIfPresent(Double.self, forKey: .x), y = try details.decodeIfPresent(Double.self, forKey: .y)
            event = .input(input, at: x.flatMap { x in y.map { Point(x: x, y: $0) } })
        }
        // Nothing is started or approved by a message that cannot say until when.
        if event.growsOld { guard let until, until > at else { throw broken(.until) } }
        self.until = event.growsOld ? until : nil
    }
}

/// Lets through what may still be acted on, once and in order.
struct ShellInbox: Sendable {
    private var last: UInt64 = 0
    /// The press whose keys are still down.
    private var press: UInt64?

    mutating func take(_ data: Data, now: UInt64 = DispatchTime.now().uptimeNanoseconds) -> ShellMessage? {
        guard let message = try? JSONDecoder().decode(ShellMessage.self, from: data), message.id > last else { return nil }
        last = message.id
        guard message.isCurrent(at: now) else { return nil }
        guard case let .gesture(gesture) = message.event else { return message }
        if gesture == .pressed {
            press = message.id
            return message
        }
        // Of a press nobody acted on, the release would be a tap of its own.
        guard let press, message.about == press else { return nil }
        if gesture != .repeated { self.press = nil }
        return message
    }
}
