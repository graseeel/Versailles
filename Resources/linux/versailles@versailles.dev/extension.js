// What only the shell can do on Wayland, for the Versailles program: tell where the windows are, move the mouse, press
// keys, take the picture of the screen, open programs in front and show the pill over them. All decisions, the safety gate's included, are made by
// that program; here is only the hand.
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {NAME, PATH, Program} from './channel.js';
import {Interface, isVirtual} from './ui.js';

// All that is on the bus for everyone: to ask for the Versailles program, or for its Settings when it is open. Whoever asks gets
// nothing back, and what the two say to each other never passes there (`channel.js`).
const DOOR = `<node><interface name="${NAME}"><method name="Open"/></interface></node>`;

// Where the package installs the program, which only the administrator can write to.
export const PROGRAMS = '/usr/lib/versailles/';
// Turning any other extension off takes this one off for a moment too.
const BACK_SOON_MS = 2000;
// Events of the virtual devices this soon after one of ours are ours.
const OWN_INPUT_MS = 250;

const box = r => [r.x, r.y, r.width, r.height];
const later = ms => new Promise(done => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    done();
    return GLib.SOURCE_REMOVE;
}));

export default class Versailles extends Extension {
    constructor(metadata) {
        super(metadata);
        // They outlive the lock of the screen, which takes the extension off: the same program goes on when the person is back.
        this._programs = new Set();
        this._app = null;
    }

    enable() {
        if (this._ending) GLib.source_remove(this._ending);
        this._ending = 0;
        this._turn = (this._turn ?? 0) + 1;
        // The buttons of the mouse a program holds down.
        this._held = new Map();
        const seat = global.stage.get_context().get_backend().get_default_seat();
        this._pointer = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        this._keyboard = seat.create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        this._lastInput = 0;
        this._watchers = new Set();
        this._copies = 0;
        this._copied = global.display.get_selection().connect('owner-changed', (_selection, kind) => {
            if (kind === Meta.SelectionType.SELECTION_CLIPBOARD) this._copies++;
        });
        this._door = Gio.DBusExportedObject.wrapJSObject(DOOR, this);
        this._door.export(Gio.DBus.session, PATH);
        this._isOn = true;
        for (const program of this._programs) program.tell('presence', {here: true});
        // Only in the folder of whoever builds it (`docs/arquitetura/linux.md`): the package does not have it.
        if (GLib.file_test(`${this.path}/development.js`, GLib.FileTest.EXISTS)) import('./development.js').then(({Development}) => {
            if (this._isOn) this._development ??= new Development(this);
        });
    }

    disable() {
        // Also when the screen locks: nobody uses the computer through here meanwhile.
        this._isOn = false;
        this._letGo();
        const isLocked = Main.sessionMode.isLocked;
        for (const program of this._programs) program.tell('presence', {here: false, why: isLocked ? 'locked' : 'off'});
        this._development?.destroy();
        this._watchers.clear();
        this._updateWatch();
        this._attach(null);
        global.display.get_selection().disconnect(this._copied);
        this._door.unexport();
        this._door = this._development = this._pointer = this._keyboard = null;
        // Turned off by the person, there is no screen nor hand left for the program.
        if (!isLocked) this._ending = GLib.timeout_add(GLib.PRIORITY_DEFAULT, BACK_SOON_MS, () => {
            this._ending = 0;
            for (const program of [...this._programs]) program.close();
            return GLib.SOURCE_REMOVE;
        });
    }

    // MARK: The program

    /** Anyone may ask for it, as anyone may open a program: it does what the icon of Versailles does. */
    Open() {
        if (this._app) this._app.tell('settings');
        else this._app = this.start([this._development?.app ?? `${PROGRAMS}VersaillesLinuxApp`]);
    }

    start(argv, terminal) {
        const program = new Program(argv, this, terminal);
        this._programs.add(program);
        return program;
    }

    /** However the program ended, nothing of it stays. */
    left(program) {
        this._programs.delete(program);
        if (program === this._app) this._app = null;
        if (!this._isOn) return;
        this._letGo(program);
        this._watchers.delete(program);
        this._updateWatch();
        if (program === this._shower) this._attach(null);
    }

    /** A drag nobody is left to end. */
    _letGo(program) {
        for (const [button, by] of this._held) if (!program || by === program) {
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.RELEASED);
            this._held.delete(button);
        }
    }

    call(program, method, args) {
        if (!Object.hasOwn(METHODS, method)) throw new Error('No such method');
        if (!this._isOn) throw new Error('Nobody is at the computer');
        return METHODS[method].call(this, args, program);
    }

    async picture(program, stream, cursor) {
        if (!this._isOn) throw new Error('Nobody is at the computer');
        // In the overview the windows are drawn small and elsewhere: what is painted over the passwords would miss them.
        await this._leaveOverview(program, false);
        const camera = new Shell.Screenshot();
        await new Promise((done, failed) => {
            const take = () => camera.screenshot(cursor, stream, (_c, result) => {
                try { done(camera.screenshot_finish(result)); } catch (e) { failed(e); }
            });
            // It paints before it returns, and only the writing goes on after: what we show is not in it, and does not blink.
            if (this._ui) this._ui.whileHidden(take);
            else take();
        });
    }

    // MARK: What the person does

    /** The program that shows things on the screen, one at a time. They leave with it. */
    _attach(program, options) {
        this._ui?.destroy();
        this._ui = this._shower = null;
        if (program) {
            this._shower = program;
            this._ui = new Interface((kind, details, lasts) => program.tell(kind, details, {lasts}), event => this._isOwnInput(event), this.path, options);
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
        for (const program of this._watchers) program.tell(kind, {x, y});
    }

    _isOwnInput(event) {
        return isVirtual(event) && GLib.get_monotonic_time() / 1000 - this._lastInput < OWN_INPUT_MS;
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
     *  the one for the administrator's password, is only for the person: nothing is pressed, and no picture taken, while one is open.
     *  What is done right after this is for the program that asked, with the person still there. */
    async _leaveOverview(program, forInput = true) {
        const turn = this._turn;
        const check = () => {
            if (!this._isOn || this._turn !== turn || program.isGone) throw new Error('Nobody is there for it any more');
            if (this._systemAsks()) throw new Error('The system is asking the person something');
        };
        check();
        // A menu of the panel left open would take the keys and the clicks.
        if (forInput) Main.panel.menuManager.activeMenu?.close();
        const isFree = () => { if (forInput && Main.modalCount > 0) throw new Error('The shell has the keyboard'); };
        if (!Main.overview.visible) return isFree();
        const hidden = new Promise(done => {
            const signal = Main.overview.connect('hidden', () => {
                Main.overview.disconnect(signal);
                done();
            });
        });
        Main.overview.hide();
        await Promise.race([hidden, later(1000)]);
        // The program in front gets the keyboard back, and says again which field takes text: what comes before is lost.
        await later(250);
        check();
        if (Main.overview.visible) throw new Error('The overview stayed open');
        isFree();
    }

    _systemAsks() { return Main.layoutManager.modalDialogGroup.get_children().some(dialog => dialog.visible); }

    _shown(program) { return program === this._shower ? this._ui : null; }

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

    Watch({on}, program) {
        this._watchers[on ? 'add' : 'delete'](program);
        this._updateWatch();
    },

    async Move({x, y}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
    },

    async Button({x, y, button, down}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        if (down) this._held.set(button, program);
        else this._held.delete(button);
        this._pointer.notify_button(this._now(), button, down ? Clutter.ButtonState.PRESSED : Clutter.ButtonState.RELEASED);
    },

    async Click({x, y, button, count}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        for (let i = 0; i < count; i++) {
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.PRESSED);
            this._pointer.notify_button(this._now(), button, Clutter.ButtonState.RELEASED);
        }
    },

    async Scroll({x, y, dx, dy}, program) {
        await this._leaveOverview(program);
        this._go(x, y);
        this._pointer.notify_scroll_continuous(this._now(), dx, dy, Clutter.ScrollSource.WHEEL, Clutter.ScrollFinishFlags.NONE);
    },

    /** Presses the keys in order and lets go of them backwards. */
    async Keys({symbols}, program) {
        await this._leaveOverview(program);
        for (const symbol of symbols) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.PRESSED);
        for (const symbol of symbols.toReversed()) this._keyboard.notify_keyval(this._now(), symbol, Clutter.KeyState.RELEASED);
    },

    /** Gives the text to the field that takes input, whole and in any language, as the screen keyboard does. False when no
     *  field told the shell that it takes text. */
    async Commit({text}, program) {
        await this._leaveOverview(program);
        if (!Main.inputMethod.currentFocus) return false;
        this._now();
        Main.inputMethod.commit(text);
        return true;
    },

    async Activate({id}, program) {
        await this._leaveOverview(program);
        Main.activateWindow(this._window(id), NOW());
    },

    /** Puts a window in full screen or takes it out. False when there was nothing to take out: a page or a program may still
     *  fill its own window, and it leaves that with Esc. `byKey` is for browsers: Chrome taken out by the shell leaves its
     *  notice about Esc on the screen for good, and in other programs F11 may be something else. */
    async FullScreen({id, on, byKey}, program) {
        const window = this._window(id);
        if (!on && !window.is_fullscreen()) return false;
        if (on) window.make_fullscreen();
        else if (byKey) await METHODS.Keys.call(this, {symbols: [Clutter.KEY_F11]}, program);
        else window.unmake_fullscreen();
        return true;
    },

    /** Brings a program to the front, opening it first when it is not open. The shell gives it the right to come to the front;
     *  opened by another program, Wayland leaves it behind the others. */
    async Open({app}, program) {
        const found = APPS().lookup_app(app);
        if (!found) throw new Error('No such application');
        await this._leaveOverview(program);
        found.activate_full(-1, NOW());
    },

    async OpenAddress({address, app}, program) {
        if (!/^(https?|mailto):/i.test(address)) throw new Error('Only pages and mail addresses are opened');
        await this._leaveOverview(program);
        const context = global.create_app_launch_context(NOW(), -1);
        const browser = app ? APPS().lookup_app(app)?.get_app_info() : null;
        if (browser) browser.launch_uris([address], context);
        else Gio.AppInfo.launch_default_for_uri(address, context);
    },

    async OpenFolder({folder}, program) {
        const file = Gio.File.new_for_path(folder);
        // Without waiting: a folder of the network that does not answer would stop the whole desktop.
        const kind = await new Promise(done => file.query_info_async('standard::type', Gio.FileQueryInfoFlags.NONE, GLib.PRIORITY_DEFAULT, null, (_f, result) => {
            try { done(file.query_info_finish(result).get_file_type()); } catch { done(null); }
        }));
        if (kind !== Gio.FileType.DIRECTORY) throw new Error('Not a folder');
        await this._leaveOverview(program, false);
        Gio.AppInfo.launch_default_for_uri(file.get_uri(), global.create_app_launch_context(NOW(), -1));
    },

    // MARK: What it shows

    Attach(options, program) { this._attach(program, options); },
    Pill({state, title, detail}, program) { this._shown(program)?.show(state, title, detail); },
    Level({level}, program) { this._shown(program)?.setLevel(level); },
    Ask(question, program) { this._shown(program)?.ask(question); },
    Hint({text}, program) { this._shown(program)?.setHint(text); },
    Invite({text}, program) { this._shown(program)?.setInvitation(text); },
    Answer({text, complete, brief}, program) { this._shown(program)?.showAnswer(text, complete, brief); },
    Hide(_none, program) { this._shown(program)?.hide(); },
    Highlight(place, program) { this._shown(program)?.highlight(place); },
    Point(place, program) { this._shown(program)?.point(place); },
    Bar(options, program) { this._shown(program)?.openBar(options); },
    GiveWay(_none, program) { return this._shown(program)?.giveWay() ?? true; },
    CloseBar(_none, program) { this._shown(program)?.closeBar(); },
    BarStatus({text}, program) { this._shown(program)?.setBarStatus(text); },
    Theme({theme}, program) { this._shown(program)?.setTheme(theme); },
    Shortcut(keys, program) { return this._shown(program)?.setShortcut(keys) ?? false; },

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
