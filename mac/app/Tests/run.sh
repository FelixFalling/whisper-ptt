#!/bin/bash
# Runs Tests/main.swift on the Mac, against the app's own sources. From the desktop:
#   tar -C mac/app -cf - Sources Tests | ssh <mac> 'D=$(mktemp -d) && tar -xf - -C $D && $D/Tests/run.sh'
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
swiftc -O -o "$OUT/checks" Tests/main.swift \
    Sources/WhisperPTT/KeyWatcher.swift Sources/WhisperPTT/Config.swift Sources/WhisperPTT/History.swift
"$OUT/checks"
