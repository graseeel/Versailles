// What Versailles shows on the screen: the pill, the questions, the answer, the bar to speak or type, and the icon beside the
// clock. It only shows and tells what the person did: what each thing means is decided by the program.
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Pango from 'gi://Pango';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

// As in `WindowsOverlay.stateCode`.
const IDLE = 0, LISTENING = 1, THINKING = 2, ACTING = 3, ASKING = 4, SPEAKING = 5, INTERRUPTED = 6, FAILED = 7;
const STATES = [
    ['Pronto', 'Ready'], ['Ouvindo', 'Listening', 'audio-input-microphone-symbolic'],
    ['Pensando', 'Thinking', 'content-loading-symbolic'], ['Agindo', 'Working'],
    ['Confirmação', 'Confirmation', 'security-high-symbolic'], ['Falando', 'Speaking', 'audio-volume-high-symbolic'],
    ['Interrompido', 'Interrupted', 'media-playback-pause-symbolic'], ['Erro', 'Error', 'dialog-warning-symbolic'],
];
const BARS = 5;
const ANSWER_WIDTH = 400, ANSWER_HEIGHT = 300;

/** Whether it came from a mouse or a keyboard that does not exist: the ones the compositor makes for who asks, this program's too. */
export const isVirtual = event => /^Virtual \w+ device for /.test((event.get_source_device() ?? event.get_device())?.get_device_name() ?? '');

const {KEY_PRESS, KEY_RELEASE, BUTTON_PRESS, BUTTON_RELEASE, TOUCH_BEGIN, TOUCH_END, TOUCH_CANCEL, IM_COMMIT} = Clutter.EventType;

export class Interface {
    /**
     * @param {(kind: string, details?: object, lasts?: number) => void} tell what the person did, and for how many ms it holds
     * @param {(event: Clutter.Event) => boolean} isOwnInput whether the program itself did it
     * @param {string} folder of the extension
     */
    constructor(tell, isOwnInput, folder, {portuguese, icon}) {
        this._tell = tell;
        this._isOwnInput = isOwnInput;
        this._folder = folder;
        this._pt = portuguese;
        this._state = IDLE;
        this._timers = new Map();
        this._shortcuts = new Map();

        this._layer = new St.Widget({name: 'versailles', layout_manager: new Clutter.FixedLayout()});
        Main.layoutManager.addTopChrome(this._layer);
        this._marks = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        this._layer.add_child(this._marks);
        Shell.util_set_hidden_from_pick(this._marks, true);
        this._buildPill();
        this._buildAnswer();
        this._buildBar();
        this._buildPointer();

        this._style = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this._style.connectObject('changed::color-scheme', () => this._paint(), this);
        this.setTheme('system');
        Main.layoutManager.connectObject('monitors-changed', () => this._place(), this);
        global.display.connectObject('accelerator-activated', (_d, action) => {
            if (!this._shortcuts.has(action)) return;
            // As on the Mac, the shortcut also closes what it opened.
            if (this._bar.visible) this._cancelBar();
            else this._tell('shortcut');
        }, this);
        if (icon) this._buildIcon();
    }

    destroy() {
        this.closeBar();
        for (const timer of this._timers.values()) GLib.source_remove(timer);
        this._timers.clear();
        this._releaseShortcuts();
        this._style.disconnectObject(this);
        Main.layoutManager.disconnectObject(this);
        global.display.disconnectObject(this);
        this._icon?.destroy();
        this._layer.destroy();
    }

    _say(portuguese, english) { return this._pt ? portuguese : english; }

    /** One timer of each kind: a new one takes the place of the last. */
    _after(name, ms, work) {
        this._cancel(name);
        this._timers.set(name, GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
            if (work() === GLib.SOURCE_CONTINUE) return GLib.SOURCE_CONTINUE;
            this._timers.delete(name);
            return GLib.SOURCE_REMOVE;
        }));
    }

    _cancel(name) {
        if (this._timers.has(name)) GLib.source_remove(this._timers.get(name));
        this._timers.delete(name);
    }

    /** A button the person clicks. The program's own mouse never presses one. */
    _button(style, label, icon, name, work) {
        const button = new St.Button({style_class: `versailles-button ${style}`, label, reactive: true, can_focus: false, accessible_name: name});
        if (icon) button.set_child(new St.Icon({icon_name: icon, icon_size: 16}));
        button.connect('captured-event', (_b, event) =>
            this._isOwnInput(event) ? Clutter.EVENT_STOP : Clutter.EVENT_PROPAGATE);
        button.connect('clicked', work);
        return button;
    }

    /** Without what this draws: the picture for the model shows only the person's screen. */
    whileHidden(work) {
        this._layer.opacity = 0;
        try { return work(); } finally { this._layer.opacity = 255; }
    }

    /** The mouse of the program reaches what is under the pill, never the pill. */
    letInputThrough() {
        for (const actor of [this._pill, this._answer]) Shell.util_set_hidden_from_pick(actor, true);
        this._after('input', 400, () => {
            for (const actor of [this._pill, this._answer]) Shell.util_set_hidden_from_pick(actor, false);
        });
    }

    holds(x, y) {
        return [this._pill, this._answer, this._bar].some(actor => {
            const [left, top] = actor.get_transformed_position(), [width, height] = actor.get_transformed_size();
            return actor.visible && x >= left && x < left + width && y >= top && y < top + height;
        });
    }

    // MARK: Look

    setTheme(theme) {
        this._theme = theme;
        this._paint();
    }

    _paint() {
        const dark = this._theme === 'dark' || (this._theme === 'system' && this._style.get_string('color-scheme') === 'prefer-dark');
        for (const actor of [this._pill, this._answer, this._bar]) {
            actor.remove_style_class_name(dark ? 'versailles-light' : 'versailles-dark');
            actor.add_style_class_name(dark ? 'versailles-dark' : 'versailles-light');
        }
    }

    /** In the middle, under the panel; each thing under the one before. */
    _place() {
        const area = Main.layoutManager.getWorkAreaForMonitor(Main.layoutManager.primaryIndex);
        let top = area.y + 12;
        for (const actor of [this._bar, this._pill, this._answer]) {
            if (!actor.visible) continue;
            const [, width] = actor.get_preferred_width(-1), [, height] = actor.get_preferred_height(width);
            actor.set_position(Math.round(area.x + (area.width - width) / 2), top);
            top += height + 8;
        }
    }

    _appear(actor) {
        if (!actor.visible) {
            actor.opacity = 0;
            actor.show();
        }
        actor.remove_transition('opacity');
        actor.ease({opacity: 255, duration: 150, mode: Clutter.AnimationMode.EASE_OUT_QUAD});
        this._place();
    }

    _leave(actor) {
        if (!actor.visible) return;
        actor.ease({
            opacity: 0, duration: 150, mode: Clutter.AnimationMode.EASE_OUT_QUAD,
            onComplete: () => {
                actor.hide();
                this._place();
            },
        });
    }

    // MARK: Pill

    _buildPill() {
        this._pill = new St.BoxLayout({style_class: 'versailles-pill', visible: false, reactive: true});
        this._mark = new St.Icon({style_class: 'versailles-mark', y_align: Clutter.ActorAlign.CENTER});
        this._meter = this._newMeter();
        const words = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL, y_align: Clutter.ActorAlign.CENTER, x_expand: true});
        this._title = new St.Label({style_class: 'versailles-title'});
        this._detail = new St.Label({style_class: 'versailles-detail'});
        // What the person approves is never cut.
        for (const label of [this._title, this._detail]) {
            label.clutter_text.line_wrap = true;
            label.clutter_text.line_wrap_mode = Pango.WrapMode.WORD_CHAR;
            label.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
        }
        words.add_child(this._title);
        words.add_child(this._detail);
        this._stop = this._button('versailles-round', null, 'media-playback-stop-symbolic', this._say('Parar', 'Stop'), () => {
            if (this._holding) {
                this._holding = false;
                this.hide();
            } else {
                this._tell('stop');
            }
        });
        this._deny = this._button('versailles-plain', '', null, null, () => this._answerQuestion('denied'));
        this._approve = this._button('versailles-main', this._say('Confirmar', 'Confirm'), null, null, () => {
            const isYes = this._hand?.up && this._hand.question === this._question;
            this._hand = null;
            if (isYes) this._answerQuestion('approved');
        });
        // As on the Mac, a yes is only a click of the person's own mouse or finger, down and up on the same question. No key, no other
        // program and no virtual device gives one.
        this._approve.connect('captured-event', (_b, event) => {
            const kind = event.type();
            if (kind === KEY_PRESS || kind === KEY_RELEASE) return Clutter.EVENT_STOP;
            if (kind === TOUCH_CANCEL) this._hand = null;
            const isDown = kind === BUTTON_PRESS || kind === TOUCH_BEGIN;
            if (!isDown && kind !== BUTTON_RELEASE && kind !== TOUCH_END) return Clutter.EVENT_PROPAGATE;
            if (!event.get_source_device() || isVirtual(event)) return Clutter.EVENT_STOP;
            if (kind !== TOUCH_BEGIN && kind !== TOUCH_END && event.get_button() !== Clutter.BUTTON_PRIMARY) return Clutter.EVENT_STOP;
            if (isDown) this._hand = {question: this._question, up: false};
            else if (this._hand) this._hand.up = true;
            // What this release does not press, nothing later does.
            if (!isDown) this._after('hand', 0, () => { this._hand = null; });
            return Clutter.EVENT_PROPAGATE;
        });
        for (const actor of [this._mark, this._meter, words, this._stop, this._deny, this._approve]) {
            actor.y_align = Clutter.ActorAlign.CENTER;
            this._pill.add_child(actor);
        }
        this._layer.add_child(this._pill);
    }

    _newMeter() {
        const meter = new St.BoxLayout({style_class: 'versailles-meter'});
        for (let i = 0; i < BARS; i++) meter.add_child(new St.Widget({style_class: 'versailles-level', y_align: Clutter.ActorAlign.CENTER, width: 3, height: 4}));
        return meter;
    }

    setLevel(level) {
        const meter = this._bar.visible ? this._barMeter : this._meter;
        if (!meter.visible) return;
        const loud = Math.min(1, Math.max(0, level) * 6);
        meter.get_children().forEach((bar, i) => {
            bar.height = 4 + Math.round(18 * loud * (1 - Math.abs(i - (BARS - 1) / 2) / BARS));
        });
    }

    show(state, title, detail) {
        // Only `ask` puts a question on the screen.
        if (state === ASKING || (state === IDLE && this._holding)) return;
        if (this._bar.visible && this._barHears) {
            if (state <= LISTENING || state >= INTERRUPTED) {
                this._state = state;
                this._setBarListening(state === LISTENING, state === FAILED ? detail : null);
                return;
            }
            this.closeBar();
        }
        if (state === IDLE && !this._pill.visible) {
            this._state = IDLE;
            return;
        }
        if (state !== ACTING) this._clearMarks();
        // An answer still being read stays while the microphone waits for the next request.
        if (state !== IDLE && !(state === LISTENING && this._answerComplete)) this._leave(this._answer);
        // The words of a failure or a notice stay for as long as they take to read.
        this._holding = !!detail && (state === INTERRUPTED || state === FAILED);
        this._state = state;
        this._draw(title || this._say(STATES[state][0], STATES[state][1]), detail);
        if (this._holding) this._after('pill', state === FAILED ? 6000 : 3000, () => { this._holding = false; this.hide(); });
        else if (state === IDLE) this._after('pill', 1500, () => this.hide());
        else this._cancel('pill');
    }

    _draw(title, detail) {
        const asking = this._state === ASKING;
        // A failure says it all by itself.
        if (this._state === FAILED && detail) [title, detail] = [detail, ''];
        this._title.text = title;
        this._detail.text = detail ?? '';
        this._detail.visible = !!detail;
        // Its own mark while all goes well.
        if (this._state === IDLE || this._state === ACTING) this._mark.gicon = Gio.icon_new_for_string(`${this._folder}/versailles.svg`);
        else this._mark.icon_name = STATES[this._state][2];
        this._mark.visible = this._state !== LISTENING;
        this._meter.visible = this._state === LISTENING;
        this._stop.visible = !asking && this._state !== IDLE;
        this._stop.child.icon_name = this._holding ? 'window-close-symbolic' : 'media-playback-stop-symbolic';
        this._deny.visible = this._approve.visible = asking;
        for (const [name, on] of [['versailles-failed', this._state === FAILED], ['versailles-asking', asking]])
            this._pill[on ? 'add_style_class_name' : 'remove_style_class_name'](name);
        this._appear(this._pill);
    }

    hide() {
        this._clearMarks();
        this._endQuestion();
        if (!this._holding) this._leave(this._pill);
        // A whole answer stays for as long as it takes to read.
        if (!this._answerComplete) this._leave(this._answer);
    }

    // MARK: Questions

    ask({id, summary, seconds}) {
        this._holding = false;
        this._cancel('pill');
        this._leave(this._answer);
        this._answerComplete = false;
        this._question = id;
        this._hint = this._invitation = '';
        this._deadline = GLib.get_monotonic_time() / 1e6 + seconds;
        this._state = ASKING;
        const count = () => {
            const left = Math.max(0, Math.ceil(this._deadline - GLib.get_monotonic_time() / 1e6));
            this._deny.label = `${this._say('Cancelar', 'Cancel')} ${left}`;
            return left > 0 ? GLib.SOURCE_CONTINUE : GLib.SOURCE_REMOVE;
        };
        count();
        this._draw(summary, '');
        this._after('question', 1000, count);
    }

    /** Under the question: how to answer by voice, or what was wrong with the answer, which comes first. */
    setHint(hint) { this._hint = hint; this._drawHint(); }
    setInvitation(invitation) { this._invitation = invitation ?? ''; this._drawHint(); }

    _drawHint() {
        if (this._state !== ASKING || !this._pill.visible) return;
        this._detail.text = this._hint || this._invitation;
        this._detail.visible = !!this._detail.text;
        this._place();
    }

    _answerQuestion(answer) {
        const id = this._question, left = this._deadline * 1000 - GLib.get_monotonic_time() / 1000;
        this._endQuestion();
        // A yes is worth nothing after the time the question gave for it. A no always is.
        if (id) this._tell(answer, {id}, answer === 'approved' ? left : undefined);
    }

    _endQuestion() {
        this._question = null;
        this._cancel('question');
    }

    // MARK: Answer

    _buildAnswer() {
        this._answer = new St.BoxLayout({style_class: 'versailles-answer', visible: false, reactive: true});
        this._scroll = new St.ScrollView({hscrollbar_policy: St.PolicyType.NEVER, x_expand: true, width: ANSWER_WIDTH, overlay_scrollbars: true});
        this._text = new St.Label({style_class: 'versailles-text', x_expand: true});
        this._text.clutter_text.line_wrap = true;
        this._text.clutter_text.line_wrap_mode = Pango.WrapMode.WORD_CHAR;
        this._text.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
        const inside = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL});
        inside.add_child(this._text);
        this._scroll.set_child(inside);
        this._answer.add_child(this._scroll);
        const close = this._button('versailles-round', null, 'window-close-symbolic', this._say('Fechar', 'Close'), () => this._closeAnswer());
        close.y_align = Clutter.ActorAlign.START;
        this._answer.add_child(close);
        this._layer.add_child(this._answer);
    }

    /** `brief`: a word back to a "thank you", gone in a moment. */
    showAnswer(text, complete, brief) {
        // A question on the screen is never covered.
        if (!text || (this._state === ASKING && this._pill.visible)) return;
        this._text.text = text;
        // A scrolled view asks for almost no height by itself.
        this._scroll.height = Math.min(ANSWER_HEIGHT, this._text.get_preferred_height(ANSWER_WIDTH)[1]);
        this._answerComplete = complete;
        this._appear(this._answer);
        if (complete) {
            this._after('answer', brief ? 1500 : Math.min(Math.max(text.length * 60, 6000), 60000), () => this._closeAnswer());
            // All that goes on beside a whole answer is its reading aloud.
            if (this._pill.visible && [THINKING, ACTING].includes(this._state)) {
                this._state = SPEAKING;
                this._draw(this._say(...STATES[SPEAKING]), '');
            }
        } else {
            this._cancel('answer');
            // What is being written is at the end.
            const place = this._scroll.vadjustment;
            this._after('scroll', 50, () => { place.value = place.upper - place.page_size; });
        }
    }

    _closeAnswer() {
        this._cancel('answer');
        this._answerComplete = false;
        this._leave(this._answer);
    }

    // MARK: Where it acts

    _buildPointer() {
        this._frame = new St.Widget({style_class: 'versailles-frame', visible: false});
        this._pointer = new St.Icon({icon_size: 48, visible: false});
        this._marks.add_child(this._frame);
        this._marks.add_child(this._pointer);
    }

    highlight({x, y, width, height}) {
        this._frame.set({x: x - 3, y: y - 3, width: width + 6, height: height + 6, visible: width > 0 && height > 0});
    }

    /** `mode`: as in `WindowsUIHost.pointerUpdate`. */
    point({x, y, mode}) {
        const picture = [null, 'moving', 'click', 'typing'][mode];
        this._pointer.visible = !!picture;
        if (!picture) return;
        if (picture !== this._picture) {
            this._picture = picture;
            this._pointer.gicon = Gio.icon_new_for_string(`${this._folder}/${picture}.svg`);
        }
        // The tip of the arrow, in the picture.
        this._pointer.set_position(Math.round(x) - 16, Math.round(y) - 14);
    }

    _clearMarks() { this._frame.visible = this._pointer.visible = false; }

    // MARK: Bar

    _buildBar() {
        this._bar = new St.BoxLayout({style_class: 'versailles-bar', visible: false, reactive: true, orientation: Clutter.Orientation.VERTICAL});
        const top = new St.BoxLayout({style_class: 'versailles-row'});
        this._barMeter = this._newMeter();
        this._status = new St.Label({style_class: 'versailles-status', x_expand: true, y_align: Clutter.ActorAlign.CENTER});
        const voice = this._button('versailles-plain', this._say('Falar', 'Speak'), null, null, () => this._tell('voice'));
        const close = this._button('versailles-round', null, 'window-close-symbolic', this._say('Fechar', 'Close'), () => this._cancelBar());
        for (const actor of [this._barMeter, this._status, voice, close]) top.add_child(actor);
        this._entry = new St.Entry({style_class: 'versailles-entry', hint_text: this._say('Digite aqui…', 'Type here…'), can_focus: true, x_expand: true});
        this._entry.clutter_text.connect('activate', () => {
            // Enter is a key: another program may run this without one.
            if (Clutter.get_current_event()?.type() !== KEY_PRESS) return;
            const text = this._entry.text.trim();
            this._stopListening();
            // First, so that the request finds the person's program in front.
            this.closeBar();
            // Nor is a yes written by another program one. The question is still there.
            if (this._question && this._isWrittenByProgram) this._appear(this._pill);
            else if (text) this._tell('text', {text});
        });
        this._entry.clutter_text.connect('text-changed', () => {
            // By no key: through accessibility, or from the clipboard.
            if (!this._entry.text) this._isWrittenByProgram = false;
            else if (![KEY_PRESS, IM_COMMIT].includes(Clutter.get_current_event()?.type())) this._isWrittenByProgram = true;
            if (this._bar.visible && this._entry.text) this._stopListening();
        });
        this._bar.add_child(top);
        this._bar.add_child(this._entry);
        this._layer.add_child(this._bar);
    }

    openBar({voice}) {
        if (this._bar.visible) return;
        this._barHears = voice;
        this._entry.text = '';
        this._isWrittenByProgram = false;
        this._setBarListening(false);
        this._leave(this._pill);
        this._appear(this._bar);
        this._grab = Main.pushModal(this._bar, {actionMode: Shell.ActionMode.POPUP});
        this._entry.grab_key_focus();
        this._bar.connectObject('captured-event', (_b, event) => {
            if (event.type() === KEY_PRESS && isVirtual(event)) this._isWrittenByProgram = true;
            const outside = event.type() === Clutter.EventType.BUTTON_PRESS && !this.holds(...event.get_coords());
            const escape = event.type() === Clutter.EventType.KEY_PRESS && event.get_key_symbol() === Clutter.KEY_Escape;
            if (!outside && !escape) return Clutter.EVENT_PROPAGATE;
            this._cancelBar();
            return Clutter.EVENT_STOP;
        }, this);
        this._tell('opened');
    }

    /** Words were heard: the bar leaves, unless the person is typing. */
    giveWay() {
        if (this._bar.visible && this._entry.text) return false;
        if (this._bar.visible) {
            const heard = this._barHears;
            this.closeBar();
            if (heard) this.show(LISTENING, null, null);
        }
        return true;
    }

    closeBar() {
        if (!this._bar.visible) return;
        this._bar.disconnectObject(this);
        if (this._grab) Main.popModal(this._grab);
        this._grab = null;
        // At once: a bar on its way out would still be there for the program's first look at the screen.
        this._bar.remove_all_transitions();
        this._bar.hide();
        this._place();
    }

    _cancelBar() {
        this._stopListening();
        this.closeBar();
        this._tell('cancelled');
    }

    _stopListening() {
        if (!this._listening) return;
        this._setBarListening(false);
        this._tell('quiet');
    }

    _setBarListening(on, problem) {
        this._listening = on;
        this._barMeter.visible = on;
        this._status.text = problem || (on ? this._say('Ouvindo. Fale ou digite.', 'Listening. Speak or type.')
            : this._say('Pronto. Fale ou digite.', 'Ready. Speak or type.'));
        // Typed before the microphone opened.
        if (on && this._entry.text) this._stopListening();
    }

    setBarStatus(text) { this._status.text = text; }

    // MARK: Keys and icon

    /** False when another program has them: the ones before stay. */
    setShortcut({accelerator, name}) {
        const action = global.display.grab_accelerator(accelerator, Meta.KeyBindingFlags.IGNORE_AUTOREPEAT);
        if (action === Meta.KeyBindingAction.NONE) return [...this._shortcuts.values()].includes(accelerator);
        this._releaseShortcuts();
        this._shortcuts.set(action, accelerator);
        Main.wm.allowKeybinding(Meta.external_binding_name_for_action(action), Shell.ActionMode.NORMAL | Shell.ActionMode.OVERVIEW | Shell.ActionMode.POPUP);
        this._shortcutName = name;
        this._talk?.label.set_text(this._talkWords());
        return true;
    }

    _releaseShortcuts() {
        for (const action of this._shortcuts.keys()) {
            Main.wm.allowKeybinding(Meta.external_binding_name_for_action(action), Shell.ActionMode.NONE);
            global.display.ungrab_accelerator(action);
        }
        this._shortcuts.clear();
    }

    _talkWords() { return this._say('Falar agora', 'Speak now') + (this._shortcutName ? `  (${this._shortcutName})` : ''); }

    _buildIcon() {
        this._icon = new PanelMenu.Button(0.5, 'Versailles');
        this._icon.add_child(new St.Icon({gicon: Gio.icon_new_for_string(`${this._folder}/versailles-symbolic.svg`), style_class: 'system-status-icon'}));
        const add = (words, kind) => {
            const item = new PopupMenu.PopupMenuItem(words);
            item.connect('activate', () => this._tell(kind));
            this._icon.menu.addMenuItem(item);
            return item;
        };
        this._talk = add(this._talkWords(), 'shortcut');
        this._icon.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        add(this._say('Configurações…', 'Settings…'), 'settings');
        add(this._say('Assistente inicial…', 'Welcome guide…'), 'welcome');
        this._icon.menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        add(this._say('Parar agente', 'Stop agent'), 'stop');
        add(this._say('Sair do Versailles', 'Quit Versailles'), 'quit');
        Main.panel.addToStatusArea('versailles', this._icon);
    }
}
