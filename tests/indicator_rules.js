// Run inside the throwaway shell by tools/check-indicator.sh. Puts the Whisper button and
// top-bar icon through every combination of what systemd says, what the service says, the
// Cleanup setting, a dictation that just ended and a switch in progress, in order and then
// shuffled (so every change from one state to another is drawn too), and checks each
// against the rules below. Each rule is a breaking point that was found by using it.
// The result is JSON: {checked, violations: [{rule, state}]}.
(() => {
    const Gio = imports.gi.Gio;
    const qs = Main.panel.statusArea.quickSettings;
    const ind = qs._indicators.get_children().find(child => child._whisper);
    if (!ind)
        return JSON.stringify({checked: 0, violations: [{rule: 'the Whisper indicator is loaded', state: {}}]});

    const UNITS = ['unknown', 'inactive', 'activating', 'active', 'reloading', 'deactivating', 'failed'];
    const STATES = [null, 'starting', 'idle', 'recording', 'working'];
    const NOTES = ['', 'Microphone not connected'];
    const OUTCOMES = [null, 'typed', 'nothing'];
    const SWITCHING = [null, 'on', 'off', 'cleanup'];
    const STALE_PID = 4242;

    const iconName = icon => icon.gicon instanceof Gio.FileIcon
        ? icon.gicon.get_file().get_basename() : icon.icon_name;
    const ALLOWED_ICONS = ['whisper-ptt-symbolic.svg', 'dialog-warning-symbolic',
        'object-select-symbolic', 'microphone-disabled-symbolic'];
    const LOOKS = ['whisper-ptt-recording', 'whisper-ptt-problem', 'whisper-ptt-done'];

    const rules = [
        ['Cleanup is blue only while Whisper is on', (s, v) => !v.cleanupChecked || s.on],
        ['Cleanup can be clicked only while Whisper is on and not switching',
            (s, v) => !v.cleanupReactive || (s.on && !s.switching)],
        ['the Whisper button is blue exactly when Whisper is on', (s, v) => v.whisperChecked === s.on],
        ['something is in the top bar exactly when Whisper is on',
            (s, v) => (v.icon !== null || v.spinner) === s.on && v.indicatorVisible === s.on],
        ['never the icon and the spinner at once', (s, v) => !(v.icon !== null && v.spinner)],
        ['the spinner turns only while starting or transcribing',
            (s, v) => !v.spinner || s.unit === 'activating' || s.busy],
        ["the top-bar icon is always one of Whisper's own", (s, v) => v.icon === null || ALLOWED_ICONS.includes(v.icon)],
        ['recording is the red W',
            (s, v) => !(s.unit === 'active' && s.effective === 'recording') ||
                (v.icon === 'whisper-ptt-symbolic.svg' && v.looks.join() === 'whisper-ptt-recording')],
        ['ready is the plain W',
            (s, v) => !(s.unit === 'active' && s.effective === 'idle' && !s.note && !s.outcome) ||
                (v.icon === 'whisper-ptt-symbolic.svg' && v.looks.length === 0)],
        ['a check or "nothing heard" only after a dictation, with Whisper on',
            (s, v) => !['object-select-symbolic', 'microphone-disabled-symbolic'].includes(v.icon) ||
                (s.on && s.outcome)],
        ['at most one colour at a time', (s, v) => v.looks.length <= 1],
        ['the Whisper button always says something', (s, v) => v.subtitle.length > 0],
    ];

    const combos = [];
    for (const unit of UNITS)
        for (const state of STATES)
            for (const note of NOTES)
                for (const polish of [true, false])
                    for (const outcome of OUTCOMES)
                        for (const switching of SWITCHING)
                            for (const stale of [false, true])
                                combos.push({unit, state, note, polish, outcome, switching, stale});

    // The same states again in a shuffled order (a fixed seed, so a failure repeats).
    let seed = 20261128;
    const random = () => (seed = (seed * 1103515245 + 12345) % 2147483648) / 2147483648;
    const shuffled = combos.slice();
    for (let i = shuffled.length - 1; i > 0; i--) {
        const j = Math.floor(random() * (i + 1));
        [shuffled[i], shuffled[j]] = [shuffled[j], shuffled[i]];
    }

    const saved = {unit: ind._unit, status: ind._status, polish: ind._polish, outcome: ind._outcome,
        switching: ind._switching, stalePid: ind._stalePid};
    const violations = [];
    const seen = new Set();
    let checked = 0;
    for (const c of [...combos, ...shuffled]) {
        ind._unit = c.unit;
        ind._status = c.state === null ? null
            : {state: c.state, note: c.note, microphone: 'Snowball', last: 'x', pid: c.stale ? STALE_PID : 1};
        ind._stalePid = STALE_PID;
        ind._polish = c.polish;
        ind._outcome = c.outcome;
        ind._switching = c.switching;
        ind._render();
        const on = ['active', 'activating', 'reloading'].includes(c.unit);
        const effective = c.state !== null && c.stale ? 'starting' : c.state;
        const s = {...c, on, effective, busy: c.unit === 'active' && ['starting', 'working'].includes(effective)};
        const v = {
            icon: ind._icon.visible ? iconName(ind._icon) : null,
            spinner: ind._spinner.visible && ind._spinner.content !== null,
            indicatorVisible: ind.visible,
            looks: LOOKS.filter(name => ind._icon.has_style_class_name(name)),
            whisperChecked: ind._whisper.checked,
            cleanupChecked: ind._cleanup.checked,
            cleanupReactive: ind._cleanup.reactive,
            subtitle: ind._whisper.subtitle ?? '',
        };
        checked++;
        for (const [rule, holds] of rules) {
            if (!holds(s, v) && !seen.has(rule)) {
                seen.add(rule);         // the first state that breaks each rule is enough to fix it
                violations.push({rule, state: c, shown: v});
            }
        }
    }
    // What a damaged or hand-edited status.json can hold, through the path the file takes.
    const DAMAGED = [null, 5, 'text', [], {}, {state: 42}, {state: 'recording', note: {}},
        {state: 'idle', note: ['x']}, {last: 5}, {last: {}}, {result: 'typed', result_at: 'soon'},
        {result: {}, result_at: 1e12}, {microphone: 7}, {state: 'idle', pid: 'x'},
        {state: 'working', result_at: NaN}, {state: 'banana'}];
    for (const unit of ['active', 'inactive']) {
        ind._unit = unit;
        ind._outcome = null;
        ind._switching = null;
        for (const raw of DAMAGED) {
            checked++;
            try {
                ind._setStatus(raw);
            } catch (error) {
                violations.push({rule: 'a damaged status.json is drawn without an error',
                    state: {unit, raw: JSON.stringify(raw)}, shown: String(error)});
                continue;
            }
            const on = unit === 'active';
            const visible = ind._icon.visible || (ind._spinner.visible && ind._spinner.content !== null);
            if (visible !== on)
                violations.push({rule: 'a damaged status.json still shows whether Whisper is on',
                    state: {unit, raw: JSON.stringify(raw)}, shown: {visible}});
        }
    }
    // One result from the future must not hide every later one.
    ind._unit = 'active';
    ind._resultAt = null;
    ind._setStatus({state: 'idle', result: 'typed', result_at: 1});
    ind._setStatus({state: 'idle', result: 'typed', result_at: 9e12});
    ind._outcome = null;
    ind._setStatus({state: 'idle', result: 'typed', result_at: 100});
    checked++;
    if (ind._outcome !== 'typed')
        violations.push({rule: 'a result after one from the future still shows its mark', state: {}, shown: {outcome: ind._outcome}});

    // A failure right after a typed dictation shows at once, not after the check mark.
    ind._setStatus({state: 'idle', result: 'typed', result_at: 200});
    ind._setStatus({state: 'idle', result: 'failed', result_at: 201, note: 'Could not type the text'});
    checked++;
    if (ind._outcome !== null || !ind._icon.has_style_class_name('whisper-ptt-problem'))
        violations.push({rule: 'a failure right after a success shows at once', state: {},
            shown: {outcome: ind._outcome, icon: ind._icon.icon_name}});
    ind._clearOutcome();

    Object.assign(ind, {_unit: saved.unit, _status: saved.status, _polish: saved.polish,
        _outcome: saved.outcome, _switching: saved.switching, _stalePid: saved.stalePid});
    ind._render();
    return JSON.stringify({checked, rules: rules.length, violations});
})()
