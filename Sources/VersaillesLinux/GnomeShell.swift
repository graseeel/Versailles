import CLinux
import Foundation
import Glibc
import Synchronization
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
    func place(sized root: Rect?) -> Rect? { match(root)?.place }

    /// `scale`: the pixels an old program counts in each point, on a screen that shows everything larger.
    private func match(_ root: Rect?) -> (place: Rect, scale: Double)? {
        guard let root else { return nil }
        let places = [frame, surface].compactMap { $0 }.filter { $0.size.width > 0 && $0.size.height > 0 }
        if let place = places.first(where: { abs($0.size.width - root.size.width) < 2 && abs($0.size.height - root.size.height) < 2 }) { return (place, 1) }
        guard x11 else { return nil }
        for place in places {
            let scale = root.size.width / place.size.width
            if scale > 1, abs(root.size.height / place.size.height - scale) < 0.02 * scale { return (place, scale) }
        }
        return nil
    }

    /// From what a program says to the screen. Some count from the shadow around the window, and say so in the place of the
    /// window itself or in its size.
    func layout(root: Rect?) -> WindowLayout {
        let (place, scale) = match(root) ?? (frame, 1)
        return WindowLayout(offset: Point(x: place.minX - (root?.minX ?? 0) / scale, y: place.minY - (root?.minY ?? 0) / scale), scale: scale)
    }

    var appRef: AppRef { applicationReference(pid: pid, desktopFile: app, wmClass: wmClass, title: title) }
}

/// Where the window of a program is, for the places it tells.
struct WindowLayout: Equatable, Sendable {
    var offset: Point
    var scale = 1.0

    func onScreen(_ rect: Rect) -> Rect {
        let rect = rect.divided(by: scale)
        return Rect(x: rect.minX + offset.x, y: rect.minY + offset.y, width: rect.size.width, height: rect.size.height)
    }

    func inWindow(_ point: Point) -> Point { Point(x: (point.x - offset.x) * scale, y: (point.y - offset.y) * scale) }
}

extension Rect {
    func divided(by scale: Double) -> Rect {
        scale == 1 ? self : Rect(x: minX / scale, y: minY / scale, width: size.width / scale, height: size.height / scale)
    }

    init(numbers: [Double]) throws {
        guard numbers.count == 4 else { throw VersaillesError.system(operation: "shell.frame", code: 0) }
        self.init(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

struct ShellState: Decodable, Sendable {
    /// Some screen shows everything larger, and then not every program counts the same way.
    var isEnlarged: Bool { screens.contains { $0.scale != 1 } }

    func scale(of window: ShellWindow) -> Double { screens.first { $0.rect.contains(window.frame.center) }?.scale ?? 1 }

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
/// move the mouse on Wayland. It answers only the program it started, by the way it gave to it (`ShellChannel`).
struct GnomeShell: Sendable {
    static let name = "dev.versailles.Shell", path = "/dev/versailles/Shell", extensionID = "versailles@versailles.dev"
    private let bus: SessionBus

    init(bus: SessionBus = ShellChannel.bus) { self.bus = bus }

    /// Nothing to tell, which the extension answers with `null`. Read as an optional, `try?` would take it for a failure.
    struct None: Codable, Sendable {
        init() {}
        init(from _: Decoder) throws {}
    }

    @discardableResult
    func call<Answer: Decodable>(_ method: String, _ arguments: some Encodable & Sendable = None(),
                                 as answer: Answer.Type = None.self) async throws -> Answer {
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

    /// How many times something was copied. A clock when an older extension does not count: then no copy is said to have failed.
    func copies() -> Int { callNow("Copies", as: Int.self) ?? Int(DispatchTime.now().uptimeNanoseconds) }

    /// None while the system asks the person something: that is only for them, and what is behind it waits.
    func state() async throws -> ShellState { try await call("Windows", as: ShellState.self).whenFree() }

    /// Whether the extension answers this program.
    func answers() async -> Bool { (try? await call("Windows", as: ShellState.self)) != nil }

    /// The whole desktop as a PNG, by a socket of its own, which nothing else can open: it never becomes a file.
    func picture(cursor: Bool) async throws -> Data {
        var ends: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &ends) == 0 else {
            throw VersaillesError.system(operation: "capture.memory", code: errno)
        }
        let (ours, theirs) = (ends[0], ends[1])
        async let picture = withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                var data = Data(), part = [UInt8](repeating: 0, count: 1 << 18), count = 0
                repeat {
                    count = read(ours, &part, part.count)
                    if count > 0 { data.append(contentsOf: part[..<count]) }
                } while count > 0 || (count < 0 && errno == EINTR)
                let isWhole = count == 0
                close(ours)
                // Part of a picture is none.
                done.resume(returning: isWhole ? data : Data())
            }
        }
        let written = await Result { try await bus.call(Self.name, Self.path, Self.name, "Picture", [.handle(0), .flag(cursor)], files: [theirs], timeout: .seconds(5)) }
        // Whoever still has a copy of that end, nothing more comes from it.
        shutdown(theirs, Int32(SHUT_WR))
        close(theirs)
        let data = await picture
        _ = try written.get()
        guard !data.isEmpty else { throw VersaillesError.system(operation: "capture.read", code: 0) }
        return data
    }

    /// What the extension tells this program and no other, while it may still be acted on.
    func events(_ heard: @escaping @Sendable (ShellMessage) -> Void) -> SessionBus.Subscription {
        let inbox = Mutex(ShellInbox())
        return bus.listen(interface: Self.name, member: "Event") { signal in
            guard let text = signal.values[0]?.text, let message = inbox.withLock({ $0.take(Data(text.utf8)) }) else { return }
            heard(message)
        }
    }
}
