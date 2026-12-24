import CLinux
import Foundation
import Glibc
import VersaillesCore

/// One window, as the shell tells it. In points of the screen, the same the mouse moves in.
struct ShellWindow: Decodable, Sendable, Equatable {
    var id: UInt64
    var pid: Int32
    var title: String
    /// `MetaWindowType`: 0 normal, 1 desktop, 2 dock, 3 dialog, 4 modal dialog; the menus come from 8 on.
    var kind: Int
    /// The file that describes its application, `org.gnome.Calculator.desktop`.
    var app: String?
    var wmClass: String?
    var frame: Rect
    /// With the shadow around it. Nil from an older extension.
    var surface: Rect?
    var focused: Bool
    /// Drawn by the layer for old programs, which counts in pixels.
    var x11: Bool
    var shown: Bool

    enum CodingKeys: CodingKey { case id, pid, title, kind, app, wmClass, frame, surface, focused, x11, shown }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UInt64.self, forKey: .id)
        pid = try values.decode(Int32.self, forKey: .pid)
        title = try values.decode(String.self, forKey: .title)
        kind = try values.decode(Int.self, forKey: .kind)
        app = try values.decodeIfPresent(String.self, forKey: .app)
        wmClass = try values.decodeIfPresent(String.self, forKey: .wmClass)
        frame = try Rect(numbers: values.decode([Double].self, forKey: .frame))
        surface = try values.decodeIfPresent([Double].self, forKey: .surface).map(Rect.init(numbers:))
        focused = try values.decode(Bool.self, forKey: .focused)
        x11 = try values.decode(Bool.self, forKey: .x11)
        shown = try values.decode(Bool.self, forKey: .shown)
    }

    /// A program's own window, not its menus nor the desktop.
    var isMain: Bool { [0, 3, 4, 5].contains(kind) }

    /// The window as its program counts it, told by the size the program gives: Chrome's has the shadow, most have not.
    /// Nil when it is the size of neither.
    func place(sized root: Rect?) -> Rect? {
        [frame, surface].compactMap { $0 }.first {
            guard let root else { return false }
            return abs($0.size.width - root.size.width) < 2 && abs($0.size.height - root.size.height) < 2
        }
    }

    var appRef: AppRef { applicationReference(pid: pid, desktopFile: app, wmClass: wmClass, title: title) }
}

extension Rect {
    init(numbers: [Double]) throws {
        guard numbers.count == 4 else { throw VersaillesError.system(operation: "shell.frame", code: 0) }
        self.init(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

struct ShellState: Decodable, Sendable {
    struct Screen: Decodable, Sendable {
        var frame: [Double]
        var primary: Bool
        var scale: Double
        var rect: Rect { (try? Rect(numbers: frame)) ?? Rect(x: 0, y: 0, width: 0, height: 0) }
    }

    /// The one in front first.
    var windows: [ShellWindow]
    var screens: [Screen]
    var pointer: [Double]
    var overview: Bool
    /// The system asks the person something over everything, as the administrator's password. Nil from an older extension:
    /// after an update, the one GNOME loaded at the last login stays until the next.
    var asking: Bool?

    /// The window that has the keyboard. None does in the overview, which is how a session starts, nor while a balloon of a
    /// program is open: it is then the one on top.
    var front: ShellWindow? { windows.first { $0.focused } ?? windows.first { $0.shown && $0.isMain } }

    func whenFree() throws -> Self {
        guard asking != true else { throw VersaillesError.unsupported("The system is asking the person something") }
        return self
    }

    /// The window of a program to read: the one with the keyboard, else the one in front of its others.
    func window(of pid: Int32) -> ShellWindow? {
        let own = windows.filter { $0.pid == pid && $0.shown && $0.isMain }
        return own.first { $0.focused } ?? own.first
    }

    /// The window a click at `point` would reach.
    func window(at point: Point) -> ShellWindow? { windows.first { $0.shown && $0.frame.contains(point) } }
}

/// The extension of Versailles in the GNOME Shell (`Resources/linux`), the only one that may see the windows, press keys and
/// move the mouse on Wayland.
struct GnomeShell: Sendable {
    static let name = "dev.versailles.Shell", path = "/dev/versailles/Shell", extensionID = "versailles@versailles.dev"
    private let bus: SessionBus

    init(bus: SessionBus = .session) { self.bus = bus }

    struct None: Codable, Sendable {}

    @discardableResult
    func call<Answer: Decodable>(_ method: String, _ arguments: some Encodable & Sendable = None(),
                                 as answer: Answer.Type = None?.self) async throws -> Answer {
        let text = String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self)
        let reply = try await bus.call(Self.name, Self.path, Self.name, "Call", [.text(method), .text(text)], timeout: .seconds(4))
        return try JSONDecoder().decode(Answer.self, from: Data((reply[0]?.text ?? "null").utf8))
    }

    /// Without waiting for it, and after everything asked before.
    func send(_ method: String, _ arguments: some Encodable & Sendable = None()) {
        guard let data = try? JSONEncoder().encode(arguments) else { return }
        bus.send(Self.name, Self.path, Self.name, "Call", [.text(method), .text(String(decoding: data, as: UTF8.self))])
    }

    /// Waiting here for the answer, for the few places that cannot wait otherwise. Nil without one.
    func callNow<Answer: Decodable>(_ method: String, _ arguments: some Encodable & Sendable = None(), as answer: Answer.Type) -> Answer? {
        guard let data = try? JSONEncoder().encode(arguments),
              let reply = bus.callNow(Self.name, Self.path, Self.name, "Call", [.text(method), .text(String(decoding: data, as: UTF8.self))])?[0]?.text
        else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: Data(reply.utf8))
    }

    /// Whether the extension is there, waiting for the answer.
    func answersNow() -> Bool { callNow("Windows", as: ShellState.self) != nil }

    /// "" when nothing is copied, nil when it is something else than text or nobody knows.
    func copiedText() -> String? { callNow("Copied", as: String.self) }

    /// None while the system asks the person something: that is only for them, and what is behind it waits.
    func state() async throws -> ShellState { try await call("Windows", as: ShellState.self).whenFree() }

    /// Whether the extension answers this program.
    func answers() async -> Bool { (try? await call("Windows", as: ShellState.self)) != nil }

    /// The whole desktop as a PNG, written by the shell into memory: it never becomes a file.
    func picture(cursor: Bool) async throws -> Data {
        let file = memfd_create("versailles-screen", 1 /* closed in the programs this one starts */)
        guard file >= 0 else { throw VersaillesError.system(operation: "capture.memory", code: errno) }
        defer { close(file) }
        try await bus.call(Self.name, Self.path, Self.name, "Picture", [.handle(0), .flag(cursor)], files: [file], timeout: .seconds(5))
        let size = Int(lseek(file, 0, SEEK_END))
        var data = Data(count: max(0, size))
        let read = data.withUnsafeMutableBytes { pread(file, $0.baseAddress, size, 0) }
        guard size > 0, read == size else { throw VersaillesError.system(operation: "capture.read", code: errno) }
        return data
    }

    /// What the extension tells this program and no other.
    func events(_ heard: @escaping @Sendable (String, Data) -> Void) -> SessionBus.Subscription {
        bus.listen(from: Self.name, interface: Self.name, member: "Event") { signal in
            guard let kind = signal.values[0]?.text, let details = signal.values[1]?.text else { return }
            heard(kind, Data(details.utf8))
        }
    }
}
