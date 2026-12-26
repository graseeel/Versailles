import CLinux
import Foundation
import Synchronization
import VersaillesCore

/// What a program answered through the bus.
enum BusValue: Sendable, Equatable {
    case text(String)
    case number(Double)
    case flag(Bool)
    case list([BusValue])

    init(_ value: OpaquePointer) {
        switch g_variant_classify(value) {
        case G_VARIANT_CLASS_STRING, G_VARIANT_CLASS_OBJECT_PATH, G_VARIANT_CLASS_SIGNATURE:
            self = .text(String(cString: g_variant_get_string(value, nil)))
        case G_VARIANT_CLASS_BOOLEAN: self = .flag(g_variant_get_boolean(value) != 0)
        case G_VARIANT_CLASS_BYTE: self = .number(Double(g_variant_get_byte(value)))
        case G_VARIANT_CLASS_INT16: self = .number(Double(g_variant_get_int16(value)))
        case G_VARIANT_CLASS_UINT16: self = .number(Double(g_variant_get_uint16(value)))
        case G_VARIANT_CLASS_INT32: self = .number(Double(g_variant_get_int32(value)))
        case G_VARIANT_CLASS_UINT32: self = .number(Double(g_variant_get_uint32(value)))
        case G_VARIANT_CLASS_INT64: self = .number(Double(g_variant_get_int64(value)))
        case G_VARIANT_CLASS_UINT64: self = .number(Double(g_variant_get_uint64(value)))
        case G_VARIANT_CLASS_HANDLE: self = .number(Double(g_variant_get_handle(value)))
        case G_VARIANT_CLASS_DOUBLE: self = .number(g_variant_get_double(value))
        case G_VARIANT_CLASS_VARIANT:
            let inside = g_variant_get_variant(value)!
            defer { g_variant_unref(inside) }
            self = BusValue(inside)
        default:
            self = .list((0..<g_variant_n_children(value)).map { index in
                let child = g_variant_get_child_value(value, index)!
                defer { g_variant_unref(child) }
                return BusValue(child)
            })
        }
    }

    var text: String? { if case let .text(text) = self { text } else { nil } }
    var number: Double? { if case let .number(number) = self { number } else { nil } }
    var flag: Bool? { if case let .flag(flag) = self { flag } else { nil } }
    var list: [BusValue] { if case let .list(list) = self { list } else { [] } }

    /// The nth value, of a list or of what a method gives back.
    subscript(index: Int) -> BusValue? { list.indices.contains(index) ? list[index] : nil }
    /// A value of a dictionary, by its key.
    subscript(key: String) -> BusValue? { list.first { $0[0]?.text == key }?[1] }
}

enum BusArgument: Sendable {
    case text(String), int(Int32), unsigned(UInt32), number(Double), flag(Bool), handle(Int32), texts([String])
    /// Anything else, written as GLib writes it: `("(ai)", "([1, 2],)")`. Only for texts of this program, never of a person.
    case written(type: String, String)
    /// A value inside a box, as setting a property wants it.
    indirect case boxed(BusArgument)

    fileprivate var variant: OpaquePointer {
        switch self {
        case let .text(text): g_variant_new_string(text)
        case let .int(number): g_variant_new_int32(number)
        case let .unsigned(number): g_variant_new_uint32(number)
        case let .number(number): g_variant_new_double(number)
        case let .flag(flag): g_variant_new_boolean(flag ? 1 : 0)
        case let .handle(index): g_variant_new_handle(index)
        case let .texts(texts):
            texts.map { g_variant_new_string($0) as OpaquePointer? }.withUnsafeBufferPointer {
                g_variant_new_array(Self.textType, $0.baseAddress, gsize($0.count))
            }
        case let .written(type, text):
            g_variant_parse(g_variant_type_new(type), text, nil, nil, nil)
        case let .boxed(value): g_variant_new_variant(value.variant)
        }
    }

    private nonisolated(unsafe) static let textType = g_variant_type_new("s")!
}

/// A bus the programs of the desktop talk through. The calls wait for nobody: many may be under way at once.
final class SessionBus: @unchecked Sendable {
    /// The programs of the person who is using the computer.
    static let session = SessionBus(connection: g_bus_get_sync(G_BUS_TYPE_SESSION, nil, nil))

    /// Whether there is a bus at all: there is none in a container or over SSH.
    var isOpen: Bool { connection != nil }

    // GDBusConnection may be used from any thread.
    private nonisolated(unsafe) let connection: OpaquePointer?

    /// The answers arrive on the main loop of GLib, which no other part of the program runs. It sleeps while nothing comes.
    private static let loop: Void = {
        let thread = Thread {
            g_main_loop_run(g_main_loop_new(nil, 0))
        }
        thread.name = "versailles.bus"
        thread.start()
    }()

    init(connection: OpaquePointer?) {
        Self.loop
        self.connection = connection
        // It would end the program with the bus.
        if let connection { g_dbus_connection_set_exit_on_close(connection, 0) }
    }

    convenience init(address: String) {
        self.init(connection: g_dbus_connection_new_for_address_sync(
            // As a client, of a bus with many programs.
            address, GDBusConnectionFlags(rawValue: 1 << 0 | 1 << 3), nil, nil, nil))
    }

    private final class Waiting: Sendable {
        let answer: CheckedContinuation<BusValue, Error>
        let operation: String
        init(_ answer: CheckedContinuation<BusValue, Error>, _ operation: String) { (self.answer, self.operation) = (answer, operation) }
    }

    /// - Parameter files: descriptors the other program receives a copy of; a `.handle` argument is a place in this list.
    @discardableResult
    func call(_ destination: String, _ path: String, _ interface: String, _ method: String, _ arguments: [BusArgument] = [],
              files: [Int32] = [], timeout: Duration = .seconds(1)) async throws -> BusValue {
        guard let connection else { throw VersaillesError.unsupported("There is no desktop session here") }
        return try await withCheckedThrowingContinuation { answer in
            let waiting = Unmanaged.passRetained(Waiting(answer, "\(interface).\(method)")).toOpaque()
            let list = files.isEmpty ? nil : g_unix_fd_list_new()
            for file in files { g_unix_fd_list_append(list, file, nil) }
            let milliseconds = Int32(timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000)
            g_dbus_connection_call_with_unix_fd_list(
                connection, destination, path, interface, method, Self.tuple(arguments), nil, GDBusCallFlags(rawValue: 0), milliseconds, list, nil,
                { source, result, context in
                    let waiting = Unmanaged<Waiting>.fromOpaque(context!).takeRetainedValue()
                    var error: UnsafeMutablePointer<GError>?
                    let connection = OpaquePointer(source!)
                    if let value = g_dbus_connection_call_with_unix_fd_list_finish(connection, nil, result, &error) {
                        let read = BusValue(value)
                        g_variant_unref(value)
                        waiting.answer.resume(returning: read)
                    } else {
                        // The message may quote what the other program shows: only its number is told.
                        let code = error?.pointee.code ?? 0
                        g_clear_error(&error)
                        waiting.answer.resume(throwing: VersaillesError.system(operation: waiting.operation, code: code))
                    }
                }, waiting)
            if let list { g_object_unref(UnsafeMutableRawPointer(list)) }
        }
    }

    /// Asks and does not look at the answer.
    func send(_ destination: String, _ path: String, _ interface: String, _ method: String, _ arguments: [BusArgument]) {
        guard let connection else { return }
        g_dbus_connection_call(connection, destination, path, interface, method, Self.tuple(arguments), nil, GDBusCallFlags(rawValue: 0), 1000, nil, nil, nil)
    }

    /// Tells one program something, and leaves only once it is on its way.
    func tell(_ destination: String, _ path: String, _ interface: String, _ signal: String) {
        guard let connection else { return }
        g_dbus_connection_emit_signal(connection, destination, path, interface, signal, nil, nil)
        g_dbus_connection_flush_sync(connection, nil, nil)
    }

    /// Asks and waits here for the answer.
    func callNow(_ destination: String, _ path: String, _ interface: String, _ method: String, _ arguments: [BusArgument]) -> BusValue? {
        guard let connection, let answer = g_dbus_connection_call_sync(
            connection, destination, path, interface, method, Self.tuple(arguments), nil, GDBusCallFlags(rawValue: 0), 1000, nil, nil) else { return nil }
        defer { g_variant_unref(answer) }
        return BusValue(answer)
    }

    private static func tuple(_ arguments: [BusArgument]) -> OpaquePointer? {
        arguments.map { $0.variant as OpaquePointer? }.withUnsafeBufferPointer { g_variant_new_tuple($0.baseAddress, gsize($0.count)) }
    }

    // MARK: What the programs tell by themselves

    struct Signal: Sendable {
        /// Empty on a connection with one other side only.
        var sender: String
        var path: String
        var interface: String
        var member: String
        var values: BusValue
    }

    private final class Listener: Sendable {
        let heard: @Sendable (Signal) -> Void
        init(_ heard: @escaping @Sendable (Signal) -> Void) { self.heard = heard }
    }

    /// Hears a signal until the subscription it gives back is let go of.
    func listen(from sender: String? = nil, interface: String, member: String? = nil,
                _ heard: @escaping @Sendable (Signal) -> Void) -> Subscription {
        guard let connection else { return Subscription {} }
        let id = g_dbus_connection_signal_subscribe(
            connection, sender, interface, member, nil, nil, GDBusSignalFlags(rawValue: 0),
            { _, sender, path, interface, member, values, context in
                guard let path, let interface, let member, let values, let context else { return }
                Unmanaged<Listener>.fromOpaque(context).takeUnretainedValue().heard(Signal(
                    sender: sender.map { String(cString: $0) } ?? "", path: String(cString: path), interface: String(cString: interface),
                    member: String(cString: member), values: BusValue(values)))
            },
            Unmanaged.passRetained(Listener(heard)).toOpaque(),
            { Unmanaged<Listener>.fromOpaque($0!).release() })
        return Subscription { [self] in g_dbus_connection_signal_unsubscribe(self.connection, id) }
    }

    /// The other side closed it, or is gone. Told once.
    func onClose(_ work: @escaping @Sendable () -> Void) {
        guard let connection else { return }
        let closed: @convention(c) (UnsafeMutableRawPointer?, gboolean, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void = { _, _, _, context in
            Unmanaged<Closing>.fromOpaque(context!).takeUnretainedValue().tell()
        }
        let closing = Closing(work)
        g_signal_connect_data(UnsafeMutableRawPointer(connection), "closed", unsafeBitCast(closed, to: GCallback.self),
                              Unmanaged.passRetained(closing).toOpaque(), { context, _ in Unmanaged<Closing>.fromOpaque(context!).release() },
                              GConnectFlags(rawValue: 0))
        if g_dbus_connection_is_closed(connection) != 0 { closing.tell() }
    }

    private final class Closing: Sendable {
        private let work: Mutex<(@Sendable () -> Void)?>
        init(_ work: @escaping @Sendable () -> Void) { self.work = Mutex(work) }
        func tell() { work.withLock { defer { $0 = nil }; return $0 }?() }
    }

    final class Subscription: Sendable {
        private let end: @Sendable () -> Void
        init(_ end: @escaping @Sendable () -> Void) { self.end = end }
        deinit { end() }
    }

    /// The process behind a name of the bus.
    func process(of name: String) async throws -> Int32 {
        let answer = try await call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                    "GetConnectionUnixProcessID", [.text(name)])
        return Int32(answer[0]?.number ?? 0)
    }
}
