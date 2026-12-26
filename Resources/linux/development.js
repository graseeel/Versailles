// Only for who builds Versailles, and never in the package: beside `extension.js`, it lets a program of the folder below be started from
// a terminal with the way to this shell that only the installed app has (`docs/arquitetura/linux.md`).
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import {PROGRAMS} from './extension.js';

const PATH = '/dev/versailles/Development';
const INTERFACE = `<node><interface name="dev.versailles.Development"><method name="Run">
  <arg type="as" direction="in" name="command"/><arg type="s" direction="in" name="folder"/>
  <arg type="h" direction="in" name="input"/><arg type="h" direction="in" name="output"/><arg type="h" direction="in" name="errors"/>
  <arg type="i" direction="out" name="status"/>
</method></interface></node>`;
const SIGTERM = 15;

export class Development {
    constructor(extension) {
        this._extension = extension;
        // Given to the shell itself when the session starts.
        this._folder = GLib.getenv('VERSAILLES_SHELL_TRUSTS') || PROGRAMS;
        this._object = Gio.DBusExportedObject.wrapJSObject(INTERFACE, this);
        this._object.export(Gio.DBus.session, PATH);
    }

    destroy() { this._object.unexport(); }

    /** The app to open: the one just built, when there is one. */
    get app() {
        const built = `${this._folder}VersaillesLinuxApp`;
        return GLib.file_test(built, GLib.FileTest.IS_EXECUTABLE) ? built : null;
    }

    RunAsync([command, folder], invocation) {
        try {
            const file = Gio.File.new_for_path(command[0]).get_path();
            if (![PROGRAMS, this._folder].some(f => file.startsWith(f))) throw new Error('Not of the folder of Versailles');
            const files = invocation.get_message().get_unix_fd_list().steal_fds();
            const {process} = this._extension.start(command, {files, folder});
            const caller = Gio.bus_watch_name_on_connection(Gio.DBus.session, invocation.get_sender(), Gio.BusNameWatcherFlags.NONE, null,
                () => process.send_signal(SIGTERM));
            process.wait_async(null, () => {
                Gio.bus_unwatch_name(caller);
                invocation.return_value(new GLib.Variant('(i)', [process.get_if_exited() ? process.get_exit_status() : 1]));
            });
        } catch (e) {
            invocation.return_dbus_error('dev.versailles.Development.Failed', `${e.message ?? e}`);
        }
    }
}
