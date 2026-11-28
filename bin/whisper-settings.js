// The Whisper Settings window, on its own (bin/whisper-settings; the system menu's
// Settings item and the app grid open it).

import Adw from 'gi://Adw?version=1';
import system from 'system';

import {WhisperSettings} from './whisper-settings-ui.js';

const application = new Adw.Application({application_id: 'io.github.felixfalling.WhisperSettings'});
application.connect('activate', () => {
    let window = application.active_window;
    if (!window) {
        window = new Adw.PreferencesWindow({application, title: 'Whisper Settings', default_width: 640, default_height: 780});
        new WhisperSettings(window).build();
    }
    window.present();
});
application.run([system.programInvocationName, ...ARGV]);
