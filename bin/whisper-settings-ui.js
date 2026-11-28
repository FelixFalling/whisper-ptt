// The Whisper Settings window: every setting a person changes, on four pages. Nothing is
// written from here: each change goes through `whisper-ptt.py settings`, which checks it as
// the service does and saves it safely (locked, private, never half written), and Whisper
// is then restarted to use it, once it is idle. bin/whisper-settings.js opens it; the
// screenshot test (tests/settings_snapshot.js) draws it.

import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';

const BIN = GLib.path_get_dirname(GLib.filename_from_uri(import.meta.url)[0]);
const REPO = GLib.path_get_dirname(BIN);
const PYTHON = GLib.build_filenamev([REPO, 'venv', 'bin', 'python']);
const SERVICE = GLib.build_filenamev([REPO, 'whisper-ptt.py']);
const SWITCHES = GLib.build_filenamev([BIN, 'whisper-ui.py']);
const APPLY_AFTER_MS = 1500;        // changes made close together restart Whisper once
const POLL_SECONDS = 3;

// Keys offered for dictating, with what a person should know about each.
const KEYS = [
    ['KEY_RIGHTCTRL', 'Right Ctrl', 'A shortcut with it cancels the dictation as soon as the other key goes down'],
    ['KEY_F18', 'F18', 'Sent by the foot pedal (Treadle); on no keyboard'],
    ['KEY_PAUSE', 'Pause', 'Does nothing in apps'],
    ['KEY_SCROLLLOCK', 'Scroll Lock', 'Does nothing in apps'],
    ['KEY_RIGHTALT', 'Right Alt', 'Also types accents on some layouts'],
    ['KEY_COMPOSE', 'Menu', 'Also opens context menus'],
];
const WHISPER_MODELS = ['tiny', 'base', 'small', 'medium', 'large-v3', 'large-v3-turbo', 'distil-large-v3'];

/** Runs a command; resolves {ok, out, err}. */
function run(argv) {
    return new Promise(resolve => {
        let process;
        try {
            process = Gio.Subprocess.new(argv, Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_PIPE);
        } catch (error) {
            resolve({ok: false, out: '', err: error.message});
            return;
        }
        process.communicate_utf8_async(null, null, (source, result) => {
            try {
                const [, out, err] = source.communicate_utf8_finish(result);
                resolve({ok: source.get_successful(), out: out ?? '', err: (err ?? '').trim()});
            } catch (error) {
                resolve({ok: false, out: '', err: error.message});
            }
        });
    });
}

const settingsCommand = (...args) => run([PYTHON, SERVICE, 'settings', ...args]);

export class WhisperSettings {
    constructor(window) {
        this.window = window;
        this.values = null;             // the settings in use
        this.defaults = null;
        this.state = {active: false, polish: true};
        this.rows = {};                 // setting name -> function that shows its value
        this._drawing = false;          // set while rows are updated from the settings
        this._apply = 0;
        this._poll = 0;
        this._timers = new Map();
    }

    async build() {
        this.window.set_search_enabled(true);
        this._dictationPage();
        this._cleanupPage();
        this._transcriptionPage();
        this._morePage();
        this.window.connect('close-request', () => {
            for (const id of [this._apply, this._poll, ...this._timers.values()]) {
                if (id)
                    GLib.source_remove(id);
            }
            this._apply = this._poll = 0;
            this._timers.clear();
            return false;
        });
        await this.reload();
        await this._refreshState();
        this._poll = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, POLL_SECONDS, () => {
            this._refreshState();
            return GLib.SOURCE_CONTINUE;
        });
        this._loadMicrophones();
        this._loadCleanupModels();
    }

    // ---- reading and saving

    async reload() {
        const result = await settingsCommand();
        if (!result.ok) {
            this.toast(`The settings could not be read: ${result.err || 'unknown error'}`);
            return;
        }
        const data = JSON.parse(result.out);
        this.values = data.values;
        this.defaults = data.defaults;
        this.path = data.path;
        this._draw();
    }

    async _refreshState() {
        const result = await run(['python3', SWITCHES, 'status']);
        if (result.ok) {
            try {
                this.state = JSON.parse(result.out);
            } catch {
                return;
            }
            this._drawState();
        }
    }

    /** Saves settings; false (with the reason on screen, and the rows put back) if refused. */
    async save(changes) {
        const args = Object.entries(changes).map(([name, value]) => `${name}=${JSON.stringify(value)}`);
        const result = await settingsCommand('set', ...args);
        if (!result.ok) {
            this.toast(result.err || 'The change was not saved.');
            this._draw();
            return false;
        }
        Object.assign(this.values, changes);
        this._scheduleApply();
        return true;
    }

    async reset(name) {
        const result = await settingsCommand('reset', name);
        if (!result.ok) {
            this.toast(result.err || 'The setting was not reset.');
            return false;
        }
        await this.reload();
        this._scheduleApply();
        return true;
    }

    /** Whisper reads its settings when it starts: restarted once changes stop coming. */
    _scheduleApply() {
        if (this._apply)
            GLib.source_remove(this._apply);
        this._apply = GLib.timeout_add(GLib.PRIORITY_DEFAULT, APPLY_AFTER_MS, () => {
            this._apply = 0;
            if (!this.state.active) {
                this.toast('Saved. Whisper uses it when it is next turned on.');
                return GLib.SOURCE_REMOVE;
            }
            this.toast('Saved. Whisper is restarting to use it…');
            settingsCommand('apply').then(result => {
                this.toast(result.ok ? 'Whisper is using the new settings.' : result.err || 'Whisper could not be restarted.');
                this._refreshState();
            });
            return GLib.SOURCE_REMOVE;
        });
    }

    /** Calls `then` once a value has stopped changing for a moment (spin buttons, typing). */
    _later(key, then, ms = 700) {
        if (this._timers.has(key))
            GLib.source_remove(this._timers.get(key));
        this._timers.set(key, GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
            this._timers.delete(key);
            then();
            return GLib.SOURCE_REMOVE;
        }));
    }

    toast(text) {
        this.window.add_toast(new Adw.Toast({title: text, use_markup: false, timeout: 4}));
    }

    _draw() {
        if (!this.values)
            return;
        this._drawing = true;
        try {
            for (const show of Object.values(this.rows))
                show(this.values);
        } finally {
            this._drawing = false;
        }
        this._drawState();
    }

    _drawState() {
        this._drawing = true;
        try {
            this.whisperRow.active = this.state.active;
            this.whisperRow.subtitle = this.state.active ? 'On: hold a dictation key to talk' : 'Off: the dictation keys do nothing';
            // Cleanup only works while Whisper is on, and says so, as in the system menu.
            this.cleanupRow.sensitive = this.state.active;
            this.cleanupRow.active = this.state.active && this.state.polish;
            this.cleanupRow.subtitle = !this.state.active ? 'Works while Whisper is on'
                : this.state.polish ? 'Fixes grammar and removes filler words' : 'Types your words as spoken';
        } finally {
            this._drawing = false;
        }
    }

    // ---- row makers: each one shows its setting and saves it when it is changed

    _switch(group, name, title, subtitle) {
        const row = new Adw.SwitchRow({title, subtitle});
        row.connect('notify::active', () => {
            if (!this._drawing)
                this.save({[name]: row.active});
        });
        this.rows[name] = values => {
            row.active = !!values[name];
        };
        group.add(row);
        return row;
    }

    _spin(group, name, title, subtitle, min, max, step, digits = 0, scale = 1) {
        const row = Adw.SpinRow.new_with_range(min, max, step);
        row.set({title, subtitle, digits});
        row.connect('notify::value', () => {
            if (this._drawing)
                return;
            this._later(name, () => {
                const value = row.value * scale;
                this.save({[name]: digits ? Math.round(value * 100) / 100 : Math.round(value)});
            });
        });
        this.rows[name] = values => {
            row.value = (values[name] ?? 0) / scale;
        };
        group.add(row);
        return row;
    }

    _entry(group, name, title, {nullWhenEmpty = false} = {}) {
        const row = new Adw.EntryRow({title, show_apply_button: true});
        row.connect('apply', () => {
            const text = row.text.trim();
            this.save({[name]: text === '' && nullWhenEmpty ? null : text});
        });
        this.rows[name] = values => {
            row.text = values[name] ?? '';
        };
        group.add(row);
        return row;
    }

    _choice(group, name, title, subtitle, options) {
        const row = new Adw.ComboRow({title, subtitle});
        let shown = [];
        row.connect('notify::selected', () => {
            if (!this._drawing && shown[row.selected] !== undefined && shown[row.selected] !== this.values[name])
                this.save({[name]: shown[row.selected]});
        });
        this.rows[name] = values => {
            shown = [...options(values)];
            if (!shown.includes(values[name]))
                shown.push(values[name]);
            row.model = Gtk.StringList.new(shown.map(String));
            row.selected = shown.indexOf(values[name]);
        };
        group.add(row);
        return row;
    }

    _button(group, title, action, {destructive = false} = {}) {
        const row = new Adw.ButtonRow({title});
        if (destructive)
            row.add_css_class('destructive-action');
        row.connect('activated', action);
        group.add(row);
        return row;
    }

    _confirm(heading, body, label, then) {
        const dialog = new Adw.AlertDialog({heading, body});
        dialog.add_response('cancel', 'Cancel');
        dialog.add_response('go', label);
        dialog.set_response_appearance('go', Adw.ResponseAppearance.DESTRUCTIVE);
        dialog.set_default_response('cancel');
        dialog.set_close_response('cancel');
        dialog.connect('response', (_dialog, response) => {
            if (response === 'go')
                then();
        });
        dialog.present(this.window);
    }

    // ---- pages

    _page(title, icon) {
        const page = new Adw.PreferencesPage({title, icon_name: icon});
        this.window.add(page);
        return page;
    }

    _dictationPage() {
        const page = this._page('Dictation', 'audio-input-microphone-symbolic');
        this.dictationPage = page;

        const whisper = new Adw.PreferencesGroup();
        this.whisperRow = new Adw.SwitchRow({title: 'Whisper'});
        this.whisperRow.connect('notify::active', () => {
            if (this._drawing)
                return;
            const on = this.whisperRow.active;
            this.toast(on ? 'Turning Whisper on…' : 'Turning Whisper off…');
            run(['python3', SWITCHES, 'all', on ? 'on' : 'off']).then(result => {
                if (!result.ok)
                    this.toast(result.err || `Whisper could not be turned ${on ? 'on' : 'off'}.`);
                this._refreshState();
            });
        });
        this.cleanupRow = new Adw.SwitchRow({title: 'Cleanup'});
        this.cleanupRow.connect('notify::active', () => {
            if (this._drawing)
                return;
            run(['python3', SWITCHES, 'polish', this.cleanupRow.active ? 'on' : 'off']).then(result => {
                if (!result.ok)
                    this.toast(result.err || 'Cleanup could not be switched.');
                this._refreshState();
            });
        });
        this.microphoneRow = new Adw.ComboRow({title: 'Microphone', subtitle: 'Looking…'});
        whisper.add(this.whisperRow);
        whisper.add(this.cleanupRow);
        whisper.add(this.microphoneRow);
        this._switch(whisper, 'microphone_fallback', 'Use the System Default When It Is Unplugged',
            'Off: dictation stops and says so until your microphone is back');
        page.add(whisper);

        const keys = new Adw.PreferencesGroup({
            title: 'Dictation Keys',
            description: 'Hold any of these to talk; the dictation ends when you let go. The key also ' +
                'reaches the app you are in, so choose keys that do nothing there.',
        });
        const keyRows = new Map();
        const addKey = (name, label, note) => {
            const row = new Adw.SwitchRow({title: label, subtitle: note});
            row.connect('notify::active', () => {
                if (this._drawing)
                    return;
                const chosen = [...keyRows].filter(([, r]) => r.active).map(([n]) => n);
                if (!chosen.length) {
                    this.toast('At least one dictation key is needed.');
                    this._draw();
                    return;
                }
                this.save({key: chosen});
            });
            keys.add(row);
            keyRows.set(name, row);
        };
        KEYS.forEach(([name, label, note]) => addKey(name, label, note));
        this.rows.key = values => {
            const chosen = Array.isArray(values.key) ? values.key : [values.key];
            for (const name of chosen) {
                if (!keyRows.has(name))
                    addKey(name, name.replace(/^KEY_/, ''), 'Set in the settings file');
            }
            for (const [name, row] of keyRows)
                row.active = chosen.includes(name);
        };
        page.add(keys);

        const typing = new Adw.PreferencesGroup({title: 'Typing and Notices'});
        this._switch(typing, 'trailing_space', 'Space After Each Dictation', 'So the next one does not run into it');
        this._spin(typing, 'short_entry_min_words', 'Short Entries Without a Full Stop',
            'Dictations shorter than this many words end without one, for form fields. 0: always keep it', 0, 20, 1);
        this._switch(typing, 'notify', 'Notifications', 'Problems, and the banners below');
        this._switch(typing, 'notify_progress', 'Progress Banners', '“Listening”, “Whisper is ready”, “Nothing heard”: the top bar shows these too');
        page.add(typing);
    }

    _cleanupPage() {
        const page = this._page('Cleanup', 'tools-check-spelling-symbolic');
        const model = new Adw.PreferencesGroup({
            title: 'Cleanup',
            description: 'A local model (Ollama) rewrites each dictation into tidy writing, keeping its meaning. ' +
                'Switch it on or off on the Dictation page or in the system menu.',
        });
        this._cleanupModels = [];
        this._choice(model, 'polish_model', 'Model', 'Installed with Ollama', () => this._cleanupModels);
        this._spin(model, 'polish_min_words', 'Skip Short Dictations', 'Fewer words than this are typed as spoken', 0, 50, 1);
        this._spin(model, 'polish_timeout', 'Longest Wait (Seconds)', 'After this, the dictation is typed as spoken', 5, 600, 5);
        this._entry(model, 'polish_keep_alive', 'Keep the model loaded for (e.g. 10m)');
        page.add(model);

        const prompt = new Adw.PreferencesGroup({
            title: 'Instructions',
            description: 'What the model is told to do with each dictation. Keep the parts about not answering ' +
                'questions and not adding facts.',
        });
        const view = new Gtk.TextView({wrap_mode: Gtk.WrapMode.WORD_CHAR, top_margin: 10, bottom_margin: 10,
            left_margin: 12, right_margin: 12, accepts_tab: false});
        const frame = new Gtk.Frame({child: new Gtk.ScrolledWindow({child: view, min_content_height: 180,
            hscrollbar_policy: Gtk.PolicyType.NEVER})});
        prompt.add(frame);
        const buttons = new Gtk.Box({spacing: 8, halign: Gtk.Align.END, margin_top: 8});
        const reset = new Gtk.Button({label: 'Use the Default'});
        const saveButton = new Gtk.Button({label: 'Save Instructions', css_classes: ['suggested-action']});
        buttons.append(reset);
        buttons.append(saveButton);
        prompt.add(buttons);
        this.rows.polish_prompt = values => {
            view.buffer.text = values.polish_prompt || this._defaultPrompt || '';
        };
        saveButton.connect('clicked', () => {
            const text = view.buffer.text.trim();
            if (!text) {
                this.toast('Empty instructions would leave the model guessing; use the default instead.');
                return;
            }
            this.save({polish_prompt: text}).then(ok => ok && this.toast('Instructions saved.'));
        });
        reset.connect('clicked', () => this._confirm('Use the default instructions?',
            'Your own instructions are replaced by the ones Whisper comes with.', 'Use the Default',
            () => this.reset('polish_prompt')));
        page.add(prompt);
    }

    _transcriptionPage() {
        const page = this._page('Speech', 'document-edit-symbolic');
        const words = new Adw.PreferencesGroup({title: 'Words'});
        this._choice(words, 'model', 'Model', 'Larger is more accurate and slower', () => WHISPER_MODELS);
        this._entry(words, 'language', 'Language code (en, de…; empty: detect it)', {nullWhenEmpty: true});
        this._entry(words, 'initial_prompt', 'Names and words to spell right');
        this._switch(words, 'transcribe_while_talking', 'Transcribe While You Talk',
            'Long dictations are ready sooner; off, Cleanup sees the whole dictation at once');
        this._spin(words, 'min_duration', 'Shortest Press That Records (Seconds)', 'Shorter presses are taken for shortcuts', 0.1, 2, 0.05, 2);
        page.add(words);

        const memory = new Adw.PreferencesGroup({title: 'Graphics Card'});
        this._spin(memory, 'idle_unload_seconds', 'Free It After (Minutes)', 'Without a dictation for this long. 0: never', 0, 240, 1, 0, 60);
        this._switch(memory, 'idle_park_in_ram', 'Keep the Model in Memory Meanwhile', 'The next dictation starts in a fraction of a second');
        page.add(memory);
    }

    _morePage() {
        const page = this._page('More', 'view-more-horizontal-symbolic');
        const history = new Adw.PreferencesGroup({title: 'Dictation History'});
        this._spin(history, 'history_size', 'Dictations Kept', 'For copying one again. 0: keep none (and delete them)', 0, 2000, 10);
        this._button(history, 'Open Dictation History', () => run([GLib.build_filenamev([BIN, 'whisper-history'])]));
        this._button(history, 'Clear History…', () => this._confirm('Clear the dictation history?',
            'Every kept dictation is deleted.', 'Clear', () => run([GLib.build_filenamev([BIN, 'whisper-ptt']), 'history', '--clear'])
                .then(result => this.toast(result.ok ? 'History cleared.' : result.err || 'Clearing failed.'))),
        {destructive: true});
        page.add(history);

        const mac = new Adw.PreferencesGroup({
            title: 'Dictating From the Mac',
            description: 'The Mac sends its recordings here over Tailscale and this graphics card transcribes them.',
        });
        this._switch(mac, 'server', 'Transcribe for the Mac', 'Reachable from your tailnet only, with the token below');
        this._spin(mac, 'server_port', 'Port', 'The Mac’s mac.json must use the same', 1024, 65535, 1);
        const token = new Adw.ActionRow({title: 'Token', subtitle: 'Hidden', subtitle_selectable: false});
        const show = new Gtk.ToggleButton({icon_name: 'view-reveal-symbolic', valign: Gtk.Align.CENTER,
            css_classes: ['flat'], tooltip_text: 'Show'});
        const copy = new Gtk.Button({icon_name: 'edit-copy-symbolic', valign: Gtk.Align.CENTER,
            css_classes: ['flat'], tooltip_text: 'Copy'});
        token.add_suffix(show);
        token.add_suffix(copy);
        const drawToken = () => {
            const value = this.values?.server_token ?? '';
            token.subtitle = !value ? 'None yet' : show.active ? value : '•'.repeat(16);
        };
        show.connect('toggled', drawToken);
        copy.connect('clicked', () => {
            this.window.get_clipboard().set(this.values?.server_token ?? '');
            this.toast('Token copied. Paste it into the Mac’s mac.json as "token".');
        });
        this.rows.server_token = drawToken;
        mac.add(token);
        this._button(mac, 'New Token…', () => this._confirm('Make a new token?',
            'The Mac cannot dictate here until its mac.json has the new token.', 'Make a New Token',
            () => settingsCommand('new-token').then(result => {
                if (!result.ok) {
                    this.toast(result.err || 'No new token was made.');
                    return;
                }
                this.reload();
                this._scheduleApply();
            })));
        this._switch(mac, 'server_control', 'Let the Mac Turn Whisper On and Off', 'Its menu’s switch for this computer');
        page.add(mac);

        const file = new Adw.PreferencesGroup({title: 'Everything Else',
            description: 'Rarer settings are in the settings file; Whisper checks it when it starts.'});
        this._button(file, 'Open the Settings File', () => {
            try {
                Gio.AppInfo.launch_default_for_uri(GLib.filename_to_uri(this.path, null), null);
            } catch (error) {
                this.toast(error.message);
            }
        });
        page.add(file);
    }

    // ---- lists that come from elsewhere

    async _loadMicrophones() {
        const row = this.microphoneRow;
        const result = await run([PYTHON, SERVICE, 'mic', '--json']);
        let found;
        try {
            found = JSON.parse(result.out);
        } catch {
            row.subtitle = 'Could not list the microphones';
            return;
        }
        const names = ['default', ...found.microphones.map(m => m.name)];
        const labels = ['System default', ...found.microphones.map(m => m.description)];
        if (found.wanted && !found.connected) {
            names.push(found.wanted);
            labels.push(`${found.wanted} (not connected)`);
        }
        this._drawing = true;
        row.model = Gtk.StringList.new(labels);
        const chosen = found.microphones.find(m => m.chosen);
        row.selected = !found.wanted ? 0 : chosen ? names.indexOf(chosen.name) : names.length - 1;
        row.subtitle = 'Switching restarts Whisper';
        this._drawing = false;
        if (!row._connected) {
            row._connected = true;
            row.connect('notify::selected', () => {
                if (this._drawing)
                    return;
                const name = row._names[row.selected], label = row._labels[row.selected];
                run([PYTHON, SERVICE, 'mic', name]).then(r => {
                    this.toast(r.ok ? `Recording from ${label}.` : r.err || 'The microphone was not changed.');
                    this._loadMicrophones();
                });
            });
        }
        row._names = names;
        row._labels = labels;
    }

    async _loadCleanupModels() {
        const result = await settingsCommand('models');
        try {
            this._cleanupModels = JSON.parse(result.out);
        } catch {
            this._cleanupModels = [];
        }
        const prompt = await run([PYTHON, '-c',
            'import importlib.util,sys;s=importlib.util.spec_from_file_location("w",sys.argv[1]);' +
            'm=importlib.util.module_from_spec(s);s.loader.exec_module(m);print(m.POLISH_PROMPT)', SERVICE]);
        if (prompt.ok)
            this._defaultPrompt = prompt.out.trim();
        this._draw();
    }
}
