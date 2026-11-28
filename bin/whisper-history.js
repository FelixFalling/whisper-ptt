// Dictation History: every dictation whisper-ptt kept (history.jsonl), newest first, to
// search and copy again. Started by bin/whisper-history, from the Whisper menu or the app
// grid. It only reads the file, except for Clear History.

import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import system from 'system';

// The whisper-ptt command beside this file: Clear History goes through it, so the service,
// which owns the history file, does the clearing (and forgets the last dictation too).
const CLI = GLib.build_filenamev([GLib.path_get_dirname(GLib.filename_from_uri(import.meta.url)[0]), 'whisper-ptt']);
const PATH = GLib.getenv('WHISPER_HISTORY_FILE') ??
    GLib.build_filenamev([GLib.get_user_state_dir(), 'whisper-ptt', 'history.jsonl']);

function readEntries() {
    let text = '';
    try {
        const [, bytes] = Gio.File.new_for_path(PATH).load_contents(null);
        text = new TextDecoder().decode(bytes);
    } catch {
        return [];                      // no dictation yet
    }
    const entries = [];
    for (const line of text.split('\n').reverse()) {
        try {
            const entry = JSON.parse(line);
            if (typeof entry?.text === 'string' && entry.text)
                entries.push(entry);
        } catch {
            // an empty or half-written line
        }
    }
    return entries;
}

function when(at) {
    const date = GLib.DateTime.new_from_unix_local(at ?? 0);
    const now = GLib.DateTime.new_now_local();
    const time = date.format('%-l:%M %p');
    if (date.format('%F') === now.format('%F'))
        return `Today, ${time}`;
    if (date.format('%F') === now.add_days(-1).format('%F'))
        return `Yesterday, ${time}`;
    return date.format(date.get_year() === now.get_year() ? '%a %b %-e, ' : '%b %-e %Y, ') + time;
}

class HistoryWindow {
    constructor(application) {
        this.window = new Adw.ApplicationWindow({
            application, title: 'Dictation History', default_width: 640, default_height: 760,
        });
        this.toasts = new Adw.ToastOverlay();
        const view = new Adw.ToolbarView();
        const header = new Adw.HeaderBar();
        const clear = new Gtk.Button({icon_name: 'user-trash-symbolic', tooltip_text: 'Clear History'});
        clear.connect('clicked', () => this.confirmClear());
        header.pack_end(clear);
        view.add_top_bar(header);

        this.search = new Gtk.SearchEntry({placeholder_text: 'Search dictations', hexpand: true});
        this.search.connect('search-changed', () => this.list.invalidate_filter());
        this.search.set_key_capture_widget(this.window);
        const searchBar = new Adw.Clamp({
            maximum_size: 720, margin_top: 6, margin_bottom: 6, margin_start: 12, margin_end: 12,
            child: this.search,
        });
        view.add_top_bar(searchBar);

        this.list = new Gtk.ListBox({selection_mode: Gtk.SelectionMode.NONE, css_classes: ['boxed-list']});
        this.list.set_filter_func(row => {
            const query = this.search.text.trim().toLowerCase();
            return !query || row.text.toLowerCase().includes(query);
        });
        this.empty = new Adw.StatusPage({
            icon_name: 'audio-input-microphone-symbolic', title: 'No Dictations Yet',
            description: 'Each dictation is kept here so you can copy it again.',
        });
        const scrolled = new Gtk.ScrolledWindow({
            hscrollbar_policy: Gtk.PolicyType.NEVER, vexpand: true,
            child: new Adw.Clamp({
                maximum_size: 720, margin_top: 6, margin_bottom: 18, margin_start: 12, margin_end: 12,
                child: this.list,
            }),
        });
        this.stack = new Gtk.Stack();
        this.stack.add_named(scrolled, 'list');
        this.stack.add_named(this.empty, 'empty');
        view.set_content(this.stack);
        this.toasts.set_child(view);
        this.window.set_content(this.toasts);

        // Follows the file, so a dictation made while the window is open shows up in it.
        this.monitor = Gio.File.new_for_path(PATH).monitor_file(Gio.FileMonitorFlags.NONE, null);
        this.monitor.set_rate_limit(300);
        this.monitor.connect('changed', (_monitor, _file, _other, event) => {
            if (event === Gio.FileMonitorEvent.CHANGES_DONE_HINT || event === Gio.FileMonitorEvent.DELETED ||
                event === Gio.FileMonitorEvent.CREATED || event === Gio.FileMonitorEvent.RENAMED ||
                event === Gio.FileMonitorEvent.MOVED_IN)
                this.load();
        });
        this.load();
    }

    load() {
        for (let row = this.list.get_first_child(); row;) {
            const next = row.get_next_sibling();
            this.list.remove(row);
            row = next;
        }
        const entries = readEntries();
        for (const entry of entries)
            this.list.append(this.row(entry));
        this.stack.visible_child_name = entries.length ? 'list' : 'empty';
    }

    row(entry) {
        const row = new Gtk.ListBoxRow({activatable: false});
        row.text = entry.text;
        const box = new Gtk.Box({spacing: 12, margin_top: 10, margin_bottom: 10, margin_start: 14, margin_end: 8});
        const words = new Gtk.Box({orientation: Gtk.Orientation.VERTICAL, spacing: 4, hexpand: true});
        words.append(new Gtk.Label({
            label: when(entry.at) + (entry.typed === false ? '   Not typed' : ''),
            xalign: 0, css_classes: ['caption', 'dim-label'],
        }));
        words.append(new Gtk.Label({
            label: entry.text, xalign: 0, wrap: true, selectable: true,
            wrap_mode: 2 /* Pango.WrapMode.WORD_CHAR */,
        }));
        const copy = new Gtk.Button({
            icon_name: 'edit-copy-symbolic', valign: Gtk.Align.START, css_classes: ['flat'],
            tooltip_text: 'Copy',
        });
        copy.connect('clicked', () => {
            this.window.get_clipboard().set(entry.text);
            this.toasts.add_toast(new Adw.Toast({title: 'Copied', timeout: 2}));
        });
        box.append(words);
        box.append(copy);
        row.set_child(box);
        return row;
    }

    confirmClear() {
        const dialog = new Adw.AlertDialog({
            heading: 'Clear the dictation history?',
            body: 'Every kept dictation is deleted. New dictations are kept again from now on.',
        });
        dialog.add_response('cancel', 'Cancel');
        dialog.add_response('clear', 'Clear');
        dialog.set_response_appearance('clear', Adw.ResponseAppearance.DESTRUCTIVE);
        dialog.set_default_response('cancel');
        dialog.set_close_response('cancel');
        dialog.connect('response', (_dialog, response) => {
            if (response !== 'clear')
                return;
            // Writing the file from here did nothing (an empty buffer reached GLib as NULL)
            // and would race the service's own writes; the service is asked instead.
            let process;
            try {
                process = Gio.Subprocess.new([CLI, 'history', '--clear'],
                    Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_PIPE);
            } catch (error) {
                this.toasts.add_toast(new Adw.Toast({title: `Could not clear: ${error.message}`}));
                return;
            }
            process.communicate_utf8_async(null, null, (source, result) => {
                let problem = '';
                try {
                    const [, , stderr] = source.communicate_utf8_finish(result);
                    if (!source.get_successful())
                        problem = stderr.trim() || 'Clearing failed.';
                } catch (error) {
                    problem = error.message;
                }
                this.toasts.add_toast(new Adw.Toast({title: problem || 'History cleared', timeout: problem ? 6 : 2}));
                this.load();
            });
        });
        dialog.present(this.window);
    }
}

const application = new Adw.Application({application_id: 'io.github.felixfalling.WhisperHistory'});
application.connect('activate', () => {
    if (!application.active_window)
        new HistoryWindow(application);
    application.active_window.present();
});
application.run([system.programInvocationName, ...ARGV]);
