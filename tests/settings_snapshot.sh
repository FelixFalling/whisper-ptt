#!/bin/sh
# Runs tests/settings_snapshot.js on a hidden display, against a settings file in a
# throwaway home folder, on a private session bus. Usage: tests/settings_snapshot.sh OUTPUT_DIR
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
: "${XDG_RUNTIME_DIR:=/run/user/$(id -u)}"
export XDG_RUNTIME_DIR
out=${1:?usage: settings_snapshot.sh OUTPUT_DIR}
mkdir -p "$out"; out=$(cd "$out" && pwd)
if [ -z "${WHISPER_SETTINGS_TEST:-}" ]; then
    exec env WHISPER_SETTINGS_TEST=1 dbus-run-session -- "$0" "$out"
fi
work=$(mktemp -d)
display=whisper-settings-test
pid=""
trap 'kill $pid 2>/dev/null || true; rm -rf "$work"; rm -f "$XDG_RUNTIME_DIR/$display" "$XDG_RUNTIME_DIR/$display.lock"' EXIT
mkdir -p "$work/.config/whisper-ptt"
cat > "$work/.config/whisper-ptt/config.json" <<JSON
{"key": ["KEY_RIGHTCTRL"], "model": "small", "server": true, "server_token": "secret-token",
 "polish_prompt": "Tidy this dictation.", "history_size": 200}
JSON
mutter --headless --virtual-monitor 1280x1100 --wayland-display "$display" --no-x11 >"$work/mutter.log" 2>&1 &
pid=$!
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/$display" ] && break; sleep 0.1; done
cd "$root"
HOME="$work" WAYLAND_DISPLAY="$display" GDK_BACKEND=wayland \
    gjs -m tests/settings_snapshot.js "$out" "$work/.config/whisper-ptt/config.json" 2>&1 |
    grep -vE 'atk-bridge|AT-SPI|a11y|Gtk-CRITICAL.*register|^$' || true
