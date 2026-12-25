// The Settings window. The program says what each page has, in the lines of `SettingsPage.swift`, and hears what the person
// changes; nothing is decided here. It is a program of its own, there only while the window is open.
import Adw from 'gi://Adw?version=1';
import Gdk from 'gi://Gdk?version=4.0';
import Gio from 'gi://Gio';
import GioUnix from 'gi://GioUnix';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';

const ICONS = {
    providers: 'network-server-symbolic', voice: 'audio-input-microphone-symbolic', shortcut: 'input-keyboard-symbolic',
    actions: 'input-mouse-symbolic', confirmations: 'security-high-symbolic', appearance: 'applications-graphics-symbolic',
    permissions: 'channel-secure-symbolic', privacy: 'preferences-system-privacy-symbolic', general: 'emblem-system-symbolic',
};
const TONES = {ok: 'success', bad: 'error', plain: 'dim-label'};
const pt = (GLib.get_language_names()[0] ?? '').startsWith('pt');

const output = new GioUnix.OutputStream({fd: 1, close_fd: false});
/** `id`, a tab and the value, as the program expects them, in one line of JSON. */
const say = (id, value = '') => output.write_all(new TextEncoder().encode(`${JSON.stringify(`${id}\t${value}`)}\n`), null);

/** The pages of a description: each with groups, each group with rows, each row with its controls. */
function read(description) {
    const window = {title: '', pages: []};
    let page, group, row;
    const newGroup = (title = '') => page.groups.push(group = {title, rows: [], notes: [], extra: []});
    for (const line of description.split('\n')) {
        const [kind, ...fields] = line.split('\t');
        switch (kind) {
        case 'window': [window.title] = fields; break;
        case 'page':
            window.pages.push(page = {id: fields[0], title: fields[1], detail: fields[2] ?? '', groups: []});
            group = row = null;
            break;
        case 'group': newGroup(fields[0]); row = null; break;
        case 'row':
            if (!group) newGroup();
            group.rows.push(row = {kind, title: fields[0], detail: fields[1] ?? '', controls: []});
            break;
        case 'option':
            if (!group) newGroup();
            group.rows.push({kind, id: fields[0], value: fields[1], on: fields[2] === '1', title: fields[3], detail: fields[4], badge: fields[5], controls: []});
            row = null;
            break;
        case 'note':
            if (!group) newGroup();
            group.notes.push(fields[0]);
            row = null;
            break;
        case 'item': (row ?? group.extra).controls?.at(-1).items.push({value: fields[0], title: fields[1]}); break;
        case '': break;
        default: {
            if (!group) newGroup();
            const control = {kind, fields, items: []};
            // Without a row of its own it goes beside the title of the group.
            if (row) row.controls.push(control);
            else group.extra.push(control);
        }
        }
    }
    return window;
}

const CONTROLS = {
    switch([id, on]) {
        const control = new Gtk.Switch({active: on === '1', valign: Gtk.Align.CENTER});
        control.connect('notify::active', () => say(id, control.active ? '1' : '0'));
        return control;
    },

    list([id, value, width], items) {
        const control = Gtk.DropDown.new_from_strings(items.map(i => i.title));
        control.set({valign: Gtk.Align.CENTER, width_request: Number(width)});
        control.selected = Math.max(0, items.findIndex(i => i.value === value));
        control.get_first_child().focus_on_click = false;
        control.connect('notify::selected', () => say(id, items[control.selected]?.value ?? ''));
        return control;
    },

    text([id, value, width, hint]) {
        const control = new Gtk.Entry({text: value, placeholder_text: hint, valign: Gtk.Align.CENTER, width_request: Math.max(200, Number(width))});
        sendWhenDone(control, id, value);
        return control;
    },

    secret([id, typed, hint]) {
        const control = new Gtk.PasswordEntry({placeholder_text: hint, show_peek_icon: true, valign: Gtk.Align.CENTER, width_request: 240});
        // What was typed is not said back to this window: it stays in the field, and nowhere else.
        if (typed === '1') control.text = secrets.get(id) ?? '';
        control.connect('changed', () => secrets.set(id, control.text));
        sendWhenDone(control, id, control.text);
        return control;
    },

    button([id, title, look]) {
        const control = new Gtk.Button({label: title, valign: Gtk.Align.CENTER});
        if (look === 'main') control.add_css_class('suggested-action');
        if (look === 'link') control.add_css_class('flat');
        control.connect('clicked', () => {
            // The field being typed in is said before the button that saves it.
            finishTyping();
            say(id);
        });
        return control;
    },

    recorder([id, title, recording]) {
        const control = new Gtk.ToggleButton({label: title, valign: Gtk.Align.CENTER});
        const keys = new Gtk.EventControllerKey({propagation_phase: Gtk.PropagationPhase.CAPTURE});
        control.connect('toggled', () => {
            control.label = control.active ? recording : title;
            // The keys the system already uses do what they do and do not come here: holding them back takes a question of GNOME.
            if (control.active) control.grab_focus();
        });
        keys.connect('key-pressed', (_c, key, code, state) => {
            if (!control.active) return false;
            const held = [[Gdk.ModifierType.ALT_MASK, 1], [Gdk.ModifierType.CONTROL_MASK, 2], [Gdk.ModifierType.SHIFT_MASK, 4], [Gdk.ModifierType.SUPER_MASK, 8]]
                .reduce((sum, [mask, value]) => state & mask ? sum + value : sum, 0);
            if (key === Gdk.KEY_Escape && !held) {
                control.active = false;
                return true;
            }
            if (/^(Shift|Control|Alt|Super|Meta|Hyper|ISO_|Caps|Num)/.test(Gdk.keyval_name(key) ?? '')) return true;
            control.active = false;
            // The key without Shift: Shift+1 is not "!".
            const [, plain] = Gdk.Display.get_default().translate_key(code, 0, 0);
            say(id, `${held},${Gdk.keyval_to_lower(plain || key)}`);
            return true;
        });
        control.add_controller(keys);
        return control;
    },

    status([tone, text]) {
        // Two words by themselves are never cut in two lines.
        const control = new Gtk.Label({label: text, wrap: text.length > 20, valign: Gtk.Align.CENTER, xalign: 1, max_width_chars: 36});
        control.add_css_class(TONES[tone] ?? 'dim-label');
        return control;
    },

    progress([percent]) {
        return new Gtk.ProgressBar({fraction: Number(percent) / 100, valign: Gtk.Align.CENTER, width_request: 140});
    },

    keys(names) {
        const control = new Gtk.Box({spacing: 4, valign: Gtk.Align.CENTER});
        for (const name of names) {
            const key = new Gtk.Label({label: name});
            key.add_css_class('versailles-key');
            control.append(key);
        }
        return control;
    },
};

const secrets = new Map();
let typing = null;

function finishTyping() {
    const done = typing;
    typing = null;
    done?.();
}

/** A field is said once, when the person leaves it. */
function sendWhenDone(control, id, first) {
    let said = first;
    const send = () => {
        if (control.text === said) return;
        said = control.text;
        say(id, said);
    };
    control.connect('changed', () => {
        if (typing !== send) finishTyping();
        typing = send;
    });
    control.connect('activate', finishTyping);
    const focus = new Gtk.EventControllerFocus();
    focus.connect('leave', () => { if (typing === send) finishTyping(); });
    control.add_controller(focus);
}

class Settings {
    constructor(app) {
        this.stack = new Adw.ViewStack();
        const header = new Adw.HeaderBar();
        this.list = new Gtk.ListBox({selection_mode: Gtk.SelectionMode.SINGLE});
        this.list.add_css_class('navigation-sidebar');
        this.list.connect('row-selected', (_l, row) => { if (row) this.choose(row.versaillesPage); });
        const side = new Adw.ToolbarView({content: new Gtk.ScrolledWindow({child: this.list, hscrollbar_policy: Gtk.PolicyType.NEVER})});
        this.sideHeader = new Adw.HeaderBar();
        side.add_top_bar(this.sideHeader);
        const main = new Adw.ToolbarView({content: this.stack});
        main.add_top_bar(header);
        this.content = new Adw.NavigationPage({child: main, title: 'Versailles'});
        this.sidebar = new Adw.NavigationPage({child: side, title: 'Versailles'});
        this.split = new Adw.NavigationSplitView({content: this.content, sidebar: this.sidebar, min_sidebar_width: 200, max_sidebar_width: 240});
        this.window = new Adw.ApplicationWindow({application: app, default_width: 860, default_height: 640, content: this.split, icon_name: 'dev.versailles.Versailles'});
        const narrow = new Adw.Breakpoint({condition: Adw.BreakpointCondition.parse('max-width: 620sp')});
        narrow.add_setter(this.split, 'collapsed', true);
        this.window.add_breakpoint(narrow);
        this.window.connect('notify::is-active', () => { if (this.window.is_active) say('window.activated'); });
        this.window.connect('close-request', () => {
            finishTyping();
            say('window.closed');
            return false;
        });
        this.drawn = new Map();
        this.controls = new Map();
        this.pages = [];
    }

    choose(id) {
        this.stack.visible_child_name = id;
        this.content.title = this.pages.find(p => p.id === id)?.title ?? '';
        this.split.show_content = true;
    }

    show(description, section) {
        const told = read(description);
        this.window.title = told.title;
        this.pages = told.pages;
        const names = told.pages.map(p => p.id + p.title).join();
        if (names !== this.names) {
            this.names = names;
            this.list.remove_all();
            for (const page of told.pages) {
                const box = new Gtk.Box({spacing: 12, margin_top: 8, margin_bottom: 8, margin_start: 4, margin_end: 4});
                box.append(new Gtk.Image({icon_name: ICONS[page.id]}));
                box.append(new Gtk.Label({label: page.title, xalign: 0}));
                const row = new Gtk.ListBoxRow({child: box});
                row.versaillesPage = page.id;
                this.list.append(row);
            }
        }
        for (const page of told.pages) this.draw(page);
        const now = section || this.stack.visible_child_name || told.pages[0]?.id;
        for (let row, i = 0; (row = this.list.get_row_at_index(i)); i++) if (row.versaillesPage === now) this.list.select_row(row);
    }

    /** The control that has the keyboard, and what is selected in it. Null for none of a page. */
    get held() {
        let control = this.window.focus_widget;
        while (control && this.controls.get(control.name) !== control) control = control.get_parent();
        return control && {name: control.name, selected: control.get_selection_bounds?.()};
    }

    /** A page is built again only when it says something else, and stays where the person had it, the keyboard included. */
    draw(page) {
        const text = JSON.stringify(page), last = this.drawn.get(page.id);
        if (last?.text === text) return;
        // What is being typed stays, and so does an open list: the program hears of it when the person is done.
        const isBusy = typing || this.window.focus_widget?.get_ancestor(Gtk.Popover);
        if (last && isBusy && this.stack.visible_child_name === page.id) {
            last.text = '';
            return;
        }
        const place = last?.widget.vadjustment.value ?? 0, held = this.held;
        const inside = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 24, margin_top: 12, margin_bottom: 24, margin_start: 16, margin_end: 16});
        if (page.detail) inside.append(new Gtk.Label({label: page.detail, wrap: true, xalign: 0, css_classes: ['dim-label']}));
        for (const group of page.groups) inside.append(this.group(group));
        const widget = new Gtk.ScrolledWindow({child: new Adw.Clamp({child: inside, maximum_size: 640}), hscrollbar_policy: Gtk.PolicyType.NEVER});
        const visible = this.stack.visible_child_name;
        if (last) this.stack.remove(last.widget);
        this.stack.add_named(widget, page.id);
        if (visible) this.stack.visible_child_name = visible;
        this.drawn.set(page.id, {text, widget});
        const again = held && visible === page.id && this.controls.get(held.name);
        if (again) {
            again.grab_focus();
            if (held.selected) again.select_region(held.selected[1], held.selected[2]);
        }
        if (place) GLib.idle_add(GLib.PRIORITY_LOW, () => {
            widget.vadjustment.value = place;
            return GLib.SOURCE_REMOVE;
        });
    }

    control({kind, fields, items}) {
        const control = CONTROLS[kind]?.(fields, items) ?? null;
        return control && this.known(control, fields[0]);
    }

    /** A click leaves the keyboard where it is: what was typed is said by the click itself, and not between the press and the
     *  release, when the page would be built again under the mouse. */
    known(control, name) {
        control.name = name;
        if (control instanceof Gtk.Button || control instanceof Gtk.CheckButton) control.focus_on_click = false;
        this.controls.set(name, control);
        return control;
    }

    group({title, rows, notes, extra}) {
        const group = new Adw.PreferencesGroup({title: GLib.markup_escape_text(title, -1)});
        if (extra.length) {
            const box = new Gtk.Box({spacing: 8});
            for (const control of extra.map(c => this.control(c)).filter(Boolean)) box.append(control);
            group.header_suffix = box;
        }
        const choices = new Map();
        for (const row of rows) {
            const line = new Adw.ActionRow({title: row.title, subtitle: row.detail, use_markup: false, title_lines: 0, subtitle_lines: 0});
            if (row.kind === 'option') {
                const check = new Gtk.CheckButton({active: row.on, valign: Gtk.Align.CENTER, group: choices.get(row.id) ?? null});
                if (!choices.has(row.id)) choices.set(row.id, check);
                check.connect('toggled', () => { if (check.active) say(row.id, row.value); });
                line.add_prefix(this.known(check, row.id + row.value));
                line.activatable_widget = check;
                if (row.badge) line.add_suffix(new Gtk.Label({label: row.badge, valign: Gtk.Align.CENTER, css_classes: ['dim-label', 'caption']}));
            }
            for (const control of row.controls.map(c => this.control(c)).filter(Boolean)) {
                control.update_property?.([Gtk.AccessibleProperty.LABEL], [row.title]);
                line.add_suffix(control);
                if (control instanceof Gtk.Switch) line.activatable_widget = control;
            }
            group.add(line);
        }
        if (!notes.length) return group;
        const box = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 8});
        box.append(group);
        for (const note of notes) box.append(new Gtk.Label({label: note, wrap: true, xalign: 0, css_classes: ['dim-label', 'caption']}));
        return box;
    }

    ask({title, body, yes}) {
        const dialog = new Adw.AlertDialog({heading: title, body});
        dialog.add_response('no', pt ? 'Cancelar' : 'Cancel');
        dialog.add_response('yes', yes);
        dialog.set_response_appearance('yes', Adw.ResponseAppearance.DESTRUCTIVE);
        dialog.close_response = dialog.default_response = 'no';
        dialog.connect('response', (_d, answer) => say('ask', answer));
        dialog.present(this.window);
    }
}

const app = new Adw.Application({application_id: 'dev.versailles.Versailles', flags: Gio.ApplicationFlags.NON_UNIQUE});
app.connect('activate', () => {
    const style = new Gtk.CssProvider();
    style.load_from_string('.versailles-key { border: 1px solid alpha(currentColor, 0.25); border-bottom-width: 2px; border-radius: 6px; padding: 3px 8px; font-weight: 600; }');
    Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), style, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION);
    const settings = new Settings(app);
    const input = new Gio.DataInputStream({base_stream: new GioUnix.InputStream({fd: 0, close_fd: false})});
    const next = () => input.read_line_async(GLib.PRIORITY_DEFAULT, null, (_s, result) => {
        const [line] = input.read_line_finish_utf8(result);
        // The program ended, and its window with it.
        if (line === null) {
            app.quit();
            return;
        }
        const {open, section, update, ask} = JSON.parse(line);
        if (open) {
            settings.show(open, section);
            settings.window.present();
        }
        if (update) settings.show(update);
        if (ask) settings.ask(ask);
        next();
    });
    next();
});
app.run([]);
