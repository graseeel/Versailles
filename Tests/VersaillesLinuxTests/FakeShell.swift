import CLinux
import Foundation
import Glibc
import Synchronization
@testable import VersaillesLinux

/// The extension, for tests on a computer without GNOME: the other end of a private way like the one `channel.js` makes. It writes
/// down what it is asked, answers what the test says, and tells what the test tells it to.
///
///     let extensionOfGnome = FakeShell()
///     extensionOfGnome.tell("gesture", #"{"phase":"pressed"}"#)
///     let shell = GnomeShell(bus: extensionOfGnome.way)
final class FakeShell: @unchecked Sendable {
    struct Call: Equatable { var method: String, arguments: String }

    /// For `GnomeShell(bus:)`.
    let way: SessionBus
    private nonisolated(unsafe) var connection: OpaquePointer?
    private let asked = Mutex<[Call]>([])
    private let answer: @Sendable (String) -> String?
    /// What it draws when asked for a picture. Nil: it refuses. It also does, after drawing it, when it has no answer to `Picture`.
    private let picture: Data?
    private let last = Mutex<UInt64>(0)
    private let calls: AsyncStream<Call>, heard: AsyncStream<Call>.Continuation

    var everythingAsked: [Call] { asked.withLock { $0 } }

    /// - Parameter answer: the JSON the extension answers to a method. Nil: it refuses.
    init(picture: Data? = nil, answer: @escaping @Sendable (String) -> String? = { _ in "null" }) {
        (self.picture, self.answer) = (picture, answer)
        (calls, heard) = AsyncStream.makeStream()
        var ends: [Int32] = [-1, -1]
        socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue | SOCK_CLOEXEC.rawValue), 0, &ends)
        // Each side waits for the other to say who it is.
        let server = ends[0], isReady = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var other: OpaquePointer?
        Thread.detachNewThread {
            let socket = g_socket_new_from_fd(server, nil)!
            let stream = g_socket_connection_factory_create_connection(socket)!
            let guid = g_dbus_generate_guid()
            // 2: the side that asks who the other is. 16: nothing is heard before there is who answers.
            other = UnsafeMutableRawPointer(stream).withMemoryRebound(to: GIOStream.self, capacity: 1) {
                g_dbus_connection_new_sync($0, guid, GDBusConnectionFlags(rawValue: 2 | 16), nil, nil, nil)
            }
            g_free(guid)
            isReady.signal()
        }
        way = SessionBus(connection: ShellChannel.connect(ends[1], to: getpid()))
        isReady.wait()
        connection = other
        listen()
    }

    private func listen() {
        let node = g_dbus_node_info_new_for_xml("""
            <node><interface name="\(GnomeShell.name)">
              <method name="Call"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
              <method name="Picture"><arg type="h" direction="in"/><arg type="b" direction="in"/></method>
              <signal name="Event"><arg type="s"/></signal>
            </interface></node>
            """, nil)
        var table = GDBusInterfaceVTable()
        table.method_call = { _, _, _, _, method, values, invocation, context in
            Unmanaged<FakeShell>.fromOpaque(context!).takeUnretainedValue()
                .serve(String(cString: method!), BusValue(values!), invocation!)
        }
        g_dbus_connection_register_object(connection, GnomeShell.path, g_dbus_node_info_lookup_interface(node, GnomeShell.name), &table,
                                          // It stays for as long as there is who asks.
                                          Unmanaged.passRetained(self).toOpaque(), { Unmanaged<FakeShell>.fromOpaque($0!).release() }, nil)
        g_dbus_connection_start_message_processing(connection)
    }

    private func serve(_ method: String, _ values: BusValue, _ invocation: OpaquePointer) {
        let call = method == "Picture" ? Call(method: method, arguments: "") : Call(method: values[0]?.text ?? "", arguments: values[1]?.text ?? "")
        asked.withLock { $0.append(call) }
        heard.yield(call)
        func refuse() { g_dbus_method_invocation_return_dbus_error(invocation, GnomeShell.name + ".Failed", "No") }
        guard method == "Picture" else {
            guard let text = answer(call.method) else { return refuse() }
            var parts: [OpaquePointer?] = [g_variant_new_string(text)]
            return g_dbus_method_invocation_return_value(invocation, g_variant_new_tuple(&parts, 1))
        }
        guard let picture else { return refuse() }
        let file = g_unix_fd_list_get(g_dbus_message_get_unix_fd_list(g_dbus_method_invocation_get_message(invocation)), 0, nil)
        nonisolated(unsafe) let waiting = invocation
        // The way holds little at a time: the reader has to be reading already.
        Thread.detachNewThread {
            try? FileHandle(fileDescriptor: file, closeOnDealloc: true).write(contentsOf: picture)
            guard self.answer(method) != nil else { return g_dbus_method_invocation_return_dbus_error(waiting, GnomeShell.name + ".Failed", "No") }
            g_dbus_method_invocation_return_value(waiting, nil)
        }
    }

    /// Tells the program something, as `Program.tell` does. The number of the message, for the ones about it.
    @discardableResult
    func tell(_ kind: String, _ details: String = "{}", lasts: Duration? = nil, about: UInt64? = nil) -> UInt64 {
        let id = last.withLock { $0 += 1; return $0 }
        let at = DispatchTime.now().uptimeNanoseconds / 1000
        let until = lasts.map { #","until":\#(at + UInt64($0 / .microseconds(1)))"# } ?? "", before = about.map { #","about":\#($0)"# } ?? ""
        send(#"{"version":1,"id":\#(id),"at":\#(at)\#(until)\#(before),"kind":"\#(kind)","details":\#(details)}"#)
        return id
    }

    func send(_ message: String) {
        var parts: [OpaquePointer?] = [g_variant_new_string(message)]
        g_dbus_connection_emit_signal(connection, nil, GnomeShell.path, GnomeShell.name, "Event", g_variant_new_tuple(&parts, 1), nil)
    }

    /// Waits until it is asked for this.
    func wasAsked(_ method: String) async { for await call in calls where call.method == method { return } }

    /// The extension goes away.
    func close() { g_dbus_connection_close_sync(connection, nil, nil) }
}
