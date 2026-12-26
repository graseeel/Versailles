// The private way between the shell and the Versailles program: a socket made here and given to the program as it starts. It is on
// no bus and has no name, so no other program of the person can open it, listen to it or take the place of either side.
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';
import GnomeDesktop from 'gi://GnomeDesktop';

// Of the messages, as in `ShellMessage.swift` and `docs/arquitetura/linux.md`. The program does not talk to another one.
const VERSION = 1;
// Where the program finds its end of the socket.
const PROGRAM_END = 3;
export const PATH = '/dev/versailles/Shell';
export const NAME = 'dev.versailles.Shell';
const INTERFACE = `<node><interface name="${NAME}">
  <method name="Call"><arg type="s" direction="in" name="method"/><arg type="s" direction="in" name="arguments"/>
    <arg type="s" direction="out" name="answer"/></method>
  <method name="Picture"><arg type="h" direction="in" name="file"/><arg type="b" direction="in" name="cursor"/></method>
  <signal name="Event"><arg type="s" name="message"/></signal>
</interface></node>`;

// How long, in ms, what the person did may still be acted on. What stops or refuses something is not here: it never grows old.
const LASTS = {shortcut: 2000, voice: 2000, text: 30000, pressed: 1500, window: 1000, focus: 1000};
// A program that has not said who it is by then never will.
const MEETING_MS = 30000;

/** The two ends of a connection. The shell has no way to ask for a pair, so it knocks at a door of its own; the system says which
 *  process is at each end, and anything but this one is somebody who got there first. */
function pair() {
    const own = new Gio.Credentials().get_unix_pid();
    const path = `${GLib.get_user_runtime_dir()}/versailles-${GLib.uuid_string_random()}`;
    const socket = () => Gio.Socket.new(Gio.SocketFamily.UNIX, Gio.SocketType.STREAM, Gio.SocketProtocol.DEFAULT);
    const isOwn = end => end.get_credentials().get_unix_pid() === own;
    const door = socket(), theirs = socket();
    // Never waits: the whole desktop would stop with it.
    door.blocking = theirs.blocking = false;
    try {
        const address = Gio.UnixSocketAddress.new(path);
        door.bind(address, false);
        door.listen();
        theirs.connect(address, null);
        if (!isOwn(theirs)) throw new Error('Another program took the place of the channel');
        for (;;) {
            const ours = door.accept(null);
            if (isOwn(ours)) return [ours, theirs];
            ours.close();
        }
    } catch (e) {
        theirs.close();
        throw e;
    } finally {
        door.close();
        GLib.unlink(path);
    }
}

/** One program this shell started, and all it is told and asks. It lives until either side closes. */
export class Program {
    /**
     * @param {string[]} argv the program to start
     * @param {{call: Function, picture: Function, left: Function}} hands do what it asks, and hear once that it left
     * @param {{files?: number[], folder?: string}} terminal its input, output and errors, for the ones started from a terminal
     */
    constructor(argv, hands, {files, folder} = {}) {
        this._hands = hands;
        this._last = 0;
        // What it is told before it can hear.
        this._early = [];
        const [ours, theirs] = pair();
        const launcher = new Gio.SubprocessLauncher({flags: Gio.SubprocessFlags.NONE});
        launcher.set_environ(global.create_app_launch_context(0, -1).get_environment());
        for (const name of ['LD_PRELOAD', 'LD_LIBRARY_PATH', 'LD_AUDIT']) launcher.unsetenv(name);
        launcher.setenv('VERSAILLES_CHANNEL', `${VERSION}`, true);
        if (folder) launcher.set_cwd(folder);
        files?.forEach((file, i) => launcher.take_fd(file, i));
        // A copy, which the launcher closes after handing it over.
        const ends = new Gio.UnixFDList();
        ends.append(theirs.get_fd());
        launcher.take_fd(ends.steal_fds()[0], PROGRAM_END);
        theirs.close();
        try {
            this.process = launcher.spawnv(argv);
        } catch (e) {
            ours.close();
            throw e;
        } finally {
            launcher.close();
        }
        // Whatever happens between the two, nothing of a program that ended stays.
        this.process.wait_async(null, () => this._leave());
        // Out of the group of the shell, which the system would end with it.
        GnomeDesktop.start_systemd_scope(argv[0], Number(this.process.get_identifier()), null, null, null, () => {});
        this._meet(ours);
    }

    _meet(end) {
        end.blocking = true;
        this._meeting = new Gio.Cancellable();
        const {AUTHENTICATION_SERVER, DELAY_MESSAGE_PROCESSING} = Gio.DBusConnectionFlags;
        Gio.DBusConnection.new(end.connection_factory_create_connection(), Gio.dbus_generate_guid(),
            AUTHENTICATION_SERVER | DELAY_MESSAGE_PROCESSING, null, this._meeting, (_source, result) => {
                try {
                    const connection = Gio.DBusConnection.new_finish(result);
                    if (this._gone) throw new Error('It left meanwhile');
                    connection.connect('closed', () => this._leave());
                    this._object = Gio.DBusExportedObject.wrapJSObject(INTERFACE, this);
                    this._object.export(connection, PATH);
                    this._connection = connection;
                    connection.start_message_processing();
                } catch {
                    // Without the way it can do nothing, and has done nothing.
                    this.process.force_exit();
                    this._leave();
                    end.close();
                } finally {
                    this._stopWaiting();
                }
            });
        this._wait = GLib.timeout_add(GLib.PRIORITY_DEFAULT, MEETING_MS, () => {
            this._wait = 0;
            this._meeting.cancel();
            return GLib.SOURCE_REMOVE;
        });
    }

    _stopWaiting() {
        if (this._wait) GLib.source_remove(this._wait);
        this._wait = 0;
    }

    get isGone() { return !!this._gone; }

    /** The program sees it and leaves too. */
    close() {
        if (this._connection) this._connection.close(null, null);
        else this._meeting.cancel();
        this._leave();
    }

    _leave() {
        if (this._gone) return;
        this._gone = true;
        this._stopWaiting();
        this._object?.unexport();
        this._hands.left(this);
    }

    /**
     * Tells it something that happened now.
     *
     * @param {string} kind of message
     * @param {object} details of that kind
     * @param {{lasts?: number, about?: number}} life how long it may be acted on, in ms, and the message it goes on from
     * @returns {number} its number, for the ones that will be about it
     */
    tell(kind, details = {}, {lasts = LASTS[details.phase ?? kind], about} = {}) {
        const at = GLib.get_monotonic_time();
        const until = lasts === undefined ? undefined : at + Math.round(lasts * 1000);
        const id = ++this._last;
        const message = JSON.stringify({version: VERSION, id, at, until, about, kind, details});
        if (this._early) this._early.push(message);
        else this._send(message);
        return id;
    }

    _send(message) { if (!this._gone) this._object.emit_signal('Event', new GLib.Variant('(s)', [message])); }

    /** It listens before it asks for the first thing. */
    _hears() {
        const early = this._early ?? [];
        this._early = null;
        for (const message of early) this._send(message);
    }

    async _serve(invocation, work) {
        try {
            this._hears();
            invocation.return_value(await work());
        } catch (e) {
            // Without the arguments: they may be what the person said.
            invocation.return_dbus_error(`${NAME}.Failed`, `${e.message ?? e}`);
        }
    }

    CallAsync([method, args], invocation) {
        this._serve(invocation, async () =>
            new GLib.Variant('(s)', [JSON.stringify(await this._hands.call(this, method, JSON.parse(args)) ?? null)]));
    }

    PictureAsync([file, cursor], invocation) {
        // Taken out of the message, which would keep it open for as long as it is remembered.
        const stream = new GioUnix.OutputStream({fd: invocation.get_message().get_unix_fd_list().steal_fds()[file], close_fd: true});
        this._serve(invocation, async () => {
            try {
                await this._hands.picture(this, stream, cursor);
            } finally {
                stream.close(null);
            }
            return null;
        });
    }
}
