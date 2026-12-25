// What only the shell can do on Wayland, for the Versailles program: tell where the windows are, move the mouse, press
// keys, take the picture of the screen, open programs in front and show the pill over them. All decisions, the safety gate's included, are made by
// that program; here is only the hand.
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {Interface} from './ui.js';

const PATH = '/dev/versailles/Shell';
const NAME = 'dev.versailles.Shell';
const INTERFACE = `<node><interface name="${NAME}">
  <method name="Call"><arg type="s" direction="in" name="method"/><arg type="s" direction="in" name="arguments"/>
    <arg type="s" direction="out" name="answer"/></method>
  <method name="Picture"><arg type="h" direction="in" name="file"/><arg type="b" direction="in" name="cursor"/></method>
  <signal name="Event"><arg type="s" name="kind"/><arg type="s" name="details"/></signal>
</interface></node>`;

// Where the package installs the program, which only the administrator can write to.
const PROGRAMS = '/usr/lib/versailles/';
// Events of the virtual devices this soon after one of ours are ours.
const OWN_INPUT_MS = 250;

const box = r => [r.x, r.y, r.width, r.height];
const later = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    done();
    return GLib.SOURCE_REMOVE;
}));

export default class Versailles extends Extension {
    enable() {
        const seat = global.stage.get_context().get_backend().get_default_seat();
        this._pointer = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        this._keyboard = seat.create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        this._lastInput = 0;
        this._trusted = new Map();
        this._watchers = new Set();
        this._copies = 0;
        this._copied = global.display.get_selection().connect('owner-changed', (_selection, kind) => {
            if (kind === Meta.SelectionType.SELECTION_CLIPBOARD) this._copies++;
        });
        this._bus = Gio.DBus.session;
        this._object = Gio.DBusExportedObject.wrapJSObject(INTERFACE, this);
        this._object.export(this._bus, PATH);
        this._name = Gio.bus_own_name_on_connection(this._bus, NAME, Gio.BusNameOwnerFlags.NONE, null, null);
    }

    disable() {
        // Also when the screen locks: nobody uses the computer through here meanwhile.
        this._watchers.clear();
        this._updateWatch();
        this._attach(null);
        global.display.get_selection().disconnect(this._copied);
        for (const leaving of this._trusted.values()) this._bus.signal_unsubscribe(leaving);
        Gio.bus_unown_name(this._name);
        this._object.unexport();
        this._object = this._bus = this._pointer = this._keyboard = null;
        this._trusted = null;
    }

    // MARK: Who asks

    /** Any program can write to the bus. Only ours is answered, told by the file it runs from, until it leaves. */
    async _isOurs(sender) {
        if (this._trusted.has(sender)) return true;
        const bus = this._bus;
        const leaving = bus.signal_subscribe('org.freedesktop.DBus', 'org.freedesktop.DBus', 'NameOwnerChanged', '/org/freedesktop/DBus',
            sender, Gio.DBusSignalFlags.NONE, (_b, _s, _p, _i, _m, values) => { if (!values.deepUnpack()[2]) this._left(sender); });
        let ours = false;
        try {
            ours = await this._runsFromOurs(sender);
        } finally {
            // Another call of the same program may have been answered meanwhile, and the extension may be off.
            if (ours && this._trusted && !this._trusted.has(sender)) this._trusted.set(sender, leaving);
            else bus.signal_unsubscribe(leaving);
        }
        return ours && !!this._trusted;
    }

    /** However the program ended, nothing of it stays. */
    _left(sender) {
        const leaving = this._trusted?.get(sender);
        if (!leaving) return;
        this._bus.signal_unsubscribe(leaving);
        this._trusted.delete(sender);
        this._watchers.delete(sender);
        this._updateWatch();
        if (sender === this._program) this._attach(null);
    }

    async _runsFromOurs(sender) {
        const [pid] = await new Promise((done, failed) => this._bus.call('org.freedesktop.DBus', '/org/freedesktop/DBus',
            'org.freedesktop.DBus', 'GetConnectionUnixProcessID', new GLib.Variant('(s)', [sender]), null,
            Gio.DBusCallFlags.NONE, 1000, null, (bus, result) => {
                try { done(bus.call_finish(result).deepUnpack()); } catch (e) { failed(e); }
            }));
        const program = GLib.file_read_link(`/proc/${pid}/exe`);
        // For whoever builds it: a folder given to the shell itself when the session starts.
        const folders = [PROGRAMS, GLib.getenv('VERSAILLES_SHELL_TRUSTS')].filter(f => f?.startsWith('/') && f.endsWith('/'));
        return folders.some(f => program.startsWith(f));
    }

    async _serve(invocation, work) {
        try {
            if (!await this._isOurs(invocation.get_sender())) {
                invocation.return_dbus_error(`${NAME}.Refused`, 'Only the installed Versailles program is answered');
                return;
            }
            invocation.return_value(await work());
        } catch (e) {
            // Without the arguments: they may be what the person said.
            invocation.return_dbus_error(`${NAME}.Failed`, `${e.message ?? e}`);
        }
    }

    CallAsync([method, args], invocation) {
        this._serve(invocation, async () => {
            if (!Object.hasOwn(METHODS, method)) throw new Error('No such method');
            const answer = await METHODS[method].call(this, JSON.parse(args), invocation.get_sender());
            return new GLib.Variant('(s)', [JSON.stringify(answer ?? null)]);
        });
    }

    PictureAsync([file, cursor], invocation) {
        this._serve(invocation, async () => {
            const stream = new GioUnix.OutputStream({
                fd: invocation.get_message().get_unix_fd_list().get(file), close_fd: true,
            });
            // In the overview the windows are drawn small and elsewhere: what is painted over the passwords would miss them.
            await this._leaveOverview(false);
            const camera = new Shell.Screenshot();
            await new Promise((done, failed) => {
                const take = () => camera.screenshot(cursor, stream, (_c, result) => {
                    try { done(camera.screenshot_finish(result)); } catch (e) { failed(e); }
                });
                // It paints before it returns, and only the writing goes on after: what we show is not in it, and does not blink.
                if (this._ui) this._ui.whileHidden(take);
                else take();
            });
            stream.close(null);
            return null;
        });
    }

    // MARK: What the person does

    /** To one program only: a signal to everyone would tell every program what is typed in the bar. */
    _tell(program, kind, details = {}) {
        if (program) this._bus.emit_signal(program, PATH, NAME, 'Event', new GLib.Variant('(ss)', [kind, JSON.stringify(details)]));
    }

    /** The program that shows things on the screen, one at a time. They leave with it. */
    _attach(sender, options) {
        // The screen locks: nobody is at the computer any more.
        if (!sender) this._tell(this._program, 'left');
        this._ui?.destroy();
        this._ui = this._program = null;
        if (sender) {
            this._program = sender;
            this._ui = new Interface((kind, details) => this._tell(sender, kind, details), event => this._isOwnInput(event), this.path, options);
        }
    }

    /** The mouse and the keyboard are listened to only while a program asks for it, which is while a request runs: an idle
     *  assistant costs nothing. */
    _updateWatch() {
        const on = this._watchers.size > 0;
        if (on === !!this._captured) return;
        if (this._captured) global.stage.disconnect(this._captured);
        if (this._active) global.backend.get_core_idle_monitor().remove_watch(this._active);
        this._captured = this._active = 0;
        if (!on) return;
        this._captured = global.stage.connect('captured-event', (_stage, event) => {
            this._sawEvent(event);
            return Clutter.EVENT_PROPAGATE;
        });
        this._waitForActivity();
    }

    _waitForActivity() {
        this._active = global.backend.get_core_idle_monitor().add_user_active_watch(() => {
            this._active = 0;
            const event = Clutter.get_current_event();
            if (event) this._sawEvent(event);
            // A watch tells of one event only.
            GLib.idle_add(GLib.PRIORITY_DEFAULT, () => {
                if (this._captured && !this._active) this._waitForActivity();
                return GLib.SOURCE_REMOVE;
            });
        });
    }

    _sawEvent(event) {
        const kinds = {[Clutter.EventType.KEY_PRESS]: 'key', [Clutter.EventType.BUTTON_PRESS]: 'click'};
        let kind = kinds[event.type()];
        if (!kind) return;
        if (this._isOwnInput(event)) return;
        if (kind === 'key' && event.get_key_symbol() === Clutter.KEY_Escape) kind = 'escape';
        const [x, y] = kind === 'click' ? event.get_coords() : global.get_pointer();
        // What is done on the pill or in the bar is said by them.
        if (this._ui?.holds(x, y)) return;
        for (const program of this._watchers) this._tell(program, kind, {x, y});
    }

    _isOwnInput(event) {
        const device = event.get_source_device() ?? event.get_device();
        return /^Virtual /.test(device?.get_device_name() ?? '') && GLib.get_monotonic_time() / 1000 - this._lastInput < OWN_INPUT_MS;
    }

    // MARK: The hand

    _now() {
        this._lastInput = GLib.get_monotonic_time() / 1000;
        return GLib.get_monotonic_time();
    }

    /** Twice: the first move of a session that had no mouse yet stops at the edge of the screen. */
    _go(x, y) {
        this._ui?.letInputThrough();
        for (let i = 0; i < 2; i++) this._pointer.notify_absolute_motion(this._now(), x, y);
    }

    /** The overview takes every click and key; it also opens by itself when the session starts. A question of the system, as
     *  the one for the administrator's password, is only for the person: nothing is pressed, and no picture taken, while one is open. */
    async _leaveOverview(forInput = true) {
        if (this._systemAsks()) throw new Error('The system is asking the person something');
        // A menu of the panel left open would take the keys and the clicks.
        if (forInput) Main.panel.menuManager.activeMenu?.close();
        if (!Main.overview.visible) {
            if (forInput && Main.modalCount > 0) throw new Error('The shell has the keyboard');
            return;
        }
        const hidden = new Promise(done => {
            const signal = Main.overview.connect('hidden', () => {
                Main.overview.disconnect(signal);
                done();
            });
        });
        Main.overview.hide();
        await Promise.race([hidden, later(1000)]);
        if (Main.overview.visible) throw new Error('The overview stayed open');
        // The program in front gets the keyboard back, and says again which field takes text: what comes before is lost.
        await later(250);
    }

    _systemAsks() { return Main.layoutManager.modalDialogGroup.get_children().some(dialog => dialog.visible); }

    _shown(sender) { return sender === this._program ? this._ui : null; }

    _window(id) {
        const window = global.get_window_actors().map(a => a.meta_window).find(w => w.get_id() === id);
        if (!window) throw new Error('No such window');
        return window;
    }
}

const APPS = () => Shell.AppSystem.get_default();
/** When a window is asked to come to the front. The shell's own idea of now may be older than the last key of the person, who has
 *  just typed the request, and then the window stays where it is and a notice says that it is ready. */
const NOW = () => Math.floor(GLib.get_monotonic_time() / 1000) >>> 0;

const METHODS = {
    /** Every window, the one in front first, with the screens and the mouse, all at the same instant. */
    Windows() {
        const tracker = Shell.WindowTracker.get_default();
        const primary = Main.layoutManager.primaryIndex;
        return {
            windows: global.get_window_actors().reverse().map(actor => {
                const w = actor.meta_window;
                return {
                    id: w.get_id(), pid: w.get_pid(), title: w.get_title() ?? '', kind: w.get_window_type(),
                    app: tracker.get_window_app(w)?.get_id() ?? null, wmClass: w.get_wm_class() ?? null,
                    frame: box(w.get_frame_rect()), surface: box(w.get_buffer_rect()), focused: w.has_focus(), x11: w.get_client_type() === Meta.WindowClientType.X11,
                    shown: actor.visible && !w.minimized && w.showing_on_its_workspace()
                        && w.located_on_workspace(global.workspace_manager.get_active_workspace()),
                };
            }),
            screens: Main.layoutManager.monitors.map((m, i) => ({
                frame: box(m), primary: i === primary, scale: global.display.get_monitor_scale(i),
            })),
            pointer: global.get_pointer().slice(0, 2),
            overview: Main.overview.visible, asking: this._systemAsks(),
        };
    },

    Watch({on}, sender) {
        this._watchers[on ? 'add' : 'delete'](sender);
        this._updateWatch();
    },

    async Move({x, y}) {
        await this._leaveOverview();
        this._go(x, y);
    },

    async Button({x, y, button, down}) {
        await this._leaveOverview();
        this._go(x, y);
        this._pointer.notify_button(this._now(), button, down ? Clutter.ButtonState.PRESSED : Clutter.ButtonState.RELEASED);
    },

    async Click({x, y, button, count}) {
        await this._leaveOverview();
        this._go(x, y);
        for (let i = 0; i < count; i++) {
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.PRESSED);
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.RELEASED);
        }
    },

    async Scroll({x, y, dx, dy}) {
        await this._leaveOverview();
        this._go(x, y);
        this._pointer.notify_scroll_continuous(this._now(), dx, dy, Clutter.ScrollSource.WHEEL, Clutter.ScrollFinishFlags.NONE);
    },

    /** Presses the keys in order and lets go of them backwards. */
    async Keys({symbols}) {
        await this._leaveOverview();
        for (const symbol of symbols) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.PRESSED);
        for (const symbol of symbols.toReversed()) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.RELEASED);
    },

    /** Gives the text to the field that takes input, whole and in any language, as the screen keyboard does. False when no
     *  field told the shell that it takes text. */
    async Commit({text}) {
        await this._leaveOverview();
        if (!Main.inputMethod.currentFocus) return false;
        this._now();
        Main.inputMethod.commit(text);
        return true;
    },

    async Activate({id}) {
        await this._leaveOverview();
        Main.activateWindow(this._window(id), NOW());
    },

    /** Puts a window in full screen or takes it out. False when there was nothing to take out: a page or a program may still
     *  fill its own window, and it leaves that with Esc. `byKey` is for browsers: Chrome taken out by the shell leaves its
     *  notice about Esc on the screen for good, and in other programs F11 may be something else. */
    async FullScreen({id, on, byKey}) {
        const window = this._window(id);
        if (!on && !window.is_fullscreen()) return false;
        if (on) window.make_fullscreen();
        else if (byKey) await METHODS.Keys.call(this, {symbols: [Clutter.KEY_F11]});
        else window.unmake_fullscreen();
        return true;
    },

    /** Brings a program to the front, opening it first when it is not open. The shell gives it the right to come to the front;
     *  opened by another program, Wayland leaves it behind the others. */
    async Open({app}) {
        const found = APPS().lookup_app(app);
        if (!found) throw new Error('No such application');
        await this._leaveOverview();
        found.activate_full(-1, NOW());
    },

    async OpenAddress({address, app}) {
        if (!/^(https?|mailto):/i.test(address)) throw new Error('Only pages and mail addresses are opened');
        await this._leaveOverview();
        const context = global.create_app_launch_context(NOW(), -1);
        const program = app ? APPS().lookup_app(app)?.get_app_info() : null;
        if (program) program.launch_uris([address], context);
        else Gio.AppInfo.launch_default_for_uri(address, context);
    },

    OpenFolder({folder}) {
        const file = Gio.File.new_for_path(folder);
        if (file.query_file_type(Gio.FileQueryInfoFlags.NONE, null) !== Gio.FileType.DIRECTORY) throw new Error('Not a folder');
        Gio.AppInfo.launch_default_for_uri(file.get_uri(), global.create_app_launch_context(NOW(), -1));
    },

    // MARK: What it shows

    Attach(options, sender) { this._attach(sender, options); },
    Pill({state, title, detail}, sender) { this._shown(sender)?.show(state, title, detail); },
    Level({level}, sender) { this._shown(sender)?.setLevel(level); },
    Ask(question, sender) { this._shown(sender)?.ask(question); },
    Hint({text}, sender) { this._shown(sender)?.setHint(text); },
    Invite({text}, sender) { this._shown(sender)?.setInvitation(text); },
    Answer({text, complete, brief}, sender) { this._shown(sender)?.showAnswer(text, complete, brief); },
    Hide(_none, sender) { this._shown(sender)?.hide(); },
    Highlight(place, sender) { this._shown(sender)?.highlight(place); },
    Point(place, sender) { this._shown(sender)?.point(place); },
    Bar(options, sender) { this._shown(sender)?.openBar(options); },
    GiveWay(_none, sender) { return this._shown(sender)?.giveWay() ?? true; },
    CloseBar(_none, sender) { this._shown(sender)?.closeBar(); },
    BarStatus({text}, sender) { this._shown(sender)?.setBarStatus(text); },
    Theme({theme}, sender) { this._shown(sender)?.setTheme(theme); },
    Shortcut(keys, sender) { return this._shown(sender)?.setShortcut(keys) ?? false; },

    /** How many times something was copied, never what. */
    Copies() { return this._copies; },

    /** '' for nothing copied, null for something that is not text. */
    async Copied() {
        const board = St.Clipboard.get_default();
        const types = board.get_mimetypes(St.ClipboardType.CLIPBOARD);
        if (!types.length) return '';
        if (!types.some(t => /^text\/plain|^UTF8_STRING$/.test(t))) return null;
        return new Promise(done => board.get_text(St.ClipboardType.CLIPBOARD, (_b, text) => done(text)));
    },
};
