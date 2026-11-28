// Draws the Whisper Settings window, page by page, and works a few of its rows, against a
// settings file in a throwaway home folder (tests/settings_snapshot.sh sets that up). Whisper
// is never restarted from here: the window's apply step is replaced.
// Usage: gjs -m tests/settings_snapshot.js OUTPUT_DIR CONFIG_JSON_PATH
import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk?version=4.0';
import system from 'system';

import {WhisperSettings} from '../bin/whisper-settings-ui.js';

const [output, configPath] = ARGV;
const application = new Adw.Application({flags: Gio.ApplicationFlags.NON_UNIQUE});
let failures = 0;
const check = (ok, what) => {
    print(`${ok ? '  ok    ' : '  FAIL  '}${what}`);
    if (!ok)
        failures++;
};
const pause = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => (resolve(), GLib.SOURCE_REMOVE)));
const saved = () => JSON.parse(new TextDecoder().decode(Gio.File.new_for_path(configPath).load_contents(null)[1]));

function shoot(window, name) {
    const paintable = new Gtk.WidgetPaintable({widget: window});
    const snapshot = new Gtk.Snapshot();
    paintable.snapshot(snapshot, window.get_width(), window.get_height());
    window.get_renderer().render_texture(snapshot.to_node(), null).save_to_png(`${output}/${name}.png`);
}

function find(widget, test) {
    if (test(widget))
        return widget;
    for (let child = widget.get_first_child(); child; child = child.get_next_sibling()) {
        const found = find(child, test);
        if (found)
            return found;
    }
    return null;
}

application.connect('activate', async () => {
    const window = new Adw.PreferencesWindow({application, default_width: 640, default_height: 1000});
    const ui = new WhisperSettings(window);
    let applied = 0;
    ui._scheduleApply = () => applied++;            // never restart Whisper from a test
    window.present();
    try {
        await ui.build();
        await pause(1500);
        check(ui.values?.model === 'small', 'the window reads the settings file');
        for (const [page, name] of [[ui.dictationPage, '1-dictation'], ['Cleanup', '2-cleanup'],
            ['Speech', '3-speech'], ['More', '4-more']]) {
            const target = typeof page === 'string'
                ? find(window, w => w instanceof Adw.PreferencesPage && w.title === page) : page;
            window.set_visible_page(target);
            await pause(500);
            shoot(window, name);
        }
        window.set_visible_page(ui.dictationPage);
        await pause(300);

        const space = find(window, w => w instanceof Adw.SwitchRow && w.title === 'Space After Each Dictation');
        space.active = false;
        await pause(1500);
        check(saved().trailing_space === false && applied === 1, 'a switch saves its setting and asks for a restart');

        const pause_ = find(window, w => w instanceof Adw.SwitchRow && w.title === 'Pause');
        const ctrl = find(window, w => w instanceof Adw.SwitchRow && w.title === 'Right Ctrl');
        pause_.active = true;
        await pause(1500);
        check(JSON.stringify(saved().key) === JSON.stringify(['KEY_RIGHTCTRL', 'KEY_PAUSE']), 'turning a key on adds it');
        pause_.active = false;
        await pause(1200);
        ctrl.active = false;
        await pause(1200);
        check(JSON.stringify(saved().key) === JSON.stringify(['KEY_RIGHTCTRL']) && ctrl.active,
            'the last key cannot be turned off, and its switch goes back on');

        const kept = find(window, w => w instanceof Adw.SpinRow && w.title === 'Dictations Kept');
        kept.value = 50;
        await pause(1800);
        check(saved().history_size === 50, 'a number saves once it stops changing');

        const before = JSON.stringify(saved());
        const refused = await ui.save({beam_size: 'lots'});
        await pause(300);
        check(!refused && JSON.stringify(saved()) === before, 'a value Whisper cannot use is refused and nothing changes');
        check(saved().server_token === 'secret-token', 'the token and other settings are kept');
        shoot(window, '5-after-changes');
    } catch (error) {
        printerr(`settings window failed: ${error.message}\n${error.stack}`);
        failures++;
    }
    print(failures ? `\n${failures} failed` : '\nall passed');
    window.close();
    application.quit();
    system.exit(failures ? 1 : 0);
});
application.run([system.programInvocationName]);
