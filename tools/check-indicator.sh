#!/usr/bin/env bash
# Checks every state of the Whisper button and top-bar icon against tests/indicator_rules.js,
# in the throwaway shell of tools/shell-rig.sh (nothing in the real session is touched).
# Exit 0 when every rule holds; otherwise each broken rule and the first state that breaks it.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export RIG="${RIG:-$XDG_RUNTIME_DIR/whisper-ptt-indicator-check}"
trap '"$ROOT/tools/shell-rig.sh" stop' EXIT
"$ROOT/tools/shell-rig.sh" start >/dev/null
sleep 1
"$ROOT/tools/shell-rig.sh" eval "$(cat "$ROOT/tests/indicator_rules.js")" | python3 -c '
import ast, json, sys
raw = sys.stdin.read().strip()
ok, _, rest = raw.partition(", ")
if not ok.startswith("(true"):
    sys.exit("the shell refused the check: " + raw[:300])
result = json.loads(ast.literal_eval(rest.rstrip(")")))
if isinstance(result, str):         # Eval encodes the returned text as JSON once more
    result = json.loads(result)
print("{} states drawn, {} rules".format(result["checked"], result.get("rules", 0)))
for v in result["violations"]:
    print("BROKEN: {}\n  state: {}\n  shown: {}".format(v["rule"], json.dumps(v["state"]), json.dumps(v.get("shown"))))
sys.exit(1 if result["violations"] else 0)
'
